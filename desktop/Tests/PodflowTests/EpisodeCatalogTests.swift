import XCTest
@testable import Podflow

/// In-memory backend: records calls, can be told to fail.
final class FakeBackend: BackendClientProtocol, @unchecked Sendable {
    var episodes: [BackendEpisode] = []
    var listError: Error?
    var deleteError: Error?
    private(set) var putMetadataCalls: [(number: String, metadata: BackendMetadata)] = []
    private(set) var deleted: [String] = []
    private(set) var events: [AppEvent] = []
    var eventError: Error?

    func listEpisodes() async throws -> [BackendEpisode] {
        if let listError { throw listError }
        return episodes
    }
    func putMetadata(number: String, metadata: BackendMetadata) async throws { putMetadataCalls.append((number, metadata)) }
    func deleteEpisode(number: String) async throws {
        if let deleteError { throw deleteError }
        deleted.append(number)
    }
    func postEvent(_ event: AppEvent) async throws {
        if let eventError { throw eventError }
        events.append(event)
    }
    private(set) var offered: [(number: String, handover: BackendHandover)] = []
    private(set) var cleared: [String] = []
    var handoverError: Error?
    func offerHandover(number: String, handover: BackendHandover) async throws {
        if let handoverError { throw handoverError }
        offered.append((number, handover))
    }
    func clearHandover(number: String) async throws {
        if let handoverError { throw handoverError }
        cleared.append(number)
    }
}

@MainActor
final class EpisodeCatalogTests: XCTestCase {
    private var root: URL!
    private var store: EpisodeStore!
    private var backend: FakeBackend!
    private var configured = true

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("podflow-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = EpisodeStore(root: root.appendingPathComponent("Podflow"))
        backend = FakeBackend()
        configured = true
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var catalog: EpisodeCatalog {
        EpisodeCatalog(store: store, backend: { [unowned self] in configured ? backend : nil })
    }

    private func video() throws -> URL {
        let url = root.appendingPathComponent("v.mp4")
        try "x".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func record(_ number: String?, id: String? = nil, title: String, steps: [String: StepState] = [:]) -> BackendEpisode {
        BackendEpisode(
            id: id ?? number ?? UUID().uuidString, episodeNumber: number, title: title,
            steps: steps.map { StepStatus(step: $0.key, status: $0.value, updatedAt: "") })
    }

    func testLocalStateWinsAndBackendAddsTheOtherHostsEpisodes() async throws {
        try store.create(number: "370", title: "Lokal", type: .compilation, video: try video(), transcript: nil)
        backend.episodes = [
            record("370", title: "Backend-Titel", steps: [StepID.auphonicCreate: .done]),
            record("371", title: "Vom Co-Host", steps: [StepID.factcheck: .done]),
        ]

        let listing = await catalog.list()

        XCTAssertEqual(listing.connection, .connected)
        XCTAssertEqual(listing.episodes.map(\.id), ["371", "370"])
        let local = listing.episodes[1]
        XCTAssertTrue(local.isLocal)
        XCTAssertEqual(local.title, "Lokal")
        XCTAssertEqual(local.backendSteps.map(\.step), [StepID.auphonicCreate])
        let remote = listing.episodes[0]
        XCTAssertFalse(remote.isLocal)
        XCTAssertEqual(remote.title, "Vom Co-Host")
    }

    func testOtherHostsScheduledEpisodeIsLiveAfterItsReleaseDate() async throws {
        var published = record("372", title: "Vom Co-Host", steps: [StepID.scheduled: .done])
        published.releaseDate = "2026-11-27T08:00:00Z"
        backend.episodes = [published]

        let listed = await catalog.list().episodes
        let episode = try XCTUnwrap(listed.first)

        XCTAssertEqual(episode.releaseDate, Date(timeIntervalSince1970: 1_795_766_400))
        XCTAssertEqual(episode.phase(at: Date(timeIntervalSince1970: 1_795_766_399)), .scheduled)
        XCTAssertEqual(episode.phase(at: Date(timeIntervalSince1970: 1_795_766_400)), .live)
    }

    func testLocalEpisodeTakesItsReleaseDateFromTheReview() async throws {
        let folder = try store.create(number: "373", title: "Lokal", type: .compilation, video: try video(), transcript: nil)
        var draft = store.loadReviewDraft(in: folder)
        draft.releaseDate = Date(timeIntervalSince1970: 1_795_766_400)
        try store.saveReviewDraft(draft, in: folder)
        var remote = record("373", title: "Lokal")
        remote.releaseDate = "2030-01-01T00:00:00Z"
        backend.episodes = [remote]

        let listed = await catalog.list().episodes
        let episode = try XCTUnwrap(listed.first)

        XCTAssertEqual(episode.releaseDate, Date(timeIntervalSince1970: 1_795_766_400))
    }

    func testPublishedReleaseDateIsShared() async throws {
        await catalog.announceRelease(number: "374", releaseDate: Date(timeIntervalSince1970: 1_795_766_400))

        XCTAssertEqual(backend.putMetadataCalls.map(\.number), ["374"])
        XCTAssertEqual(backend.putMetadataCalls.first?.metadata.releaseDate, "2026-11-27T08:00:00Z")
        XCTAssertNil(backend.putMetadataCalls.first?.metadata.title)
    }

    func testRecordWithoutNumberIsKeyedByIdAndSortedAfterNumbers() async {
        backend.episodes = [record(nil, id: "spezial", title: "Ohne Nummer"), record("2", title: "Zwei"), record("10", title: "Zehn")]

        let listing = await catalog.list()

        XCTAssertEqual(listing.episodes.map(\.id), ["10", "2", "spezial"])
    }

    func testBackendProblemsKeepLocalEpisodes() async throws {
        try store.create(number: "5", title: "Lokal", type: .compilation, video: try video(), transcript: nil)

        backend.listError = BackendError.unauthorized
        var listing = await catalog.list()
        XCTAssertEqual(listing.connection, .authError)
        XCTAssertEqual(listing.episodes.map(\.id), ["5"])

        backend.listError = URLError(.notConnectedToInternet)
        listing = await catalog.list()
        XCTAssertEqual(listing.connection, .offline)
        XCTAssertEqual(listing.episodes.map(\.id), ["5"])

        configured = false
        listing = await catalog.list()
        XCTAssertEqual(listing.connection, .unconfigured)
        XCTAssertEqual(listing.episodes.map(\.id), ["5"])
    }

    func testCreateMakesFolderAndAnnouncesEpisode() async throws {
        try await catalog.create(number: "12", title: "Neu", type: .compilation, video: try video(), transcript: nil)

        XCTAssertNotNil(store.readState(in: store.folder(for: "12")))
        XCTAssertEqual(backend.putMetadataCalls.map(\.number), ["12"])
        XCTAssertEqual(backend.putMetadataCalls.first?.metadata.profile, BackendProfile.video)
        XCTAssertEqual(backend.putMetadataCalls.first?.metadata.title, "Neu")
    }

    func testDeleteRemovesSharedStatusAndFolder() async throws {
        try store.create(number: "8", title: "Weg", type: .compilation, video: try video(), transcript: nil)

        let listed = await catalog.list().episodes
        let episode = try XCTUnwrap(listed.first)
        try await catalog.delete(episode)

        XCTAssertEqual(backend.deleted, ["8"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.folder(for: "8").path))
    }

    func testBackendFailureLeavesLocalEpisodeUntouched() async throws {
        try store.create(number: "9", title: "Bleibt", type: .compilation, video: try video(), transcript: nil)
        backend.deleteError = BackendError.http(500)

        let listed = await catalog.list().episodes
        let episode = try XCTUnwrap(listed.first)
        do {
            try await catalog.delete(episode)
            XCTFail("expected the backend error")
        } catch {
            XCTAssertEqual(error as? BackendError, .http(500))
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: store.folder(for: "9").path))
    }

    func testOtherHostsEpisodeIsOnlyRemovedFromSharedStatus() async throws {
        backend.episodes = [record("40", title: "Fremd")]

        let listed = await catalog.list().episodes
        let episode = try XCTUnwrap(listed.first)
        try await catalog.delete(episode)

        XCTAssertEqual(backend.deleted, ["40"])
    }
}
