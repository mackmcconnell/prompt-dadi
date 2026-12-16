import Foundation
import SQLite3

/// Starts a thread in the Codex Mac app, the way the app would if you typed the prompt there.
///
/// The app's own app-server has no socket, so this runs `codex app-server` on stdio. It shares
/// ~/.codex with the app, so the thread lands in the app's own list. The first turn runs in this
/// app-server: it has to stay up until the turn ends, then exit to release the thread's writer
/// lock (until then the app shows the thread as "open in another app"). See NOTES.md.
final class CodexSender: @unchecked Sendable { // state is only touched on `queue`
    private let process: Process
    private let queue = DispatchQueue(label: "promptdadi.codex")
    private var reader: LineReader?
    private var stdin: FileHandle?
    private var nextId = 0
    private var pending: [Int: (Result<[String: Any], Error>) -> Void] = [:]
    private var turnResult: Result<Void, Error>?
    private var turnWaiter: CheckedContinuation<Result<Void, Error>, Never>?
    private var stderrTail = ""

    private let model: String

    init(folder: String, model: String) {
        self.model = model
        process = Shell.process("codex", ["app-server"], cwd: folder)
    }

    /// Calls `onStarted` once the prompt is running in a new thread, and `onFinished` when the
    /// first turn is over and the app can take the thread back.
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

                if let pinnedId {
                    var move: [String: Any] = ["threadId": id, "sectionId": pinnedId]
                    if let top = Self.topPinnedThread(section: pinnedId) { move["beforeThreadId"] = top }
                    _ = try await call("thread/section/move", move)
                }

                _ = try await call("turn/start", [
                    "threadId": id,
                    "input": [["type": "text", "text": prompt]],
                    "model": model, "effort": Models.effort,
                    "sandboxPolicy": ["type": "dangerFullAccess"],
                    "approvalPolicy": "never"])

                // Make the app pick up the new thread, without coming to the front.
                await MainActor.run { Shell.openInBackground(URL(string: "codex://threads/\(id)")!) }
                onStarted(.success(id))

                let result = await waitForTurn()
                close()
                onFinished(result)
            } catch {
                close()
                if threadId == nil { onStarted(.failure(error)) } else { onFinished(.failure(error)) }
            }
        }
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

    /// Resolves when the first turn ends, even if it ended before anyone was waiting.
    private func waitForTurn() async -> Result<Void, Error> {
        await withCheckedContinuation { cont in
            queue.async {
                if let r = self.turnResult { cont.resume(returning: r) } else { self.turnWaiter = cont }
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
        } else if method == "turn/completed" {
            let turn = (msg["params"] as? [String: Any])?["turn"] as? [String: Any]
            if turn?["status"] as? String == "failed" {
                let error = (turn?["error"] as? [String: Any])?["message"] as? String ?? "the turn failed"
                finishTurn(.failure(SendError("Codex: \(error)")))
            } else {
                finishTurn(.success(()))
            }
        }
    }

    private func finishTurn(_ result: Result<Void, Error>) {
        guard turnResult == nil else { return }
        turnResult = result
        turnWaiter?.resume(returning: result)
        turnWaiter = nil
    }

    private func failAll(_ error: Error) {
        let calls = pending.values
        pending.removeAll()
        calls.forEach { $0(.failure(error)) }
        finishTurn(.failure(error))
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
