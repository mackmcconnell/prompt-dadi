import Foundation
import Combine

enum Target: String, CaseIterable, Identifiable {
    case codex, claude, dot, t3
    var id: String { rawValue }
    var label: String { switch self { case .codex: "Codex"; case .claude: "Claude Code"; case .dot: "Dot"; case .t3: "T3" } }
    var canPin: Bool { self == .codex }
}

struct ModelOption: Hashable, Identifiable {
    let id: String      // what the CLI takes
    let name: String    // what we show
}

/// Direct Codex and Claude sends use medium effort. T3 manages its own defaults.
enum Models {
    static let effort = "medium"
    static let codexDefault = "gpt-6.1-sol"
    static let claudeDefault = "claude-opus-5-5"

    static let claude: [ModelOption] = [
        ModelOption(id: "claude-opus-5-5", name: "Opus 5.5"),
        ModelOption(id: "claude-fable-5-2", name: "Fable 5.2"),
        ModelOption(id: "claude-sonnet-5-5", name: "Sonnet 5.5"),
        ModelOption(id: "claude-haiku-5-5", name: "Haiku 5.5"),
    ]

    /// The models Codex itself lists, from its own cache (~/.codex/models_cache.json).
    static var codex: [ModelOption] {
        let path = (NSHomeDirectory() as NSString).appendingPathComponent(".codex/models_cache.json")
        var found: [ModelOption] = []
        if let data = FileManager.default.contents(atPath: path),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let models = json["models"] as? [[String: Any]] {
            found = models.compactMap { m in
                guard m["visibility"] as? String == "list", let slug = m["slug"] as? String else { return nil }
                return ModelOption(id: slug, name: m["display_name"] as? String ?? slug)
            }
        }
        if !found.contains(where: { $0.id == codexDefault }) {
            found.insert(ModelOption(id: codexDefault, name: "GPT-6.1-Sol"), at: 0)
        }
        return found
    }

    static let t3Default = "project-default"
    static let t3Fallback = "gpt-6.3-astra"
    static let t3 = [
        ModelOption(id: t3Default, name: "Project default"),
        ModelOption(id: t3Fallback, name: "GPT-6.3-Astra"),
        ModelOption(id: "claude-opus-5-6", name: "Opus 5.6"),
        ModelOption(id: "claude-opus-5-5", name: "Opus 5.5"),
    ]

    static func options(for target: Target) -> [ModelOption] {
        switch target {
        case .codex: codex
        case .claude: claude
        case .dot: []
        case .t3: t3
        }
    }

    static func name(_ id: String, for target: Target) -> String {
        options(for: target).first { $0.id == id }?.name ?? id
    }
}

/// Everything the user can change, kept in UserDefaults.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let defaults = UserDefaults.standard

    @Published var hotKey: HotKeyCombo { didSet { save(hotKey, "hotKey") } }
    @Published var projectsRoot: String { didSet { defaults.set(projectsRoot, forKey: "projectsRoot") } }
    @Published var defaultTarget: Target { didSet { defaults.set(defaultTarget.rawValue, forKey: "defaultTarget") } }
    @Published var pinByDefault: Bool { didSet { defaults.set(pinByDefault, forKey: "pinByDefault") } }
    @Published var codexModel: String { didSet { defaults.set(codexModel, forKey: "codexModel") } }
    @Published var claudeModel: String { didSet { defaults.set(claudeModel, forKey: "claudeModel") } }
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
        codexModel = defaults.string(forKey: "codexModel") ?? Models.codexDefault
        claudeModel = defaults.string(forKey: "claudeModel") ?? Models.claudeDefault
    }

    func defaultModel(for target: Target) -> String {
        switch target {
        case .codex: codexModel
        case .claude: claudeModel
        case .dot: ""
        case .t3: Models.t3Default
        }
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
