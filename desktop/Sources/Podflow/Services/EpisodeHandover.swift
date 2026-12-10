import Foundation

/// Hands an episode's production to the other host through the podcast
/// server's FTP. Handing over uploads the episode folder, offers it in the
/// backend and puts the local folder aside; taking over downloads it into
/// the episodes folder, withdraws the offer and deletes the upload.
@MainActor
struct EpisodeHandover {
    enum HandoverError: LocalizedError, Equatable {
        case backendRequired
        case notOnThisMac
        case alreadyOnThisMac
        case notOffered
        case videoMissing(String)

        var errorDescription: String? {
            switch self {
            case .backendRequired:
                return "Zum Übergeben muss das Backend eingerichtet und erreichbar sein."
            case .notOnThisMac:
                return "Diese Episode liegt nicht auf diesem Mac."
            case .alreadyOnThisMac:
                return "Diese Episode liegt schon auf diesem Mac."
            case .notOffered:
                return "Diese Episode wurde nicht übergeben."
            case .videoMissing(let path):
                return "Das Video wurde noch nicht zu Auphonic hochgeladen und liegt nicht mehr hier: \(path)"
            }
        }
    }

    /// Folder for all handovers on the FTP. The FTP root is served on the
    /// web without a listing, so each episode gets an unguessable subfolder.
    static let remoteRoot = "podflow-handover"
    /// Uploaded last: `<remote name>\t<local name>` per file. The FTP server
    /// lists no hidden files, so the download goes by this list.
    static let manifest = "handover.txt"
    /// Local and remote base name of the video, when it is handed over.
    static let videoBase = "video"

    struct Item: Equatable {
        var local: URL
        var name: String
        var remoteName: String
    }

    let store: EpisodeStore
    let backend: () -> BackendClientProtocol?
    let ftp: FTPTransport

    /// What a handover uploads: the episode's files and the plugin's hidden
    /// Auphonic markers, plus the video while Auphonic does not have it yet.
    func items(in folder: URL, state: EpisodeState) throws -> [Item] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var items = names.sorted().filter(Self.isHandedOver).compactMap { name -> Item? in
            let url = folder.appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue else { return nil }
            return Item(local: url, name: name, remoteName: Self.remoteName(name))
        }
        if state.status(of: StepID.auphonicUpload) != .done {
            let video = URL(fileURLWithPath: state.video)
            guard FileManager.default.fileExists(atPath: video.path) else {
                throw HandoverError.videoMissing(state.video)
            }
            let name = video.pathExtension.isEmpty ? Self.videoBase : "\(Self.videoBase).\(video.pathExtension)"
            items.append(Item(local: video, name: name, remoteName: name))
        }
        return items
    }

    private static func isHandedOver(_ name: String) -> Bool {
        if name == EpisodeFile.auphonicProduction || name.hasPrefix(EpisodeFile.auphonicPublishedPrefix) {
            return true
        }
        return !name.hasPrefix(".") && name != manifest
    }

    /// `.x` is stored as `dot.x`: the FTP server may hide or refuse dot files.
    private static func remoteName(_ name: String) -> String {
        name.hasPrefix(".") ? "dot\(name)" : name
    }

    /// Uploads the episode, offers it in the backend, then moves the local
    /// folder aside (`.handed-over/`), so this Mac shows it as the other
    /// host's. A failed upload is deleted again and changes nothing locally.
    func handOver(_ episode: Episode, from host: String, progress: @escaping (String) -> Void) async throws {
        guard let folder = episode.folderURL, let state = store.readState(in: folder) else {
            throw HandoverError.notOnThisMac
        }
        guard let client = backend() else { throw HandoverError.backendRequired }
        let items = try items(in: folder, state: state)
        let dir = "\(Self.remoteRoot)/\(episode.number)-\(UUID().uuidString.lowercased())"

        var uploaded: [String] = []
        do {
            for item in items {
                progress("Lade \(item.name) hoch (\(Self.size(of: item.local))) …")
                try await ftp.upload(item.local, to: "\(dir)/\(item.remoteName)")
                uploaded.append("\(dir)/\(item.remoteName)")
            }
            let manifest = items.map { "\($0.remoteName)\t\($0.name)" }.joined(separator: "\n") + "\n"
            let manifestFile = FileManager.default.temporaryDirectory
                .appendingPathComponent("podflow-\(UUID().uuidString)-\(Self.manifest)")
            try manifest.write(to: manifestFile, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: manifestFile) }
            try await ftp.upload(manifestFile, to: "\(dir)/\(Self.manifest)")
            uploaded.append("\(dir)/\(Self.manifest)")

            progress("Melde die Übergabe …")
            try await client.offerHandover(number: episode.number, handover: BackendHandover(dir: dir, from: host))
        } catch {
            try? await ftp.remove(files: uploaded, directories: [dir])
            throw error
        }
        try store.retire(number: episode.number)
        progress("Übergeben.")
    }

    /// Downloads an offered episode into the episodes folder. The video, if
    /// it came along, becomes the episode's video. Withdrawing the offer and
    /// deleting the upload are best effort once the folder is in place.
    func takeOver(_ episode: Episode, progress: @escaping (String) -> Void) async throws {
        guard !episode.isLocal else { throw HandoverError.alreadyOnThisMac }
        guard let handover = episode.handover else { throw HandoverError.notOffered }
        guard let client = backend() else { throw HandoverError.backendRequired }

        let staging = try store.makeStagingFolder(for: episode.number)
        var entries: [(remote: String, local: String)] = []
        do {
            progress("Lade die Dateiliste …")
            let manifestFile = staging.appendingPathComponent(Self.manifest)
            try await ftp.download("\(handover.dir)/\(Self.manifest)", to: manifestFile)
            entries = try String(contentsOf: manifestFile, encoding: .utf8)
                .split(separator: "\n")
                .compactMap { line -> (remote: String, local: String)? in
                    let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
                    guard parts.count == 2, Self.isSafeName(parts[0]), Self.isSafeName(parts[1]) else { return nil }
                    return (parts[0], parts[1])
                }
            try FileManager.default.removeItem(at: manifestFile)
            for entry in entries {
                progress("Lade \(entry.local) herunter …")
                try await ftp.download("\(handover.dir)/\(entry.remote)", to: staging.appendingPathComponent(entry.local))
            }
            try store.adopt(staging, number: episode.number, videoBase: Self.videoBase)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }

        progress("Räume den Server auf …")
        try? await client.clearHandover(number: episode.number)
        let files = (entries.map(\.remote) + [Self.manifest]).map { "\(handover.dir)/\($0)" }
        try? await ftp.remove(files: files, directories: [handover.dir])
        progress("Übernommen.")
    }

    /// A plain file name: the manifest comes from the server, so it must not
    /// write outside the episode folder.
    static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/")
    }

    private static func size(of url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
