import Foundation

/// File transfer to the podcast server, for handing an episode over.
/// Paths are relative to the FTP root, e.g. `podflow-handover/393-…/state.json`.
protocol FTPTransport: Sendable {
    func upload(_ local: URL, to remote: String) async throws
    func download(_ remote: String, to local: URL) async throws
    /// Deletes the files, then the directories, ignoring ones already gone.
    func remove(files: [String], directories: [String]) async throws
}

enum FTPError: LocalizedError, Equatable {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let detail): return "FTP-Übertragung fehlgeschlagen: \(detail)"
        }
    }
}

/// FTP over explicit TLS (`--ssl-reqd`) through the system curl: the podcast
/// server refuses logins without TLS. The login goes to curl in a config file only
/// the user can read (`-K`), never on the command line, where other
/// processes could read it.
struct CurlFTP: FTPTransport {
    var host: String
    var port: String
    var user: String
    var password: String
    var curl = URL(fileURLWithPath: "/usr/bin/curl")

    func upload(_ local: URL, to remote: String) async throws {
        try await run(["--ftp-create-dirs", "-T", local.path, url(remote)])
    }

    func download(_ remote: String, to local: URL) async throws {
        try await run(["-o", local.path, url(remote)])
    }

    func remove(files: [String], directories: [String]) async throws {
        // Quote commands run right after login, relative to the FTP root; a
        // leading `*` makes curl ignore a failing one (already deleted).
        var args: [String] = []
        for file in files { args += ["-Q", "*DELE /\(file)"] }
        for dir in directories { args += ["-Q", "*RMD /\(dir)"] }
        try await run(args + ["--list-only", "-o", "/dev/null", url("")])
    }

    /// `ftp://host:port/<remote>` with each path component percent-encoded.
    func url(_ remote: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let path = remote.split(separator: "/", omittingEmptySubsequences: false)
            .map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0) }
            .joined(separator: "/")
        let port = port.isEmpty ? "21" : port
        return "ftp://\(host):\(port)/\(path)"
    }

    /// curl config file syntax: a double-quoted value with `\` and `"` escaped.
    var config: String {
        let escaped = "\(user):\(password)"
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "user = \"\(escaped)\"\n"
    }

    private func run(_ arguments: [String]) async throws {
        let configFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("podflow-ftp-\(UUID().uuidString).conf")
        guard FileManager.default.createFile(
            atPath: configFile.path, contents: Data(config.utf8), attributes: [.posixPermissions: 0o600]
        ) else { throw FTPError.failed("Zugangsdaten konnten nicht übergeben werden.") }
        defer { try? FileManager.default.removeItem(at: configFile) }

        let process = Process()
        process.executableURL = curl
        process.arguments = ["-sS", "--fail", "--ssl-reqd", "--connect-timeout", "20", "-K", configFile.path] + arguments
        let stderr = Pipe()
        process.standardError = stderr
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            process.terminationHandler = { process in
                let message = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if process.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: FTPError.failed(
                        message.isEmpty ? "curl beendet mit Code \(process.terminationStatus)" : message))
                }
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }
}
