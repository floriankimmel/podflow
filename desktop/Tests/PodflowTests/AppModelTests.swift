import XCTest
@testable import Podflow

/// The run bookkeeping of `AppModel`, with a fake `claude` that plays the plugin.
@MainActor
final class AppModelTests: XCTestCase {
    func testLogsAFinishedUploadOnceWithSizeAndSpeed() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("podflow-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        setenv("PODFLOW_PLUGIN_DIR", root.path, 1)
        setenv("PODFLOW_CLI", "/usr/bin/true", 1)
        defer {
            unsetenv("PODFLOW_PLUGIN_DIR")
            unsetenv("PODFLOW_CLI")
        }

        // The sleep outlasts the app's 2 s poll of state.json.
        let fake = root.appendingPathComponent("claude")
        try #"""
        #!/bin/bash
        jq '.steps.auphonic_upload = {status: "done", data: {bytes: "6900000000", seconds: "1815.25"}}
            | .steps.review = {status: "in_progress"}' state.json > s.tmp && mv s.tmp state.json
        sleep 2.5
        echo '{"type":"result","is_error":false,"result":"ok"}'
        """#.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)

        let suite = "podflow-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults, keychain: MemoryKeychain())
        settings.episodesFolder = root.appendingPathComponent("Podflow").path
        settings.auphonicPreset = "PRESET"
        for secret in SettingsStore.Secret.allCases where secret != .workspaceKey { settings.setSecret(secret, "geheim") }
        let backend = FakeBackend()
        backend.listError = BackendError.http(502) // keeps the FTP sync after a run off

        let model = AppModel(
            settings: settings, setup: ClaudeSetup(binaryOverride: fake.path), backend: { backend },
            reporter: EventReporter(logDirectory: root.appendingPathComponent("logs")))
        let video = root.appendingPathComponent("v.mp4")
        try "x".write(to: video, atomically: true, encoding: .utf8)
        _ = try model.store.create(number: "395", title: "Test", type: .compilation, video: video, transcript: nil)
        await model.refresh()

        // The second run resumes after the upload and must not log it again.
        for _ in 1...2 {
            await model.startPrepare(try XCTUnwrap(model.episodes.first))
            XCTAssertNil(model.lastError)
        }

        let uploads = backend.events.filter { $0.kind == "upload_done" }
        XCTAssertEqual(uploads.map(\.message), ["Video hochgeladen: 6,9 GB in 30 min 15 s (30,4 Mbit/s)"])
        XCTAssertEqual(uploads.first?.episode, "395")
    }
}
