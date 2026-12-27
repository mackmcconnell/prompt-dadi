import AppKit
import XCTest
@testable import PromptDadi

final class DotTests: XCTestCase {
    @MainActor
    func testLiveDotCheck() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CHECK_DOT_PANEL"] == "1")
        let pid = try XCTUnwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.sky.app").first?.processIdentifier)
        let app = AXUIElementCreateApplication(pid)
        func windowCount() throws -> Int {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, "AXWindows" as CFString, &value) == .success
            else { throw SendError("Cannot inspect Dot panel") }
            return try XCTUnwrap(value as? [AXUIElement]).count
        }
        let before = try windowCount()
        let sender = DotSender()
        XCTAssertFalse(sender.delivery.useMenuBar)
        try await sender.send(nil)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(try windowCount(), before)
    }

    func testDraftRetry() throws {
        XCTAssertEqual(try DotDraft.action(value: " ", prompt: nil), .checkOnly)
        XCTAssertEqual(try DotDraft.action(value: " \n", prompt: "hi"), .replaceWhitespace)
        XCTAssertThrowsError(try DotDraft.action(value: " hi ", prompt: "hi"))
        XCTAssertThrowsError(try DotDraft.action(value: "", prompt: " "))
        XCTAssertEqual(try DotDraft.action(value: "", prompt: nil), .checkOnly)
        XCTAssertEqual(try DotDraft.action(value: "", prompt: "hello"), .insert)
        XCTAssertEqual(try DotDraft.action(value: "hello", prompt: "hello"), .reuse)
        XCTAssertThrowsError(try DotDraft.action(value: "hello", prompt: "hello "))
        XCTAssertThrowsError(try DotDraft.action(value: "hello", prompt: "different"))
        XCTAssertThrowsError(try DotDraft.action(value: "hello", prompt: nil))
        XCTAssertThrowsError(try DotDraft.action(value: nil, prompt: "hello"))
        XCTAssertThrowsError(try DotDraft.action(value: "", prompt: ""))
    }

    func testQuietFallback() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let quiet = DotDelivery(defaults: defaults)
        let routes = quiet.destinations(menuBarPID: 1, chatGPTPID: 2)
        XCTAssertEqual(routes, [.chatGPT(2), .panel(1, dismiss: true)])
        XCTAssertEqual(quiet.destinations(menuBarPID: 1, chatGPTPID: nil), [.panel(1, dismiss: true)])
        var calls = [DotDelivery.Destination]()
        try quiet.attempt(routes) { calls.append($0); return $0 != .chatGPT(2) }
        XCTAssertEqual(calls, routes)
        calls.removeAll()
        try quiet.attempt(routes) { calls.append($0); return true }
        XCTAssertEqual(calls, [.chatGPT(2)])
        calls.removeAll()
        XCTAssertThrowsError(try quiet.attempt(routes) { calls.append($0); throw SendError("draft") })
        XCTAssertEqual(calls, [.chatGPT(2)])
        XCTAssertThrowsError(try quiet.attempt([]) { _ in true })
        defaults.set(true, forKey: DotDelivery.key)
        let original = DotDelivery(defaults: defaults)
        XCTAssertEqual(original.destinations(menuBarPID: 1, chatGPTPID: 2), [.panel(1, dismiss: false)])
        XCTAssertEqual(original.destinations(menuBarPID: nil, chatGPTPID: 2), [.chatGPT(2)])
    }

    func testNativeSendSearchSkipsTranscriptButChecksComposer() {
        let panel = DotDelivery.Destination.panel(1, dismiss: true)
        XCTAssertTrue(panel.skipsTranscript(role: "AXList"))
        for role in ["AXScrollArea", "AXGroup", "AXTextArea", "AXTextField", "AXButton"] {
            XCTAssertFalse(panel.skipsTranscript(role: role))
        }
        XCTAssertFalse(DotDelivery.Destination.chatGPT(2).skipsTranscript(role: "AXList"))
    }

    func testDotMenuLabelWithUnreadBadge() {
        for label in ["Dot", "Dot, 1 unread message", "Dot, 2 unread messages", "Dot, 12 unread messages",
                      "Dot, 27 unread messages", "  DOT, 1 unread message "] {
            XCTAssertTrue(DotIdentity.isMenuLabel(label), label)
        }
        for label in ["ChatGPT Dot", "Dot Settings", "Dot, 2 unread messages elsewhere", "Other Dot, 1 unread message",
                      "Dot, open a menu", "Mail, 1 unread message"] {
            XCTAssertFalse(DotIdentity.isMenuLabel(label), label)
        }
    }

    func testMenuBarDotIdentity() {
        XCTAssertEqual(DotIdentity.nativeName(buttons: ["Call Nova"], configured: ""), "Nova")
        let buttons = ["Send", "Open Nova in Codex", "Call Nova"]
        XCTAssertEqual(DotIdentity.nativeName(buttons: buttons, configured: ""), "Nova")
        XCTAssertEqual(DotIdentity.nativeName(buttons: buttons, configured: " nova "), "Nova")
        XCTAssertNil(DotIdentity.nativeName(buttons: buttons, configured: "Other"))
        XCTAssertNil(DotIdentity.nativeName(buttons: buttons + ["Open Luna in Codex"], configured: ""))
        XCTAssertNil(DotIdentity.nativeName(buttons: ["Message Nova"], configured: ""))
    }

    func testExplicitComposer() {
        XCTAssertTrue(DotIdentity.matches(labels: ["Message your Dot…"], name: "", document: nil))
        XCTAssertTrue(DotIdentity.matches(labels: ["Message Nova..."], name: " nova ", document: nil))
        XCTAssertFalse(DotIdentity.matches(labels: ["Message Nova team"], name: "Nova", document: nil))
        XCTAssertFalse(DotIdentity.matches(labels: ["Message Dot"], name: "Nova", document: nil))
    }

    func testGenericComposerRequiresDotDocument() {
        for url in ["https://chatgpt.com/c/123", "https://chatgpt.com/dots-other", "https://other.example/dots"] {
            XCTAssertFalse(DotIdentity.matches(labels: ["Message"], name: "", document: URL(string: url)))
        }
        XCTAssertFalse(DotIdentity.matches(labels: ["Message Dot"], name: "", document: URL(string: "https://other.example")))
        let dot = URL(string: "https://chatgpt.com/dots")
        XCTAssertTrue(DotIdentity.matches(labels: ["Message"], name: "", document: dot))
        XCTAssertFalse(DotIdentity.matches(labels: ["Message"], name: "Nova", document: dot))
        XCTAssertFalse(DotIdentity.matches(labels: ["Search"], name: "", document: dot))
    }

    func testDotHasNoProjectControls() {
        XCTAssertFalse(Target.dot.canPin)
        XCTAssertTrue(Models.options(for: .dot).isEmpty)
    }
}
