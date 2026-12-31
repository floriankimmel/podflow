import Combine
import Foundation
import SwiftUI

/// Central view model: local episode folders merged with the shared backend
/// status, and the headless Claude runs (prepare / publish) for an episode.
@MainActor
final class AppModel: ObservableObject {
    typealias ConnectionState = EpisodeCatalog.Connection

    /// One thing at a time: a pipeline run, taking an episode over or
    /// replacing its images.
    struct ActiveRun: Equatable {
        enum Kind: Equatable {
            case run(RunMode)
            case takeOver
            case updateImages

            /// Name in the remote log.
            var logName: String {
                switch self {
                case .run(let mode): return mode.rawValue
                case .takeOver: return "takeover"
                case .updateImages: return "update-images"
                }
            }
        }

        var episodeNumber: String
        var kind: Kind

        var mode: RunMode? {
            if case .run(let mode) = kind { return mode }
            return nil
        }
    }

    @Published var episodes: [Episode] = []
    @Published var selectedEpisodeNumber: String?
    @Published var connection: ConnectionState = .unconfigured
    @Published var activeRun: ActiveRun?
    @Published var runLog: [String] = []
    @Published var lastError: String?
    @Published var claudeStatus: ClaudeSetup.Status?

    let settings: SettingsStore
    let setup: ClaudeSetup
    /// Rebuilt when the episodes folder changes in the settings.
    private(set) var store: EpisodeStore
    private(set) var pipeline: EpisodePipeline
    private(set) var catalog: EpisodeCatalog

    private var pollTask: Task<Void, Never>?
    private var folderObserver: AnyCancellable?
    private var secretsObserver: AnyCancellable?
    private var launchReported = false
    /// Remote log (backend `/events`, read with `make logs`) plus ~/Library/Logs/Podflow.
    let reporter: EventReporter

    init(
        settings: SettingsStore,
        setup: ClaudeSetup = ClaudeSetup(),
        backend: (() -> BackendClientProtocol?)? = nil,
        reporter: EventReporter = EventReporter()
    ) {
        self.settings = settings
        self.setup = setup
        self.reporter = reporter
        let backend = backend ?? { [settings] in
            guard settings.isBackendConfigured else { return nil }
            return BackendClient(baseURL: settings.backendURL, workspaceKey: settings.workspaceKey)
        }
        self.backend = backend
        let store = EpisodeStore(root: settings.episodesFolderURL)
        self.store = store
        self.pipeline = EpisodePipeline(store: store, runner: ClaudeRunner(setup: setup))
        self.catalog = EpisodeCatalog(store: store, backend: backend)
        folderObserver = settings.$episodesFolder
            .dropFirst()
            .removeDuplicates()
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.useEpisodesFolder(self.settings.episodesFolderURL)
            }
        secretsObserver = settings.$secrets
            .sink { [reporter] secrets in
                let values = Array(secrets.values)
                Task { await reporter.setSecrets(values) }
            }
    }

    // MARK: Remote log

    /// Fire-and-forget: logging must never block or fail the UI.
    func log(_ kind: String, _ level: AppEvent.Level = .info, episode: String? = nil,
             message: String, detail: String? = nil) {
        let client = backend()
        Task { [reporter] in
            await reporter.report(kind, level, episode: episode, message: message, detail: detail, client: client)
        }
    }

    /// App start: report the launch, crash reports written since the last launch, and send
    /// events that were queued while offline.
    func reportLaunch() {
        guard !launchReported else { return }
        launchReported = true
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        log("app_start", message: "Podflow gestartet (macOS \(os))")
        var crashes = CrashReports()
        for crash in crashes.new() {
            log("crash", .error, message: "Absturz: \(crash.name)", detail: crash.text)
        }
    }

    private let backend: () -> BackendClientProtocol?

    private func useEpisodesFolder(_ root: URL) {
        store = EpisodeStore(root: root)
        pipeline = EpisodePipeline(store: store, runner: ClaudeRunner(setup: setup))
        catalog = EpisodeCatalog(store: store, backend: backend)
        selectedEpisodeNumber = nil
        Task { await refresh() }
    }

    var selectedEpisode: Episode? {
        episodes.first { $0.id == selectedEpisodeNumber }
    }

    func isRunning(_ episode: Episode) -> Bool {
        activeRun?.episodeNumber == episode.id
    }

    var nextEpisodeNumber: String {
        EpisodeStore.nextNumber(known: episodes.map(\.number))
    }

    // MARK: Refresh

    func refresh() async {
        let listing = await catalog.list()
        episodes = listing.episodes
        connection = listing.connection
    }

    /// Re-reads `state.json` of the local episodes (cheap; used while a run is active).
    func reloadLocalState() {
        for index in episodes.indices {
            guard let folder = episodes[index].folderURL, let state = store.readState(in: folder) else { continue }
            if episodes[index].state != state { episodes[index].state = state }
        }
    }

    func refreshClaudeStatus() async {
        claudeStatus = await setup.status()
    }

    // MARK: Episodes

    func createEpisode(number: String, title: String, type: EpisodeType, video: URL?, transcript: URL?) async throws {
        do {
            try await catalog.create(number: number, title: title, type: type, video: video, transcript: transcript)
            log("episode_created", episode: number,
                message: "Episode angelegt: \(title) (\(type.rawValue), Video \(video?.lastPathComponent ?? "–"), Transkript \(transcript?.lastPathComponent ?? "–"))")
        } catch {
            log("episode_create_failed", .error, episode: number, message: error.localizedDescription,
                detail: "Video: \(video?.path ?? "–")\nTranskript: \(transcript?.path ?? "–")")
            throw error
        }
        await refresh()
        selectedEpisodeNumber = number
    }

    /// Removes the episode from the shared status (for both hosts) and, when
    /// it is on this Mac, moves its folder to the Trash. Nothing is removed
    /// from Auphonic, YouTube or WordPress.
    func deleteEpisode(_ episode: Episode) async {
        guard !isRunning(episode) else { return }
        lastError = nil
        do {
            try await catalog.delete(episode)
            if let copy = episode.handover, !ftpMissing { await handover.removeCopy(copy) }
            if selectedEpisodeNumber == episode.id { selectedEpisodeNumber = nil }
        } catch {
            lastError = "Episode konnte nicht gelöscht werden: \(error.localizedDescription)"
            log("episode_delete_failed", .error, episode: episode.id, message: error.localizedDescription)
        }
        await refresh()
    }

    // MARK: Handover

    /// This app install as owner of the episodes on this Mac.
    var owner: EpisodeHandover.Owner {
        EpisodeHandover.Owner(
            id: settings.installationID,
            name: Host.current().localizedName ?? ProcessInfo.processInfo.hostName)
    }

    private var handover: EpisodeHandover {
        EpisodeHandover(store: store, backend: backend, ftp: CurlFTP(
            host: settings.ftpHost, port: settings.ftpPort,
            user: settings.secret(.ftpUser), password: settings.secret(.ftpPassword)))
    }

    private var ftpMissing: Bool {
        settings.ftpHost.isEmpty || settings.secret(.ftpUser).isEmpty || settings.secret(.ftpPassword).isEmpty
    }

    private var syncTask: Task<Void, Never>?
    private var syncing = false

    /// Every two minutes: keep the copies of this Mac's episodes current, and
    /// put aside the ones the other host took over.
    func startSync() {
        guard syncTask == nil else { return }
        syncTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.syncEpisodes()
                try? await Task.sleep(for: .seconds(120))
            }
        }
    }

    func syncEpisodes() async {
        guard !syncing, !ftpMissing else { return }
        syncing = true
        defer { syncing = false }
        await refresh()
        guard connection == .connected else { return }
        let handover = handover
        let owner = owner
        var changed = false
        for episode in episodes where episode.isLocal && activeRun?.episodeNumber != episode.id {
            if EpisodeHandover.isTakenOver(episode, from: owner) {
                do {
                    try store.retire(number: episode.number)
                    changed = true
                    log("episode_released", episode: episode.id,
                        message: "Von \(episode.handover?.from ?? "–") übernommen; Ordner beiseitegelegt")
                } catch {
                    log("episode_release_failed", .error, episode: episode.id, message: error.localizedDescription)
                }
                continue
            }
            do {
                if try await handover.sync(episode, as: owner) { changed = true }
            } catch {
                log("sync_failed", .warning, episode: episode.id, message: "Kopie für die Übergabe: \(error.localizedDescription)")
            }
        }
        if changed { await refresh() }
    }

    /// Downloads an episode of the other host's Mac and takes over its production.
    func takeOver(_ episode: Episode) async {
        guard activeRun == nil else { return }
        lastError = nil
        guard !ftpMissing else {
            lastError = "In den Einstellungen fehlt noch: FTP-Zugang."
            return
        }
        activeRun = ActiveRun(episodeNumber: episode.id, kind: .takeOver)
        runLog = []
        let started = Date()
        log("takeover_start", episode: episode.id, message: "Übernahme von \(episode.handover?.from ?? "–") gestartet")
        do {
            try await handover.takeOver(episode, as: owner) { [weak self] line in self?.appendLog(line) }
            log("takeover_done", episode: episode.id, message: "Übernahme fertig nach \(Self.duration(since: started))")
        } catch {
            lastError = "Übernehmen fehlgeschlagen: \(error.localizedDescription)"
            log("takeover_failed", .error, episode: episode.id, message: lastError ?? "",
                detail: runLog.joined(separator: "\n"))
        }
        activeRun = nil
        await refresh()
    }

    // MARK: Runs

    func startPrepare(_ episode: Episode) async {
        await track(.run(.prepare), episode) { [pipeline, settings = settings.pipelineSettings] onLog in
            try await pipeline.prepare(episode, settings: settings, onLog: onLog)
        }
    }

    func startPublish(_ episode: Episode, review: EpisodePipeline.Review) async {
        await track(.run(.publish), episode) { [pipeline, catalog, settings = settings.pipelineSettings] onLog in
            let state = try await pipeline.publish(episode, review: review, settings: settings, onLog: onLog)
            await catalog.announceRelease(number: episode.number, releaseDate: review.releaseDate)
            return state
        }
    }

    /// Puts the picked Cover and featured image of a published episode online.
    func updateImages(_ episode: Episode, coverFile: String, featuredFile: String) async {
        await track(.updateImages, episode) { [pipeline, settings = settings.pipelineSettings] onLog in
            try await pipeline.updateImages(
                episode, coverFile: coverFile, featuredFile: featuredFile, settings: settings, onLog: onLog)
        }
    }

    /// UI bookkeeping around one pipeline run: one run at a time, live log,
    /// live step status, error banner.
    private func track(
        _ kind: ActiveRun.Kind,
        _ episode: Episode,
        _ work: @escaping (@escaping @Sendable (String) -> Void) async throws -> EpisodeState
    ) async {
        guard activeRun == nil else { return }
        if EpisodeHandover.isTakenOver(episode, from: owner) {
            lastError = "\(episode.handover?.from ?? "Der andere Mac") hat die Episode übernommen."
            return
        }
        activeRun = ActiveRun(episodeNumber: episode.id, kind: kind)
        runLog = []
        lastError = nil
        startPolling(episode)
        let started = Date()
        log("run_start", episode: episode.id, message: "\(kind.logName) gestartet")
        do {
            _ = try await work { [weak self] line in
                Task { @MainActor in self?.appendLog(line) }
            }
            log("run_done", episode: episode.id,
                message: "\(kind.logName) fertig nach \(Self.duration(since: started))")
        } catch {
            lastError = error.localizedDescription
            log("run_failed", .error, episode: episode.id,
                message: "\(kind.logName) fehlgeschlagen nach \(Self.duration(since: started)): \(error.localizedDescription)",
                detail: runLog.suffix(200).joined(separator: "\n"))
        }
        stopPolling()
        activeRun = nil
        await refresh()
        Task { await syncEpisodes() }
    }

    private static func duration(since start: Date) -> String {
        duration(seconds: Int(Date().timeIntervalSince(start)))
    }

    private static func duration(seconds: Int) -> String {
        seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min \(seconds % 60) s"
    }

    private func appendLog(_ line: String) {
        runLog.append(line)
        if runLog.count > 500 { runLog.removeFirst(runLog.count - 500) }
    }

    private func startPolling(_ episode: Episode) {
        pollTask?.cancel()
        // An upload from an earlier run is already in the log.
        var loggedUpload = episode.folderURL.flatMap(store.readState)?.upload
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self else { return }
                self.reloadLocalState()
                let upload = self.episodes.first { $0.id == episode.id }?.state?.upload
                if let upload, upload != loggedUpload {
                    loggedUpload = upload
                    self.logUpload(upload, episode: episode.id)
                }
            }
        }
    }

    private func logUpload(_ upload: UploadStats, episode: String) {
        log("upload_done", episode: episode,
            message: "Video hochgeladen: \(upload.size) in \(Self.duration(seconds: Int(upload.seconds))) (\(upload.speed))")
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }
}
