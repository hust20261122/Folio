import Foundation

public struct ProjectGroup: Identifiable, Hashable, Sendable {
    public let agent: String, name: String, path: String, count: Int
    public var id: String { agent + "|" + path }
}

public struct AgentGroup: Identifiable, Hashable, Sendable {
    public let agent: Agent, count: Int, projects: [ProjectGroup]
    public var id: String { agent.id }
}

/// A folder that contains Markdown somewhere below it. Chains of single folders are kept as they are.
public struct FolderNode: Identifiable, Hashable, Sendable {
    public let path: String, name: String
    public var count: Int
    public var children: [FolderNode]
    public var id: String { path }
    public var childrenOrNil: [FolderNode]? { children.isEmpty ? nil : children }
}

/// An immutable view of the library; everything the sidebar and the lists need.
public struct Snapshot: Sendable {
    public var docs: [Doc] = []             // newest first
    public var agents: [AgentGroup] = []
    public var projects: [Project] = []     // most recently touched first
    public var folders: [FolderNode] = []
    public var isComplete = false           // false while only the cache is shown
    public init() {}
}

public struct LibraryConfig: Equatable, Sendable {
    public var home: String
    public var roots: [String]              // folders chosen by the user
    public var hiddenAgents: Set<String>
    public var tags: [String: String]       // folder → agent id ("" = none)
    public var ignored: [String]
    public init(home: String, roots: [String], hiddenAgents: Set<String> = [], tags: [String: String] = [:], ignored: [String] = []) {
        self.home = home; self.roots = roots; self.hiddenAgents = hiddenAgents; self.tags = tags; self.ignored = ignored
    }

    public var agentHomes: [String] {
        Agent.all.filter { !hiddenAgents.contains($0.id) }.flatMap { $0.homes.map { home + "/" + $0 } }
            .filter { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: $0, isDirectory: &d) && d.boolValue }
    }
    /// Roots to walk, without folders already covered by another one.
    var walked: [String] {
        let all = Array(Set(roots + agentHomes)).sorted { $0.count < $1.count }
        return all.reduce(into: []) { kept, p in if !kept.contains(where: { p.hasPrefix($0 + "/") && !p.contains("/.") }) { kept.append(p) } }
    }
}

/// Owns the file table. Works on its own queue and publishes snapshots on the main queue.
public final class Indexer: @unchecked Sendable {
    public var onSnapshot: (@MainActor (Snapshot) -> Void)?
    /// Files whose content changed on disk, after the snapshot that contains them.
    public var onFilesChanged: (@MainActor (Set<String>) -> Void)?

    /// Called before a folder is walked. Checks use it to stand in for a permission question that nobody has answered yet.
    public var willScan: (@Sendable (String) -> Void)?

    private let queue = DispatchQueue(label: "folio.indexer", qos: .userInitiated)
    private let cacheURL: URL?
    private var config: LibraryConfig
    private var scanner: Scanner
    private var attribution: Attribution
    private var table: [String: Doc] = [:]
    private var complete = false
    private lazy var watcher = Watcher { [weak self] change in self?.queue.async { self?.apply(change) } }

    public init(config: LibraryConfig, cacheURL: URL?) {
        self.config = config
        self.cacheURL = cacheURL
        scanner = Scanner(extraIgnored: config.ignored)
        attribution = Attribution(home: config.home, roots: config.roots, tags: config.tags)
    }

    public func start() {
        queue.async { [self] in
            loadCache()
            if !table.isEmpty { publish() }
            rescan()
            watcher.watch(config.walked)
        }
    }

    public func update(config new: LibraryConfig) {
        queue.async { [self] in
            guard new != config else { return }
            config = new
            scanner = Scanner(extraIgnored: new.ignored)
            attribution = Attribution(home: new.home, roots: new.roots, tags: new.tags)
            let all = table.values
            table = [:]
            for d in all { table[d.path] = reattribute(d) }
            rescan()
            watcher.watch(new.walked)
        }
    }

    public func refresh() { queue.async { [self] in rescan() } }

    /// Synchronous one-shot scan for tools and checks.
    public func scanNow() -> Snapshot { queue.sync { rescan(); return snapshot() } }

    // MARK: Scanning

    private func rescan() {
        let roots = config.walked
        let found = Found(count: roots.count), work = DispatchGroup()
        let scanner = scanner, willScan = willScan
        for (i, root) in roots.enumerated() {
            DispatchQueue.global(qos: .userInitiated).async(group: work) { willScan?(root); found.set(i, scanner.scan(root: root)) }
        }
        // The very first scan may sit behind the system's "allow access to Documents?" question.
        // Meanwhile show what needs no permission, such as the agents' own folders.
        if !complete, table.isEmpty, work.wait(timeout: .now() + 0.5) == .timedOut {
            // Not kept in `table`: these docs are judged by name only and get read again properly below.
            let quick = Attribution(home: config.home, roots: config.roots, tags: config.tags, namesOnly: true)
            var early = Snapshot()
            early.docs = read(found.files, quick).sorted { $0.modified != $1.modified ? $0.modified > $1.modified : $0.path < $1.path }
            early.agents = Indexer.groupAgents(early.docs)
            early.projects = Project.all(in: early.docs)
            if !early.docs.isEmpty { DispatchQueue.main.async { [self, early] in onSnapshot?(early) } }
        }
        work.wait()
        let files = found.files
        var next: [String: Doc] = [:]
        var stale: [Scanner.File] = []
        for f in files where next[f.path] == nil {
            if let old = table[f.path], old.modified == f.modified, old.size == f.size { next[f.path] = old } else { stale.append(f) }
        }
        for d in read(stale) { next[d.path] = d }
        let changed = complete ? Set(stale.map(\.path)) : []
        let dirty = !stale.isEmpty || next.count != table.count || !complete
        table = next
        complete = true
        if dirty { publish(changed: changed); saveCache() }
    }

    private final class Found: @unchecked Sendable {
        private let lock = NSLock()
        private var lists: [[Scanner.File]]
        init(count: Int) { lists = Array(repeating: [], count: count) }
        func set(_ i: Int, _ f: [Scanner.File]) { lock.withLock { lists[i] = f } }
        var files: [Scanner.File] { lock.withLock { lists.flatMap { $0 } } }
    }

    private func read(_ files: [Scanner.File], _ judge: Attribution? = nil) -> [Doc] {
        guard !files.isEmpty else { return [] }
        var heads = [HeadParser.Head?](repeating: nil, count: files.count)
        heads.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            DispatchQueue.concurrentPerform(iterations: files.count) { i in out[i] = HeadParser.read(path: files[i].path) }
        }
        return zip(files, heads).map { make($0, $1!, judge ?? attribution) }
    }

    private func make(_ f: Scanner.File, _ head: HeadParser.Head, _ attribution: Attribution) -> Doc {
        let a = attribution.attribute(path: f.path, properties: head.properties)
        let name = ((f.path as NSString).lastPathComponent as NSString).deletingPathExtension
        // "MEMORY" or "README" alone says nothing in a list of thirty of them.
        let generic = ["readme", "memory", "claude", "agents", "gemini", "skill", "index", "todo", "notes", "plan"].contains(name.lowercased())
        let fallback = generic ? [a.project, name].compactMap { $0 }.joined(separator: " · ") : name
        return Doc(path: f.path, title: head.title ?? fallback, excerpt: head.excerpt, modified: f.modified, created: f.created,
                   size: f.size, kind: a.kind, agent: a.agent, project: a.project, projectPath: a.projectPath)
    }

    private func reattribute(_ d: Doc) -> Doc {
        make(Scanner.File(path: d.path, modified: d.modified, created: d.created, size: d.size), HeadParser.read(path: d.path), attribution)
    }

    private func apply(_ change: Watcher.Change) {
        let roots = config.walked
        var stale: [Scanner.File] = [], removed = false
        for folder in change.folders {
            let inside = table.keys.filter { $0.hasPrefix(folder + "/") }
            guard let root = roots.first(where: { folder == $0 || folder.hasPrefix($0 + "/") }) else {
                if roots.contains(where: { $0.hasPrefix(folder + "/") }) { rescan(); return }
                continue
            }
            let rel = folder.dropFirst(root.count).split(separator: "/")
            let found = rel.contains { scanner.skips(directory: String($0)) } ? [] : scanner.scan(root: folder)
            let paths = Set(found.map(\.path))
            for p in inside where !paths.contains(p) { table[p] = nil; removed = true }
            stale += found.filter { table[$0.path]?.modified != $0.modified || table[$0.path]?.size != $0.size }
        }
        for path in change.files {
            guard let root = roots.first(where: { path.hasPrefix($0 + "/") }), scanner.accepts(path: path, root: root) else { continue }
            if let f = Scanner.info(path: path) {
                if table[path]?.modified != f.modified || table[path]?.size != f.size { stale.append(f) }
            } else if table.removeValue(forKey: path) != nil { removed = true }
        }
        guard removed || !stale.isEmpty else { return }
        for d in read(stale) { table[d.path] = d }
        publish(changed: Set(stale.map(\.path)))
        saveCache()
    }

    // MARK: Publishing

    private func publish(changed: Set<String> = []) {
        let s = snapshot()
        DispatchQueue.main.async { [self] in
            onSnapshot?(s)
            if !changed.isEmpty { onFilesChanged?(changed) }
        }
    }

    private func snapshot() -> Snapshot {
        var s = Snapshot()
        s.docs = table.values.sorted { $0.modified != $1.modified ? $0.modified > $1.modified : $0.path < $1.path }
        s.isComplete = complete
        s.agents = Indexer.groupAgents(s.docs)
        s.projects = Project.all(in: s.docs)
        s.folders = config.roots.compactMap { root in Indexer.tree(root: root, docs: s.docs) }
        return s
    }

    static func groupAgents(_ docs: [Doc]) -> [AgentGroup] {
        var byAgent: [String: [Doc]] = [:]
        for d in docs { if let a = d.agent { byAgent[a, default: []].append(d) } }
        return Agent.all.compactMap { agent in
            guard let docs = byAgent[agent.id] else { return nil }
            var counts: [String: (name: String, count: Int)] = [:]
            for d in docs { if let p = d.projectPath, let n = d.project { counts[p, default: (n, 0)].count += 1 } }
            let projects = counts.map { ProjectGroup(agent: agent.id, name: $1.name, path: $0, count: $1.count) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return AgentGroup(agent: agent, count: docs.count, projects: projects)
        }.sorted { $0.count > $1.count }
    }

    static func tree(root: String, docs: [Doc]) -> FolderNode {
        final class Box { var count = 0; var kids: [String: Box] = [:] }
        let top = Box()
        for d in docs where d.path.hasPrefix(root + "/") {
            var box = top
            box.count += 1
            for part in d.path.dropFirst(root.count + 1).split(separator: "/").dropLast() {
                let next = box.kids[String(part)] ?? Box()
                box.kids[String(part)] = next
                box = next
                box.count += 1
            }
        }
        func build(_ box: Box, _ path: String) -> FolderNode {
            let kids = box.kids.map { build($1, path + "/" + $0) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return FolderNode(path: path, name: FileManager.default.displayName(atPath: path), count: box.count, children: kids)
        }
        return build(top, root)
    }

    // MARK: Cache

    private struct Cache: Codable { var version: Int; var docs: [Doc] }
    private static let version = 2

    private func loadCache() {
        guard let cacheURL, let data = try? Data(contentsOf: cacheURL),
              let c = try? PropertyListDecoder().decode(Cache.self, from: data), c.version == Indexer.version else { return }
        let roots = config.walked
        for d in c.docs where roots.contains(where: { d.path.hasPrefix($0 + "/") }) { table[d.path] = d }
    }

    private var pendingSave: DispatchWorkItem?
    private func saveCache() {
        guard let cacheURL else { return }
        pendingSave?.cancel()
        let item = DispatchWorkItem { [self] in
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            if let data = try? encoder.encode(Cache(version: Indexer.version, docs: Array(table.values))) {
                try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: cacheURL, options: .atomic)
            }
        }
        pendingSave = item
        queue.asyncAfter(deadline: .now() + 2, execute: item)
    }
}
