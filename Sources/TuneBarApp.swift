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
    let model = TuneBarModel(catalog: AppleMusicCatalog())
    let artwork = ArtworkStore()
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
        if !model.connected { showSetup() }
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
