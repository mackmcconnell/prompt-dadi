import AppKit
import SwiftUI

/// What's in the prompt box right now.
final class PromptModel: ObservableObject {
    @Published var text = ""
    @Published var target: Target = .codex
    @Published var folder = ""
    @Published var pin = true
    @Published var folders: [String] = []

    /// Back to the defaults from Settings; the folder stays on the most recently used one.
    func reset(keepText: Bool) {
        let s = AppSettings.shared
        if !keepText { text = "" }
        target = s.defaultTarget
        pin = s.pinByDefault
        folders = s.folders()
        if !folders.contains(folder) { folder = folders.first ?? "" }
        if !keepText, let recent = folders.first { folder = recent }
    }
}

/// A panel that can take typing without activating Prompt Dadi, so the app you were in stays
/// active underneath (like Spotlight).
final class PromptPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PromptPanelController: NSObject, NSWindowDelegate {
    let model = PromptModel()
    var onSend: ((String, Target, String, Bool) -> Void)?
    var onOpenSettings: (() -> Void)?
    private var panel: PromptPanel!
    private let textView = SubmitTextView()
    private var sentLastTime = true

    override init() {
        super.init()
        panel = PromptPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 200),
                            styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.backgroundColor = .clear
        panel.delegate = self

        textView.onSubmit = { [weak self] in self?.submit() }
        textView.onCancel = { [weak self] in self?.hide() }
        let root = PromptView(model: model, textView: textView,
                              submit: { [weak self] in self?.submit() },
                              openSettings: { [weak self] in self?.hide(); self?.onOpenSettings?() })
        let host = NSHostingView(rootView: root)
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
    }

    var isVisible: Bool { panel.isVisible }

    /// Renders the box to a PNG (for checking the layout without a screen).
    func snapshot(to url: URL) {
        guard let view = panel.contentView else { return }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    func toggle() { isVisible ? hide() : show() }

    func show() {
        model.reset(keepText: !sentLastTime)
        sentLastTime = false
        textView.string = model.text
        let screen = NSScreen.withMouse ?? NSScreen.main
        if let f = screen?.visibleFrame {
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.minY + f.height * 0.62))
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(textView)
        textView.selectAll(nil)
    }

    func hide() {
        model.text = textView.string
        panel.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        // Clicking anywhere else dismisses the box; the draft is kept for next time.
        if panel.attachedSheet == nil && NSApp.modalWindow == nil { hide() }
    }

    private func submit() {
        let text = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !model.folder.isEmpty else { NSSound.beep(); return }
        onSend?(text, model.target, model.folder, model.pin && model.target.canPin)
        sentLastTime = true
        textView.string = ""
        model.text = ""
        panel.orderOut(nil)
    }
}

private struct PromptView: View {
    @ObservedObject var model: PromptModel
    let textView: SubmitTextView
    let submit: () -> Void
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PromptEditor(textView: textView)
                .frame(height: 96)

            HStack(spacing: 10) {
                Picker("", selection: $model.target) {
                    ForEach(Target.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()

                Picker(selection: $model.folder) {
                    ForEach(model.folders, id: \.self) { path in
                        Text((path as NSString).lastPathComponent).tag(path)
                    }
                } label: {
                    Image(systemName: "folder")
                }
                .frame(maxWidth: 220)

                Toggle(isOn: $model.pin) {
                    Label(model.pin && model.target.canPin ? "Pinned" : "Not pinned",
                          systemImage: model.pin && model.target.canPin ? "pin.fill" : "pin.slash")
                }
                .toggleStyle(.button)
                .disabled(!model.target.canPin)
                .help(model.target.canPin ? "Pin the new thread in Codex (⌘P)"
                                          : "The Claude app can't pin sessions from outside yet")

                Spacer()

                Button(action: openSettings) { Image(systemName: "gearshape") }
                    .buttonStyle(.borderless)
                    .help("Settings")
                Button("Send ↩", action: submit)
                    .keyboardShortcut(.defaultAction)
            }
            // Keyboard: ⌘1 Codex, ⌘2 Claude Code, ⌘P pin.
            .background {
                Group {
                    Button("") { model.target = .codex }.keyboardShortcut("1", modifiers: .command)
                    Button("") { model.target = .claude }.keyboardShortcut("2", modifiers: .command)
                    Button("") { model.pin.toggle() }.keyboardShortcut("p", modifiers: .command)
                }
                .opacity(0)
            }
        }
        .padding(14)
        .frame(width: 640)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}

/// Text view where Return sends, Shift-Return adds a line, and Escape closes.
final class SubmitTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if isReturn && !event.modifierFlags.contains(.shift) && !hasMarkedText() { onSubmit?(); return }
        if event.keyCode == 53 { onCancel?(); return }
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.placeholderTextColor,
                                                    .font: font ?? .systemFont(ofSize: 15)]
        ("Ask Codex or Claude…  (↩ send · ⇧↩ new line · esc close)" as NSString)
            .draw(at: NSPoint(x: textContainerInset.width + 5, y: textContainerInset.height), withAttributes: attrs)
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }
}

private struct PromptEditor: NSViewRepresentable {
    let textView: SubmitTextView

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = .systemFont(ofSize: 15)
        textView.textContainerInset = NSSize(width: 2, height: 4)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        scroll.documentView = textView
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {}
}
