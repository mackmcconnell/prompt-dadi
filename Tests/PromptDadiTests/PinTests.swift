import XCTest
@testable import PromptDadi

final class PinTests: XCTestCase {
    func testVerifyAndRetryPin() async throws {
        var calls = [String]()
        try await CodexSender.pinThread("new", section: "pinned", top: "first") { method, params in
            calls.append(method)
            XCTAssertEqual(params["threadId"] as? String, "new")
            if method == "thread/section/move" {
                XCTAssertEqual(params["beforeThreadId"] as? String, "first")
                XCTAssertEqual(params["sectionId"] as? String, "pinned")
                return [:]
            }
            return ["thread": ["section": ["id": calls.count == 2 ? "other" : "pinned"]]]
        }
        XCTAssertEqual(calls, ["thread/section/move", "thread/read", "thread/section/move", "thread/read"])
    }

    func testMissingPinFails() async {
        var moves = 0
        do {
            try await CodexSender.pinThread("new", section: "pinned", top: nil) { method, _ in
                if method == "thread/section/move" { moves += 1 }
                return [:]
            }
            XCTFail("Reported an unverified pin")
        } catch {
            XCTAssertEqual(moves, 2)
        }
    }
}
