import Foundation
import Combine

enum Target: String, CaseIterable, Identifiable {
    case codex, claude
    var id: String { rawValue }
    var label: String { self == .codex ? "Codex" : "Claude Code" }
    var canPin: Bool { self == .codex }
}

/// Everything the user can change, kept in UserDefaults.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let defaults = UserDefaults.standard

    @Published var hotKey: HotKeyCombo { didSet { save(hotKey, "hotKey") } }
    @Published var projectsRoot: String { didSet { defaults.set(projectsRoot, forKey: "projectsRoot") } }
    @Published var defaultTarget: Target { didSet { defaults.set(defaultTarget.rawValue, forKey: "defaultTarget") } }
    @Published var pinByDefault: Bool { didSet { defaults.set(pinByDefault, forKey: "pinByDefault") } }
    /// Folder paths, most recently used first.
    @Published var recentFolders: [String] { didSet { defaults.set(recentFolders, forKey: "recentFolders") } }

    private init() {
        hotKey = (defaults.data(forKey: "hotKey")).flatMap { try? JSONDecoder().decode(HotKeyCombo.self, from: $0) }
            ?? .defaultCombo
        projectsRoot = defaults.string(forKey: "projectsRoot")
            ?? (NSHomeDirectory() as NSString).appendingPathComponent("code")
        defaultTarget = Target(rawValue: defaults.string(forKey: "defaultTarget") ?? "") ?? .codex
        pinByDefault = defaults.object(forKey: "pinByDefault") as? Bool ?? true
        recentFolders = defaults.stringArray(forKey: "recentFolders") ?? []
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    func markUsed(_ folder: String) {
        recentFolders = [folder] + recentFolders.filter { $0 != folder }.prefix(50)
    }

    /// Subfolders of the projects root: recently used first, then most recently modified.
    func folders() -> [String] {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: projectsRoot)
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey]
        let items = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: keys,
                                                 options: [.skipsHiddenFiles])) ?? []
        let dirs = items.compactMap { url -> (String, Date)? in
            let v = try? url.resourceValues(forKeys: Set(keys))
            guard v?.isDirectory == true else { return nil }
            return (url.path, v?.contentModificationDate ?? .distantPast)
        }
        let rank = Dictionary(recentFolders.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return dirs.sorted { a, b in
            switch (rank[a.0], rank[b.0]) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.1 > b.1
            }
        }.map(\.0)
    }
}
