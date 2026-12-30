import AppKit
import Combine
import FolioCore
import FolioReader

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published private(set) var snapshot = Snapshot()
    @Published private(set) var collection = Shelf.today
    /// The 今日 page is in front of the reader. (With `collection == .today` alone, a document opened from it is.)
    @Published private(set) var isHome = false
    @Published var kind: DocKind?
    @Published var sort: SortOrder { didSet { store.change { $0.sort = sort } } }
    @Published private(set) var current: Doc?
    @Published private(set) var theme: Theme
    @Published var prefs: Preferences { didSet { if prefs != oldValue { store.change { $0.prefs = prefs }; applyStyle() } } }
    @Published private(set) var favorites: [String]
    @Published private(set) var roots: [String]
    @Published private(set) var hiddenAgents: Set<String>
    @Published private(set) var tags: [String: String]
    @Published private(set) var ignored: [String]
    @Published var expanded: Set<String> { didSet { store.change { $0.expanded = expanded } } }
    @Published private(set) var unread: Set<String> = []
    @Published private(set) var tints: [String: Int]
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published var findIndex = 0
    @Published var findTotal = 0

    let reader = WebReader()
    let store = StateStore()
    let home = ProcessInfo.processInfo.environment["FOLIO_HOME"] ?? NSHomeDirectory()
    private(set) var keys: [String: SearchKey] = [:]
    private var titles: [String: String] = [:]
    /// What the reader pane really shows.
    var reading: Doc? { isHome ? nil : current }

    private let indexer: Indexer
    /// A document that was read ("" for the 今日 page) and the list it was read from.
    private struct Step { let path: String; var shelf: Shelf }
    private var history: [Step] = [], cursor = -1
    /// Read while 新产出 was in view: they keep their rows there until it is chosen anew.
    private var kept: Set<String> = []
    private var loadToken = 0
    private let keyQueue = DispatchQueue(label: "folio.keys", qos: .userInitiated)
    /// The document the page already holds although nobody has opened it yet.
    private var prepared: (doc: Doc, at: Date, shown: Bool)?
    /// Whether the page shows `current`; `onPageReady` tells when it does.
    private(set) var pageReady = true
    var onPageReady: (() -> Void)?
    /// A shelf was picked by hand, as opposed to one that came along with a document.
    let picked = PassthroughSubject<Void, Never>()
    /// A document was opened from somewhere else than the list, which now has to show its row.
    let arrived = PassthroughSubject<Void, Never>()
    private var strays: [String: Doc?] = [:]
    private var outsideWatcher: Watcher?
    private var appearance: NSKeyValueObservation?

    private init() {
        let s = store.state
        prefs = s.prefs; sort = s.sort; tints = s.tints
        favorites = s.favorites; hiddenAgents = s.hiddenAgents; tags = s.tags; ignored = s.ignored; expanded = s.expanded
        let firstRoots = store.isFirstRun ? [home + "/Documents"] : s.roots
        roots = firstRoots
        theme = AppModel.theme(for: s.prefs)
        indexer = Indexer(config: LibraryConfig(home: home, roots: firstRoots, hiddenAgents: s.hiddenAgents, tags: s.tags, ignored: s.ignored),
                          cacheURL: StateStore.directory.appendingPathComponent("library.plist"))
        if store.isFirstRun { store.change { $0.roots = firstRoots }; expanded = [home + "/Documents"] }

        // A page that was only prepared has not been read.
        reader.onScroll = { [weak self] path, p in if let self, self.current?.path == path { self.store.change { $0.positions[path] = p } } }
        reader.onShown = { [weak self] path in
            guard let self else { return }
            if self.current?.path == path { self.pageReady = true; self.onPageReady?() } else if self.prepared?.doc.path == path { self.prepared?.shown = true }
        }
        reader.onOpen = { [weak self] in self?.open(path: $0) }
        reader.onLink = { [weak self] in self?.follow($0) }
        reader.onFind = { [weak self] i, n in self?.findIndex = i; self?.findTotal = n }
        reader.resolveWiki = { [weak self] names, dir in
            guard let self else { return [:] }
            return Dictionary(uniqueKeysWithValues: Set(names).map { ($0, Links.wiki($0, from: dir, docs: self.snapshot.docs) != nil || Links.neighbour($0, from: dir) != nil) })
        }
        reader.onRendered = { path, s in
            Log.debug(String(format: "rendered %@ in %.0f ms (%d blocks)", (path as NSString).lastPathComponent, s.milliseconds, s.blocks))
        }
        applyStyle()
        appearance = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { self?.applyStyle() }
        }
    }

    func start() {
        indexer.onSnapshot = { [weak self] in self?.receive($0) }
        indexer.onFilesChanged = { [weak self] changed in
            guard let self, let c = self.current, changed.contains(c.path) else { return }
            self.reloadCurrent()
        }
        indexer.start()
        // The guide ships with the app, so the first window has something to read before any scan is done.
        if store.isFirstRun { open(path: AppModel.guide, record: false) } else if current == nil { showHome() }
    }

    private func receive(_ s: Snapshot) {
        let old = Dictionary(uniqueKeysWithValues: snapshot.docs.map { ($0.path, $0) })
        var next: [String: SearchKey] = [:], missing: [Doc] = []
        next.reserveCapacity(s.docs.count)
        for d in s.docs { if old[d.path] == d, let k = keys[d.path] { next[d.path] = k } else { missing.append(d) } }
        if !missing.isEmpty {
            // Pinyin takes a moment, the very first title most of all: not on the main thread. One after the other, so the latest wins.
            let todo = missing
            for d in todo { if let k = keys[d.path] { next[d.path] = k } }
            keyQueue.async { [weak self] in
                let made = todo.map { ($0.path, SearchKey($0)) }
                DispatchQueue.main.async { [weak self] in self?.keys.merge(made) { _, new in new } }
            }
        }
        keys = next
        titles = Dictionary(uniqueKeysWithValues: s.projects.map { ($0.path, $0.title) })
        if s.isComplete { giveTints(s.projects) }
        snapshot = s
        if let c = current, let d = s.docs.first(where: { $0.path == c.path }), d != c { current = d }
        refreshUnread()
        prepare()
    }

    /// Every project keeps the colour it got first, and neighbours differ for as long as there are colours.
    private func giveTints(_ projects: [Project]) {
        let new = projects.filter { tints[$0.path] == nil }
        guard !new.isEmpty else { return }
        var used = Array(repeating: 0, count: Tint.all.count), next = tints
        for p in projects { if let t = next[p.path], used.indices.contains(t) { used[t] += 1 } }
        for p in new { let t = used.firstIndex(of: used.min()!)!; used[t] += 1; next[p.path] = t }
        tints = next
        store.change { $0.tints = next }
    }
    func tint(path: String?) -> Tint { path.flatMap { tints[$0] }.flatMap { Tint.all.indices.contains($0) ? Tint.all[$0] : nil } ?? .none }
    func tint(_ d: Doc) -> Tint { tint(path: d.projectPath) }
    func setTint(_ i: Int, for path: String) { tints[path] = i; store.change { $0.tints = tints } }

    func projectTitle(_ d: Doc) -> String? { d.projectPath.flatMap { titles[$0] } ?? d.project }
    func progress(_ d: Doc) -> Double { store.state.positions[d.path]?.progress ?? 0 }

    // MARK: Home and shelves

    func showHome(record: Bool = true) {
        if record, !isHome { remember("") }
        if collection != .today { collection = .today; picked.send() }
        isHome = true
        prepare()
    }

    /// What to go on with. Something left half-way is worth more than something merely recent.
    var resume: Doc? {
        let read = docs(in: .recent).filter { $0.path != AppModel.guide }
        return read.prefix(12).first { let p = progress($0); return p > 0.03 && p < 0.96 } ?? read.first
    }

    /// After launch the page behind 今日 is empty. It gets the document one will most likely go on with, so that a click only has to uncover it.
    private func prepare() {
        guard isHome, current == nil, let d = resume, prepared?.doc != d else { return }
        load(d) { [weak self] source in
            guard let self, self.isHome, self.current == nil else { return }
            self.prepared = (d, Date(), false)
            var r = self.request(d, source)
            r.position = self.store.state.positions[d.path]
            self.reader.show(r)
        }
    }

    func choose(_ s: Shelf) {
        if s == .today { showHome(); return }
        if collection != s {
            leave()
            if s == .unread { kept = [] }
            collection = s
            picked.send()
        }
        if let only = onlyDoc(in: s) { open(only, stay: true) }
        else if isHome {
            if let c = current { remember(c.path); isHome = false }
            else if let p = store.state.lastDocument, FileManager.default.fileExists(atPath: p) { open(path: p, stay: true) }
            else if let first = docs(in: s).first { open(first, stay: true) }
            else { open(path: AppModel.guide, stay: true) }
        }
    }

    /// A project or folder with a single document needs no list: the document itself is shown.
    func onlyDoc(in s: Shelf) -> Doc? {
        switch s {
        case .project, .folder: let found = docs(in: s); return found.count == 1 ? found[0] : nil
        default: return nil
        }
    }
    var needsList: Bool { collection != .today && onlyDoc(in: collection) == nil }

    static var guide: String {
        if let r = Bundle.main.resourceURL?.appendingPathComponent("guide/welcome.md"), FileManager.default.fileExists(atPath: r.path) { return (r.path as NSString).standardizingPath }
        return (WebReader.resources.deletingLastPathComponent().appendingPathComponent("guide/welcome.md").path as NSString).standardizingPath
    }

    // MARK: Collections

    func docs(in c: Shelf) -> [Doc] {
        let all = snapshot.docs
        switch c {
        case .today, .all: return all
        case .unread: return all.filter { unread.contains($0.path) || (collection == .unread && kept.contains($0.path)) }
        case .recent:
            let byPath = Dictionary(uniqueKeysWithValues: all.map { ($0.path, $0) })
            return store.state.opened.sorted { $0.value > $1.value }.prefix(100).compactMap { byPath[$0.key] ?? stray($0.key) }
        case .favorites:
            let wanted = Set(favorites), inside = all.filter { wanted.contains($0.path) }
            return inside + wanted.subtracting(inside.map(\.path)).compactMap(stray).sorted { $0.modified > $1.modified }
        case .agent(let a): return all.filter { $0.agent == a }
        case .project(let p, let a): return all.filter { $0.projectPath == p && (a == nil || $0.agent == a) }
        case .folder(let f): return all.filter { $0.path.hasPrefix(f + "/") }
        }
    }

    func title(of c: Shelf) -> String {
        switch c {
        case .today: "今日"
        case .all: "全部文档"
        case .unread: "新产出"
        case .recent: "最近阅读"
        case .favorites: "收藏"
        case .agent(let a): Agent.find(a)?.name ?? a
        case .project(let p, _): titles[p] ?? (p as NSString).lastPathComponent
        case .folder(let f): FileManager.default.displayName(atPath: f)
        }
    }

    func lastOpened(_ d: Doc) -> Date? { store.state.opened[d.path] }

    private func refreshUnread() {
        let s = store.state
        unread = Set(snapshot.docs.filter { $0.modified > s.seen[$0.path] ?? s.firstLaunch }.map(\.path))
    }

    func setUnread(_ d: Doc, _ on: Bool) {
        store.change { $0.seen[d.path] = on ? d.modified.addingTimeInterval(-1) : Date() }
        refreshUnread()
    }
    func markAllRead(_ list: [Doc]) {
        let now = Date()
        store.change { s in for d in list where unread.contains(d.path) { s.seen[d.path] = now } }
        refreshUnread()
    }

    func toggleFavorite(_ path: String) {
        if let i = favorites.firstIndex(of: path) { favorites.remove(at: i) } else { favorites.insert(path, at: 0) }
        store.change { $0.favorites = favorites }
    }

    // MARK: Opening

    /// Wherever a document is opened from (a link, ⌘K, the next one, going back), the list and the sidebar come along.
    /// - stay: the shelf or its row has just been picked, so the shelf is not to change, whether it has the document or not.
    /// - shelf: where the document was read before, when going back to it.
    func open(_ doc: Doc, record: Bool = true, query: String? = nil, line: Int? = nil, hash: String? = nil, stay: Bool = false, shelf: Shelf? = nil) {
        let loaded = doc.path == current?.path && query == nil && line == nil
        if loaded, !isHome {
            if let hash, !hash.isEmpty { reader.jump(hash) }
            return
        }
        if record { remember(doc.path) }
        if !stay { reveal(doc, shelf) }
        if collection == .unread, unread.contains(doc.path) { kept.insert(doc.path) }
        let ready = prepared.flatMap { $0.doc == doc && query == nil && line == nil ? $0 : nil }
        prepared = nil
        if !loaded { pageReady = ready?.shown == true; current = doc }
        if isHome { isHome = false }
        store.change { $0.opened[doc.path] = Date(); $0.seen[doc.path] = Date(); $0.lastDocument = doc.path }
        unread.remove(doc.path)
        if loaded { if let hash, !hash.isEmpty { reader.jump(hash) }; return }
        watchOutside(doc)
        if let ready {
            if let hash, !hash.isEmpty { reader.jump(hash) }
            // "12 分钟前" in its first line may have grown old.
            if Date().timeIntervalSince(ready.at) > 60 { reloadCurrent() }
            return
        }
        load(doc) { [weak self] source in
            guard let self else { return }
            var r = self.request(doc, source)
            r.position = self.store.state.positions[doc.path]
            r.query = query; r.line = line; r.hash = hash
            self.reader.show(r)
        }
    }

    /// Turns to a shelf that has the document: the one it was read in before, the one in view, its project, or all there is.
    private func reveal(_ doc: Doc, _ before: Shelf?) {
        // Whoever reads from 今日 has no list in view and gets none.
        let project = doc.projectPath.map { Shelf.project(path: $0, agent: nil) }
        let to = before == .today || (before == nil && collection == .today) ? .today
            : [before, collection, project, .all].compactMap { $0 }.first { $0 != .today && has($0, doc) } ?? .recent
        if to != .today, let k = kind, k != doc.kind { kind = nil }
        if collection != to { collection = to }
        if history.indices.contains(cursor), history[cursor].path == doc.path { history[cursor].shelf = to }
        arrived.send()
    }
    private func has(_ s: Shelf, _ doc: Doc) -> Bool {
        // Opening a document puts it among the recent ones.
        s == .recent || (s == .unread && kept.contains(doc.path)) || docs(in: s).contains { $0.path == doc.path }
    }

    /// Adds a step to the history; "" is the 今日 page.
    private func remember(_ path: String) {
        leave()
        if cursor < history.count - 1 { history.removeSubrange((cursor + 1)...) }
        if history.last?.path != path { history.append(Step(path: path, shelf: collection)) }
        if history.count > 200 { history.removeFirst() }
        cursor = history.count - 1
        refreshSteps()
    }
    /// Before the list or the document changes: the shelf may have been changed by hand since the document was opened.
    private func leave() {
        guard !isHome, let c = current, history.indices.contains(cursor), history[cursor].path == c.path, history[cursor].shelf != collection, has(collection, c) else { return }
        history[cursor].shelf = collection
    }
    private func refreshSteps() { canGoBack = cursor > 0; canGoForward = cursor < history.count - 1 }

    func open(path: String, record: Bool = true, hash: String? = nil, stay: Bool = false, shelf: Shelf? = nil) {
        let path = (path as NSString).standardizingPath
        func known(_ p: String) -> Doc? { snapshot.docs.first { $0.path == p } }
        // A link may spell the name in other letters, or lead through a symbolic link: the same document all the same.
        if let d = known(path) ?? Links.real(path).flatMap(known) { open(d, record: record, hash: hash, stay: stay, shelf: shelf); return }
        guard let d = outside(path) else { NSSound.beep(); return }
        strays[path] = d
        open(d, record: record, hash: hash, stay: stay, shelf: shelf)
    }

    /// Same as `outside`, remembered: shelves ask for these on every redraw.
    private func stray(_ path: String) -> Doc? {
        if let known = strays[path] { return known }
        // Until the library has been read, everything would look like a stray. Reading files here, on the main thread,
        // would also keep the window from opening while macOS asks for access to 文稿.
        guard snapshot.isComplete else { return nil }
        let d = outside(path)
        strays[path] = .some(d)
        return d
    }

    /// A file that is not part of the library, opened from Finder or through a link.
    private func outside(_ path: String) -> Doc? {
        guard let f = Scanner.info(path: path) else { return nil }
        let head = HeadParser.read(path: path)
        let a = Attribution(home: home, roots: roots, tags: tags).attribute(path: path, properties: head.properties)
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let guide = path == AppModel.guide
        return Doc(path: path, title: head.title ?? name, excerpt: head.excerpt, modified: f.modified, created: f.created, size: f.size,
                   kind: a.kind, agent: guide ? nil : a.agent, project: guide ? "使用说明" : a.project, projectPath: guide ? nil : a.projectPath)
    }

    private func watchOutside(_ d: Doc) {
        outsideWatcher?.stop(); outsideWatcher = nil
        guard !snapshot.docs.contains(where: { $0.path == d.path }), d.path != AppModel.guide else { return }
        let path = d.path
        outsideWatcher = Watcher { [weak self] change in
            guard change.files.contains(path) else { return }
            DispatchQueue.main.async { self?.reloadCurrent() }
        }
        outsideWatcher?.watch([d.directory])
    }

    private func load(_ doc: Doc, _ done: @escaping @MainActor (String) -> Void) {
        loadToken += 1
        let token = loadToken
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let source = (try? Data(contentsOf: doc.url)).map(Markdown.decode)
            DispatchQueue.main.async { [weak self] in
                guard let self, token == self.loadToken else { return }
                done(source ?? "> [!CAUTION] 打不开这个文件\n> `\(doc.path)`\n>\n> 它可能已被移动或删除，或者 Folio 没有读取权限。")
            }
        }
    }

    func request(_ doc: Doc, _ source: String) -> RenderRequest {
        var r = RenderRequest(path: doc.path, title: (doc.fileName as NSString).deletingPathExtension, source: source)
        if let a = Agent.find(doc.agent) { r.agentName = a.name; r.agentColor = a.color }
        r.project = projectTitle(doc)
        r.kind = doc.kind == .document ? nil : doc.kind.name
        r.next = next(after: doc).map { .init(path: $0.path, title: $0.title, label: doc.projectPath == nil ? "同文件夹的下一篇" : "同项目的下一篇") }
        r.modified = doc.path == AppModel.guide ? nil : doc.modified
        return r
    }

    /// What to read after this: something new from the same project, else the next older one, else one never opened.
    func next(after doc: Doc) -> Doc? {
        guard doc.path != AppModel.guide else { return nil }
        // An agent's notes to itself follow each other, not the documents meant for people.
        let all = snapshot.docs.filter { ($0.kind == .memory) == (doc.kind == .memory) }.filter { doc.projectPath == nil ? $0.projectPath == nil && $0.directory == doc.directory : $0.projectPath == doc.projectPath }
        let others = all.filter { $0.path != doc.path }
        if let new = others.first(where: { unread.contains($0.path) }) { return new }
        if let i = all.firstIndex(where: { $0.path == doc.path }), i + 1 < all.count { return all[i + 1] }
        return others.first { store.state.opened[$0.path] == nil }
    }
    func openNext() { if let d = reading.flatMap(next) { open(d) } }

    private func reloadCurrent() {
        guard let c = current, FileManager.default.fileExists(atPath: c.path) else { return }
        if !snapshot.docs.contains(where: { $0.path == c.path }), let fresh = outside(c.path) { current = fresh; strays[c.path] = fresh }
        if !isHome { store.change { $0.seen[c.path] = Date() }; unread.remove(c.path) }
        load(c) { [weak self] source in
            guard let self, let doc = self.current, doc.path == c.path else { return }
            self.reader.update(self.request(doc, source))
        }
    }

    func go(_ step: Int) {
        let next = cursor + step
        guard history.indices.contains(next) else { return }
        leave()
        cursor = next
        refreshSteps()
        let to = history[next]
        if to.path.isEmpty { showHome(record: false) } else { open(path: to.path, record: false, shelf: to.shelf) }
    }

    private func follow(_ link: WebReader.Link) {
        guard let dir = current?.directory else { return }
        switch link {
        case .wiki(let name, let hash, _):
            if let d = Links.wiki(name, from: dir, docs: snapshot.docs) { open(d, hash: hash) }
            else if let p = Links.neighbour(name, from: dir) { openFile(p, hash: hash) }
            else { NSSound.beep() }
        case .url(let href, _):
            let parts = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            let hash = parts.count > 1 ? String(parts[1]) : ""
            if let u = URL(string: href), let scheme = u.scheme?.lowercased(), scheme != "file" {
                if ["http", "https", "mailto"].contains(scheme) { NSWorkspace.shared.open(u) } else { NSSound.beep() }
            } else if let p = Links.neighbour(String(parts[0]), from: dir) { openFile(p, hash: hash) }
            else { NSSound.beep() }
        }
    }

    /// Markdown opens here. Anything else is shown in Finder rather than launched: a document should not be able to run things.
    private func openFile(_ path: String, hash: String) {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        if isDir.boolValue, let d = ["README.md", "readme.md", "index.md"].map({ path + "/" + $0 }).first(where: FileManager.default.fileExists) { open(path: d) }
        else if !isDir.boolValue, Markdown.isMarkdown(path) { open(path: path, hash: hash) }
        else { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
    }

    // MARK: Library settings

    private func applyLibrary() {
        store.change { $0.roots = roots; $0.hiddenAgents = hiddenAgents; $0.tags = tags; $0.ignored = ignored }
        indexer.update(config: LibraryConfig(home: home, roots: roots, hiddenAgents: hiddenAgents, tags: tags, ignored: ignored))
    }
    func addRoot(_ path: String) {
        if !roots.contains(path) { roots.append(path); expanded.insert(path); applyLibrary() }
        choose(.folder(path))
    }
    func removeRoot(_ path: String) {
        roots.removeAll { $0 == path }
        if case .folder(let f) = collection, f == path || f.hasPrefix(path + "/") { choose(.today) }
        applyLibrary()
    }
    func setAgent(_ id: String, hidden: Bool) { if hidden { hiddenAgents.insert(id) } else { hiddenAgents.remove(id) }; applyLibrary() }
    func tag(_ folder: String, _ agent: String?) { tags[folder] = agent; applyLibrary() }
    func setIgnored(_ names: [String]) { guard names != ignored else { return }; ignored = names; applyLibrary() }
    func refresh() { indexer.refresh() }

    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = true
        p.prompt = "添加"; p.message = "选择要加入资料库的文件夹。Folio 只读取其中的 Markdown，不会改动任何文件。"
        guard p.runModal() == .OK else { return }
        p.urls.forEach { addRoot($0.path) }
    }

    // MARK: Appearance

    private static func theme(for p: Preferences) -> Theme {
        let dark: Bool = switch p.mode {
        case .light: false
        case .dark: true
        case .system: NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        }
        return Theme.find(dark ? p.darkTheme : p.lightTheme) ?? (dark ? Theme.dark[0] : Theme.light[0])
    }

    private func applyStyle() {
        let t = AppModel.theme(for: prefs)
        if t != theme { theme = t }
        reader.setStyle(theme: t, type: prefs.type, outline: prefs.outline)
        reader.setOptions(breaks: prefs.keepLineBreaks, remoteImages: prefs.remoteImages)
    }

    func pick(_ t: Theme) {
        var p = prefs
        if t.isDark { p.darkTheme = t.id } else { p.lightTheme = t.id }
        // Picking a theme of the other brightness means "show me this one now".
        if t.isDark != theme.isDark { p.mode = t.isDark ? .dark : .light }
        prefs = p
    }

    func zoom(_ step: Double?) {
        let range = Typography.sizes
        prefs.type.size = step.map { min(max(prefs.type.size + $0, range.lowerBound), range.upperBound) } ?? Typography().size
    }
}

enum Log {
    static func debug(_ s: @autoclosure () -> String) {
        #if DEBUG
        FileHandle.standardError.write(Data((s() + "\n").utf8))
        #endif
    }
}
