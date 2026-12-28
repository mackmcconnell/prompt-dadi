import AppKit
import SwiftUI

/// What's in the prompt box right now.
final class PromptModel: ObservableObject {
    @Published var text = ""
    @Published private(set) var attachments: [Attachment] = []
    @Published var attachmentError: String?

    func addFiles(_ urls: [URL]) {
        add(urls, make: Attachment.init(file:))
    }

    private func add<T>(_ inputs: [T], make: (T) throws -> Attachment) {
        attachmentError = nil
        for input in inputs {
            guard attachments.count < Attachment.limit else {
                attachmentError = "Up to \(Attachment.limit) files per prompt."
                break
            }
            do { attachments.append(try make(input)) }
            catch { attachmentError = error.localizedDescription }
        }
    }

    func remove(_ item: Attachment) {
        attachments.removeAll { $0.id == item.id }
        attachmentError = nil
    }

    func paste(_ board: NSPasteboard) -> Bool {
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            addFiles(urls)
            return true
        }
        guard let type = board.availableType(from: SubmitTextView.imageTypes),
              let data = board.data(forType: type) else { return false }
        add([data], make: Attachment.init(imageData:))
        return true
    }

    @Published var target: Target = .codex
    @Published var folder = ""
    @Published var pin = true
    /// The model picked for each app in this prompt; starts at the Settings default.
    @Published var models: [Target: String] = [:]

    var model: String {
        get { models[target] ?? AppSettings.shared.defaultModel(for: target) }
        set { models[target] = newValue }
    }
    @Published var folders: [String] = []
    /// Which inline list is open under the controls (⌘F folders, ⌘M models), if any.
    @Published var chooser: Chooser?
    @Published var query = ""
    @Published var highlighted = 0

    enum Chooser { case folder, model }
    struct Item: Hashable { let id: String; let label: String }

    var items: [Item] {
        switch chooser {
        case .folder: return folders.map { Item(id: $0, label: ($0 as NSString).lastPathComponent) }
        case .model: return Models.options(for: target).map { Item(id: $0.id, label: $0.name) }
        case nil: return []
        }
    }

    var selectedId: String { chooser == .model ? model : folder }

    /// Items matching the search, best match first (ties keep list order, e.g. most recently used).
    var matches: [Item] {
        guard !query.isEmpty else { return items }
        return items.enumerated()
            .compactMap { i, item in FuzzyMatch.score(query, item.label).map { (item, $0, i) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }
            .map(\.0)
    }

    /// Back to the defaults from Settings; the folder stays on the most recently used one.
    func reset(keepText: Bool) {
        let s = AppSettings.shared
        if !keepText {
            text = ""
            attachments = []
            attachmentError = nil
        }
        if text.isEmpty && attachments.isEmpty { target = s.defaultTarget }
        pin = s.pinByDefault
        models = [.codex: s.codexModel, .claude: s.claudeModel]
        folders = s.folders()
        if !folders.contains(folder) { folder = folders.first ?? "" }
        if !keepText, let recent = folders.first { folder = recent }
        chooser = nil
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
    var onSend: ((String, Target, String, Bool, String) -> Void)?
    var onOpenSettings: (() -> Void)?
    private var panel: PromptPanel!
    private let textView = SubmitTextView()
    private var sentLastTime = true

    override init() {
        super.init()
        panel = PromptPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 200),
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

        textView.onPaste = { [weak model] in model?.paste($0) ?? false }
        textView.onSubmit = { [weak self] in self?.submit() }
        textView.onCancel = { [weak self] in self?.hide() }
        let root = PromptView(model: model, textView: textView,
                              pickFiles: { [weak self] in self?.pickFiles() },
                              submit: { [weak self] in self?.submit() },
                              openSettings: { [weak self] in self?.hide(restoreFocus: false); self?.onOpenSettings?() },
                              closeSearch: { [weak self] in self?.closeSearch() },
                              close: { [weak self] in self?.hide() })
        let host = NSHostingView(rootView: root)
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        layoutWatch = model.$chooser.combineLatest(model.$attachments, model.$attachmentError).sink { [weak self] _ in
            DispatchQueue.main.async { self?.fitToContent() }
        }
        watchActivations()
    }

    private var layoutWatch: Any?

    /// Grow or shrink with the chooser and attachments, keeping the top edge where it is.
    private func fitToContent() {
        guard let host = panel.contentView else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        var frame = panel.frame
        frame.origin.y += frame.height - size.height
        frame.size = size
        panel.setFrame(frame, display: true, animate: false)
    }

    private func closeSearch() {
        model.chooser = nil
        model.query = ""
        panel.makeFirstResponder(textView)
    }

    var isVisible: Bool { panel.isVisible }

    /// Renders the box to a PNG (for checking the layout without a screen).
    func snapshot(to url: URL) {
        fitToContent()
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
        // Become the active app while the box is up, so keyboard focus can be handed back
        // cleanly when it closes (a key panel in an inactive app keeps the keyboard).
        // If Prompt Dadi is already frontmost (a press that lands while the last close is still
        // handing focus back), fall back to the last other app, or closing would strand the
        // keyboard in Prompt Dadi with no window. With Settings open, closing returns there.
        if let front = NSWorkspace.shared.frontmostApplication, front != .current {
            previousApp = front
        } else {
            previousApp = ownWindow() == nil ? lastOtherApp : nil
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(textView)
        textView.selectAll(nil)
    }

    private var previousApp: NSRunningApplication?
    /// The most recent other app to become active, kept up to date while Prompt Dadi runs.
    private var lastOtherApp: NSRunningApplication?
    private var activationWatch: Any?

    private func watchActivations() {
        if let front = NSWorkspace.shared.frontmostApplication, front != .current { lastOtherApp = front }
        activationWatch = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app != .current else { return }
            MainActor.assumeIsolated { self?.lastOtherApp = app }
        }
    }

    /// A visible window of ours other than the box, such as Settings.
    private func ownWindow() -> NSWindow? {
        NSApp.windows.first { $0 !== panel && $0.isVisible && $0.canBecomeMain }
    }

    /// Closes the box and gives the keyboard back to the app you were in.
    func hide(restoreFocus: Bool = true) {
        model.text = textView.string
        model.chooser = nil
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        guard restoreFocus else { return }
        let previous = previousApp
        previousApp = nil
        // Hand activation (and the keyboard) straight back. Never NSApp.deactivate(): it hands
        // focus to no one, leaving Prompt Dadi frontmost with no window and the keyboard dead.
        if let previous, !previous.isTerminated, previous != .current {
            NSApp.yieldActivation(to: previous)
            previous.activate()
        } else if let window = ownWindow() {
            window.makeKeyAndOrderFront(nil)
        } else {
            NSApp.hide(nil)  // the system activates the next app; the toast is exempt (canHide)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        // Clicking anywhere else dismisses the box; the draft is kept for next time.
        // (Not when the box itself is opening something, like Settings.)
        if panel.isVisible && panel.attachedSheet == nil && NSApp.modalWindow == nil { hide() }
    }

    private func pickFiles() {
        closeSearch()
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = true
        picker.canChooseDirectories = false
        picker.prompt = "Attach"
        picker.beginSheetModal(for: panel) { [weak self] result in
            guard let self else { return }
            if result == .OK { self.model.addFiles(picker.urls) }
            self.panel.makeFirstResponder(self.textView)
        }
    }

    private func submit() {
        let text = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, model.target == .dot || !model.folder.isEmpty else { return }
        let message: String
        do { message = try Attachment.message(text, attachments: model.attachments, target: model.target) }
        catch {
            model.attachmentError = error.localizedDescription
            return
        }
        onSend?(message, model.target, model.folder, model.pin && model.target.canPin, model.model)
        sentLastTime = true
        textView.string = ""
        hide()
        model.reset(keepText: false)
    }
}

/// Rule uses Glacier in light appearance and Graphite in dark appearance.
private struct RulePalette {
    let dark: Bool
    var surface: Color { dark ? Color(white: 0.15) : Color(red: 0.965, green: 0.984, blue: 1) }
    var toolbar: Color { dark ? Color(white: 0.13) : Color(red: 0.92, green: 0.95, blue: 0.98) }
    var line: Color { dark ? Color(white: 0.33) : Color(red: 0.60, green: 0.69, blue: 0.77) }
    var ink: Color { dark ? Color(white: 0.95) : Color(red: 0.10, green: 0.17, blue: 0.24) }
    var accent: Color { dark ? Color(red: 1, green: 0.70, blue: 0.32) : Color(red: 0.03, green: 0.39, blue: 0.86) }
    var selected: Color { dark ? accent : Color(red: 0.02, green: 0.31, blue: 0.67) }
}

private struct PromptView: View {
    @Environment(\.colorScheme) private var scheme
    private var palette: RulePalette { RulePalette(dark: scheme == .dark) }
    private var divider: some View { palette.line.frame(width: 1) }

    @ObservedObject var model: PromptModel
    let textView: SubmitTextView
    let pickFiles: () -> Void
    let submit: () -> Void
    let openSettings: () -> Void
    let closeSearch: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PromptEditor(textView: textView, palette: palette)
                .frame(height: 92)
                .padding(12)

            if !model.attachments.isEmpty {
                HStack(spacing: 8) {
                    ForEach(model.attachments) { item in
                        AttachmentTile(item: item) { model.remove(item) }
                    }
                    Text("\(model.attachments.count)/\(Attachment.limit)")
                        .font(.caption).foregroundStyle(.secondary)
                    if model.target == .dot {
                        Text("Local paths only. Dot may need Mac access.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 18).padding(.bottom, 12)
            }
            if let error = model.attachmentError {
                Text(error).font(.callout).foregroundStyle(.red).lineLimit(1)
                    .padding(.horizontal, 18).padding(.bottom, 10)
            }

            palette.line.frame(height: 1)
            toolbar
                .frame(height: 44)
                .font(.system(size: 13, weight: .medium))
                .buttonStyle(.plain)
                .background(palette.toolbar)
            .onChange(of: model.target) { _, target in
                if target == .dot, model.chooser != nil { closeSearch() }
                else if model.chooser == .model { model.highlighted = 0 }
            }
            // Keyboard: ⌘1 Codex, ⌘2 Claude Code, ⌘3 Dot, ⌘4 T3, ⌘P pin, ⌘F folder, ⌘M model, ⌘, settings, ⌘W close.
            .background {
                Group {
                    Button("") { model.target = .codex }.keyboardShortcut("1", modifiers: .command)
                    Button("") { model.target = .claude }.keyboardShortcut("2", modifiers: .command)
                    Button("") { model.target = .dot }.keyboardShortcut("3", modifiers: .command)
                    Button("") { model.target = .t3 }.keyboardShortcut("4", modifiers: .command)
                    Button("") { if model.target.canPin { model.pin.toggle() } }.keyboardShortcut("p", modifiers: .command)
                    Button("") { toggle(.folder) }.keyboardShortcut("f", modifiers: .command)
                    Button("") { toggle(.model) }.keyboardShortcut("m", modifiers: .command)
                    Button("", action: openSettings).keyboardShortcut(",", modifiers: .command)
                    Button("", action: close).keyboardShortcut("w", modifiers: .command)
                }
                .opacity(0)
            }

            if let chooser = model.chooser {
                ChooserList(model: model, choose: choose, cancel: closeSearch)
                    .padding(12)
                    .overlay(alignment: .top) { palette.line.frame(height: 1) }
                    .id(chooser)  // a fresh list (and focus) when switching folder ↔ model
            }
        }
        .frame(width: 720)
        .foregroundStyle(palette.ink)
        .background(palette.surface)
        .border(palette.line)
    }

    private var toolbar: some View {
        HStack(spacing: 0) {
            ForEach(Target.allCases) { target in
                let selected = model.target == target
                Button { model.target = target } label: {
                    Text(target.label)
                        .padding(.horizontal, 10)
                        .frame(maxHeight: .infinity)
                        .foregroundStyle(selected ? palette.selected : palette.ink)
                        .overlay(alignment: .bottom) {
                            if selected { palette.accent.frame(height: 3) }
                        }
                        .contentShape(Rectangle())
                }
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            divider
            if model.target == .dot {
                Text("Existing Dot conversation in ChatGPT")
                    .font(.callout).foregroundStyle(.secondary).padding(.leading, 14)
            } else {
                HStack(spacing: 16) {
                    chooserButton(.folder,
                                  model.folder.isEmpty ? "Choose folder" : (model.folder as NSString).lastPathComponent,
                                  help: "Choose folder (⌘F)")
                    chooserButton(.model, Models.name(model.model, for: model.target),
                                  help: model.target == .t3 ? "Model for this prompt (⌘M). Uses the T3 project default or GPT-6.3-Astra if unset"
                                      : "Model for this prompt (⌘M). The default is set in Settings")
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 14)
                if model.target != .t3 {
                    divider
                    let pinned = model.pin && model.target.canPin
                    Button { model.pin.toggle() } label: {
                        toolIcon(pinned ? "pin.fill" : "pin.slash")
                            .foregroundStyle(pinned ? palette.accent : palette.ink)
                    }
                    .accessibilityLabel(pinned ? "Unpin thread" : "Pin thread")
                    .disabled(!model.target.canPin)
                    .help(model.target.canPin ? "Pin the new thread in Codex (⌘P)"
                                              : "The Claude app can't pin sessions from outside yet")
                    divider
                }
            }
            Spacer(minLength: 0)
            divider
            Button(action: pickFiles) { toolIcon("paperclip") }
                .keyboardShortcut("o")
                .disabled(model.attachments.count >= Attachment.limit)
                .help("Attach files (⌘O)")
            divider
            Button(action: openSettings) { toolIcon("gearshape") }
                .help("Settings (⌘,)")
            Button(action: submit) {
                Text("Send ↩").fontWeight(.semibold)
                    .frame(width: 89, height: 44)
                    .foregroundStyle(palette.dark ? Color.black : Color.white)
                    .background(palette.accent)
            }
            .keyboardShortcut(.defaultAction)
        }
    }

    private func toolIcon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 15))
            .frame(width: 41, height: 44).contentShape(Rectangle())
    }

    private func chooserButton(_ kind: PromptModel.Chooser, _ title: String, help: String) -> some View {
        Button { toggle(kind) } label: {
            HStack(spacing: 4) {
                Text(title).lineLimit(1).truncationMode(.middle)
                Image(systemName: model.chooser == kind ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
            }
            .frame(height: 44).contentShape(Rectangle())
        }
        .help(help)
    }

    private func toggle(_ kind: PromptModel.Chooser) {
        guard model.target != .dot else { return }
        if model.chooser == kind { closeSearch(); return }
        model.query = ""
        model.chooser = kind
        model.highlighted = max(model.items.firstIndex { $0.id == model.selectedId } ?? 0, 0)
    }

    private func choose(_ id: String) {
        if model.chooser == .model { model.model = id } else { model.folder = id }
        closeSearch()
    }
}

private struct AttachmentTile: View {
    let item: Attachment
    let remove: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let preview = item.preview {
                    Image(nsImage: preview).resizable().scaledToFill()
                } else {
                    VStack(spacing: 2) {
                        Image(systemName: "doc")
                        Text(item.name).font(.caption2).lineLimit(1).truncationMode(.middle)
                    }.padding(.horizontal, 4)
                }
            }
            .frame(width: 78, height: 46)
            .background(.quaternary)
            .clipped()
            .help(item.name)

            Button(action: remove) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white).frame(width: 17, height: 17).background(.black.opacity(0.75))
                    .padding(2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(item.name)")
        }
    }
}

/// Type to filter, ↑/↓ to move, Return to pick, Esc to go back to the prompt.
private struct ChooserList: View {
    @ObservedObject var model: PromptModel
    let choose: (String) -> Void
    let cancel: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let matches = model.matches
        VStack(alignment: .leading, spacing: 6) {
            TextField(model.chooser == .model ? "Search models…" : "Search folders…", text: $model.query)
                .textFieldStyle(.plain).padding(7).border(.secondary.opacity(0.45))
                .focused($focused)
                .onSubmit { if model.highlighted < matches.count { choose(matches[model.highlighted].id) } }
                .onKeyPress(.downArrow) { move(1, matches.count); return .handled }
                .onKeyPress(.upArrow) { move(-1, matches.count); return .handled }
                .onKeyPress(.escape) { cancel(); return .handled }
                .onChange(of: model.query) { model.highlighted = 0 }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(matches.enumerated()), id: \.element) { i, item in
                            Button { choose(item.id) } label: {
                                HStack {
                                    Text(item.label)
                                    Spacer()
                                    if item.id == model.selectedId {
                                        Image(systemName: "checkmark").foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .contentShape(Rectangle())
                                .background(i == model.highlighted ? Color.accentColor.opacity(0.25) : .clear,
                                            in: Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(item.id)
                        }
                        if matches.isEmpty {
                            Text("Nothing matches").foregroundStyle(.secondary).padding(8)
                        }
                    }
                }
                .frame(height: min(CGFloat(max(matches.count, 1)) * 27 + 4, 180))
                .onChange(of: model.highlighted) {
                    if model.highlighted < matches.count { proxy.scrollTo(matches[model.highlighted].id) }
                }
                .onAppear {
                    if model.highlighted < matches.count { proxy.scrollTo(matches[model.highlighted].id) }
                }
            }
        }
        .onAppear { focused = true }
    }

    private func move(_ by: Int, _ count: Int) {
        guard count > 0 else { return }
        model.highlighted = min(max(model.highlighted + by, 0), count - 1)
    }
}

/// Subsequence match: every query letter must appear in order. Scores favour the start of the
/// name, the start of words (after - _ . space or a capital), and runs of consecutive letters.
enum FuzzyMatch {
    static func score(_ query: String, _ name: String) -> Int? {
        let q = Array(query.lowercased().filter { !$0.isWhitespace })
        let n = Array(name)
        let lower = Array(name.lowercased())
        guard !q.isEmpty else { return 0 }
        var score = 0, qi = 0, last = -2
        for (i, c) in lower.enumerated() where qi < q.count && c == q[qi] {
            var s = 1
            if i == 0 { s += 8 }
            else if "-_. ".contains(n[i - 1]) || (n[i].isUppercase && n[i - 1].isLowercase) { s += 6 }
            if i == last + 1 { s += 5 }
            score += s
            last = i
            qi += 1
        }
        guard qi == q.count else { return nil }
        if lower.starts(with: q) { score += 20 }
        return score - n.count / 4
    }
}

/// Text view where Return sends, Shift-Return adds a line, and Escape closes.
final class SubmitTextView: NSTextView {
    nonisolated static let imageTypes: [NSPasteboard.PasteboardType] = [.png, .tiff, .init("public.jpeg"), .init("public.heic"), .init("com.compuserve.gif")]
    var onPaste: ((NSPasteboard) -> Bool)?

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(paste(_:)),
           NSPasteboard.general.availableType(from: [.fileURL] + Self.imageTypes) != nil { return true }
        return super.validateMenuItem(menuItem)
    }

    override func paste(_ sender: Any?) {
        if onPaste?(.general) != true { super.paste(sender) }
    }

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
        let attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.secondaryLabelColor,
                                                    .font: font ?? .systemFont(ofSize: 15)]
        ("Ask Codex, Claude, Dot or T3…  (↩ send · ⇧↩ new line · esc close)" as NSString)
            .draw(at: NSPoint(x: textContainerInset.width + 5, y: textContainerInset.height), withAttributes: attrs)
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }
}

private struct PromptEditor: NSViewRepresentable {
    let textView: SubmitTextView

    let palette: RulePalette

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = .systemFont(ofSize: 16)
        textView.textContainerInset = NSSize(width: 2, height: 4)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        scroll.documentView = textView
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        let ink = NSColor(palette.ink)
        if textView.textColor != ink { textView.textColor = ink }
        textView.insertionPointColor = NSColor(palette.accent)
    }
}
