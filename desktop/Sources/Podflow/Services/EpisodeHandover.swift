import Foundation

/// Lets either host take over an episode's production. The app that owns an
/// episode keeps a copy of its folder on the podcast server's FTP and records
/// it in the backend; the other host's app downloads that copy and becomes
/// the owner, and the former owner then puts its folder aside.
@MainActor
struct EpisodeHandover {
    /// One app install: `id` is stable, `name` is the Mac's name for people.
    struct Owner: Equatable, Sendable {
        var id: String
        var name: String
    }

    enum HandoverError: LocalizedError, Equatable {
        case backendRequired
        case alreadyOnThisMac
        case unavailable(String)

        var errorDescription: String? {
            switch self {
            case .backendRequired:
                return "Dafür muss das Backend eingerichtet und erreichbar sein."
            case .alreadyOnThisMac:
                return "Diese Episode liegt schon auf diesem Mac."
            case .unavailable(let reason):
                return reason
            }
        }
    }

    /// Folder for all copies on the FTP. The FTP root is served on the web
    /// without a listing, so each episode gets an unguessable subfolder.
    static let remoteRoot = "podflow-handover"
    /// Uploaded after the files: `<remote name>\t<local name>` per file. The
    /// FTP server lists no hidden files, so a download goes by this list.
    static let manifest = "handover.txt"
    /// In the episode folder: where its copy is and what was uploaded.
    static let syncFile = ".podflow-sync.json"

    struct Item: Equatable {
        var local: URL
        var name: String
        var remoteName: String
        /// Size and modification time; a change means upload again.
        var fingerprint: String
    }

    private struct SyncRecord: Codable {
        var dir: String
        var files: [String: String] = [:]
    }

    let store: EpisodeStore
    let backend: () -> BackendClientProtocol?
    let ftp: FTPTransport

    // MARK: Rules

    /// Why the episode cannot be taken over now, or nil if it can.
    static func takeOverBlocker(_ episode: Episode) -> String? {
        if episode.isLocal { return HandoverError.alreadyOnThisMac.errorDescription }
        guard let copy = episode.handover, !copy.dir.isEmpty else {
            return "Vom anderen Mac liegt noch keine Kopie auf dem Server. Sie entsteht, sobald dort Podflow 1.7 oder neuer läuft und das Video bei Auphonic ist."
        }
        if episode.status(of: StepID.auphonicUpload) != .done {
            return "Übernehmen geht erst, wenn das Video bei Auphonic ist."
        }
        if episode.hasStepInProgress {
            return "Auf \(copy.from.isEmpty ? "dem anderen Mac" : copy.from) läuft gerade ein Schritt. Warte, bis er fertig ist."
        }
        return nil
    }

    /// The local folder is stale: another install took the episode over.
    static func isTakenOver(_ episode: Episode, from owner: Owner) -> Bool {
        guard episode.isLocal, let copy = episode.handover else { return false }
        return !copy.owner.isEmpty && copy.owner != owner.id
    }

    // MARK: Sync

    /// What a copy holds: the episode's files and the plugin's hidden Auphonic
    /// markers, so the production is neither created nor published twice.
    /// Not the video: a copy is only made once Auphonic has it.
    func items(in folder: URL) -> [Item] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted().filter(Self.isCopied).compactMap { name in
            let url = folder.appendingPathComponent(name)
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true else { return nil }
            let mtime = values.contentModificationDate?.timeIntervalSince1970 ?? 0
            return Item(local: url, name: name, remoteName: Self.remoteName(name),
                        fingerprint: "\(values.fileSize ?? 0)-\(mtime)")
        }
    }

    private static func isCopied(_ name: String) -> Bool {
        if name == EpisodeFile.auphonicProduction || name.hasPrefix(EpisodeFile.auphonicPublishedPrefix) {
            return true
        }
        return !name.hasPrefix(".") && name != manifest
    }

    /// `.x` is stored as `dot.x`: the FTP server may hide or refuse dot files.
    private static func remoteName(_ name: String) -> String {
        name.hasPrefix(".") ? "dot\(name)" : name
    }

    /// Brings the episode's copy up to date: uploads changed files, then the
    /// manifest, and records the copy with this install as owner. Skips
    /// episodes Auphonic has no video for yet, live ones and ones another
    /// install owns. Returns whether anything was sent.
    @discardableResult
    func sync(_ episode: Episode, as owner: Owner) async throws -> Bool {
        guard let folder = episode.folderURL, let state = store.readState(in: folder),
              state.status(of: StepID.auphonicUpload) == .done,
              episode.phase != .live,
              !Self.isTakenOver(episode, from: owner) else { return false }
        guard let client = backend() else { throw HandoverError.backendRequired }

        var record = readSyncRecord(in: folder)
            ?? SyncRecord(dir: "\(Self.remoteRoot)/\(state.number)-\(UUID().uuidString.lowercased())")
        let items = items(in: folder)
        let changed = items.filter { record.files[$0.name] != $0.fingerprint }
        let gone = Set(record.files.keys).subtracting(items.map(\.name))
        let recorded = episode.handover.map { $0.dir == record.dir && $0.owner == owner.id } ?? false
        guard !changed.isEmpty || !gone.isEmpty || !recorded else { return false }

        for item in changed {
            try await ftp.upload(item.local, to: "\(record.dir)/\(item.remoteName)")
            record.files[item.name] = item.fingerprint
            try writeSyncRecord(record, in: folder)
        }
        try await uploadManifest(items, to: record.dir)
        if !gone.isEmpty {
            try? await ftp.remove(files: gone.map { "\(record.dir)/\(Self.remoteName($0))" }, directories: [])
            for name in gone { record.files[name] = nil }
            try writeSyncRecord(record, in: folder)
        }
        try await client.offerHandover(
            number: state.number, handover: BackendHandover(dir: record.dir, from: owner.name, owner: owner.id))
        return true
    }

    private func uploadManifest(_ items: [Item], to dir: String) async throws {
        let text = items.map { "\($0.remoteName)\t\($0.name)" }.joined(separator: "\n") + "\n"
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("podflow-\(UUID().uuidString)-\(Self.manifest)")
        try text.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        try await ftp.upload(file, to: "\(dir)/\(Self.manifest)")
    }

    // MARK: Take over

    /// Downloads the episode's copy into the episodes folder and makes this
    /// install its owner. The former owner's app puts its folder aside on its
    /// next sync.
    func takeOver(_ episode: Episode, as owner: Owner, progress: @escaping (String) -> Void) async throws {
        if let blocker = Self.takeOverBlocker(episode) { throw HandoverError.unavailable(blocker) }
        guard let copy = episode.handover else { return }
        guard let client = backend() else { throw HandoverError.backendRequired }

        let staging = try store.makeStagingFolder(for: episode.number)
        do {
            progress("Lade die Dateiliste …")
            let entries = try await manifest(of: copy.dir, into: staging)
            for entry in entries {
                progress("Lade \(entry.local) herunter …")
                try await ftp.download("\(copy.dir)/\(entry.remote)", to: staging.appendingPathComponent(entry.local))
            }
            let files = Dictionary(uniqueKeysWithValues: items(in: staging).map { ($0.name, $0.fingerprint) })
            try writeSyncRecord(SyncRecord(dir: copy.dir, files: files), in: staging)
            try store.adopt(staging, number: episode.number)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
        progress("Melde die Übernahme …")
        try await client.offerHandover(
            number: episode.number, handover: BackendHandover(dir: copy.dir, from: owner.name, owner: owner.id))
        progress("Übernommen.")
    }

    /// Deletes an episode's copy from the FTP. Best effort.
    func removeCopy(_ copy: BackendHandover) async {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("podflow-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let entries = (try? await manifest(of: copy.dir, into: scratch)) ?? []
        let files = (entries.map(\.remote) + [Self.manifest]).map { "\(copy.dir)/\($0)" }
        try? await ftp.remove(files: files, directories: [copy.dir])
    }

    /// Reads the copy's manifest; drops lines whose names could leave the folder.
    private func manifest(of dir: String, into folder: URL) async throws -> [(remote: String, local: String)] {
        let file = folder.appendingPathComponent(Self.manifest)
        try await ftp.download("\(dir)/\(Self.manifest)", to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        return try String(contentsOf: file, encoding: .utf8).split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2, Self.isSafeName(parts[0]), Self.isSafeName(parts[1]) else { return nil }
            return (parts[0], parts[1])
        }
    }

    /// A plain file name: the manifest comes from the server, so it must not
    /// write outside the episode folder.
    static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/")
    }

    // MARK: Sync record

    private func readSyncRecord(in folder: URL) -> SyncRecord? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(Self.syncFile)) else { return nil }
        return try? JSONDecoder().decode(SyncRecord.self, from: data)
    }

    private func writeSyncRecord(_ record: SyncRecord, in folder: URL) throws {
        try JSONEncoder().encode(record).write(to: folder.appendingPathComponent(Self.syncFile), options: .atomic)
    }
}
