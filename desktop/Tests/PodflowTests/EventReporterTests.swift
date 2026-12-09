import XCTest
@testable import Podflow

final class EventReporterTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("podflow-events-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func reporter(secrets: [String] = []) -> EventReporter {
        EventReporter(secrets: secrets, logDirectory: dir, host: "test-mac", user: "Tester", appVersion: "9.9.9")
    }

    func testScrubsSecretsAndWordPressPassword() async {
        let wpKey = Data("peter:abcd efgh ijkl".utf8).base64EncodedString()
        let r = reporter(secrets: ["ftp-secret-1", wpKey])
        let text = "FTP_PWD=ftp-secret-1 WP_KEY=\(wpKey) pw abcd efgh ijkl / abcdefghijkl"
        let scrubbed = await r.scrub(text)
        XCTAssertFalse(scrubbed.contains("ftp-secret-1"))
        XCTAssertFalse(scrubbed.contains(wpKey))
        XCTAssertFalse(scrubbed.contains("abcd efgh ijkl"))
        XCTAssertFalse(scrubbed.contains("abcdefghijkl"))
    }

    func testSendsEventWithIdentityAndScrubbedDetail() async throws {
        let backend = FakeBackend()
        let r = reporter(secrets: ["auphonic-pw"])
        await r.report("run_failed", .error, episode: "393", message: "kaputt", detail: "login auphonic-pw", client: backend)
        XCTAssertEqual(backend.events.count, 1)
        let event = try XCTUnwrap(backend.events.first)
        XCTAssertEqual(event.kind, "run_failed")
        XCTAssertEqual(event.level, .error)
        XCTAssertEqual(event.episode, "393")
        XCTAssertEqual(event.host, "test-mac")
        XCTAssertEqual(event.appVersion, "9.9.9")
        XCTAssertEqual(event.detail, "login ***")
        let log = try String(contentsOf: dir.appendingPathComponent("podflow.log"), encoding: .utf8)
        XCTAssertTrue(log.contains("[error] run_failed #393 kaputt"))
        XCTAssertFalse(log.contains("auphonic-pw"))
    }

    func testQueuesWhileOfflineAndSendsInOrderLater() async {
        let backend = FakeBackend()
        backend.eventError = BackendError.http(502)
        let r = reporter()
        await r.report("app_start", message: "eins", client: backend)
        await r.report("run_start", message: "zwei", client: nil)
        XCTAssertTrue(backend.events.isEmpty)

        backend.eventError = nil
        await r.report("run_done", message: "drei", client: backend)
        XCTAssertEqual(backend.events.map(\.message), ["eins", "zwei", "drei"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("pending.jsonl").path))
    }
}
