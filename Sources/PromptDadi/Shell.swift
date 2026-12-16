import AppKit

struct SendError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum Shell {
    /// Runs `tool args…` through a login zsh, so it sees the same PATH as Terminal.
    /// Prompts are passed as arguments, never pasted into the command string.
    static func process(_ tool: String, _ args: [String], cwd: String) -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "exec \"$@\"", "zsh", tool] + args
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        // Don't leak a parent Claude Code session's settings into the agents we start.
        p.environment = ProcessInfo.processInfo.environment.filter { key, _ in
            !(key.hasPrefix("CLAUDE") || key.hasPrefix("ANTHROPIC") || key.hasPrefix("CODEX_"))
        }
        return p
    }

    /// Opens a URL in its app without bringing that app forward, then makes sure the app the
    /// user was in stays in front (some apps activate themselves on a deep link anyway).
    static func openInBackground(_ url: URL) {
        let previous = NSWorkspace.shared.frontmostApplication
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.open(url, configuration: config) { _, _ in
            for delay in [0.3, 0.8, 1.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    guard let previous, !previous.isTerminated,
                          NSWorkspace.shared.frontmostApplication != previous else { return }
                    previous.activate()
                }
            }
        }
    }
}

/// Reads newline-delimited output from a pipe and hands each line over on a serial queue.
final class LineReader {
    private var buffer = Data()
    private let queue: DispatchQueue
    private let onLine: (String) -> Void

    init(_ handle: FileHandle, queue: DispatchQueue, onLine: @escaping (String) -> Void) {
        self.queue = queue
        self.onLine = onLine
        handle.readabilityHandler = { [weak self] h in
            let chunk = h.availableData
            if chunk.isEmpty { h.readabilityHandler = nil; return }
            queue.async { self?.consume(chunk) }
        }
    }

    private func consume(_ chunk: Data) {
        buffer.append(chunk)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...nl)
            if !line.isEmpty { onLine(line) }
        }
    }
}
