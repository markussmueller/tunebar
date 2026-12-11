import AppKit
import OSLog
import SwiftUI

/// Shared measurements, so the menu, options, and toast stay one system.
enum TuneBarStyle {
    static let width: CGFloat = 320
    static let padding: CGFloat = 14
    static let spacing: CGFloat = 14
    static let artworkSize: CGFloat = 60
    static let groupRadius: CGFloat = 14
    static let groupInset: CGFloat = 4
    /// Nested inside a group: outer radius minus the group's inset.
    static var rowRadius: CGFloat { groupRadius - groupInset }
    /// Reserved for the primary action and playlist state. Applied per element:
    /// a panel-wide tint would also colour every secondary glass button.
    static let accent = Color.pink
}

struct TuneBarMenu: View {
    @Bindable var model: TuneBarModel
    let artwork: ArtworkStore
    @State private var showingOptions = false
    @State private var menuID = UUID()
    @State private var menuWindow = MenuWindowHandle()
    private let visibilityManagedByWindow: Bool

    init(model: TuneBarModel, artwork: ArtworkStore, menuID: UUID = UUID(), visibilityManagedByWindow: Bool = false) {
        self.model = model
        self.artwork = artwork
        _menuID = State(initialValue: menuID)
        self.visibilityManagedByWindow = visibilityManagedByWindow
    }

    private var track: MusicTrack? { model.snapshot?.track }

    var body: some View {
        Group {
            if showingOptions {
                OptionsPage(model: model) { showingOptions = false }
            } else {
                mainPage
            }
        }
        .padding(TuneBarStyle.padding)
        .frame(width: TuneBarStyle.width)
        .fixedSize(horizontal: false, vertical: true)
        .background(MenuWindowReader(handle: menuWindow).frame(width: 0, height: 0))
        .task(id: track) {
            if let track { await artwork.load(track) }
        }
        .onAppear { if !visibilityManagedByWindow { model.menuOpened(menuID) } }
        .onDisappear {
            showingOptions = false
            if !visibilityManagedByWindow { model.menuClosed(menuID) }
        }
    }

    private var mainPage: some View {
        VStack(alignment: .leading, spacing: TuneBarStyle.spacing) {
            NowPlayingHeader(model: model, artwork: artwork.image(for: track))
            if !model.connected {
                connectControls
            } else if let track, track.isFromPodcasts, model.snapshot?.running != true {
                PodcastSongNotice(text: "Open Music to save this song to your playlists.",
                    button: "Open Music", action: model.openMusic)
            } else if let choice = model.choice {
                SongChoiceView(choice: choice, choose: chooseAndDismiss, cancel: model.cancelChoice)
                    .disabled(model.busy)
            } else if let track, showsOpenInMusic {
                PodcastSongNotice(text: model.appleMusicDenied
                        ? "This song isn’t in your library. To add new songs, TuneBar needs access to Apple Music."
                        : "This song isn’t in your library.",
                    prominent: false, button: track.openTitle,
                    action: { track.musicURL == nil ? model.openMusic() : model.openInMusic(track) })
            } else {
                saveControls
            }
            if let message = model.message {
                StatusBanner(message: message, busy: model.busy, isError: model.isError)
            }
            if let song = model.songToOpen, !(showsOpenInMusic && song == track) {
                Button { model.openInMusic(song) } label: {
                    Label(song.openTitle, systemImage: "arrow.up.forward.app").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
            }
            if model.permissionDenied {
                Button { model.openPrivacy() } label: {
                    Label("Open Automation settings…", systemImage: "lock.open").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
            }
            if model.appleMusicDenied {
                Button { model.openAppleMusicPrivacy() } label: {
                    Label("Open Media & Apple Music settings…", systemImage: "lock.open").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
            }
            footer
        }
    }

    /// The song can't be saved, so opening it in Music takes the buttons' place.
    private var showsOpenInMusic: Bool { model.snapshot?.reachable == false && !model.addsNewSong }

    private var connectControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Allow TuneBar to read the current song and add it to your playlists.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button { model.refresh(connect: true) } label: {
                Text("Connect Apple Music").bold().frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent).controlSize(.large)
            .tint(TuneBarStyle.accent)
            .disabled(model.busy || model.refreshing)
        }
    }

    private var saveControls: some View {
        let month = model.snapshot?.month
        let favorites = model.snapshot?.favorites
        let inBoth = month?.contains == true && favorites?.contains == true
        return VStack(spacing: 10) {
            Button { saveAndDismiss(to: ["favorites", "month"]) } label: {
                Label(inBoth ? "In both playlists" : "Add to both playlists", systemImage: inBoth ? "checkmark" : "plus")
                    .bold().frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent).controlSize(.large)
            .tint(TuneBarStyle.accent)
            .keyboardShortcut("b", modifiers: .command)
            .disabled(!model.canSave || inBoth)

            VStack(spacing: 0) {
                DestinationRow(title: model.monthName, symbol: "calendar", playlist: month,
                    missingSubtitle: "Created when you save", checking: model.refreshing,
                    enabled: model.canSave) { saveAndDismiss(to: ["month"]) }
                Divider().padding(.leading, 46).padding(.trailing, 8)
                DestinationRow(title: favorites?.name ?? model.favoritesName, symbol: "heart.fill", playlist: favorites,
                    missingSubtitle: "Not found in Music", checking: model.refreshing,
                    enabled: model.canSave) { saveAndDismiss(to: ["favorites"]) }
                if let christmasName = model.christmasName {
                    Divider().padding(.leading, 46).padding(.trailing, 8)
                    DestinationRow(title: christmasName, symbol: "snowflake", playlist: model.snapshot?.christmas,
                        missingSubtitle: "Created when you save", checking: model.refreshing,
                        enabled: model.canSave) { saveAndDismiss(to: ["christmas"]) }
                }
            }
            .padding(TuneBarStyle.groupInset)
            .background(.fill.quaternary, in: .rect(cornerRadius: TuneBarStyle.groupRadius))

            if let saveHint {
                Text(saveHint)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// What a save does beyond the playlists, and macOS' prompt before it comes.
    private var saveHint: String? {
        let prompt = model.asksForAppleMusic ? " The first time, macOS asks if TuneBar may use Apple Music." : ""
        if model.addsNewSong { return "New to your library, so it’s added there too." + prompt }
        if model.asksForAppleMusic { return "There are several versions. Apple Music tells TuneBar which one this is." + prompt }
        return nil
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button("Options", systemImage: "gearshape") { showingOptions = true }
            Spacer(minLength: 0)
            Button("Open Music", systemImage: "arrow.up.forward.app") { model.openMusic() }
            Button("Quit TuneBar", systemImage: "power") { NSApplication.shared.terminate(nil) }
                .labelStyle(.iconOnly)
                .help("Quit TuneBar")
                .keyboardShortcut("q")
        }
        .buttonStyle(.glass)
        .controlSize(.small)
    }

    private func saveAndDismiss(to targets: [String]) {
        let mayAsk = model.mayNeedChoice
        guard model.save(to: targets), !mayAsk else { return }
        dismiss()
    }

    private func chooseAndDismiss(_ song: SongOption) {
        model.choose(song)
        dismiss()
    }

    private func dismiss() {
        model.menuClosed(menuID)
        menuWindow.close()
    }
}

private struct NowPlayingHeader: View {
    let model: TuneBarModel
    let artwork: NSImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var track: MusicTrack? { model.snapshot?.track }
    private var isPlaying: Bool { track != nil && model.snapshot?.playerState == "playing" }
    private var status: String {
        guard let track else { return "Apple Music" }
        if track.isFromPodcasts { return isPlaying ? "Playing in Podcasts" : "Paused in Podcasts" }
        return isPlaying ? "Now playing" : "Paused"
    }
    /// Only the first load spins here; a save already shows progress in its banner.
    private var loading: Bool { model.refreshing && model.snapshot == nil }

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(image: track == nil ? nil : artwork, size: TuneBarStyle.artworkSize)
            VStack(alignment: .leading, spacing: 3) {
                Label {
                    Text(status)
                } icon: {
                    Image(systemName: isPlaying ? "waveform" : track == nil ? "music.note" : "pause.fill")
                        .symbolEffect(.variableColor.iterative.dimInactiveLayers, options: .repeating,
                                      isActive: isPlaying && !reduceMotion)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(isPlaying ? AnyShapeStyle(TuneBarStyle.accent) : AnyShapeStyle(.secondary))
                Text(track?.name ?? "Your next favorite, saved.")
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(track?.artist ?? "Play a song in Music, then save it here.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            if model.connected {
                ZStack {
                    Button("Refresh Apple Music", systemImage: "arrow.clockwise") { model.refresh(connect: true) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.small)
                        .help("Refresh Apple Music")
                        .opacity(loading ? 0 : 1)
                        .disabled(model.busy || model.refreshing)
                    if loading {
                        ProgressView().controlSize(.small).accessibilityLabel("Reading Apple Music")
                    }
                }
            }
        }
    }
}

/// In place of the save buttons when an episode's song cannot be saved yet:
/// why, and a way to Music.
private struct PodcastSongNotice: View {
    let text: String
    var prominent = true
    let button: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text)
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if prominent {
                openButton.bold().buttonStyle(.glassProminent).tint(TuneBarStyle.accent)
            } else {
                openButton.buttonStyle(.glass)
            }
        }
        .controlSize(.large)
    }

    private var openButton: some View {
        Button(action: action) {
            Label(button, systemImage: "arrow.up.forward.app").frame(maxWidth: .infinity)
        }
    }
}

/// Apple Music's answer was not certain. Nothing is added before one is picked.
private struct SongChoiceView: View {
    let choice: SongChoice
    let choose: (SongOption) -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text([choice.note, choice.isBetweenVersions
                  ? "Which version of “\(choice.track.name)” by \(choice.track.artist)? Nothing is saved until you pick."
                  : "Which one is “\(choice.track.name)” by \(choice.track.artist)? Nothing is added until you pick."]
                .compactMap(\.self).joined(separator: " "))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                ForEach(choice.options) { option in
                    Button { choose(option) } label: { row(option) }
                        .buttonStyle(RowButtonStyle())
                        .accessibilityHint("Saves this one")
                }
            }
            .padding(TuneBarStyle.groupInset)
            .background(.fill.quaternary, in: .rect(cornerRadius: TuneBarStyle.groupRadius))
            Button(action: cancel) { Text("None of these").frame(maxWidth: .infinity) }
                .buttonStyle(.glass)
        }
    }

    private func row(_ option: SongOption) -> some View {
        let text = text(option)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(text.title).lineLimit(2)
                if !text.details.isEmpty {
                    Text(text.details).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Image(systemName: "plus").font(.callout.weight(.semibold)).foregroundStyle(TuneBarStyle.accent)
        }
        .contentShape(.rect)
    }

    /// Versions share their title and artist, so the album comes first there.
    private func text(_ option: SongOption) -> (title: String, details: String) {
        switch option {
        case .catalog(let song):
            (song.name, [song.artist, song.album, length(song.duration), song.isExplicit ? "Explicit" : ""]
                .filter { !$0.isEmpty }.joined(separator: " · "))
        case .version(let track):
            (track.album.isEmpty ? track.name : track.album, length(track.duration))
        }
    }

    /// Music has no length for some library copies.
    private func length(_ seconds: Double) -> String {
        seconds <= 0 ? "" : Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }
}

/// One destination, shaped like a Control Center row: the circle fills in once
/// the song is in the playlist, and only addable rows are buttons.
private struct DestinationRow: View {
    let title: String
    let symbol: String
    let playlist: MusicPlaylist?
    let missingSubtitle: String
    let checking: Bool
    let enabled: Bool
    let action: () -> Void

    private var present: Bool { playlist?.contains == true }
    private var subtitle: String {
        if present { return "Already added" }
        if playlist?.exists == false { return missingSubtitle }
        if playlist?.contains == nil { return checking ? "Checking…" : "Add this song" }
        return "Not added yet"
    }

    var body: some View {
        if present {
            content.padding(.horizontal, 8).padding(.vertical, 6)
                .accessibilityElement(children: .combine)
        } else {
            Button(action: action) { content }
                .buttonStyle(RowButtonStyle())
                .disabled(!enabled)
                .accessibilityLabel("Add to \(title)")
                .accessibilityHint(subtitle)
        }
    }

    private var content: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.callout.weight(.semibold))
                .foregroundStyle(present ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                .frame(width: 28, height: 28)
                .background(present ? AnyShapeStyle(TuneBarStyle.accent) : AnyShapeStyle(.fill.secondary), in: .circle)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if !present {
                Image(systemName: "plus").font(.callout.weight(.semibold)).foregroundStyle(TuneBarStyle.accent)
            }
        }
        .contentShape(.rect)
    }
}

/// Menu-style highlight on hover and press, shared by every row button.
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        RowButtonBody(configuration: configuration)
    }

    private struct RowButtonBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background {
                    RoundedRectangle(cornerRadius: TuneBarStyle.rowRadius)
                        .fill(configuration.isPressed ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.fill.tertiary))
                        .opacity(isEnabled && (hovering || configuration.isPressed) ? 1 : 0)
                }
                .opacity(isEnabled ? 1 : 0.45)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

struct StatusBanner: View {
    let message: String
    let busy: Bool
    let isError: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Group {
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(isError ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                }
            }
            .frame(width: 16, height: 16)
            Text(message)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.callout)
        .padding(10)
        .background(.fill.quaternary, in: .rect(cornerRadius: TuneBarStyle.groupRadius))
        .accessibilityElement(children: .combine)
    }
}

/// MenuBarExtra's window presentation has no public presentation binding.
/// Capture only this view's host, so dismissal cannot close a toast or another
/// TuneBar window. The app-owned model keeps the accepted save alive.
@MainActor
private final class MenuWindowHandle {
    weak var window: NSWindow?
    private let logger = Logger(subsystem: TuneBarLog.subsystem, category: "Menu")
    func close() {
        guard let window else {
            logger.error("Save accepted but the menu window was unavailable for dismissal")
            return
        }
        // window.close() leaves MenuBarExtra believing the menu is still open, so the next click
        // on the icon does nothing (reproduced 22 Nov 2026). Cancelling takes its own closing path.
        window.cancelOperation(nil)
        Task { [logger] in
            try? await Task.sleep(for: .milliseconds(350))
            if window.isVisible { window.close() }
            logger.notice("Save menu dismissed: \(!window.isVisible, privacy: .public)")
        }
    }
}

private struct MenuWindowReader: NSViewRepresentable {
    let handle: MenuWindowHandle

    func makeNSView(context: Context) -> WindowProbe { WindowProbe(handle: handle) }
    func updateNSView(_ view: WindowProbe, context: Context) { view.handle = handle }

    final class WindowProbe: NSView {
        var handle: MenuWindowHandle
        init(handle: MenuWindowHandle) {
            self.handle = handle
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            handle.window = window
        }
    }
}

private extension MusicTrack {
    var openTitle: String { linkIsSearch ? "Find song in Music" : "Open song in Music" }
}
