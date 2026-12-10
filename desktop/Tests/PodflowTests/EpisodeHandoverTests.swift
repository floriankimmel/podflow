import XCTest
@testable import Podflow

/// FTP server in memory: remote path to file content.
final class FakeFTP: FTPTransport, @unchecked Sendable {
    var files: [String: Data] = [:]
    var removedDirectories: [String] = []
    var failUploadOf: String?

    func upload(_ local: URL, to remote: String) async throws {
        if let failUploadOf, remote.hasSuffix(failUploadOf) { throw FTPError.failed("boom") }
        files[remote] = try Data(contentsOf: local)
    }

    func download(_ remote: String, to local: URL) async throws {
        guard let data = files[remote] else { throw FTPError.failed("550 \(remote)") }
        try data.write(to: local)
    }

    func remove(files paths: [String], directories: [String]) async throws {
        for path in paths { files[path] = nil }
        removedDirectories += directories
    }
}

@MainActor
final class EpisodeHandoverTests: XCTestCase {
    private var root: URL!
    private var store: EpisodeStore!
    private var backend: FakeBackend!
    private var ftp: FakeFTP!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("podflow-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = EpisodeStore(root: root.appendingPathComponent("Podflow"))
        backend = FakeBackend()
        ftp = FakeFTP()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func handover(_ store: EpisodeStore? = nil) -> EpisodeHandover {
        EpisodeHandover(store: store ?? self.store, backend: { [unowned self] in backend }, ftp: ftp)
    }

    /// Episode 393 with generated files and Auphonic markers; the video
    /// already uploaded unless `uploaded` is false.
    @discardableResult
    private func makeEpisode(uploaded: Bool = true) throws -> Episode {
        let video = root.appendingPathComponent("Folge 393.mp4")
        try "video".write(to: video, atomically: true, encoding: .utf8)
        let folder = try store.create(number: "393", title: "Readiness", type: .compilation, video: video, transcript: nil)
        if uploaded {
            var state = try XCTUnwrap(store.readState(in: folder))
            state.steps[StepID.auphonicUpload] = .init(status: .done)
            try store.writeState(state, in: folder)
        }
        for name in [EpisodeFile.shownotes, "cover.png", EpisodeFile.auphonicProduction,
                     "\(EpisodeFile.auphonicPublishedPrefix)abc", ".auphonic-upload-abc.pid", ".DS_Store"] {
            try name.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        return try XCTUnwrap(store.listEpisodes().first)
    }

    private var offeredDir: String { backend.offered.first?.handover.dir ?? "" }

    func testHandOverUploadsFilesOffersAndPutsFolderAside() async throws {
        let episode = try makeEpisode()
        var lines: [String] = []
        try await handover().handOver(episode, from: "geordi") { lines.append($0) }

        XCTAssertEqual(backend.offered.map(\.number), ["393"])
        XCTAssertEqual(backend.offered.first?.handover.from, "geordi")
        XCTAssertTrue(offeredDir.hasPrefix("\(EpisodeHandover.remoteRoot)/393-"))
        let names = Set(ftp.files.keys.map { String($0.dropFirst(offeredDir.count + 1)) })
        XCTAssertEqual(names, ["state.json", "shownotes.md", "cover.png", "dot.auphonic-production",
                               "dot.auphonic-published-abc", EpisodeHandover.manifest])
        let manifest = String(decoding: try XCTUnwrap(ftp.files["\(offeredDir)/\(EpisodeHandover.manifest)"]), as: UTF8.self)
        XCTAssertTrue(manifest.contains("dot.auphonic-production\t.auphonic-production"))

        XCTAssertTrue(store.listEpisodes().isEmpty, "folder put aside")
        let aside = try FileManager.default.contentsOfDirectory(atPath: store.root.appendingPathComponent(".handed-over").path)
        XCTAssertEqual(aside.count, 1)
        XCTAssertEqual(lines.last, "Übergeben.")
    }

    func testVideoGoesAlongUntilAuphonicHasIt() async throws {
        let episode = try makeEpisode(uploaded: false)
        try await handover().handOver(episode, from: "geordi") { _ in }
        XCTAssertNotNil(ftp.files["\(offeredDir)/video.mp4"])
    }

    func testMissingVideoStopsBeforeUploading() async throws {
        let episode = try makeEpisode(uploaded: false)
        try FileManager.default.removeItem(at: root.appendingPathComponent("Folge 393.mp4"))
        do {
            try await handover().handOver(episode, from: "geordi") { _ in }
            XCTFail("expected an error")
        } catch EpisodeHandover.HandoverError.videoMissing {}
        XCTAssertTrue(ftp.files.isEmpty)
        XCTAssertEqual(store.listEpisodes().count, 1)
    }

    func testFailedOfferDeletesUploadAndKeepsFolder() async throws {
        let episode = try makeEpisode()
        backend.handoverError = BackendError.http(500)
        do {
            try await handover().handOver(episode, from: "geordi") { _ in }
            XCTFail("expected an error")
        } catch {}
        XCTAssertTrue(ftp.files.isEmpty)
        XCTAssertEqual(ftp.removedDirectories.count, 1)
        XCTAssertEqual(store.listEpisodes().count, 1)
    }

    func testFailedUploadKeepsFolderAndOffersNothing() async throws {
        let episode = try makeEpisode()
        ftp.failUploadOf = "shownotes.md"
        do {
            try await handover().handOver(episode, from: "geordi") { _ in }
            XCTFail("expected an error")
        } catch {}
        XCTAssertTrue(backend.offered.isEmpty)
        XCTAssertTrue(ftp.files.isEmpty)
        XCTAssertEqual(store.listEpisodes().count, 1)
    }

    func testTakeOverRestoresFolderOnOtherMac() async throws {
        let episode = try makeEpisode(uploaded: false)
        try await handover().handOver(episode, from: "geordi") { _ in }

        let other = EpisodeStore(root: root.appendingPathComponent("Other"))
        let offered = Episode(id: "393", handover: backend.offered.first?.handover)
        try await handover(other).takeOver(offered) { _ in }

        let folder = other.folder(for: "393")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(Set(names), ["state.json", "shownotes.md", "cover.png", ".auphonic-production",
                                    ".auphonic-published-abc", "video.mp4"])
        let state = try XCTUnwrap(other.readState(in: folder))
        XCTAssertEqual(state.video, folder.appendingPathComponent("video.mp4").path)
        XCTAssertEqual(state.title, "Readiness")
        XCTAssertEqual(backend.cleared, ["393"])
        XCTAssertTrue(ftp.files.isEmpty, "upload deleted")
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.root.appendingPathComponent(".incoming-393").path))
    }

    func testTakeOverIgnoresUnsafeNames() async throws {
        let dir = "\(EpisodeHandover.remoteRoot)/393-x"
        let state = EpisodeState(number: "393", title: "T", type: .compilation, audioBasename: "393_t", video: "/v.mp4")
        ftp.files["\(dir)/state.json"] = try JSONEncoder().encode(state)
        ftp.files["\(dir)/evil"] = Data("x".utf8)
        ftp.files["\(dir)/\(EpisodeHandover.manifest)"] = Data("state.json\tstate.json\nevil\t../evil\n".utf8)

        try await handover().takeOver(Episode(id: "393", handover: BackendHandover(dir: dir, from: "h"))) { _ in }

        XCTAssertFalse(FileManager.default.fileExists(atPath: store.root.appendingPathComponent("evil").path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.folder(for: "393").path), ["state.json"])
        XCTAssertEqual(store.readState(in: store.folder(for: "393"))?.video, "/v.mp4")
    }

    func testTakeOverRefusesWhenFolderExists() async throws {
        let episode = try makeEpisode()
        try await handover().handOver(episode, from: "geordi") { _ in }
        _ = try store.create(number: "393", title: "Neu", type: .compilation,
                             video: root.appendingPathComponent("Folge 393.mp4"), transcript: nil)
        let offered = Episode(id: "393", handover: backend.offered.first?.handover)
        do {
            try await handover().takeOver(offered) { _ in }
            XCTFail("expected an error")
        } catch EpisodeStore.StoreError.exists {}
        XCTAssertTrue(backend.cleared.isEmpty)
        XCTAssertFalse(ftp.files.isEmpty, "upload kept for another try")
    }

    func testCurlFTPKeepsLoginOutOfURLAndEscapesIt() {
        let ftp = CurlFTP(host: "example.org", port: "", user: "u", password: #"p"a\ss"#)
        XCTAssertEqual(ftp.url("podflow-handover/393-x/Folge 1.mp4"),
                       "ftp://example.org:21/podflow-handover/393-x/Folge%201.mp4")
        XCTAssertEqual(ftp.config, #"user = "u:p\"a\\ss""# + "\n")
    }
}
