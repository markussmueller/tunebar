import AppKit
import QuartzCore
import SwiftUI

/// A local, permission-free completion toast. It never activates TuneBar or
/// steals keyboard focus, and the full receipt remains available in the menu.
@MainActor
final class CompletionToast {
    private var panel: NSPanel?
    private var dismissal: Task<Void, Never>?

    func show(_ receipt: SaveReceipt, artwork: NSImage?) {
        present(CompletionToastView(title: receipt.title, song: "“\(receipt.track.name)” · \(receipt.track.artist)",
            detail: receipt.isError ? "Open TuneBar for details and retry." : nil,
            isError: receipt.isError, artwork: artwork))
    }

    func preview(artwork: NSImage?) {
        present(CompletionToastView(title: "This is a TuneBar toast",
            song: "Save results appear here, even with the menu closed.",
            detail: "Preview only, no song was added.", isError: false, artwork: artwork))
    }

    private func present(_ view: CompletionToastView) {
        dismissal?.cancel()
        panel?.orderOut(nil)
        let controller = NSHostingController(rootView: view)
        let window = NSPanel(contentViewController: controller)
        window.styleMask = [.borderless, .nonactivatingPanel]
        window.isFloatingPanel = true
        window.hidesOnDeactivate = false
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false // The glass draws its own edge and shadow.
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.setContentSize(controller.view.fittingSize)
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        let resting = NSRect(x: visible.maxX - window.frame.width - 12, y: visible.maxY - window.frame.height - 12,
                             width: window.frame.width, height: window.frame.height)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        // Enter: a short drop from just under the menu bar, eased out.
        window.alphaValue = reduceMotion ? 1 : 0
        window.setFrame(reduceMotion ? resting : resting.offsetBy(dx: 0, dy: 10), display: false)
        panel = window
        window.orderFrontRegardless()
        if !reduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.24
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0, 1)
                window.animator().alphaValue = 1
                window.animator().setFrame(resting, display: true)
            }
        }
        NSAccessibility.post(element: window, notification: .announcementRequested,
            userInfo: [.announcement: "\(view.title). \(view.song)", .priority: NSAccessibilityPriorityLevel.high.rawValue])

        let lifetime: Duration = .seconds(view.isError ? 8 : 5)
        dismissal = Task { [weak self, weak window] in
            do { try await Task.sleep(for: lifetime) } catch { return }
            // Exit: quieter and faster than the entrance.
            if !reduceMotion, let window {
                await NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.16
                    context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                    window.animator().alphaValue = 0
                }
                // A newer toast took over during the fade; leave it alone.
                guard !Task.isCancelled else { return }
            }
            window?.orderOut(nil)
            if self?.panel === window { self?.panel = nil }
        }
    }
}

private struct CompletionToastView: View {
    let title: String
    let song: String
    let detail: String?
    let isError: Bool
    let artwork: NSImage?

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                if let artwork {
                    ArtworkView(image: artwork, size: 44)
                        .padding([.bottom, .trailing], 4)
                    badge.font(.system(size: 17))
                } else {
                    badge.font(.system(size: 30))
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
                Text(song).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: TuneBarStyle.width)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .padding(8) // Room for the glass shadow inside the borderless panel.
        .accessibilityElement(children: .combine)
    }

    private var badge: some View {
        Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, isError ? Color.orange : TuneBarStyle.accent)
            .shadow(color: .black.opacity(0.2), radius: 1.5, y: 0.5)
            .accessibilityHidden(true)
    }
}
