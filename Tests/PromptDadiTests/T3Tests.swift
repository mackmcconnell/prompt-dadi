import AppKit
import XCTest
@testable import PromptDadi

final class T3Tests: XCTestCase {
    private let success = #"echo '{"threadId":"new","runId":"run"}'"#
    private let noDefault = "echo 'Pass modelSelection: the project has no default model.' >&2; exit 1"

    private func stub(_ script: String) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        return process
    }

    @MainActor
    func testTargetAndModelReset() {
        XCTAssertEqual(Target.allCases.map(\.label), ["Codex", "Claude Code", "Dot", "T3"])
        XCTAssertFalse(Target.t3.canPin)
        let panel = PromptModel()
        panel.target = .t3
        XCTAssertEqual(panel.model, Models.t3Default)
        panel.model = "claude-opus-5-5"
        panel.target = .codex
        XCTAssertEqual(panel.model, AppSettings.shared.codexModel)
        panel.target = .t3
        XCTAssertEqual(panel.model, "claude-opus-5-5")
        panel.reset(keepText: false)
        panel.target = .t3
        XCTAssertEqual(panel.model, Models.t3Default)
    }

    @MainActor
    func testPanelShortcutAndReturn() throws {
        let app = NSApplication.shared
        let controller = PromptPanelController()
        let window = try XCTUnwrap(app.windows.compactMap { $0 as? PromptPanel }.first)
        let host = try XCTUnwrap(window.contentView)
        host.layoutSubtreeIfNeeded()
        func editor(in root: NSView) -> SubmitTextView? {
            if let text = root as? SubmitTextView { return text }
            return root.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        let text = try XCTUnwrap(editor(in: host))
        let model = controller.model
        model.target = .codex
        model.folder = "/code/example"
        model.pin = true
        text.string = "test prompt"
        func key(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, characters: characters,
                                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        }
        XCTAssertTrue(window.performKeyEquivalent(with: try key("4", 21, .command)))
        XCTAssertEqual(model.target, .t3)
        var sends = 0
        controller.onSend = { prompt, target, folder, pin, model in
            sends += 1
            XCTAssertEqual(prompt, "test prompt")
            XCTAssertEqual(target, .t3)
            XCTAssertEqual(folder, "/code/example")
            XCTAssertFalse(pin)
            XCTAssertEqual(model, Models.t3Default)
        }
        text.keyDown(with: try key("\r", 36, []))
        XCTAssertEqual(sends, 1)
    }

    func testProjectAndProviderArguments() throws {
        let folder = "/projects/a b; $(echo no)"
        let base = ["thread", "start", "--json"]
        XCTAssertEqual(try T3Sender.arguments(folder: folder, model: Models.t3Default), base + [folder, "-"])
        for (provider, model) in [("codex", "gpt-6.3-astra"), ("claudeAgent", "claude-opus-5-5"),
                                  ("claudeAgent", "claude-opus-5-6")] {
            XCTAssertEqual(try T3Sender.arguments(folder: folder, model: model),
                           base + ["--provider", provider, "--model", model, folder, "-"])
        }
        XCTAssertThrowsError(try T3Sender.arguments(folder: folder, model: "unsupported"))
    }

    func testLargePromptAndStderrAreDrainedWithoutShellExpansion() async throws {
        let text = String(repeating: "--wait\n$(whoami) $HOME 'é' \"test\"\n", count: 10000)
        let process = stub("""
        head -c 200000 /dev/zero >&2
        test "$(wc -c)" -eq \(text.utf8.count) || exit 1
        \(success)
        """)
        let id = try await T3Sender.launch(process, prompt: text, timeout: 5)
        XCTAssertEqual(id, "new")
    }

    func testMissingDefaultUsesOneExplicitLaunch() async throws {
        var calls = [[String]]()
        let sender = T3Sender { args, folder in
            calls.append(args)
            XCTAssertEqual(folder, "/code")
            return self.stub("cat >/dev/null; " + (calls.count == 1 ? self.noDefault : self.success))
        }
        let id = try await sender.send(prompt: "test", folder: "/code", model: Models.t3Default)
        XCTAssertEqual(id, "new")
        XCTAssertEqual(calls.count, 2)
        XCTAssertFalse(calls.first!.contains("--model"))
        XCTAssertTrue(calls.last!.contains(Models.t3Fallback))
    }

    func testNoRetriesOnUncertainOrRejectedDelivery() async {
        for script in ["exit 0", "echo malformed", #"echo '{"threadId":"new","runId":null}'"#,
                       #"echo '{"runId":"run"}'"#, "echo 'No T3 Code project matches' >&2; exit 1",
                       "echo 'No running T3 Code server' >&2; exit 1", "exit 127", success + "; exit 1"] {
            var attempts = 0
            let sender = T3Sender { _, _ in
                attempts += 1
                return self.stub("cat >/dev/null; " + script)
            }
            do {
                _ = try await sender.send(prompt: "test", folder: "/code", model: Models.t3Default)
                XCTFail("Accepted an unconfirmed launch")
            } catch { XCTAssertEqual(attempts, 1) }
        }
    }

    func testUnresponsiveCLIAndBrokenPipe() async {
        for script in ["exec sleep 10", "exit 127"] {
            let process = stub(script)
            let start = Date()
            do {
                _ = try await T3Sender.launch(process, prompt: String(repeating: "x", count: 500000), timeout: 0.2)
                XCTFail("Expected launch failure")
            } catch {
                XCTAssertLessThan(Date().timeIntervalSince(start), 3)
                XCTAssertTrue(error.localizedDescription.contains(script == "exit 127" ? "Install" : "before retrying"))
            }
        }
    }
}
