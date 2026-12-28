import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let prompt = PromptPanelController()
    private var settingsWindow: NSWindow?
    /// Senders still working on a first turn; kept alive until they finish.
    private var inFlight: [ObjectIdentifier: AnyObject] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.global(qos: .utility).async { Attachment.pruneCache() }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "paperplane", accessibilityDescription: "Prompt Dadi")
        rebuildMenu()
        NSApp.mainMenu = MainMenu.make()

        prompt.onSend = { [weak self] in self?.send($0, to: $1, in: $2, pin: $3, model: $4) }
        prompt.onOpenSettings = { [weak self] in self?.openSettings() }

        HotKeyManager.shared.onPress = { [weak self] in self?.prompt.toggle() }
        HotKeyManager.shared.register(AppSettings.shared.hotKey)
        Notifier.requestPermission()
        ClaudeImports.shared.start()

        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildMenu() }
        }
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        let open = NSMenuItem(title: "New Prompt  (\(AppSettings.shared.hotKey.display))",
                              action: #selector(showPrompt), keyEquivalent: "")
        menu.addItem(open)
        menu.addItem(NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Prompt Dadi", action: #selector(quit), keyEquivalent: "q"))
        menu.items.forEach { $0.target = self }
        statusItem.menu = menu
    }

    @objc private func showPrompt() { prompt.show() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc func openSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.title = "Prompt Dadi Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.center()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func send(_ text: String, to target: Target, in folder: String, pin: Bool, model: String) {
        if target != .dot { AppSettings.shared.markUsed(folder) }
        let name = (folder as NSString).lastPathComponent
        let dotSender = target == .dot ? DotSender() : nil
        let quiet = dotSender?.delivery.useMenuBar == false
        if !quiet { Toast.shared.show("Sending to \(target.label)…", style: .working, for: 60) }

        let started: (Result<String, Error>) -> Void = { result in
            DispatchQueue.main.async {
                switch result {
                case .success:
                    guard !quiet else { return }
                    Toast.shared.show(target == .dot ? "Submitted to Dot" : "Sent to \(target.label) · \(name)\(pin ? " · pinned" : "")", style: .success)
                case .failure(let error):
                    Notifier.failed(target, prompt: text, error: error, afterStart: false)
                }
            }
        }

        switch target {
        case .dot:
            guard let sender = dotSender else { return }
            let key = ObjectIdentifier(sender)
            inFlight[key] = sender
            Task {
                defer { inFlight[key] = nil }
                do {
                    try await sender.send(text)
                    started(.success("dot"))
                } catch {
                    started(.failure(error))
                }
            }
        case .t3:
            let sender = T3Sender()
            let key = ObjectIdentifier(sender)
            inFlight[key] = sender
            Task {
                defer { inFlight[key] = nil }
                do { started(.success(try await sender.send(prompt: text, folder: folder, model: model))) }
                catch { started(.failure(error)) }
            }
        case .codex:
            let sender = CodexSender(folder: folder, model: model)
            let key = ObjectIdentifier(sender)
            inFlight[key] = sender
            sender.send(prompt: text, folder: folder, pin: pin, onStarted: { result in
                started(result)
                if case .failure = result { DispatchQueue.main.async { self.inFlight[key] = nil } }
            }, onFinished: { result in
                DispatchQueue.main.async {
                    self.inFlight[key] = nil
                    if case .failure(let error) = result {
                        Notifier.failed(target, prompt: text, error: error, afterStart: true)
                    }
                }
            })
        case .claude:
            let sender = ClaudeSender(folder: folder, prompt: text, model: model)
            let key = ObjectIdentifier(sender)
            inFlight[key] = sender
            sender.send(onStarted: { result in
                started(result)
                if case .failure = result { DispatchQueue.main.async { self.inFlight[key] = nil } }
            }, onFinished: { result in
                DispatchQueue.main.async {
                    self.inFlight[key] = nil
                    if case .failure(let error) = result {
                        Notifier.failed(target, prompt: text, error: error, afterStart: true)
                    }
                }
            })
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !inFlight.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "\(inFlight.count) prompt(s) still starting"
        alert.informativeText = "Quitting now stops their first run. The threads stay in the app."
        alert.addButton(withTitle: "Quit Anyway")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }
}

/// Prompt Dadi lives in the status bar and never shows a menu bar, but AppKit finds the standard
/// editing shortcuts (⌘V, ⌘C, ⌘X, ⌘A, ⌘Z, ⇧⌘Z) through the main menu: without one, text fields
/// ignore them. This menu is never seen; it exists so those keys work in the box and Settings.
enum MainMenu {
    static func make() -> NSMenu {
        let main = NSMenu()
        main.addItem(submenu(NSMenu(title: "Prompt Dadi")))  // the first item is always the app menu

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
            .keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Paste and Match Style", action: #selector(NSTextView.pasteAsPlainText(_:)),
                     keyEquivalent: "v").keyEquivalentModifierMask = [.command, .option, .shift]
        edit.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(submenu(edit))

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(submenu(window))
        return main
    }

    private static func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}

struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @AppStorage("dotName") private var dotName = ""
    @AppStorage(DotDelivery.key) private var useDotMenuBar = false
    @State private var dotCheck = ""
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            LabeledContent("Shortcut") {
                HotKeyRecorder(combo: $settings.hotKey)
            }
            LabeledContent("Projects folder") {
                HStack {
                    Text(settings.projectsRoot).truncationMode(.middle).lineLimit(1)
                    Button("Choose…", action: chooseRoot)
                }
            }
            Picker("Default app", selection: $settings.defaultTarget) {
                ForEach(Target.allCases) { Text($0.label).tag($0) }
            }
            Toggle("Always use Dot menu bar", isOn: $useDotMenuBar)
                .onChange(of: useDotMenuBar) { _, _ in dotCheck = "" }
                .disabled(dotCheck == "Checking…")
            HStack {
                TextField("Dot name", text: $dotName, prompt: Text("Optional"))
                    .onChange(of: dotName) { _, _ in dotCheck = "" }
                Button("Check Dot input") {
                    dotCheck = "Checking…"
                    Task {
                        do {
                            try await DotSender().send(nil)
                            dotCheck = "Found one empty Dot input. No message sent."
                        } catch { dotCheck = error.localizedDescription }
                    }
                }
                .disabled(dotCheck == "Checking…")
            }
            if !dotCheck.isEmpty {
                Text(dotCheck).fixedSize(horizontal: false, vertical: true)
            }
            Text(useDotMenuBar
                 ? "Opens the Dot panel when available. Leave the name blank to detect it automatically."
                 : "Tries ChatGPT first. If needed, briefly opens the Dot panel and closes it after sending. Panels you opened stay open.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Picker("Default Codex model", selection: $settings.codexModel) {
                ForEach(Models.codex) { Text($0.name).tag($0.id) }
            }
            Picker("Default Claude model", selection: $settings.claudeModel) {
                ForEach(Models.claude) { Text($0.name).tag($0.id) }
            }
            Toggle("Pin new Codex threads", isOn: $settings.pinByDefault)
            Toggle("Open at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, on in
                    do {
                        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    } catch {
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }
                }
            Text("Codex and Claude run in full auto with medium thinking, directly in the chosen folder. T3 starts a new thread in an existing T3 project using its permission settings. Only Codex supports pinning.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize()
    }

    private func chooseRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: settings.projectsRoot)
        if panel.runModal() == .OK, let url = panel.url { settings.projectsRoot = url.path }
    }
}

/// Test hooks, no UI:
///   PromptDadi --send codex|claude|t3 <folder> [--no-pin] <prompt>   run a sender, print what happens
///   PromptDadi --snapshot <out.png> [codex|claude|dot|t3] [folder query|models]  render the prompt box to a PNG
@MainActor
enum TestMode {
    static var keep: [AnyObject] = []

    static func run(_ args: [String]) -> Bool {
        if args.contains("--check-closed-dot-panel") {
            Task { @MainActor in
                do {
                    try await DotSender().send(nil, checkClosedPanel: true)
                    print("Opened and verified Dot input from a closed panel. No message sent.")
                    exit(0)
                } catch {
                    print(error.localizedDescription)
                    exit(1)
                }
            }
            return true
        }
        if let i = args.firstIndex(of: "--send"), args.count > i + 3 {
            guard let target = Target(rawValue: args[i + 1]), target != .dot else { exit(2) }
            let folder = args[i + 2]
            let pin = !args.contains("--no-pin")
            let prompt = args.last!
            let done: (String) -> Void = { print($0); fflush(stdout) }
            let finished: (Result<Void, Error>) -> Void = { r in
                switch r {
                case .success: done("finished ok")
                case .failure(let e): done("finished with error: \(e.localizedDescription)")
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
            }
            let started: (Result<String, Error>) -> Void = { r in
                switch r {
                case .success(let id): done("started \(id)")
                case .failure(let e): done("failed to start: \(e.localizedDescription)"); exit(1)
                }
            }
            if target == .t3 {
                let model = args.count == i + 6 && args[i + 3] == "--model" ? args[i + 4] : Models.t3Default
                Task {
                    do {
                        let id = try await T3Sender().send(prompt: prompt, folder: folder, model: model)
                        started(.success(id))
                        exit(0)
                    } catch { started(.failure(error)) }
                }
            } else if target == .codex {
                let s = CodexSender(folder: folder, model: AppSettings.shared.codexModel)
                keep.append(s)
                s.send(prompt: prompt, folder: folder, pin: pin, onStarted: started, onFinished: finished)
            } else {
                let s = ClaudeSender(folder: folder, prompt: prompt, model: AppSettings.shared.claudeModel)
                keep.append(s)
                s.send(onStarted: started, onFinished: finished)
            }
            return true
        }
        if let i = args.firstIndex(of: "--snapshot"), args.count > i + 1 {
            switch ProcessInfo.processInfo.environment["SNAPSHOT_APPEARANCE"] {
            case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
            case "light": NSApp.appearance = NSAppearance(named: .aqua)
            default: break
            }
            let c = PromptPanelController()
            c.model.reset(keepText: false)
            if args.count > i + 2, let t = Target(rawValue: args[i + 2]) { c.model.target = t }
            if args.count > i + 3, args[i + 3] == "--files" {
                c.model.addFiles(args.dropFirst(i + 4).map { URL(fileURLWithPath: $0) })
            } else if args.count > i + 3 {
                c.model.chooser = args[i + 3] == "models" ? .model : .folder
                c.model.query = args[i + 3] == "models" ? "" : args[i + 3]
            }
            c.snapshot(to: URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
        return false
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    if TestMode.run(CommandLine.arguments) {
        app.setActivationPolicy(.prohibited)
        app.run()
    }
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
