import Foundation

/// Runs the prompt as a Claude Code session in the background with the `claude` CLI, then hands
/// the session to the Claude app's Code tab with its `claude://resume?session=` link, which
/// imports a CLI session. See NOTES.md.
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
                DispatchQueue.main.async {
                    Shell.openInBackground(URL(string: "claude://resume?session=\(self.sessionId)")!)
                }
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
