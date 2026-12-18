import Foundation
import SQLite3

/// Starts a thread in the Codex Mac app, the way the app would if you typed the prompt there.
///
/// The app's own app-server has no socket, so this runs `codex app-server` on stdio (it shares
/// ~/.codex with the app) just long enough to create, name, pin and configure the thread, then
/// exits so it holds no lock on it. `codex queue` stores the prompt without running it, and the
/// `codex://threads/wake/<id>` link makes the app resume the thread and run the prompt in its own
/// app-server, in the background: the app never comes forward and never shows the thread as
/// "open in another app". See NOTES.md.
final class CodexSender: @unchecked Sendable { // state is only touched on `queue`
    private let process: Process
    private let queue = DispatchQueue(label: "promptdadi.codex")
    private var reader: LineReader?
    private var stdin: FileHandle?
    private var nextId = 0
    private var pending: [Int: (Result<[String: Any], Error>) -> Void] = [:]
    private var stderrTail = ""

    private let model: String

    init(folder: String, model: String) {
        self.model = model
        process = Shell.process("codex", ["app-server"], cwd: folder)
    }

    /// Calls `onStarted` once the app has been handed the new thread and its prompt, then
    /// `onFinished` straight away: the turn runs in the app, which reports its own errors.
    func send(prompt: String, folder: String, pin: Bool,
              onStarted: @escaping (Result<String, Error>) -> Void,
              onFinished: @escaping (Result<Void, Error>) -> Void) {
        Task {
            var threadId: String?
            do {
                try launch()
                _ = try await call("initialize", [
                    "clientInfo": ["name": "prompt_dadi", "title": "Prompt Dadi", "version": "0.1.0"],
                    "capabilities": ["experimentalApi": true]])
                notify("initialized")

                var pinnedId: String?
                if pin {
                    let sections = try await call("threadSection/list", [:])["data"] as? [[String: Any]] ?? []
                    pinnedId = sections.first { $0["name"] as? String == "Pinned" }?["id"] as? String
                    if pinnedId == nil { throw SendError("Codex has no Pinned section") }
                }

                let thread = try await call("thread/start", [
                    "cwd": folder, "model": model,
                    "sandbox": "danger-full-access", "approvalPolicy": "never"])
                guard let id = (thread["thread"] as? [String: Any])?["id"] as? String else {
                    throw SendError("Codex did not create a thread")
                }
                threadId = id
                _ = try await call("thread/name/set", ["threadId": id, "name": Self.title(for: prompt)])

                // Saved on the thread, so they apply when the app runs the prompt.
                _ = try await call("thread/settings/update", [
                    "threadId": id, "model": model, "effort": Models.effort,
                    "sandboxPolicy": ["type": "dangerFullAccess"], "approvalPolicy": "never"])

                if let pinnedId {
                    try await Self.pinThread(id, section: pinnedId, top: Self.topPinnedThread(section: pinnedId),
                                             request: call)
                }

                // Exit before queueing: queueing here would run the prompt in this app-server.
                await closeAndWait()
                try await Self.queue(prompt, thread: id, folder: folder)
                await MainActor.run { Shell.openInBackground(URL(string: "codex://threads/wake/\(id)")!) }
                onStarted(.success(id))
                onFinished(.success(()))
            } catch {
                close()
                onStarted(.failure(threadId == nil ? error : SendError(
                    "\(error.localizedDescription) (an empty thread may be left in Codex)")))
            }
        }
    }

    // A move returns an empty response. Confirm membership before queueing the
    // prompt so a retry can never submit a second turn.
    static func pinThread(_ id: String, section: String, top: String?,
                          request: (String, [String: Any]) async throws -> [String: Any]) async throws {
        var move: [String: Any] = ["threadId": id, "sectionId": section]
        if let top, top != id { move["beforeThreadId"] = top }
        for _ in 0..<2 {
            _ = try await request("thread/section/move", move)
            let result = try await request("thread/read", ["threadId": id, "includeTurns": false])
            let thread = result["thread"] as? [String: Any]
            let actual = thread?["section"] as? [String: Any]
            if actual?["id"] as? String == section { return }
        }
        throw SendError("Codex didn’t confirm the pin. The prompt wasn’t queued.")
    }

    // MARK: JSON-RPC over stdio

    private func launch() throws {
        let out = Pipe(), inp = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardInput = inp
        process.standardError = err
        process.terminationHandler = { [weak self] p in
            self?.queue.async { self?.failAll(SendError("Codex stopped (exit \(p.terminationStatus)). \(self?.stderrTail ?? "")")) }
        }
        do { try process.run() } catch { throw SendError("Couldn't start codex: \(error.localizedDescription)") }
        stdin = inp.fileHandleForWriting
        reader = LineReader(out.fileHandleForReading, queue: queue) { [weak self] in self?.handle($0) }
        err.fileHandleForReading.readabilityHandler = { [weak self] h in
            let s = String(decoding: h.availableData, as: UTF8.self)
            self?.queue.async { self?.stderrTail = String(((self?.stderrTail ?? "") + s).suffix(400)) }
        }
    }

    private func write(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        stdin?.write(data + Data([0x0A]))
    }

    private func notify(_ method: String) { queue.async { self.write(["method": method]) } }

    private func call(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                self.nextId += 1
                self.pending[self.nextId] = { cont.resume(with: $0) }
                self.write(["id": self.nextId, "method": method, "params": params])
            }
        }
    }

    private func handle(_ line: String) {
        guard let data = line.data(using: .utf8),
              let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let method = msg["method"] as? String
        if let id = msg["id"] as? Int, method == nil {
            let done = pending.removeValue(forKey: id)
            if let error = msg["error"] as? [String: Any] {
                done?(.failure(SendError("Codex: \(error["message"] as? String ?? "error")")))
            } else {
                done?(.success(msg["result"] as? [String: Any] ?? [:]))
            }
        } else if let method, let id = msg["id"] {
            // Codex is asking us something. Full auto: approve; anything else gets an error.
            if method.hasSuffix("requestApproval") {
                write(["id": id, "result": ["decision": "accept"]])
            } else {
                write(["id": id, "error": ["code": -32601, "message": "Prompt Dadi can't answer \(method)"]])
            }
        }
    }

    private func failAll(_ error: Error) {
        let calls = pending.values
        pending.removeAll()
        calls.forEach { $0(.failure(error)) }
    }

    private func close() {
        queue.sync {
            try? stdin?.close()
            stdin = nil
        }
        process.terminationHandler = nil
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { [process] in
            if process.isRunning { process.terminate() }
        }
    }

    /// Closes the app-server and waits (up to 10 s, when `close` kills it) for it to exit and
    /// release the thread.
    private func closeAndWait() async {
        close()
        while process.isRunning { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// `codex queue` stores the prompt on the thread without running it.
    private static func queue(_ prompt: String, thread: String, folder: String) async throws {
        // `--message=` so a prompt starting with "-" isn't read as a flag.
        let p = Shell.process("codex", ["queue", "--thread", thread, "--message=\(prompt)"], cwd: folder)
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            p.terminationHandler = { p in
                guard p.terminationStatus != 0 else { return cont.resume() }
                let detail = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                cont.resume(throwing: SendError("codex queue failed: \(detail.suffix(300))"))
            }
            do { try p.run() } catch {
                cont.resume(throwing: SendError("Couldn't run codex queue: \(error.localizedDescription)"))
            }
        }
    }

    /// A sidebar title from the prompt: its first line, cut at a word near 60 characters.
    static func title(for prompt: String) -> String {
        let line = prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? prompt
        guard line.count > 60 else { return line }
        let cut = line.prefix(60)
        let word = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return word.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) + "…"
    }

    /// The thread at the top of Codex's Pinned section, read straight from its database
    /// (read-only): the app-server lists a section by date, not in the order the app shows.
    static func topPinnedThread(section: String) -> String? {
        let path = (NSHomeDirectory() as NSString).appendingPathComponent(".codex/state_5.sqlite")
        var db: OpaquePointer?
        guard sqlite3_open_v2("file:\(path)?mode=ro", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK
        else { return nil }
        defer { sqlite3_close(db) }
        let sql = """
            SELECT id FROM threads WHERE thread_section_id = ? AND archived = 0
            ORDER BY section_position ASC LIMIT 1
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, section, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        guard sqlite3_step(stmt) == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: text)
    }
}
