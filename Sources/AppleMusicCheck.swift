import Foundation

/// Asks Apple Music for one public song, to see whether Apple lets TuneBar in:
///
///     open -n -g ~/Applications/TuneBar.app --args --check-apple-music
///
/// Never shows a prompt, never adds anything and never touches Music. The
/// result goes to TuneBar's log, category "AppleMusicCheck".
@MainActor
enum AppleMusicCheck {
    static let argument = "--check-apple-music"
    /// “Never Gonna Give You Up (2022 Remaster)” by Rick Astley.
    static let songID = "1624945512"

    static func run(_ catalog: any MusicCatalog) async -> (ok: Bool, text: String) {
        switch catalog.access {
        case .notAsked: return (false, "not allowed: macOS has not asked for Apple Music yet. Apple was not asked.")
        case .denied: return (false, "not allowed: Apple Music is off for TuneBar in System Settings. Apple was not asked.")
        case .allowed: break
        }
        do {
            try await catalog.renewToken()
            guard let song = try await catalog.song(id: songID) else {
                return (false, "failed: access is allowed and Apple Music answered, but the song \(songID) was not found.")
            }
            return (true, "ok: access is allowed and Apple Music answered with “\(song.name)” by \(song.artist).")
        } catch {
            let details = (error as? CatalogFailure)?.details ?? ""
            return (false, "failed: access is allowed. \(error.localizedDescription)" + (details.isEmpty ? "" : " | \(details)"))
        }
    }
}
