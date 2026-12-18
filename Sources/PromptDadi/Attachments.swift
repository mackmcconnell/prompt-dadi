import AppKit
import ImageIO

struct Attachment: Identifiable {
    static let limit = 5
    let id = UUID()
    let name: String
    let preview: NSImage?
    private let file: URL?
    private let png: Data?

    init(file: URL) throws {
        try Self.check(file)
        self.file = file
        png = nil
        name = file.lastPathComponent
        preview = Self.thumbnail(CGImageSourceCreateWithURL(file as CFURL, nil))
    }

    private static func check(_ url: URL) throws {
        guard url.isFileURL, FileManager.default.isReadableFile(atPath: url.path),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        else { throw SendError("Can't read \(url.lastPathComponent). Choose a readable file.") }
    }

    init(imageData: Data) throws {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let preview = Self.thumbnail(source) else { throw SendError("Can't read clipboard image.") }
        self.preview = preview
        file = nil
        name = "Pasted image.png"
        if CGImageSourceGetType(source) as String? == "public.png" {
            png = imageData
        } else {
            guard let bitmap = NSBitmapImageRep(data: imageData),
                  let data = bitmap.representation(using: .png, properties: [:])
            else { throw SendError("Can't convert clipboard image to PNG.") }
            png = data
        }
    }

    private static func thumbnail(_ source: CGImageSource?) -> NSImage? {
        guard let source, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 200
        ] as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }

    // The receiving app reads files after the panel closes. Keep sent pastes across
    // restarts, but never write unsent images or remove user-picked files.
    static var cache: URL {
        URL.cachesDirectory.appending(path: "PromptDadi/Attachments", directoryHint: .isDirectory)
    }

    static func message(_ text: String, attachments: [Attachment], target: Target, directory: URL = cache) throws -> String {
        guard !attachments.isEmpty else { return text }
        for item in attachments {
            if let file = item.file { try check(file) }
        }
        var paths = [String]()
        for item in attachments {
            if let file = item.file {
                paths.append(file.path)
            } else if let png = item.png {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                let url = directory.appendingPathComponent("\(item.id).png")
                try png.write(to: url, options: .atomic)
                paths.append(url.path)
            }
        }
        if target == .dot {
            return text + " " + paths.joined(separator: " | ")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let files = String(decoding: try encoder.encode(paths), as: UTF8.self)
        return text + "\n\nOpen these attached local files (in order): " + files
    }

    static func pruneCache() {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-7 * 86400)
        for url in (try? fm.contentsOfDirectory(at: cache, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            guard url.pathExtension == "png", UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
                  let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  date < cutoff else { continue }
            try? fm.removeItem(at: url)
        }
    }
}
