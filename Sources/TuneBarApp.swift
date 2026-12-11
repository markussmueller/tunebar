import SwiftUI
import AppKit
import Observation
import OSLog

@main
enum TuneBarMain {
    static func main() {
        if CommandLine.arguments.contains(AppleMusicCheck.argument) { checkAppleMusic() }
        TuneBarApp.main()
    }

    /// Runs without the app around it: no menu bar item, no window, no reads.
    private static func checkAppleMusic() -> Never {
        let logger = Logger(subsystem: TuneBarLog.subsystem, category: "AppleMusicCheck")
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        func finish(_ ok: Bool, _ text: String) -> Never {
            if ok { logger.notice("TuneBar \(version, privacy: .public) \(text, privacy: .public)") }
            else { logger.error("TuneBar \(version, privacy: .public) \(text, privacy: .public)") }
            exit(ok ? 0 : 1)
        }
        Task {
            let result = await AppleMusicCheck.run(AppleMusicCatalog())
            finish(result.ok, result.text)
        }
        Task {
            try? await Task.sleep(for: .seconds(60))
            finish(false, "failed: no answer within 60 seconds.")
        }
        dispatchMain()
    }
}

struct TuneBarApp: App {
    @NSApplicationDelegateAdaptor(TuneBarDelegate.self) private var delegate
    var body: some Scene {
        MenuBarExtra("TuneBar", systemImage: delegate.model.menuSymbol) {
            TuneBarMenu(model: delegate.model, artwork: delegate.artwork)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class TuneBarDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = DemoMode.isOn ? DemoMode.model() : TuneBarModel(catalog: AppleMusicCatalog())
    let artwork = DemoMode.isOn ? DemoMode.artwork() : ArtworkStore()
    private let toast = CompletionToast()
    private var setupWindow: NSWindow?
    private let setupMenuID = UUID()
    private var artworkPreload: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Fetch the cover when the song changes, so an opening menu has it ready.
        artworkPreload = Task { [model, artwork] in
            for await track in Observations({ model.snapshot?.track }) {
                if let track { await artwork.load(track) }
            }
        }
        model.onCompletion = { [weak self] receipt in
            guard let self else { return }
            toast.show(receipt, artwork: artwork.image(for: receipt.track))
        }
        model.onPreviewToast = { [weak self] in
            guard let self else { return }
            toast.preview(artwork: artwork.image(for: model.snapshot?.track))
        }
        if DemoMode.isOn { model.refresh(); DemoMode.showForScreenshot(model: model, artwork: artwork) } else if !model.connected { showSetup() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.busy else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "A song is still being saved"
        alert.informativeText = "You can close the menu and keep using your Mac. Quitting TuneBar now would interrupt the save."
        alert.addButton(withTitle: "Keep saving")
        alert.addButton(withTitle: "Quit anyway")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSetup()
        return true
    }

    private func showSetup() {
        if setupWindow == nil {
            let controller = NSHostingController(rootView: TuneBarMenu(model: model, artwork: artwork,
                menuID: setupMenuID, visibilityManagedByWindow: true))
            let window = NSWindow(contentViewController: controller)
            window.title = "TuneBar"
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            setupWindow = window
        }
        setupWindow?.makeKeyAndOrderFront(nil)
        model.menuOpened(setupMenuID)
        NSApplication.shared.activate()
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === setupWindow { model.menuClosed(setupMenuID) }
    }
}

/// `--demo`: a made-up song for screenshots. Never talks to Music, keeps its
/// settings apart from yours, and a click saves nothing.
@MainActor
enum DemoMode {
    static let isOn = CommandLine.arguments.contains("--demo")
    private static let track = MusicTrack(id: "demo", name: "Paper Lanterns", artist: "The Harbour Lights",
                                          album: "Harbour Songs", duration: 214)

    final class Bridge: MusicBridging {
        func execute(_ request: BridgeRequest) async throws -> BridgeResponse {
            let month = MonthName.current()
            let christmas = ChristmasName.current().map { MusicPlaylist(id: "c", name: $0, exists: true, contains: false) }
            return BridgeResponse(ok: true, running: true, playerState: "playing", track: track,
                favorites: MusicPlaylist(id: "f", name: "Favorites", exists: true, contains: true),
                month: MusicPlaylist(id: "m", name: month, exists: true, contains: false),
                created: false, results: nil, error: nil, code: nil, christmas: christmas)
        }
    }

    /// With `--screenshot` as well: shows the menu in a glass panel at the top
    /// right of the main screen for about four seconds, prints its frame, hands
    /// focus back and quits. A crowded menu bar can hide the real menu bar item.
    static func showForScreenshot(model: TuneBarModel, artwork: ArtworkStore) {
        guard CommandLine.arguments.contains("--screenshot"), let screen = NSScreen.screens.first else { return }
        let content = TuneBarMenu(model: model, artwork: artwork, visibilityManagedByWindow: true)
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
            .padding(40) // Room for the glass shadow, which the window would cut square.
        let host = NSHostingView(rootView: content)
        let size = host.fittingSize
        let previous = NSWorkspace.shared.frontmostApplication
        let panel = KeyPanel(contentRect: NSRect(x: screen.visibleFrame.maxX - size.width - 12,
                                                y: screen.visibleFrame.maxY - size.height - 6,
                                                width: size.width, height: size.height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false // A borderless window's shadow is square.
        panel.level = .popUpMenu
        panel.contentView = host
        Task {
            try? await Task.sleep(for: .seconds(1))
            panel.setContentSize(host.fittingSize)
            panel.setFrameTopLeftPoint(NSPoint(x: screen.visibleFrame.maxX - host.fittingSize.width - 8,
                                               y: screen.visibleFrame.maxY - 8))
            // An open menu is the key window; only then is the add button tinted.
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(1.5))
            print("frame \(panel.frame) screen \(screen.frame) scale \(panel.backingScaleFactor)")
            fflush(stdout)
            try? await Task.sleep(for: .seconds(2.5))
            panel.orderOut(nil)
            previous?.activate()
            NSApp.terminate(nil)
        }
    }

    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    static func model() -> TuneBarModel {
        let defaults = UserDefaults(suiteName: "TuneBarDemo.\(UUID())")!
        defaults.set(true, forKey: "connected")
        defaults.set(true, forKey: "christmasPlaylist")
        defaults.set(false, forKey: "autoCreate")
        return TuneBarModel(bridge: Bridge(), defaults: defaults, monitor: false,
                            musicIsRunning: { true }, podcastsIsRunning: { false })
    }

    static func artwork() -> ArtworkStore {
        let image = NSImage(size: NSSize(width: 600, height: 600), flipped: false) { rect in
            NSGradient(colors: [NSColor(red: 0.98, green: 0.55, blue: 0.35, alpha: 1),
                                NSColor(red: 0.85, green: 0.20, blue: 0.45, alpha: 1),
                                NSColor(red: 0.45, green: 0.25, blue: 0.65, alpha: 1)])!.draw(in: rect, angle: -90)
            NSColor(white: 1, alpha: 0.92).setFill()
            NSBezierPath(ovalIn: NSRect(x: 190, y: 300, width: 220, height: 220)).fill()
            NSColor(white: 1, alpha: 0.18).setFill()
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: 600, height: 230)).fill()
            return true
        }
        let data = NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        return ArtworkStore(read: { _ in .artwork(data) }, musicIsRunning: { true })
    }
}
