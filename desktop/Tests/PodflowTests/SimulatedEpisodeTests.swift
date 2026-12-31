import AppKit
import CryptoKit
import SwiftUI
import XCTest
@testable import Podflow

/// Whole episodes through the real app model, plugin scripts, CLI and backend,
/// against the services simulated by `Tests/sim`. `make test` runs them;
/// a plain `swift test` has no simulation and skips them.
@MainActor
final class SimulatedEpisodeTests: XCTestCase {
    private var simulation: Simulation!
    private var scratch: URL!

    override func setUp() async throws {
        simulation = try XCTUnwrap(Simulation.current)
        scratch = simulation.folder.appendingPathComponent("scratch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func invokeTest() {
        // Before setUp: without run.sh there is nothing to run against.
        guard ProcessInfo.processInfo.environment["PODFLOW_SIMULATION"] != nil else { return }
        super.invokeTest()
    }

    // MARK: Tests

    func testAnEpisodeIsPublishedAndItsSwappedImagesAreFixed() async throws {
        let model = mac("publish")
        try await prepare(model, number: "501")
        let review = try session(model, "501")
        let square = try image("square", .systemRed), wide = try image("wide", .systemBlue)
        // The mistake: both images the wrong way round.
        review.pickImage(wide, as: .cover)
        review.pickImage(square, as: .featured)
        await publish(model, "501", review)

        // Every step of the plugin ran.
        for stage in PipelineStage.all {
            XCTAssertEqual(try episode(model, "501").status(of: stage.id), .done, stage.id)
        }
        XCTAssertEqual(try episode(model, "501").phase, .scheduled)
        var online = try await website("501")
        let before = online
        XCTAssertEqual(online.wordpress["status"] as? String, "future")
        XCTAssertEqual(online.podlove["title"] as? String, "LEP#501 - Simulation 501")
        // YouTube gets the episode title, not a generated one.
        let metadata = try await production("501")["metadata"] as? [String: Any]
        XCTAssertEqual(metadata?["title"] as? String, "Simulation 501")
        XCTAssertEqual(metadata?["summary"] as? String, "Simuliert YouTube Beschreibung")
        XCTAssertTrue((online.wordpress["content"] as? String ?? "").contains("youtube.com/watch?v=sim"))
        XCTAssertEqual(online.featured, try hash(square))
        XCTAssertEqual(online.cover, try hash(wide))
        try await snapshot(model, "501", "published")

        review.runStatus = .init(phase: .scheduled)
        review.swapImages()
        await updateImages(model, "501", review)

        XCTAssertNil(model.lastError)
        online = try await website("501")
        XCTAssertEqual(online.featured, try hash(wide))
        XCTAssertEqual(online.cover, try hash(square))
        // Nothing else moved, and YouTube still has its first and only video.
        for key in ["content", "date", "status", "slug", "meta"] {
            XCTAssertEqual(online.wordpress[key] as? NSObject, before.wordpress[key] as? NSObject, key)
        }
        XCTAssertEqual(online.writes, before.writes + 2)
        let production = try await production("501")
        XCTAssertEqual(production["published"] as? Int, 1)
        XCTAssertEqual((production["publishedImage"] as? [String: Any])?["sha256"] as? String, try hash(wide))
        XCTAssertEqual(try episode(model, "501").phase, .scheduled)
        try await snapshot(model, "501", "swapped")
    }

    func testANewCoverWithAnotherFileTypeGetsANewAddress() async throws {
        let model = mac("filetype")
        try await publishedEpisode(model, "502")
        let review = try session(model, "502")
        review.runStatus = .init(phase: .scheduled)
        let jpeg = try image("neu", .systemGreen, type: .jpeg)

        review.pickImage(jpeg, as: .cover)
        await updateImages(model, "502", review)

        XCTAssertNil(model.lastError)
        let online = try await website("502")
        XCTAssertTrue((online.podlove["poster"] as? String ?? "").hasSuffix(".jpg"))
        XCTAssertEqual(online.cover, try hash(jpeg))
    }

    func testAFailedPublishResumesWithoutPublishingTwice() async throws {
        let model = mac("resume")
        try await prepare(model, number: "503")
        let review = try session(model, "503")
        review.pickImage(try image("a", .systemRed), as: .cover)
        review.pickImage(try image("b", .systemBlue), as: .featured)
        try await fail("POST /wp-json/wp/v2/media")

        await publish(model, "503", review)
        XCTAssertTrue(model.lastError?.contains("WordPress planen") == true, model.lastError ?? "no error")
        XCTAssertEqual(try episode(model, "503").phase, .publishing)
        await publish(model, "503", review)

        XCTAssertNil(model.lastError)
        XCTAssertEqual(try episode(model, "503").phase, .scheduled)
        let production = try await production("503")
        XCTAssertEqual(production["published"] as? Int, 1)
        let posts = try await posts("503")
        XCTAssertEqual(posts.count, 1)
    }

    func testAFailedImageUpdateIsShownAndCanBeRepeated() async throws {
        let model = mac("repeat")
        try await publishedEpisode(model, "504")
        let review = try session(model, "504")
        review.runStatus = .init(phase: .scheduled)
        let before = try await website("504")
        review.swapImages()
        try await fail("POST /wp-json/wp/v2/media")

        await updateImages(model, "504", review)
        XCTAssertTrue(model.lastError?.contains("upload featured image") == true, model.lastError ?? "no error")
        XCTAssertEqual(try episode(model, "504").phase, .scheduled)
        await updateImages(model, "504", review)

        XCTAssertNil(model.lastError)
        let after = try await website("504")
        XCTAssertEqual(after.featured, before.cover)
        XCTAssertEqual(after.cover, before.featured)
    }

    func testAWrongFTPLoginIsShownAndChangesNothing() async throws {
        let model = mac("login")
        try await publishedEpisode(model, "505")
        let before = try await website("505")
        let review = try session(model, "505")
        review.runStatus = .init(phase: .scheduled)
        review.swapImages()
        model.settings.setSecret(.ftpPassword, "falsch")

        await updateImages(model, "505", review)

        XCTAssertTrue(model.lastError?.contains("530") == true, model.lastError ?? "no error")
        let after = try await website("505")
        XCTAssertEqual(after.writes, before.writes)
        XCTAssertEqual(after.cover, before.cover)
    }

    func testTheOtherHostCanFixTheImagesAfterTakingOver() async throws {
        let first = mac("first"), second = mac("second")
        try await publishedEpisode(first, "506")
        await first.syncEpisodes()
        await second.refresh()
        await second.takeOver(try episode(second, "506"))
        XCTAssertNil(second.lastError)
        let before = try await website("506")

        let review = try session(second, "506")
        review.runStatus = .init(phase: .scheduled)
        review.swapImages()
        await updateImages(second, "506", review)

        XCTAssertNil(second.lastError)
        let after = try await website("506")
        XCTAssertEqual(after.featured, before.cover)
        XCTAssertEqual(after.cover, before.featured)
    }

    // MARK: Driving the app

    private func mac(_ name: String) -> AppModel {
        AppModel(settings: simulation.settings(mac: name), setup: simulation.claude, reporter: simulation.reporter)
    }

    private func episode(_ model: AppModel, _ number: String) throws -> Episode {
        try XCTUnwrap(model.episodes.first { $0.id == number })
    }

    private func session(_ model: AppModel, _ number: String) throws -> ReviewSession {
        ReviewSession(folder: try XCTUnwrap(episode(model, number).folderURL), store: model.store,
                      releaseTime: model.settings.releaseTime)
    }

    private func prepare(_ model: AppModel, number: String) async throws {
        let video = scratch.appendingPathComponent("\(number).mp4")
        try Data(count: 200_000).write(to: video)
        try await model.createEpisode(
            number: number, title: "Simulation \(number)", type: .compilation, video: video, transcript: nil)
        await model.startPrepare(try episode(model, number))
        XCTAssertNil(model.lastError)
        XCTAssertEqual(try episode(model, number).phase, .review)
    }

    private func publish(_ model: AppModel, _ number: String, _ review: ReviewSession) async {
        guard let decisions = review.publishDecisions(), let episode = try? episode(model, number) else {
            return XCTFail("publishing is blocked")
        }
        await model.startPublish(episode, review: decisions)
    }

    private func publishedEpisode(_ model: AppModel, _ number: String) async throws {
        try await prepare(model, number: number)
        let review = try session(model, number)
        review.pickImage(try image("cover-\(number)", .systemRed), as: .cover)
        review.pickImage(try image("post-\(number)", .systemBlue), as: .featured)
        await publish(model, number, review)
        XCTAssertNil(model.lastError)
        XCTAssertEqual(try episode(model, number).phase, .scheduled)
    }

    private func updateImages(_ model: AppModel, _ number: String, _ review: ReviewSession) async {
        XCTAssertTrue(review.canUpdateImages)
        guard let cover = review.draft.coverFile, let featured = review.draft.featuredFile,
              let episode = try? episode(model, number) else { return XCTFail("images missing") }
        await model.updateImages(episode, coverFile: cover, featuredFile: featured)
    }

    private func image(_ name: String, _ color: NSColor, type: NSBitmapImageRep.FileType = .png) throws -> URL {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: 64, height: 64).fill()
        NSGraphicsContext.restoreGraphicsState()
        let url = scratch.appendingPathComponent("\(name).\(type == .jpeg ? "jpg" : "png")")
        try XCTUnwrap(rep.representation(using: type, properties: [:])).write(to: url)
        return url
    }

    // MARK: Looking at the services

    private struct Website {
        var wordpress: [String: Any]
        var podlove: [String: Any]
        var writes: Int
        /// SHA-256 of the images a visitor gets.
        var featured: String?
        var cover: String
    }

    private var site: String { ProcessInfo.processInfo.environment["PODFLOW_SITE"] ?? "" }

    private func get(_ url: String) async throws -> Data {
        var request = URLRequest(url: try XCTUnwrap(URL(string: url)))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, url)
        return data
    }

    private func services(_ key: String) async throws -> [[String: Any]] {
        let state = try JSONSerialization.jsonObject(with: await get(site + "/sim/state")) as? [String: Any]
        return state?[key] as? [[String: Any]] ?? []
    }

    private func posts(_ number: String) async throws -> [[String: Any]] {
        try await services("posts").filter { ($0["wordpress"] as? [String: Any])?["slug"] as? String == number }
    }

    private func website(_ number: String) async throws -> Website {
        let found = try await posts(number)
        let post = try XCTUnwrap(found.first)
        let podlove = try XCTUnwrap(post["podlove"] as? [String: Any])
        let cover = try await get(try XCTUnwrap(podlove["poster"] as? String))
        return Website(
            wordpress: try XCTUnwrap(post["wordpress"] as? [String: Any]), podlove: podlove,
            writes: post["writes"] as? Int ?? 0,
            featured: (post["featuredImage"] as? [String: Any])?["sha256"] as? String, cover: hash(cover))
    }

    private func production(_ number: String) async throws -> [String: Any] {
        let all = try await services("productions").filter {
            (($0["input"] as? [String: Any])?["name"] as? String) == "\(number).mp4"
        }
        XCTAssertEqual(all.count, 1, "one production per episode")
        return try XCTUnwrap(all.first)
    }

    /// The next matching request gets HTTP 500.
    private func fail(_ match: String) async throws {
        var request = URLRequest(url: try XCTUnwrap(URL(string: site + "/sim/fail")))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: ["match": match, "times": 1])
        _ = try await URLSession.shared.data(for: request)
    }

    private func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func hash(_ url: URL) throws -> String { hash(try Data(contentsOf: url)) }

    /// With PODFLOW_SNAPSHOTS=<folder>: a picture of the publish tab, to look at.
    private func snapshot(_ model: AppModel, _ number: String, _ name: String) async throws {
        guard let target = ProcessInfo.processInfo.environment["PODFLOW_SNAPSHOTS"] else { return }
        let episode = try episode(model, number)
        let view = ReviewView(episode: episode, folder: try XCTUnwrap(episode.folderURL), store: model.store,
                              releaseTime: "09:00", tab: .publish)
            .environmentObject(model).environmentObject(model.settings)
            .frame(width: 720, height: 640)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 640),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        window.contentView = host
        try await Task.sleep(for: .milliseconds(500))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: target).appendingPathComponent("\(name).png"))
        window.close()
    }
}
