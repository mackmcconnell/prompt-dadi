import AppKit

/// Match composer metadata only. A sidebar link or a chat mentioning Dot is insufficient.
enum DotIdentity {
    // The menu bar includes the unread count until the panel opens.
    static func isMenuLabel(_ label: String) -> Bool {
        let value = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return value == "dot" || value.wholeMatch(of: #/dot, [0-9]+ unread messages?/#) != nil
    }

    static func nativeName(buttons: [String], configured: String) -> String? {
        let names = Set(buttons.compactMap { label -> String? in
            if label.hasPrefix("Call ") {
                return String(label.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard label.hasPrefix("Open "), label.hasSuffix(" in Codex") else { return nil }
            return String(label.dropFirst(5).dropLast(9)).trimmingCharacters(in: .whitespacesAndNewlines)
        })
        let expected = configured.trimmingCharacters(in: .whitespacesAndNewlines)
        guard names.count == 1, let name = names.first, !name.isEmpty,
              expected.isEmpty || expected.lowercased() == name.lowercased() else { return nil }
        return name
    }

    static func matches(labels: [String], name: String, document: URL?) -> Bool {
        if let document, ["http", "https"].contains(document.scheme),
           document.scheme != "https" || document.host != "chatgpt.com" { return false }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = name.isEmpty ? ["dot", "your dot", "my dot"] : [name.lowercased()]
        let labels = labels.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ….")) }
        if names.contains(where: { labels.contains("message \($0)") }) { return true }
        guard name.isEmpty, let document, document.scheme == "https", document.host == "chatgpt.com",
              document.path == "/dots" || document.path.hasPrefix("/dots/") else { return false }
        return labels.contains("message") || labels.contains("send a message")
    }
}

private extension AXUIElement {
    func attribute(_ key: String) -> AnyObject? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, key as CFString, &value) == .success else { return nil }
        return value
    }

    var role: String { attribute("AXRole") as? String ?? "" }
    var labels: [String] {
        ["AXPlaceholderValue", "AXTitle", "AXDescription"].compactMap { attribute($0) as? String }
    }
    var children: [AXUIElement] { attribute("AXChildren") as? [AXUIElement] ?? [] }
    var value: String? { attribute("AXValue") as? String }
    var parent: AXUIElement? {
        guard let item = attribute("AXParent"), CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
        return (item as! AXUIElement)
    }
}

enum DotDraft {
    case checkOnly, insert, replaceWhitespace, reuse

    static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func action(value: String?, prompt: String?) throws -> Self {
        guard let value else { throw SendError("Couldn’t read Dot’s input. Reopen Dot and try again.") }
        guard let prompt else {
            guard isBlank(value) else { throw SendError("Dot has an unsent draft. Send or clear it in Dot first.") }
            return .checkOnly
        }
        guard !isBlank(prompt) else { throw SendError("The Dot prompt is empty.") }
        if value.isEmpty { return .insert }
        if isBlank(value) { return .replaceWhitespace }
        guard value.utf8.elementsEqual(prompt.utf8) else {
            throw SendError("Dot has a different draft. Send or clear it in Dot, then retry.")
        }
        return .reuse
    }
}

struct DotDelivery {
    static let key = "useDotMenuBar"
    let useMenuBar: Bool

    init(defaults: UserDefaults = .standard) {
        useMenuBar = defaults.bool(forKey: Self.key)
    }

    enum Destination: Equatable {
        case chatGPT(pid_t)
        case panel(pid_t, dismiss: Bool)

        func skipsTranscript(role: String) -> Bool {
            // Native Dot shares a group between the composer and the transcript.
            // Each past message is an AXTextArea inside the transcript's AXList.
            if case .panel = self { return role == "AXList" }
            return false
        }
    }

    func destinations(menuBarPID: pid_t?, chatGPTPID: pid_t?) -> [Destination] {
        if useMenuBar, let menuBarPID { return [.panel(menuBarPID, dismiss: false)] }
        var routes = [Destination]()
        if let chatGPTPID { routes.append(.chatGPT(chatGPTPID)) }
        if let menuBarPID { routes.append(.panel(menuBarPID, dismiss: true)) }
        return routes
    }

    // Only an absent composer may fall through. Drafts, ambiguity and submission
    // failures throw immediately so we never double-submit the same prompt.
    func attempt(_ routes: [Destination], deliver: (Destination) throws -> Bool) throws {
        for route in routes {
            if try deliver(route) { return }
        }
        throw SendError("Open ChatGPT Dot from the Mac menu bar and try again.")
    }
}

final class DotSender: @unchecked Sendable {
    let delivery = DotDelivery()

    // Serialize sends and keep synchronous cross-process accessibility calls off the main thread.
    private static let queue = DispatchQueue(label: "promptdadi.dot")
    private var deadline = Date.distantPast
    private var remaining = 0

    @MainActor
    func send(_ prompt: String?, checkClosedPanel: Bool = false) async throws {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        guard AXIsProcessTrustedWithOptions(options as CFDictionary) else {
            throw SendError("Enable Prompt Dadi in System Settings → Privacy & Security → Accessibility.")
        }
        let menuBarPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.sky.app").first?.processIdentifier
        let routes: [DotDelivery.Destination]
        if checkClosedPanel {
            guard prompt == nil, let menuBarPID else { throw SendError("Dot menu bar app is not running.") }
            let app = AXUIElementCreateApplication(menuBarPID)
            guard (app.attribute("AXWindows") as? [AXUIElement] ?? []).isEmpty else {
                throw SendError("Close the existing Dot panel before checking automatic opening.")
            }
            routes = [.panel(menuBarPID, dismiss: true)]
        } else {
            routes = delivery.destinations(menuBarPID: menuBarPID,
                chatGPTPID: NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").first?.processIdentifier)
        }
        let name = UserDefaults.standard.string(forKey: "dotName") ?? ""
        try await withCheckedThrowingContinuation { (result: CheckedContinuation<Void, Error>) in
            Self.queue.async {
                result.resume(with: Result {
                    try self.delivery.attempt(routes) { route in
                        try self.deliver(prompt, route: route, name: name, checkClosedPanel: checkClosedPanel)
                    }
                })
            }
        }
    }

    private func deliver(_ prompt: String?, route: DotDelivery.Destination, name configured: String, checkClosedPanel: Bool) throws -> Bool {
        let pid: pid_t
        switch route {
        case .chatGPT(let id), .panel(let id, _): pid = id
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        deadline = Date().addingTimeInterval(10)
        remaining = 10000
        var name = configured
        var windows: [AXUIElement]
        var openedPanel: AXUIElement?
        var canDismiss = true
        defer {
            if canDismiss, let openedPanel { dismissPanel(openedPanel, app: app) }
        }
        if case .panel(_, let dismiss) = route {
            let panel = try openDotPanel(app, route: route, checkClosedPanel: checkClosedPanel)
            windows = [panel.window]
            if dismiss && panel.opened { openedPanel = panel.window }
            var buttons: [String] = []
            try visit(windows[0], skip: route.skipsTranscript) { element, role in
                if role == "AXButton" { buttons += element.labels }
            }
            guard let detected = DotIdentity.nativeName(buttons: buttons, configured: configured) else {
                throw SendError("Couldn’t verify the Dot name. Check the menu bar panel and Prompt Dadi Settings.")
            }
            name = detected
        } else {
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            Thread.sleep(forTimeInterval: 0.25)
            windows = app.attribute("AXWindows") as? [AXUIElement] ?? []
        }
        var fields: [AXUIElement] = []
        for window in windows {
            try visit(window, skip: route.skipsTranscript) { element, role in
                if ["AXTextArea", "AXTextField"].contains(role), self.matches(element, name: name) {
                    fields.append(element)
                }
            }
        }
        guard fields.count == 1, let field = fields.first else {
            if fields.isEmpty, case .chatGPT = route { return false }
            throw SendError(fields.isEmpty ? "Open Dot in ChatGPT and check the Dot name in Settings."
                            : "Multiple Dot inputs found. Leave just one open.")
        }
        guard matches(field, name: name) else {
            throw SendError("Dot’s conversation changed. Reopen Dot and try again.")
        }
        if checkClosedPanel { return true } // The live probe verifies identity without reading the draft.
        // Leave the panel visible for resolving draft conflicts. Never append to an existing draft.
        if prompt != nil { canDismiss = false }
        let original = field.value
        let action = try DotDraft.action(value: original, prompt: prompt)
        guard let prompt else { return true }
        if action == .replaceWhitespace, let original {
            // Select only the verified whitespace so it cannot prefix the outgoing text.
            var range = CFRange(location: 0, length: original.utf16.count)
            guard let selection = AXValueCreate(.cfRange, &range), field.value == original,
                  AXUIElementSetAttributeValue(field, "AXSelectedTextRange" as CFString, selection) == .success,
                  field.value == original, field.attribute("AXSelectedText") as? String == original,
                  AXUIElementSetAttributeValue(field, "AXSelectedText" as CFString, prompt as CFString) == .success
            else { throw SendError("Clear the blank space in Dot and retry.") }
        } else if action == .insert {
            guard field.value == "" else { throw SendError("Dot’s draft changed. Review it before retrying.") }
            guard AXUIElementSetAttributeValue(field, "AXSelectedText" as CFString, prompt as CFString) == .success
                    || (field.value == "" && AXUIElementSetAttributeValue(field, "AXValue" as CFString, prompt as CFString) == .success)
            else { throw SendError("ChatGPT didn’t allow editing the Dot input.") }
        }

        // The native composer updates the draft and enables Send independently.
        // Only poll before pressing. A failed AXPress may still have submitted.
        let button = try waitForSend(route: route, field: field, name: name, prompt: prompt)
        guard AXUIElementPerformAction(button, "AXPress" as CFString) == .success else {
            throw SendError("Dot didn’t confirm the Send press. Check the conversation before resending.")
        }
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 0.1)
            if let value = field.value, DotDraft.isBlank(value) {
                canDismiss = true
                return true
            }
        }
        throw SendError("Delivery uncertain. Check Dot before resending.")
    }

    private func waitForSend(route: DotDelivery.Destination, field: AXUIElement, name: String, prompt: String) throws -> AXUIElement {
        let until = min(deadline, Date().addingTimeInterval(3))
        repeat {
            Thread.sleep(forTimeInterval: 0.1)
            guard field.value == prompt, matches(field, name: name),
                  let button = try sendButton(near: field, route: route),
                  button.attribute("AXEnabled") as? Bool == true else { continue }
            guard field.value == prompt, matches(field, name: name) else { break }
            return button
        } while Date() < until
        if field.value != prompt {
            throw SendError("Dot’s draft differs from the prompt. Review the draft before sending.")
        }
        throw SendError("Dot’s Send button or conversation couldn’t be verified. Review the draft.")
    }

    private func menuItem(_ app: AXUIElement) -> AXUIElement? {
        var bars = app.children.filter { $0.role == "AXMenuBar" }
        // Some macOS builds expose status items only through AXExtrasMenuBar.
        for key in ["AXExtrasMenuBar", "AXMenuBar"] {
            if let bar = app.attribute(key), CFGetTypeID(bar) == AXUIElementGetTypeID() {
                let element = bar as! AXUIElement
                if !bars.contains(element) { bars.append(element) }
            }
        }
        var items: [AXUIElement] = []
        for bar in bars {
            for child in bar.children where
                ["AXMenuBarItem", "AXButton"].contains(child.role) &&
                child.labels.contains(where: DotIdentity.isMenuLabel) {
                if !items.contains(child) { items.append(child) }
            }
        }
        return items.count == 1 ? items.first : nil
    }

    private func dismissPanel(_ panel: AXUIElement, app: AXUIElement) {
        func stillOpen() -> Bool {
            guard let windows = app.attribute("AXWindows") as? [AXUIElement] else { return false }
            return windows.count == 1 && windows.first == panel
        }
        guard stillOpen() else { return }
        AXUIElementPerformAction(panel, "AXCancel" as CFString)
        Thread.sleep(forTimeInterval: 0.15)
        if let item = menuItem(app), stillOpen() {
            AXUIElementPerformAction(item, "AXPress" as CFString)
        }
    }

    private func openDotPanel(_ app: AXUIElement, route: DotDelivery.Destination, checkClosedPanel: Bool) throws -> (window: AXUIElement, opened: Bool) {
        func windows() -> [AXUIElement]? { app.attribute("AXWindows") as? [AXUIElement] }
        var opened = false
        let until = Date().addingTimeInterval(5)
        repeat {
            let panels = windows() ?? []
            if panels.count == 1 {
                // The panel shell can appear before the native composer is mounted.
                var ready = false
                try visit(panels[0], skip: route.skipsTranscript) { element, role in
                    if ["AXTextArea", "AXTextField"].contains(role), checkClosedPanel || element.value != nil {
                        ready = true
                    }
                }
                if ready { return (panels[0], opened) }
            }
            if panels.isEmpty, !opened, let item = menuItem(app) {
                // AXPress may report AXFailure even when Dot opens. Press once and verify the window.
                opened = true
                AXUIElementPerformAction(item, "AXPress" as CFString)
            }
            Thread.sleep(forTimeInterval: 0.15)
        } while Date() < until
        throw SendError("Open one Dot panel from the Mac menu bar and try again.")
    }

    private func matches(_ field: AXUIElement, name: String) -> Bool {
        let labels = field.labels
        var node = field.parent
        for _ in 0..<40 {
            guard let current = node else { break }
            if current.role == "AXWebArea" {
                return DotIdentity.matches(labels: labels, name: name, document: current.attribute("AXURL") as? URL)
            }
            node = current.parent
        }
        return DotIdentity.matches(labels: labels, name: name, document: nil)
    }

    /// Stay inside the composer's local group. Never send a global Return keystroke.
    private func sendButton(near field: AXUIElement, route: DotDelivery.Destination) throws -> AXUIElement? {
        var node = field.parent
        for _ in 0..<6 {
            guard let group = node, ["AXGroup", "AXForm", "AXSection", "AXScrollArea"].contains(group.role) else { break }
            var buttons: [AXUIElement] = []
            var inputs: [AXUIElement] = []
            try visit(group, skip: route.skipsTranscript) { element, role in
                if ["AXTextArea", "AXTextField"].contains(role) { inputs.append(element) }
                if role == "AXButton", element.labels.contains(where: { ["send", "send message", "send prompt"].contains($0.lowercased()) }) {
                    buttons.append(element)
                }
            }
            guard inputs.count == 1, inputs.first == field, buttons.count <= 1 else { return nil }
            if let button = buttons.first { return button }
            node = group.parent
        }
        return nil
    }

    private func visit(_ element: AXUIElement, depth: Int = 0,
                       skip: (String) -> Bool = { _ in false },
                       inspect: (AXUIElement, String) -> Void) throws {
        remaining -= 1
        guard depth < 100, remaining >= 0, Date() < deadline else {
            throw SendError("Couldn’t finish checking ChatGPT. Close extra ChatGPT windows and try again.")
        }
        let role = element.role
        if skip(role) { return }
        inspect(element, role)
        if ["AXButton", "AXStaticText", "AXImage", "AXTextField", "AXTextArea", "AXLink"].contains(role) { return }
        for child in element.children { try visit(child, depth: depth + 1, skip: skip, inspect: inspect) }
    }
}
