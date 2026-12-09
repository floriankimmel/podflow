import Foundation

/// One entry of the remote log (`POST /events` on the backend). Read them with `make logs`.
struct AppEvent: Codable, Equatable, Sendable {
    enum Level: String, Codable, Sendable { case info, warning, error }

    var time: String
    var host: String
    var user: String
    var appVersion: String
    var episode: String?
    var kind: String
    var level: Level
    var message: String
    var detail: String?
}

/// Remote log of what the app does: app start, run start/end/failure, errors and crash reports.
/// Every event also goes to ~/Library/Logs/Podflow/podflow.log; events that cannot be sent
/// (offline, backend not configured) wait in pending.jsonl and go out with the next event.
/// Secrets from the settings are blanked out before anything leaves the app or hits the disk.
actor EventReporter {
    private var secretValues: [String]
    private let logDirectory: URL
    private let host: String
    private let user: String
    private let appVersion: String

    init(
        secrets: [String] = [],
        logDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Podflow", isDirectory: true),
        host: String = Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
        user: String = NSFullUserName(),
        appVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    ) {
        self.secretValues = secrets
        self.logDirectory = logDirectory
        self.host = host
        self.user = user
        self.appVersion = appVersion
    }

    /// The app passes the current secret values on start and whenever the settings change.
    func setSecrets(_ values: [String]) {
        secretValues = values
    }

    private var logFile: URL { logDirectory.appendingPathComponent("podflow.log") }
    private var pendingFile: URL { logDirectory.appendingPathComponent("pending.jsonl") }

    /// `client` nil (backend not configured): the event is only logged locally and queued.
    func report(_ kind: String, _ level: AppEvent.Level = .info, episode: String? = nil,
                message: String, detail: String? = nil, client: BackendClientProtocol?) async {
        let event = AppEvent(
            time: ISO8601DateFormatter().string(from: Date()),
            host: host, user: user, appVersion: appVersion, episode: episode,
            kind: kind, level: level, message: scrub(message), detail: detail.map(scrub))
        writeLog(event)
        var queue = readPending()
        queue.append(event)
        await flush(queue, client: client)
    }

    /// Sends queued events (oldest first) and keeps the ones that fail.
    func flushPending(client: BackendClientProtocol?) async {
        await flush(readPending(), client: client)
    }

    private func flush(_ queue: [AppEvent], client: BackendClientProtocol?) async {
        guard let client else { return writePending(queue) }
        var remaining: [AppEvent] = []
        for event in queue {
            if !remaining.isEmpty { remaining.append(event); continue }  // keep order after a failure
            do { try await client.postEvent(event) } catch { remaining.append(event) }
        }
        writePending(Array(remaining.suffix(500)))
    }

    /// Replaces every secret value, and the password inside the Base64 WordPress key, with ***.
    func scrub(_ text: String) -> String {
        var values: [String] = []
        for secret in secretValues where secret.count >= 4 {
            values.append(secret)
            if let data = Data(base64Encoded: secret), let decoded = String(data: data, encoding: .utf8),
               let colon = decoded.firstIndex(of: ":") {
                let password = String(decoded[decoded.index(after: colon)...])
                if password.count >= 4 {
                    values.append(password)
                    values.append(password.replacingOccurrences(of: " ", with: ""))
                }
            }
        }
        var result = text
        for value in values.sorted(by: { $0.count > $1.count }) {
            result = result.replacingOccurrences(of: value, with: "***")
        }
        return result
    }

    private func writeLog(_ event: AppEvent) {
        try? FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        var line = "\(event.time) [\(event.level.rawValue)] \(event.kind)"
        if let episode = event.episode { line += " #\(episode)" }
        line += " \(event.message)\n"
        if let detail = event.detail, !detail.isEmpty {
            line += detail.split(separator: "\n", omittingEmptySubsequences: false).map { "    \($0)" }.joined(separator: "\n") + "\n"
        }
        append(line, to: logFile)
        // Keep the local log small: start over above 5 MB, keeping the previous one.
        if let size = try? FileManager.default.attributesOfItem(atPath: logFile.path)[.size] as? Int, size > 5_000_000 {
            let old = logDirectory.appendingPathComponent("podflow.1.log")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: logFile, to: old)
        }
    }

    private func readPending() -> [AppEvent] {
        guard let data = try? Data(contentsOf: pendingFile), let text = String(data: data, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? JSONDecoder().decode(AppEvent.self, from: Data($0.utf8)) }
    }

    private func writePending(_ queue: [AppEvent]) {
        if queue.isEmpty {
            try? FileManager.default.removeItem(at: pendingFile)
            return
        }
        try? FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        let lines = queue.compactMap { try? JSONEncoder().encode($0) }.compactMap { String(data: $0, encoding: .utf8) }
        try? (lines.joined(separator: "\n") + "\n").write(to: pendingFile, atomically: true, encoding: .utf8)
    }

    private func append(_ text: String, to url: URL) {
        let data = Data(text.utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
}

/// Finds macOS crash reports of Podflow written since the last check, so they can be sent
/// on the next launch (a crashed app cannot report itself).
struct CrashReports {
    var directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
    var defaults = UserDefaults.standard
    private let key = "lastCrashReportCheck"

    /// New reports (name, first 48 KB) since the last call; the first call only sets the mark.
    mutating func new() -> [(name: String, text: String)] {
        let last = defaults.object(forKey: key) as? Date
        defaults.set(Date(), forKey: key)
        guard let last else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files
            .filter { $0.lastPathComponent.hasPrefix("Podflow") && ["ips", "crash"].contains($0.pathExtension) }
            .filter { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > last }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return (url.lastPathComponent, String(decoding: data.prefix(48 * 1024), as: UTF8.self))
            }
    }
}
