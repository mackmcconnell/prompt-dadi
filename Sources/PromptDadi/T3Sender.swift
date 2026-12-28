import Foundation

/// The local T3 server owns the turn. Only wait for confirmation of the launch.
/// Never retry a missing acknowledgement: the thread may already exist.
final class T3Sender {
    private enum Rejection: Error { case noDefault }
    private let makeProcess: ([String], String) -> Process

    init(makeProcess: @escaping ([String], String) -> Process = { Shell.process("t3", $0, cwd: $1) }) {
        self.makeProcess = makeProcess
    }

    private struct Launch: Decodable {
        let threadId: String
        let runId: String
    }

    static func arguments(folder: String, model: String) throws -> [String] {
        var args = ["thread", "start", "--json"]
        guard Models.t3.contains(where: { $0.id == model }) else {
            throw SendError("Choose a supported T3 model.")
        }
        if model != Models.t3Default {
            let provider = model.hasPrefix("claude-") ? "claudeAgent" : "codex"
            args += ["--provider", provider, "--model", model]
        }
        return args + [folder, "-"]
    }

    func send(prompt: String, folder: String, model: String) async throws -> String {
        func start(_ selection: String) async throws -> String {
            let args = try Self.arguments(folder: folder, model: selection)
            return try await Self.launch(makeProcess(args, folder), prompt: prompt)
        }
        do { return try await start(model) }
        catch Rejection.noDefault where model == Models.t3Default {
            // T3 rejected the request before creating a thread. No project settings are changed.
            return try await start(Models.t3Fallback)
        }
    }

    static func launch(_ process: Process, prompt: String, timeout: TimeInterval = 30) async throws -> String {
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        let writer = input.fileHandleForWriting
        // A missing CLI or early rejection must not terminate the menu bar app with SIGPIPE.
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw SendError("Couldn't prepare the prompt for T3.")
        }
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() }
        catch { throw SendError("Couldn't start t3: \(error.localizedDescription)") }

        // Drain both streams while writing. A large paste can fill the stdin pipe.
        async let stdout = io { try output.fileHandleForReading.readToEnd() ?? Data() }
        async let stderr = io { try errors.fileHandleForReading.readToEnd() ?? Data() }
        async let write = io {
            defer { try? writer.close() }
            try writer.write(contentsOf: Data(prompt.utf8))
            return true
        }
        let finished = await io {
            if exited.wait(timeout: .now() + timeout) == .timedOut {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                return false
            }
            return true
        }
        let (data, diagnostics, sent) = await (stdout, stderr, write)
        let uncertain = SendError("T3 didn't confirm delivery. Check T3 before retrying.")
        guard finished == true, process.terminationReason == .exit else { throw uncertain }
        guard process.terminationStatus == 0 else {
            let detail = String(decoding: diagnostics ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if process.terminationStatus == 127 { throw SendError("Install the t3 CLI from T3 Code.") }
            if detail.hasPrefix("Pass modelSelection: the project has no default model.") {
                throw Rejection.noDefault
            }
            if detail.contains("No T3 Code project matches") {
                throw SendError("Add this folder as a project in T3 Code first.")
            }
            if detail.contains("No running T3 Code server") {
                throw SendError("Open T3 Code, then retry.")
            }
            throw detail.isEmpty ? uncertain : SendError(String(detail.prefix(300)))
        }
        guard sent == true, let data, let launch = try? JSONDecoder().decode(Launch.self, from: data),
              !launch.threadId.isEmpty, !launch.runId.isEmpty else { throw uncertain }
        return launch.threadId
    }

    // Blocking pipe operations must stay off Swift's cooperative thread pool.
    private static func io<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async -> T? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: try? work()) }
        }
    }
}
