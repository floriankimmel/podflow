import AppKit
import XCTest
@testable import Podflow

/// The review of one episode, against a real episode folder.
@MainActor
final class ReviewSessionTests: XCTestCase {
    private var root: URL!
    private var store: EpisodeStore!
    private var folder: URL!
    /// Monday 2026-11-23 12:00 local time.
    private let monday = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 12))!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("podflow-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = EpisodeStore(root: root.appendingPathComponent("Podflow"))
        folder = try store.create(number: "7", title: "T", type: .compilation, video: try file("v.mp4"), transcript: nil)
        try write("# Titel", to: EpisodeFile.shownotes)
        try write("## Discord\nKurz\n\n## Instagram\nLang", to: EpisodeFile.social)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func file(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try "x".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func write(_ text: String, to name: String) throws {
        try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func session() -> ReviewSession {
        ReviewSession(folder: folder, store: store, releaseTime: "09:00", now: { self.monday })
    }

    private func onDisk() -> ReviewDraft { store.loadReviewDraft(in: folder) }

    func testEditsInReviewAreSavedRightAway() {
        let review = session()
        review.draft.shownotes = "Geändert"
        review.draft.posts[1].text = "Neu"

        XCTAssertEqual(onDisk().shownotes, "Geändert")
        XCTAssertEqual(onDisk().posts[1].text, "Neu")
        XCTAssertNil(review.saveError)
    }

    func testTextsAreNotSavedWhileARunIsGoingOrAfterReview() {
        let review = session()
        review.runStatus = .init(phase: .review, isRunning: true, anyRunActive: true)
        review.draft.shownotes = "Während des Laufs"
        XCTAssertEqual(onDisk().shownotes, "# Titel")

        let published = session()
        published.runStatus = .init(phase: .publishing)
        published.draft.shownotes = "Nach dem Review"
        XCTAssertEqual(onDisk().shownotes, "# Titel")
        XCTAssertFalse(published.isEditable)
    }

    func testSocialPostsStayEditableAfterPublishing() {
        let review = session()
        review.runStatus = .init(phase: .scheduled)
        XCTAssertTrue(review.canEditPosts)
        review.draft.posts[1].text = "Nach dem Veröffentlichen angepasst"
        XCTAssertEqual(onDisk().posts[1].text, "Nach dem Veröffentlichen angepasst")

        review.runStatus = .init(phase: .publishing, isRunning: true, anyRunActive: true)
        XCTAssertFalse(review.canEditPosts)
    }

    func testRunEndRereadsWhatTheRunWroteWithoutOverwritingIt() throws {
        let review = session()
        review.runStatus = .init(phase: .review, isRunning: true, anyRunActive: true)
        try write("# Vom Lauf", to: EpisodeFile.shownotes)

        review.runStatus = .init(phase: .review)

        XCTAssertEqual(review.draft.shownotes, "# Vom Lauf")
        XCTAssertEqual(onDisk().shownotes, "# Vom Lauf")
    }

    func testReleaseDateIsNextFridayUntilPickedAndThenSurvivesReopening() {
        let review = session()
        let friday = ReviewSession.suggestedReleaseDate(time: "09:00", now: monday)
        XCTAssertEqual(review.releaseDate, friday)
        XCTAssertNil(onDisk().releaseDate, "a suggestion is not a decision")

        let picked = friday.addingTimeInterval(7 * 24 * 3600)
        review.releaseDate = picked

        XCTAssertEqual(session().releaseDate, picked)
    }

    func testReleaseDateCanStillChangeWhenResumingAPublish() {
        let review = session()
        review.runStatus = .init(phase: .publishing)
        let picked = monday.addingTimeInterval(3 * 24 * 3600)
        review.releaseDate = picked

        XCTAssertEqual(session().releaseDate, picked)
    }

    func testPickedImagesKeepUnsavedNothingAndUnlockPublishing() throws {
        let review = session()
        XCTAssertFalse(review.canPublish)
        XCTAssertEqual(review.publishHint, "Bitte zuerst beide Bilder auswählen.")
        XCTAssertNil(review.publishDecisions())

        review.pickImage(try file("a.png"), as: .cover)
        review.pickImage(try file("b.jpg"), as: .featured)

        XCTAssertEqual(onDisk().coverFile, "cover.png")
        XCTAssertEqual(session().draft.featuredFile, "wordpress.jpg")
        XCTAssertTrue(review.canPublish)
        let decisions = try XCTUnwrap(review.publishDecisions())
        XCTAssertEqual(decisions.coverFile, "cover.png")
        XCTAssertEqual(decisions.featuredFile, "wordpress.jpg")
        XCTAssertEqual(decisions.releaseDate, review.releaseDate)
    }

    func testAnotherRunBlocksPublishing() throws {
        let review = session()
        review.pickImage(try file("a.png"), as: .cover)
        review.pickImage(try file("b.png"), as: .featured)
        review.runStatus = .init(phase: .review, isRunning: false, anyRunActive: true)

        XCTAssertFalse(review.canPublish)
        XCTAssertEqual(review.publishHint, "Gerade läuft eine andere Episode.")
        XCTAssertNil(review.publishDecisions())
    }

    func testYouTubeThumbnailIsOptional() throws {
        let review = session()
        review.pickImage(try file("a.png"), as: .cover)
        review.pickImage(try file("b.jpg"), as: .featured)
        XCTAssertTrue(review.canPublish)

        review.pickImage(try png("t.png", width: 1280, height: 720), as: .youtubeThumbnail)

        XCTAssertEqual(onDisk().youtubeThumbnailFile, "youtube-thumbnail.png")
        XCTAssertNil(review.youtubeThumbnailWarning)
        XCTAssertTrue(review.canPublish)
    }

    func testTooLargeYouTubeThumbnailIsRefusedAndKeepsTheEarlierOne() throws {
        let review = session()
        review.pickImage(try png("t.png", width: 1280, height: 720), as: .youtubeThumbnail)
        let large = root.appendingPathComponent("gross.jpg")
        try Data(count: ReviewSession.maxThumbnailBytes + 1).write(to: large)

        review.pickImage(large, as: .youtubeThumbnail)

        XCTAssertEqual(review.saveError, "Das YouTube-Thumbnail darf höchstens 2 MB groß sein.")
        XCTAssertEqual(onDisk().youtubeThumbnailFile, "youtube-thumbnail.png")
    }

    func testYouTubeThumbnailNotSixteenByNineIsKeptWithAWarning() throws {
        let review = session()
        review.pickImage(try png("q.png", width: 400, height: 400), as: .youtubeThumbnail)

        XCTAssertEqual(review.draft.youtubeThumbnailFile, "youtube-thumbnail.png")
        XCTAssertEqual(review.youtubeThumbnailWarning, "Kein 16:9-Format (400×400). YouTube empfiehlt 1280×720.")
    }

    func testSwappingImagesKeepsTheirExtensions() throws {
        let review = session()
        let cover = root.appendingPathComponent("a.png"), featured = root.appendingPathComponent("b.jpg")
        try "A".write(to: cover, atomically: true, encoding: .utf8)
        try "B".write(to: featured, atomically: true, encoding: .utf8)
        review.pickImage(cover, as: .cover)
        XCTAssertFalse(review.canSwapImages)
        review.pickImage(featured, as: .featured)

        review.swapImages()

        XCTAssertNil(review.saveError)
        XCTAssertEqual(review.draft.coverFile, "cover.jpg")
        XCTAssertEqual(review.draft.featuredFile, "wordpress.png")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("cover.jpg"), encoding: .utf8), "B")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("wordpress.png"), encoding: .utf8), "A")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("cover.png").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("wordpress.jpg").path))
    }

    func testSwappingImagesWithTheSameExtension() throws {
        let review = session()
        let cover = root.appendingPathComponent("a.png"), featured = root.appendingPathComponent("b.png")
        try "A".write(to: cover, atomically: true, encoding: .utf8)
        try "B".write(to: featured, atomically: true, encoding: .utf8)
        review.pickImage(cover, as: .cover)
        review.pickImage(featured, as: .featured)

        review.swapImages()

        XCTAssertNil(review.saveError)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("cover.png"), encoding: .utf8), "B")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("wordpress.png"), encoding: .utf8), "A")
    }

    func testImagesCanBeUpdatedOnlyOncePublished() throws {
        let review = session()
        review.pickImage(try file("a.png"), as: .cover)
        review.pickImage(try file("b.jpg"), as: .featured)
        XCTAssertFalse(review.canUpdateImages)

        review.runStatus = .init(phase: .live)
        XCTAssertTrue(review.canUpdateImages)
        XCTAssertTrue(review.youtubeShowsCover)

        review.runStatus = .init(phase: .live, anyRunActive: true)
        XCTAssertFalse(review.canUpdateImages)
    }

    private func png(_ name: String, width: Int, height: Int) throws -> URL {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let url = root.appendingPathComponent(name)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        return url
    }
}
