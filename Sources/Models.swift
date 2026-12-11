import Foundation

nonisolated struct MusicTrack: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let artist: String
    let album: String
    let duration: Double
    /// The playlist the song was playing from when it was read. The helper
    /// finds a song that is not in the library there after Music moved on.
    var playlistID: String? = nil
    /// "podcasts" for a song in a podcast episode that has a song list; nil for Music.
    var source: String? = nil
    /// The song's Apple Music page, or a search for it, from the episode's notes.
    var link: String? = nil

    var isFromPodcasts: Bool { source == "podcasts" }
    /// The song's number in the Apple Music catalogue; a search link has none.
    var catalogID: String? {
        guard let musicURL, let parts = URLComponents(url: musicURL, resolvingAgainstBaseURL: false),
              let id = parts.queryItems?.first(where: { $0.name == "i" })?.value,
              !id.isEmpty, id.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return id
    }
    var linkIsSearch: Bool { musicURL?.path().hasSuffix("/search") == true }
    /// The same page with Music's own URL scheme: an https link opens the browser.
    var musicURL: URL? {
        guard let link, var parts = URLComponents(string: link),
              parts.scheme == "https", parts.host == "music.apple.com" else { return nil }
        parts.scheme = "music"
        return parts.url
    }

    /// The same song is the same song from whichever playlist it plays.
    static func == (left: Self, right: Self) -> Bool {
        left.id == right.id && left.name == right.name && left.artist == right.artist
            && left.album == right.album && left.duration == right.duration
    }
}

nonisolated struct MusicPlaylist: Codable, Sendable {
    let id: String?
    let name: String
    let exists: Bool
    let contains: Bool?

    func withMembership(_ value: Bool?) -> Self {
        Self(id: id, name: name, exists: exists, contains: value)
    }
}

nonisolated struct SaveResult: Codable, Sendable {
    let target: String
    let name: String
    let status: String
    let message: String?
    var code: Int? = nil
}

nonisolated struct BridgeResponse: Codable, Sendable {
    let ok: Bool
    let running: Bool?
    let playerState: String?
    let track: MusicTrack?
    let favorites: MusicPlaylist?
    let month: MusicPlaylist?
    let created: Bool?
    let results: [SaveResult]?
    let error: String?
    let code: Int?
    /// Podcast songs, full reads only: false when neither the library nor a
    /// saved Apple Music playlist has the song, so TuneBar cannot save it.
    var reachable: Bool? = nil
    /// What the helper found in Podcasts, for the log.
    var podcastNote: String? = nil
    /// Full reads only: several versions fit, so a save has to settle which.
    var severalVersions: Bool? = nil
    /// A save only: Music showed the song's library copy.
    var inLibrary: Bool? = nil
    /// A save only: the album of the version that was taken among several.
    var version: String? = nil
    /// A save that is not settled: the versions, and every library row that
    /// already has this title.
    var versions: [MusicTrack]? = nil
    var known: [String]? = nil
    /// The season's playlist: only from 10 November to 31 December.
    var christmas: MusicPlaylist? = nil

    /// The versions to settle, when a playlist still waits for one.
    var openVersions: [MusicTrack]? {
        results?.contains { $0.code == TuneBarError.severalVersions } == true ? versions : nil
    }

    func withMonth(_ value: MusicPlaylist?) -> Self {
        Self(ok: ok, running: running, playerState: playerState, track: track, favorites: favorites,
             month: value, created: created, results: results, error: error, code: code,
             reachable: reachable, podcastNote: podcastNote, severalVersions: severalVersions,
             christmas: christmas)
    }

    func withFavorites(_ value: MusicPlaylist?) -> Self {
        Self(ok: ok, running: running, playerState: playerState, track: track, favorites: value,
             month: month, created: created, results: results, error: error, code: code,
             reachable: reachable, podcastNote: podcastNote, severalVersions: severalVersions,
             christmas: christmas)
    }

    func withChristmas(_ value: MusicPlaylist?) -> Self {
        Self(ok: ok, running: running, playerState: playerState, track: track, favorites: favorites,
             month: month, created: created, results: results, error: error, code: code,
             reachable: reachable, podcastNote: podcastNote, severalVersions: severalVersions,
             christmas: value)
    }

    func mergingPlaylists(from previous: Self?, sameTrack: Bool) -> Self {
        Self(ok: ok, running: running, playerState: playerState, track: track,
             favorites: sameTrack ? previous?.favorites : previous?.favorites?.withMembership(nil),
             month: sameTrack ? previous?.month : previous?.month?.withMembership(nil),
             created: created, results: results, error: error, code: code,
             reachable: sameTrack ? previous?.reachable : nil, podcastNote: podcastNote,
             severalVersions: sameTrack ? previous?.severalVersions : nil,
             christmas: sameTrack ? previous?.christmas : previous?.christmas?.withMembership(nil))
    }

    func applying(_ receipt: [SaveResult], monthName: String) -> Self {
        func updated(_ playlist: MusicPlaylist?, target: String) -> MusicPlaylist? {
            guard let result = receipt.first(where: { $0.target == target }),
                  result.status == "added" || result.status == "alreadyPresent" else { return playlist }
            // A captured October write must not update November's membership.
            guard target != "month" || playlist?.name == monthName else { return playlist }
            // Nor a write to last season's playlist this season's.
            guard target != "christmas" || playlist?.name == result.name else { return playlist }
            return MusicPlaylist(id: playlist?.id, name: result.name, exists: true, contains: true)
        }
        return Self(ok: ok, running: running, playerState: playerState, track: track,
                    favorites: updated(favorites, target: "favorites"), month: updated(month, target: "month"),
                    created: created, results: results, error: error, code: code,
                    reachable: reachable, podcastNote: podcastNote, severalVersions: severalVersions,
                    christmas: updated(christmas, target: "christmas"))
    }
}

nonisolated struct SaveReceipt: Sendable {
    let track: MusicTrack
    let results: [SaveResult]
    let isError: Bool
    let title: String
    let detail: String
    var message: String { "“\(track.name)”\n\(detail)" }

    /// `addedToLibrary`: this save also put the song into the library.
    /// `version`: the album of the version that was taken among several.
    init(track: MusicTrack, results: [SaveResult], targets: [String], addedToLibrary: Bool = false,
         version: String? = nil) throws {
        guard !targets.isEmpty, results.count == targets.count,
              Set(results.map(\.target)) == Set(targets), Set(targets).count == targets.count else {
            throw TuneBarError(message: "Music did not confirm every destination. Refresh before retrying.")
        }
        self.track = track
        self.results = results
        let saved = results.filter { $0.status == "added" || $0.status == "alreadyPresent" }
        isError = saved.count != results.count
        if isError {
            title = saved.isEmpty ? "Couldn’t save this song" : "Saved to \(saved.count) of \(results.count) playlists"
        } else if results.allSatisfy({ $0.status == "alreadyPresent" }) {
            title = results.count == 2 ? "Already in both playlists" : "Already in \(results[0].name)"
        } else {
            title = results.count == 2 ? "Saved to both playlists" : "Saved to \(results[0].name)"
        }
        let lines = results.map { result in
            switch result.status {
            case "added": "Added to \(result.name)."
            case "alreadyPresent": "Already in \(result.name)."
            default: "\(result.name): \(result.message ?? "Could not save this song.")"
            }
        }
        let added = results.contains { $0.status == "added" }
        let versionLine = if added, let version, !version.isEmpty { ["Version: the one on “\(version)”."] } else { [String]() }
        detail = ((addedToLibrary ? ["Added to your library."] : []) + lines + versionLine).joined(separator: "\n")
    }

    init(track: MusicTrack, title: String = "Couldn’t confirm the save", error: String) {
        self.track = track
        results = []
        isError = true
        self.title = title
        detail = error
    }
}

nonisolated struct BridgeRequest: Encodable, Sendable {
    let command: String
    let monthName: String
    var favoritesID: String? = nil
    var track: MusicTrack? = nil
    var targets: [String]? = nil
    /// The folder with the episodes' song lists. Sent only when the
    /// helper may look at Podcasts.
    var episodes: String? = nil
    /// The version to save, when there are several.
    var versionID: String? = nil
    /// Library rows from before Apple Music added the song.
    var known: [String]? = nil
    /// The season's playlist, sent only while it is offered.
    var christmasName: String? = nil
    /// The favorites playlist's name; the helper has a default.
    var favoritesName: String? = nil
}

extension BridgeRequest {
    /// The request as one process argument, in plain ASCII. macOS rewrites a
    /// process argument's accented letters ("é" becomes "e" plus a combining
    /// accent), which made the helper take "Beyoncé" for another artist and
    /// refuse the save as "song changed" (16 November 2026). Escaped as
    /// \uXXXX, every character reaches the helper exactly as Music spelled it.
    func argument() throws -> String {
        let json = String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
        var ascii = ""
        ascii.reserveCapacity(json.utf16.count)
        for unit in json.utf16 {
            if unit < 0x80 {
                ascii.unicodeScalars.append(Unicode.Scalar(UInt8(unit)))
            } else {
                ascii += "\\u" + String(repeating: "0", count: 4 - String(unit, radix: 16).count) + String(unit, radix: 16)
            }
        }
        return ascii
    }
}

nonisolated enum MonthName {
    static let months = ["January", "February", "March", "April", "May", "June",
                         "July", "August", "September", "October", "November", "December"]

    static func current(at date: Date = .now, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.month, .year], from: date)
        guard let month = components.month, let year = components.year,
              (1...12).contains(month) else { return "Unknown month" }
        return "\(months[month - 1]) \(year)"
    }
}

/// "Christmas 2026": a third playlist from 10 November to 31 December, named
/// after the year it is in. Outside that time there is none. Off unless it is
/// switched on in Options.
nonisolated enum ChristmasName {
    static func current(at date: Date = .now, timeZone: TimeZone = .autoupdatingCurrent) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.day, .month, .year], from: date)
        guard let day = components.day, let month = components.month, let year = components.year,
              month == 12 || (month == 11 && day >= 10) else { return nil }
        return "Christmas \(year)"
    }
}

nonisolated enum TuneBarLog {
    /// The app's bundle identifier, so `log show --predicate 'subsystem == "<identifier>"'` finds every line.
    static let subsystem = Bundle.main.bundleIdentifier ?? "TuneBar"
}

nonisolated struct TuneBarError: LocalizedError, Sendable {
    let message: String
    /// Music's Apple Event error number, when the helper reported one.
    var code: Int? = nil
    var errorDescription: String? { message }

    /// macOS refused the Apple Event: Automation for Music is off for TuneBar.
    static let notAuthorized = -1743
    /// The helper's code: several versions fit and none is certain.
    static let severalVersions = 9001
    /// The helper's code: Apple Music accepted the song, Music has no copy yet.
    static let notArrived = 9003
    /// Apple's token service does not know TuneBar.
    static let notActivated = 9004
    /// The helper's code: neither the library nor a saved playlist has the song.
    static let notInLibrary = 9002
}
