import Foundation
import MusicKit
import OSLog

/// Apple Music through MusicKit. macOS issues the tokens for TuneBar's bundle
/// identifier (MusicKit is switched on for it in the developer account), so
/// TuneBar stores no key. Not part of the test package: tests use a fake and
/// can never cause a permission prompt or change the library.
final class AppleMusicCatalog: MusicCatalog {
    var access: CatalogAccess {
        switch MusicAuthorization.currentStatus {
        case .authorized: .allowed
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    func requestAccess() async -> Bool { await MusicAuthorization.request() == .authorized }

    func renewToken() async throws {
        _ = try await explained { try await DefaultMusicTokenProvider().developerToken(options: .ignoreCache) }
    }

    func song(id: String) async throws -> CatalogSong? {
        try await explained {
            let request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(id))
            return try await request.response().items.first.map(CatalogSong.init)
        }
    }

    func search(_ term: String) async throws -> [CatalogSong] {
        try await explained {
            var request = MusicCatalogSearchRequest(term: term, types: [Song.self])
            request.limit = 15
            return try await request.response().songs.map(CatalogSong.init)
        }
    }

    /// `MusicLibrary.add` does not exist on macOS, so this is the web request
    /// behind it ("Add a Resource to a Library", answered with 202).
    func addToLibrary(id: String) async throws {
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw TuneBarError(message: "This song has no Apple Music ID.")
        }
        var parts = URLComponents(string: "https://api.music.apple.com/v1/me/library")!
        parts.queryItems = [URLQueryItem(name: "ids[songs]", value: id)]
        var request = URLRequest(url: parts.url!, timeoutInterval: 30)
        request.httpMethod = "POST"
        let status = try await explained { [request] in try await MusicDataRequest(urlRequest: request).response().urlResponse.statusCode }
        guard status == 202 else {
            throw TuneBarError(message: "Apple Music answered \(status).")
        }
    }

    /// MusicKit says only "Failed to request developer token". The reason Apple
    /// gave is in the errors that MusicKit logs in TuneBar's own process.
    private func explained<Answer: Sendable>(_ ask: () async throws -> Answer) async throws -> Answer {
        let started = Date.now
        do { return try await ask() } catch {
            let details = [String(reflecting: error)] + Self.chain(error as NSError) + (await Self.loggedErrors(since: started))
            throw CatalogFailure(message: error.localizedDescription, details: details.joined(separator: " | "))
        }
    }

    private static func chain(_ error: NSError) -> [String] {
        ["\(error.domain) \(error.code)"] + error.underlyingErrors.flatMap { chain($0 as NSError) }
    }

    @concurrent nonisolated private static func loggedErrors(since date: Date) async -> [String] {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier),
              let entries = try? store.getEntries(at: store.position(date: date),
                                                  matching: NSPredicate(format: "subsystem == 'com.apple.MusicKit'")) else { return [] }
        return entries.compactMap { $0 as? OSLogEntryLog }
            .filter { $0.date >= date && ($0.level == .error || $0.level == .fault) }
            .map { $0.composedMessage.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    }
}

private extension CatalogSong {
    init(_ song: Song) {
        self.init(id: song.id.rawValue, name: song.title, artist: song.artistName, album: song.albumTitle ?? "",
                  duration: song.duration ?? 0, isrc: song.isrc, isExplicit: song.contentRating == .explicit)
    }
}
