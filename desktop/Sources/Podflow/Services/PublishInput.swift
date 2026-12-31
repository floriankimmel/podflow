import Foundation

/// What the bundled CLI needs to publish the website post:
/// `podflow publish-episode publish.json`, run in the episode folder, and
/// later `podflow update-images publish.json` to replace the images.
/// The CLI owns its config and progress; secrets come from the environment.
/// `Tests/fixtures/publish.json` pins this shape for the app and the CLI.
struct PublishInput: Codable, Equatable {
    struct FTP: Codable, Equatable {
        var host: String
        var port: String
    }

    var episodeNumber: String
    var title: String
    var releaseDate: Date
    /// Base name of the audio file on the server (Podlove slug).
    var audioSlug: String
    /// File names inside the episode folder.
    var coverFile: String
    var featuredImageFile: String
    var coverBaseURL: String
    var wordpressServer: String
    var ftp: FTP

    func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    static func read(from episodeFolder: URL) throws -> PublishInput {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(
            PublishInput.self, from: Data(contentsOf: episodeFolder.appendingPathComponent(EpisodeFile.publishInput)))
    }

    func write(to episodeFolder: URL) throws {
        try json().write(to: episodeFolder.appendingPathComponent(EpisodeFile.publishInput), options: .atomic)
    }
}
