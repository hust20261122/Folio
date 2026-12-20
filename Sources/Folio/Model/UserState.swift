import Foundation
import FolioCore
import FolioReader

enum AppearanceMode: String, Codable, CaseIterable { case system, light, dark
    var name: String { switch self { case .system: "跟随系统"; case .light: "浅色"; case .dark: "深色" } }
}

struct Preferences: Codable, Equatable {
    var mode: AppearanceMode = .system
    var lightTheme = "snow"
    var darkTheme = "ink"
    var type = Typography()
    var outline = true
    var keepLineBreaks = false
    var remoteImages = false
}

/// Everything Folio remembers. Lives in Application Support; never next to the documents.
struct UserState: Codable {
    var prefs = Preferences()
    var roots: [String] = []
    var hiddenAgents: Set<String> = []
    var tags: [String: String] = [:]
    var ignored: [String] = []
    var favorites: [String] = []
    /// When a document was last read, and up to when its changes count as known (reading it, or marking it read).
    var opened: [String: Date] = [:]
    var seen: [String: Date] = [:]
    var positions: [String: ReadingPosition] = [:]
    var expanded: Set<String> = []
    var firstLaunch = Date()
    var lastDocument: String?
    /// The colour of each project (index into `Tint.all`).
    var tints: [String: Int] = [:]
    var sort: SortOrder = .modified

    init() {}
    // Every key is optional on disk, so a new field never throws away the rest.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? fallback }
        prefs = get(.prefs, Preferences()); roots = get(.roots, []); hiddenAgents = get(.hiddenAgents, []); tags = get(.tags, [:])
        ignored = get(.ignored, []); favorites = get(.favorites, []); opened = get(.opened, [:]); seen = get(.seen, [:]); positions = get(.positions, [:])
        expanded = get(.expanded, []); firstLaunch = get(.firstLaunch, Date()); lastDocument = get(.lastDocument, nil)
        tints = get(.tints, [:]); sort = get(.sort, .modified)
    }
}

enum SortOrder: String, Codable, CaseIterable { case modified, created, title
    var name: String { switch self { case .modified: "修改时间"; case .created: "创建时间"; case .title: "标题" } }
}

/// What the list pane shows. 今日 has a page of its own instead of a list.
enum Shelf: Hashable {
    case today, all, unread, recent, favorites
    case agent(String)
    /// A project, or only the part of it that one agent wrote.
    case project(path: String, agent: String?)
    case folder(String)
}

@MainActor
final class StateStore {
    private(set) var state: UserState
    let isFirstRun: Bool
    private let url: URL
    private var pending: DispatchWorkItem?

    static var directory: URL {
        if let d = ProcessInfo.processInfo.environment["FOLIO_STATE"] { return URL(fileURLWithPath: d) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Folio")
    }

    init() {
        url = StateStore.directory.appendingPathComponent("state.json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        if let data = try? Data(contentsOf: url), let s = try? decoder.decode(UserState.self, from: data) {
            state = s; isFirstRun = false
        } else { state = UserState(); isFirstRun = true }
    }

    func change(_ body: (inout UserState) -> Void) {
        body(&state)
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.save() }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: item)
    }

    func save() {
        pending?.cancel(); pending = nil
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(state) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
