import AppKit

/// Runs the prompt as a Claude Code session in the background with the `claude` CLI, then hands
/// the session to the Claude app's Code tab (see `ClaudeImports`). See NOTES.md.
final class ClaudeSender: @unchecked Sendable { // state is only touched on `queue`
    private let process: Process
    private let queue = DispatchQueue(label: "promptdadi.claude")
    private var reader: LineReader?
    private var started = false
    private var lastError = ""
    private let sessionId = UUID().uuidString.lowercased()

    init(folder: String, prompt: String, model: String) {
        process = Shell.process("claude", [
            "-p", "--session-id", sessionId,
            "--model", model, "--effort", Models.effort,
            "--permission-mode", "bypassPermissions",
            "--output-format", "stream-json", "--verbose",
            "--", prompt,
        ], cwd: folder)
    }

    func send(onStarted: @escaping (Result<String, Error>) -> Void,
              onFinished: @escaping (Result<Void, Error>) -> Void) {
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        reader = LineReader(out.fileHandleForReading, queue: queue) { [weak self] line in
            self?.handle(line, onStarted)
        }
        err.fileHandleForReading.readabilityHandler = { [weak self] h in
            let s = String(decoding: h.availableData, as: UTF8.self)
            self?.queue.async { if !s.isEmpty { self?.lastError = String(s.suffix(300)) } }
        }
        process.terminationHandler = { [weak self] p in
            guard let self else { return }
            // Let the reader drain the last lines before deciding.
            self.queue.asyncAfter(deadline: .now() + 0.3) {
                let detail = self.lastError.trimmingCharacters(in: .whitespacesAndNewlines)
                let error = SendError(detail.isEmpty ? "claude exited with status \(p.terminationStatus)" : detail)
                if !self.started {
                    self.started = true
                    if p.terminationStatus != 0 { onStarted(.failure(error)); return }
                    onStarted(.success(self.sessionId))  // finished before saying anything
                }
                // Hand the session to the Claude app whatever happened, so it can be picked up there.
                let id = self.sessionId
                Task { @MainActor in ClaudeImports.shared.add(id) }
                onFinished(p.terminationStatus == 0 ? .success(()) : .failure(error))
            }
        }
        do {
            try process.run()
        } catch {
            onStarted(.failure(SendError("Couldn't start claude: \(error.localizedDescription)")))
        }
    }

    private func handle(_ line: String, _ onStarted: (Result<String, Error>) -> Void) {
        guard let data = line.data(using: .utf8),
              let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let type = msg["type"] as? String
        // `init` comes before the sign-in check, so wait for a real model reply.
        let model = (msg["message"] as? [String: Any])?["model"] as? String
        if type == "assistant", model != nil, model != "<synthetic>", !started {
            started = true
            onStarted(.success(sessionId))
        } else if type == "assistant", let text = Self.text(msg), !text.isEmpty, model == "<synthetic>" {
            lastError = text
        } else if type == "result", msg["is_error"] as? Bool == true, let text = msg["result"] as? String {
            lastError = text
        }
    }

    private static func text(_ msg: [String: Any]) -> String? {
        let content = (msg["message"] as? [String: Any])?["content"] as? [[String: Any]]
        return content?.compactMap { $0["text"] as? String }.joined()
    }
}

/// Imports finished CLI sessions into the Claude app's Code tab with its
/// `claude://resume?session=` link. The app shows and focuses its window whenever it handles
/// that link, so a session waits here until Claude is in front anyway: right away if it already
/// is, otherwise the next time the user switches to it. Waiting sessions survive a restart.
@MainActor
final class ClaudeImports {
    static let shared = ClaudeImports()
    private static let bundleId = "com.anthropic.claudefordesktop"
    private static let key = "pendingClaudeImports"
    private var observer: Any?

    private var pending: [String] {
        get { UserDefaults.standard.stringArray(forKey: Self.key) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: Self.key) }
    }

    private var claudeInFront: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.bundleId
    }

    /// Starts watching for the user switching to Claude, and imports anything left from before.
    func start() {
        guard observer == nil else { return }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == Self.bundleId else { return }
            MainActor.assumeIsolated { self?.flush() }
        }
        if claudeInFront { flush() }
    }

    func add(_ sessionId: String) {
        pending.append(sessionId)
        if claudeInFront { flush() }
    }

    private func flush() {
        let ids = pending
        guard !ids.isEmpty else { return }
        pending = []
        // Oldest first and a little apart, so the newest session is the one left on screen.
        for (i, id) in ids.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5 * Double(i)) {
                NSWorkspace.shared.open(URL(string: "claude://resume?session=\(id)")!)
            }
        }
    }
}
