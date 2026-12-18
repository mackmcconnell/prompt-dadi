import AppKit
import SwiftUI
import UserNotifications

/// A small pill at the bottom of the screen ("Sending…", "Sent to Codex"). Never takes focus.
@MainActor
final class Toast {
    static let shared = Toast()
    private var window: NSPanel?
    private var hideWork: DispatchWorkItem?

    enum Style { case working, success, failure }

    func show(_ text: String, style: Style, for seconds: Double? = 2.0) {
        hideWork?.cancel()
        let panel = window ?? makeWindow()
        window = panel
        let host = NSHostingView(rootView: ToastView(text: text, style: style))
        host.frame.size = host.fittingSize
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        let screen = NSScreen.withMouse ?? NSScreen.main
        if let f = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: f.midX - host.fittingSize.width / 2, y: f.minY + 80))
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        guard let seconds else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let window = self?.window else { return }
                NSAnimationContext.runAnimationGroup { $0.duration = 0.25; window.animator().alphaValue = 0 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    if window.alphaValue < 0.01 { window.orderOut(nil) }
                }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func makeWindow() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.canHide = false  // stays up when closing the prompt box hides the app
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        return p
    }
}

private struct ToastView: View {
    let text: String
    let style: Toast.Style

    var body: some View {
        HStack(spacing: 8) {
            switch style {
            case .working: ProgressView().controlSize(.small)
            case .success: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .failure: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            Text(text).font(.system(size: 13, weight: .medium)).lineLimit(2)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .fixedSize()
        .padding(4)
    }
}

enum Notifier {
    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// Something went wrong: say so, and put the prompt on the clipboard to paste by hand.
    @MainActor
    static func failed(_ target: Target, prompt: String, error: Error, afterStart: Bool) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(prompt, forType: .string)
        let what = afterStart ? "\(target.label) hit a problem" : "Couldn't send to \(target.label)"
        if target == .dot {
            Toast.shared.show("\(error.localizedDescription)\nPrompt copied to clipboard.", style: .failure, for: 7)
        } else {
            post(what, "\(error.localizedDescription)\nYour prompt is on the clipboard.")
            Toast.shared.show("\(what): prompt copied to clipboard", style: .failure, for: 4)
        }
    }
}

extension NSScreen {
    static var withMouse: NSScreen? {
        let p = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(p, $0.frame, false) }
    }
}
