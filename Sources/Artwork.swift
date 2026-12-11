import AppKit
import Observation
import OSLog
import ScriptingBridge
import SwiftUI

/// Cover art is presentation only, so it stays out of the tested model and the
/// helper's serialized queue. It reuses TuneBar's Music permission, never
/// launches Music, and is keyed by persistent ID, title and artist: a live
/// radio stream keeps one persistent ID across songs, so the ID alone would
/// keep showing the first song's cover.
@MainActor
@Observable
final class ArtworkStore {
    private var images: [String: NSImage] = [:]
    @ObservationIgnored private var recent: [String] = []
    @ObservationIgnored private var withoutArtwork = Set<String>()
    @ObservationIgnored private var loading = Set<String>()
    @ObservationIgnored private let read: @Sendable (MusicTrack) -> MusicArtworkReader.Result
    @ObservationIgnored private let musicIsRunning: () -> Bool
    @ObservationIgnored private let logger = Logger(subsystem: TuneBarLog.subsystem, category: "Artwork")

    init(read: @escaping @Sendable (MusicTrack) -> MusicArtworkReader.Result = MusicArtworkReader.read,
         musicIsRunning: @escaping () -> Bool = {
             !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").isEmpty
         }) {
        self.read = read
        self.musicIsRunning = musicIsRunning
    }

    func image(for track: MusicTrack?) -> NSImage? {
        guard let track else { return nil }
        return images[track.artworkKey]
    }

    func load(_ track: MusicTrack) async {
        let trackID = track.artworkKey
        // Music's cover belongs to the song Music has, not to the episode's.
        guard !track.isFromPodcasts, images[trackID] == nil, !withoutArtwork.contains(trackID), !loading.contains(trackID),
              musicIsRunning() else { return }
        loading.insert(trackID)
        defer { loading.remove(trackID) }
        let read = read
        let result = await Task.detached(priority: .utility) { read(track) }.value
        switch result {
        case .artwork(let data):
            guard let image = NSImage(data: data) else {
                withoutArtwork.insert(trackID)
                logger.notice("Cover art could not be decoded")
                return
            }
            images[trackID] = image
            recent.append(trackID)
            if recent.count > 12 { images[recent.removeFirst()] = nil }
            logger.notice("Loaded cover art")
        case .none:
            withoutArtwork.insert(trackID)
            logger.notice("Current song has no cover art")
        case .unavailable:
            // The song changed or Music was busy; the next change or menu opening retries.
            logger.notice("Cover art unavailable for now")
        }
    }
}

nonisolated extension MusicTrack {
    var artworkKey: String { [id, name, artist].joined(separator: "\u{0}") }
}

/// Read-only Apple Events on a background thread. Errors are recorded by the
/// delegate; without one, ScriptingBridge raises an Objective-C exception.
nonisolated enum MusicArtworkReader {
    enum Result: Sendable { case artwork(Data), none, unavailable }

    static func read(_ expected: MusicTrack) -> Result {
        guard let music = SBApplication(bundleIdentifier: "com.apple.Music"), music.isRunning else { return .unavailable }
        let errors = AppleEventErrors()
        music.delegate = errors
        music.timeout = 5 * 60 // Ticks: a busy Music never holds a cover request for long.
        guard let reference = music.value(forKey: "currentTrack") as? SBObject else { return .unavailable }
        // Resolve once so the ID and the artwork come from the same track.
        let track = reference.get() as? SBObject ?? reference
        guard track.value(forKey: "persistentID") as? String == expected.id,
              track.value(forKey: "name") as? String == expected.name,
              let artworks = track.value(forKey: "artworks") as? SBElementArray else { return .unavailable }
        guard artworks.count > 0 else { return errors.failed ? .unavailable : .none }
        guard let artwork = artworks.object(at: 0) as? SBObject else { return .unavailable }
        // Music's `raw data` arrives as a lazy reference; get() fetches the bytes.
        var raw = artwork.value(forKey: "rawData")
        if let reference = raw as? SBObject { raw = reference.get() }
        switch raw {
        case let data as Data where !data.isEmpty: return .artwork(data)
        case let descriptor as NSAppleEventDescriptor where !descriptor.data.isEmpty: return .artwork(descriptor.data)
        case let image as NSImage: return image.tiffRepresentation.map(Result.artwork) ?? .none
        default:
            Logger(subsystem: TuneBarLog.subsystem, category: "Artwork")
                .notice("Unexpected cover art value: \(String(describing: raw.map { type(of: $0) }), privacy: .public)")
            return errors.failed ? .unavailable : .none
        }
    }
}

private nonisolated final class AppleEventErrors: NSObject, SBApplicationDelegate {
    private(set) var failed = false

    func eventDidFail(_ event: UnsafePointer<AppleEvent>, withError error: any Error) -> Any? {
        failed = true
        return nil
    }
}

/// Album art with Music's empty-artwork fallback and a 1px inner outline.
struct ArtworkView: View {
    let image: NSImage?
    let size: CGFloat
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: (size * 0.2).rounded())
        ZStack {
            shape.fill(.fill.tertiary)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.38, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1 / displayScale) }
        .shadow(color: .black.opacity(image == nil ? 0 : 0.16), radius: size / 10, y: size / 30)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: image.map(ObjectIdentifier.init))
        .accessibilityHidden(true)
    }
}
