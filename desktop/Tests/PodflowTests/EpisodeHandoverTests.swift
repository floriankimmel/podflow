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
    private let me = EpisodeHandover.Owner(id: "id-me", name: "Studio")
    private let other = EpisodeHandover.Owner(id: "id-other", name: "geordi")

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
    /// already at Auphonic unless `uploaded` is false.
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
        return try local()
    }

    private func local(_ copy: BackendHandover? = nil) throws -> Episode {
        var episode = try XCTUnwrap(store.listEpisodes().first)
        episode.handover = copy
        return episode
    }

    private var lastCopy: BackendHandover? { backend.offered.last?.handover }
    private var remoteNames: Set<String> {
        let dir = lastCopy?.dir ?? ""
        return Set(ftp.files.keys.map { String($0.dropFirst(dir.count + 1)) })
    }

    /// Remote copy as the other host's app sees it.
    private func offered(_ copy: BackendHandover?, uploaded: Bool = true, inProgress: Bool = false) -> Episode {
        var steps = [StepStatus(step: StepID.auphonicUpload, status: uploaded ? .done : .inProgress)]
        if inProgress { steps.append(StepStatus(step: StepID.generateSEO, status: .inProgress)) }
        return Episode(id: "393", backendSteps: steps, handover: copy)
    }

    func testSyncUploadsFilesAndMarkersAndRecordsOwner() async throws {
        let episode = try makeEpisode()
        let sent = try await handover().sync(episode, as: me)

        XCTAssertTrue(sent)
        XCTAssertEqual(backend.offered.map(\.number), ["393"])
        XCTAssertEqual(lastCopy?.owner, "id-me")
        XCTAssertEqual(lastCopy?.from, "Studio")
        XCTAssertTrue(lastCopy?.dir.hasPrefix("\(EpisodeHandover.remoteRoot)/393-") ?? false)
        XCTAssertEqual(remoteNames, ["state.json", "shownotes.md", "cover.png", "dot.auphonic-production",
                                     "dot.auphonic-published-abc", EpisodeHandover.manifest])
        let manifest = String(decoding: try XCTUnwrap(ftp.files["\(lastCopy!.dir)/\(EpisodeHandover.manifest)"]), as: UTF8.self)
        XCTAssertTrue(manifest.contains("dot.auphonic-production\t.auphonic-production"))
        XCTAssertEqual(store.listEpisodes().count, 1, "folder stays")
    }

    func testSyncSendsOnlyChangesAndDropsRemovedFiles() async throws {
        let episode = try makeEpisode()
        try await handover().sync(episode, as: me)
        let copy = try XCTUnwrap(lastCopy)

        let unchanged = try await handover().sync(try local(copy), as: me)
        XCTAssertFalse(unchanged)
        XCTAssertEqual(backend.offered.count, 1)

        let folder = store.folder(for: "393")
        try "neu".write(to: folder.appendingPathComponent(EpisodeFile.shownotes), atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("cover.png"))
        ftp.files["\(copy.dir)/shownotes.md"] = nil
        let changed = try await handover().sync(try local(copy), as: me)

        XCTAssertTrue(changed)
        XCTAssertEqual(lastCopy?.dir, copy.dir, "same folder on the server")
        XCTAssertEqual(ftp.files["\(copy.dir)/shownotes.md"], Data("neu".utf8))
        XCTAssertNil(ftp.files["\(copy.dir)/cover.png"])
    }

    func testSyncWaitsForAuphonicToHaveTheVideo() async throws {
        let episode = try makeEpisode(uploaded: false)
        let sent = try await handover().sync(episode, as: me)
        XCTAssertFalse(sent)
        XCTAssertTrue(ftp.files.isEmpty)
    }

    func testSyncLeavesAnEpisodeAnotherInstallOwns() async throws {
        let episode = try makeEpisode()
        let taken = try local(BackendHandover(dir: "d", from: "geordi", owner: "id-other"))
        XCTAssertTrue(EpisodeHandover.isTakenOver(taken, from: me))
        XCTAssertFalse(EpisodeHandover.isTakenOver(episode, from: me))
        let sent = try await handover().sync(taken, as: me)
        XCTAssertFalse(sent)
        XCTAssertTrue(ftp.files.isEmpty)
    }

    func testFailedUploadRecordsNothing() async throws {
        let episode = try makeEpisode()
        ftp.failUploadOf = "shownotes.md"
        do {
            try await handover().sync(episode, as: me)
            XCTFail("expected an error")
        } catch {}
        XCTAssertTrue(backend.offered.isEmpty)
    }

    func testTakeOverDownloadsCopyAndClaimsIt() async throws {
        try await handover().sync(try makeEpisode(), as: me)
        let copy = try XCTUnwrap(lastCopy)

        let otherStore = EpisodeStore(root: root.appendingPathComponent("Other"))
        try await handover(otherStore).takeOver(offered(copy), as: other) { _ in }

        let folder = otherStore.folder(for: "393")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(Set(names), ["state.json", "shownotes.md", "cover.png", ".auphonic-production",
                                    ".auphonic-published-abc", EpisodeHandover.syncFile])
        XCTAssertEqual(otherStore.readState(in: folder)?.title, "Readiness")
        XCTAssertEqual(lastCopy, BackendHandover(dir: copy.dir, from: "geordi", owner: "id-other"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: otherStore.root.appendingPathComponent(".incoming-393").path))

        // The new owner's first sync sends nothing: the copy is current.
        var adopted = try XCTUnwrap(otherStore.listEpisodes().first)
        adopted.handover = lastCopy
        let sent = try await handover(otherStore).sync(adopted, as: other)
        XCTAssertFalse(sent)
    }

    func testTakeOverIsBlockedUntilItMakesSense() {
        let copy = BackendHandover(dir: "d", from: "geordi", owner: "id-other")
        XCTAssertNotNil(EpisodeHandover.takeOverBlocker(offered(nil)), "no copy yet")
        XCTAssertNotNil(EpisodeHandover.takeOverBlocker(offered(copy, uploaded: false)), "video not at Auphonic")
        XCTAssertNotNil(EpisodeHandover.takeOverBlocker(offered(copy, inProgress: true)), "step running there")
        XCTAssertNil(EpisodeHandover.takeOverBlocker(offered(copy)))
    }

    func testTakeOverIgnoresUnsafeNames() async throws {
        let dir = "\(EpisodeHandover.remoteRoot)/393-x"
        let state = EpisodeState(number: "393", title: "T", type: .compilation, audioBasename: "393_t", video: "/v.mp4")
        ftp.files["\(dir)/state.json"] = try JSONEncoder().encode(state)
        ftp.files["\(dir)/evil"] = Data("x".utf8)
        ftp.files["\(dir)/\(EpisodeHandover.manifest)"] = Data("state.json\tstate.json\nevil\t../evil\n".utf8)

        try await handover().takeOver(offered(BackendHandover(dir: dir, from: "h", owner: "o")), as: me) { _ in }

        XCTAssertFalse(FileManager.default.fileExists(atPath: store.root.appendingPathComponent("evil").path))
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: store.folder(for: "393").path)),
                       ["state.json", EpisodeHandover.syncFile])
    }

    func testTakeOverRefusesWhenFolderExists() async throws {
        try await handover().sync(try makeEpisode(), as: me)
        do {
            try await handover().takeOver(offered(lastCopy), as: other) { _ in }
            XCTFail("expected an error")
        } catch EpisodeStore.StoreError.exists {}
        XCTAssertEqual(backend.offered.count, 1, "not claimed")
    }

    func testRetirePutsFolderAside() throws {
        try makeEpisode()
        try store.retire(number: "393")
        XCTAssertTrue(store.listEpisodes().isEmpty)
        let aside = try FileManager.default.contentsOfDirectory(atPath: store.root.appendingPathComponent(".handed-over").path)
        XCTAssertEqual(aside.count, 1)
    }

    func testRemoveCopyDeletesFilesAndFolder() async throws {
        try await handover().sync(try makeEpisode(), as: me)
        await handover().removeCopy(try XCTUnwrap(lastCopy))
        XCTAssertTrue(ftp.files.isEmpty)
        XCTAssertEqual(ftp.removedDirectories, [lastCopy?.dir])
    }

    func testCurlFTPKeepsLoginOutOfURLAndEscapesIt() {
        let ftp = CurlFTP(host: "example.org", port: "", user: "u", password: #"p"a\ss"#)
        XCTAssertEqual(ftp.url("podflow-handover/393-x/Folge 1.mp4"),
                       "ftp://example.org:21/podflow-handover/393-x/Folge%201.mp4")
        XCTAssertEqual(ftp.config, #"user = "u:p\"a\\ss""# + "\n")
    }
}
