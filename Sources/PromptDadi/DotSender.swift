import AppKit

/// Match composer metadata only. A sidebar link or a chat mentioning Dot is insufficient.
enum DotIdentity {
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

struct DotDelivery {
    static let key = "useDotMenuBar"
    let useMenuBar: Bool

    init(defaults: UserDefaults = .standard) {
        useMenuBar = defaults.bool(forKey: Self.key)
    }

    enum Destination: Equatable {
        case chatGPT(pid_t)
        case panel(pid_t, dismiss: Bool)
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
    func send(_ prompt: String?) async throws {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        guard AXIsProcessTrustedWithOptions(options as CFDictionary) else {
            throw SendError("Enable Prompt Dadi in System Settings → Privacy & Security → Accessibility.")
        }
        let routes = delivery.destinations(
            menuBarPID: NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.sky.app").first?.processIdentifier,
            chatGPTPID: NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").first?.processIdentifier)
        let name = UserDefaults.standard.string(forKey: "dotName") ?? ""
        try await withCheckedThrowingContinuation { (result: CheckedContinuation<Void, Error>) in
            Self.queue.async {
                result.resume(with: Result {
                    try self.delivery.attempt(routes) { route in
                        try self.deliver(prompt, route: route, name: name)
                    }
                })
            }
        }
    }

    private func deliver(_ prompt: String?, route: DotDelivery.Destination, name configured: String) throws -> Bool {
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
            let panel = try openDotPanel(app)
            windows = [panel.window]
            if dismiss && panel.opened { openedPanel = panel.window }
            var buttons: [String] = []
            try visit(windows[0]) { element, role in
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
            try visit(window) { element, role in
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
        guard field.value == "", matches(field, name: name) else {
            throw SendError("Dot’s input changed or has a draft. Check it before trying again.")
        }
        guard let prompt else { return true } // Settings check never edits or submits.
        canDismiss = false
        guard AXUIElementSetAttributeValue(field, "AXSelectedText" as CFString, prompt as CFString) == .success
                || (field.value == "" && AXUIElementSetAttributeValue(field, "AXValue" as CFString, prompt as CFString) == .success)
        else { throw SendError("ChatGPT didn’t allow editing the Dot input.") }

        // The native composer updates the draft and enables Send independently.
        // Only poll before pressing. A failed AXPress may still have submitted.
        let button = try waitForSend(field: field, name: name, prompt: prompt)
        guard AXUIElementPerformAction(button, "AXPress" as CFString) == .success else {
            throw SendError("Dot didn’t confirm the Send press. Check the conversation before resending.")
        }
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 0.1)
            if field.value == "" {
                canDismiss = true
                return true
            }
        }
        throw SendError("Delivery uncertain. Check Dot before resending.")
    }

    private func waitForSend(field: AXUIElement, name: String, prompt: String) throws -> AXUIElement {
        let until = min(deadline, Date().addingTimeInterval(3))
        repeat {
            Thread.sleep(forTimeInterval: 0.1)
            guard field.value == prompt, matches(field, name: name),
                  let button = try sendButton(near: field),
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
        let items = app.children.filter { $0.role == "AXMenuBar" }.flatMap { $0.children }
            .filter { $0.role == "AXMenuBarItem" && $0.labels.contains("Dot") }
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

    private func openDotPanel(_ app: AXUIElement) throws -> (window: AXUIElement, opened: Bool) {
        func windows() -> [AXUIElement]? { app.attribute("AXWindows") as? [AXUIElement] }
        var opened = false
        if windows()?.isEmpty == true, let item = menuItem(app) {
            // Dot can report AXFailure even when the panel opens. Verify the window directly.
            AXUIElementPerformAction(item, "AXPress" as CFString)
            opened = true
        }
        for _ in 0..<20 {
            if let panels = windows(), panels.count == 1, !panels[0].children.isEmpty {
                return (panels[0], opened)
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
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
    private func sendButton(near field: AXUIElement) throws -> AXUIElement? {
        var node = field.parent
        for _ in 0..<6 {
            guard let group = node, ["AXGroup", "AXForm", "AXSection", "AXScrollArea"].contains(group.role) else { break }
            var buttons: [AXUIElement] = []
            var inputs: [AXUIElement] = []
            try visit(group) { element, role in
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
                       inspect: (AXUIElement, String) -> Void) throws {
        remaining -= 1
        guard depth < 100, remaining >= 0, Date() < deadline else {
            throw SendError("Couldn’t finish checking ChatGPT. Close extra ChatGPT windows and try again.")
        }
        let role = element.role
        inspect(element, role)
        if ["AXButton", "AXStaticText", "AXImage", "AXTextField", "AXTextArea", "AXLink"].contains(role) { return }
        for child in element.children { try visit(child, depth: depth + 1, inspect: inspect) }
    }
}
