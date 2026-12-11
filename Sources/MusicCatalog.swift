import Foundation

/// A song in the Apple Music catalogue.
nonisolated struct CatalogSong: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let artist: String
    let album: String
    let duration: Double
    /// Identifies the recording: the same one can be on several albums.
    var isrc: String? = nil
    var isExplicit = false
}

enum CatalogAccess { case notAsked, allowed, denied }

/// The part of Apple Music that Music's scripting interface cannot do: add a
/// song that is neither in the library nor playing. Only a save uses it.
@MainActor
protocol MusicCatalog: AnyObject {
    /// Reading this never shows a prompt.
    var access: CatalogAccess { get }
    /// Shows macOS' prompt the first time. Called only for a save the user clicked.
    func requestAccess() async -> Bool
    /// Marks the stored token as outdated. macOS asks Apple for a new one at
    /// once, or with the next request when it still had a stored one.
    func renewToken() async throws
    func song(id: String) async throws -> CatalogSong?
    func search(_ term: String) async throws -> [CatalogSong]
    /// Returns when Apple Music accepted the request, which is not yet a song
    /// in the library: the helper confirms that.
    func addToLibrary(id: String) async throws
}

/// Apple Music did not answer, with everything macOS says about why.
nonisolated struct CatalogFailure: LocalizedError, Sendable {
    let message: String
    let details: String
    var errorDescription: String? { message }

    init(message: String, details: String) {
        self.message = message
        self.details = Self.withoutTokens(details)
    }

    /// Apple's token service does not know TuneBar's bundle identifier.
    var isNotActivated: Bool { details.contains("Client not found") }

    /// Details go to the log, where a token must never appear.
    static func withoutTokens(_ text: String) -> String {
        text.replacing(/[A-Za-z0-9_\-+\/=]{16,}(\.[A-Za-z0-9_\-+\/=]{16,}){2}|[A-Za-z0-9_\-+=]{64,}/, with: "[token]")
    }
}

nonisolated enum CatalogMatch: Equatable, Sendable {
    case exact(CatalogSong)
    /// Not certain: the user picks one before anything is added.
    case choose([CatalogSong])
    case none

    static let mostChoices = 3

    /// Apple Music's answer for a song on screen. Only one recording with the
    /// same title and artist counts as certain.
    static func find(_ track: MusicTrack, in songs: [CatalogSong]) -> Self {
        let title = folded(track.name), artist = folded(track.artist)
        let exact = songs.filter { folded($0.name) == title && folded($0.artist) == artist }
        if let first = exact.first {
            let oneRecording = exact.count == 1
                || (first.isrc != nil && exact.allSatisfy { $0.isrc == first.isrc })
            return oneRecording ? .exact(first) : .choose(Array(exact.prefix(mostChoices)))
        }
        let shortTitle = withoutBrackets(title)
        let similar = songs.filter { song in
            let name = folded(song.name), by = folded(song.artist)
            return withoutBrackets(name) == shortTitle && (by.contains(artist) || artist.contains(by))
        }
        return similar.isEmpty ? .none : .choose(Array(similar.prefix(mostChoices)))
    }

    static func folded(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// "Song (feat. X) [Edit]" and "Song" are similar, never the same.
    private static func withoutBrackets(_ text: String) -> String {
        let short = text.replacing(/\s*[(\[].*$/, with: "")
        return short.isEmpty ? text : short
    }
}

/// A save that waits for the user to pick the right song or version.
nonisolated struct SongChoice: Error, Sendable {
    let request: BridgeRequest
    let track: MusicTrack
    let options: [SongOption]
    /// Why Apple Music did not settle it.
    var note: String? = nil

    var isBetweenVersions: Bool { options.contains { if case .version = $0 { true } else { false } } }
}

nonisolated enum SongOption: Equatable, Identifiable, Sendable {
    case catalog(CatalogSong)
    /// A copy in the library or in a saved Apple Music playlist.
    case version(MusicTrack)

    var id: String {
        switch self {
        case .catalog(let song): song.id
        case .version(let track): track.id
        }
    }
    var name: String {
        switch self {
        case .catalog(let song): song.name
        case .version(let track): track.name
        }
    }
}

extension CatalogSong {
    /// The version that is this catalogue song: same album, length within two
    /// seconds, the closest one.
    nonisolated func match(in versions: [MusicTrack]) -> MusicTrack? {
        versions.filter { CatalogMatch.folded($0.album) == CatalogMatch.folded(album) && abs($0.duration - duration) <= 2 }
            .min { (abs($0.duration - duration), $0.id) < (abs($1.duration - duration), $1.id) }
    }
}
