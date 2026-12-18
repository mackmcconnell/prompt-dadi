import AppKit
import XCTest
@testable import PromptDadi

final class AttachmentTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    @MainActor
    func testPasteAndDraft() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let model = PromptModel()
        board.setString("normal text", forType: .string)
        XCTAssertFalse(model.paste(board))
        board.clearContents()
        let png = try Data(contentsOf: root.appendingPathComponent("assets/prompt-dadi-icon.png"))
        board.setData(png, forType: .png)
        for _ in 0..<6 { XCTAssertTrue(model.paste(board)) }
        XCTAssertEqual(Set(model.attachments.map(\.id)).count, 5)
        XCTAssertNotNil(model.attachmentError)
        model.remove(try XCTUnwrap(model.attachments.first))
        XCTAssertNil(model.attachmentError)
        let file = root.appendingPathComponent("README.md")
        board.clearContents()
        board.writeObjects([file as NSURL])
        XCTAssertTrue(model.paste(board))
        model.reset(keepText: true)
        XCTAssertEqual(model.attachments.count, 5)
        XCTAssertEqual(model.attachments.last?.name, "README.md")
        XCTAssertNotNil(model.attachments.first?.preview)
        model.reset(keepText: false)
        XCTAssertTrue(model.attachments.isEmpty)
    }

    func testMessageAndMissingFile() throws {
        let directory = root.appendingPathComponent(".build/\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("my notes.txt")
        try Data("notes".utf8).write(to: file)
        let image = try XCTUnwrap(NSImage(contentsOf: root.appendingPathComponent("assets/prompt-dadi-icon.png")))
        let paste = try Attachment(imageData: XCTUnwrap(image.tiffRepresentation))
        let items = [paste, try Attachment(file: file)]
        XCTAssertEqual(try Attachment.message("hello", attachments: [], target: .codex), "hello")
        let message = try Attachment.message("compare", attachments: items, target: .codex, directory: directory)
        let saved = directory.appendingPathComponent("\(paste.id).png")
        XCTAssertNotNil(NSImage(contentsOf: saved))
        XCTAssertTrue(message.hasPrefix("compare\n"))
        XCTAssertTrue(message.hasSuffix("[\"\(saved.path)\",\"\(file.path)\"]"))
        let dot = try Attachment.message("compare", attachments: items, target: .dot, directory: directory)
        XCTAssertEqual(dot, "compare \(saved.path) | \(file.path)")
        XCTAssertEqual(try Attachment.message("check", attachments: [paste], target: .dot, directory: directory),
                       "check \(saved.path)")
        try FileManager.default.removeItem(at: file)
        XCTAssertThrowsError(try Attachment.message("compare", attachments: items, target: .codex, directory: directory))
    }
}
