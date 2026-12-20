import AppKit
import SwiftUI
import FolioCore
import FolioReader

/// ⌘K. Names first (titles, files, projects, pinyin), then text inside the documents; the page itself beside them.
@MainActor
final class QuickOpenPanel: NSPanel {
    static let shared = QuickOpenPanel()
    private let search = QuickSearch()
    /// Room around the card for its shadow.
    static let margin: CGFloat = 48
    static let size = CGSize(width: 900, height: 560)

    private init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.size.width + Self.margin * 2, height: Self.size.height + Self.margin * 2), styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: true)
        isFloatingPanel = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false  // losing key status closes it (see resignKey)
        animationBehavior = .utilityWindow
        contentView = NSHostingView(rootView: QuickOpenView(search: search, model: .shared, choose: { [weak self] in self?.choose($0) }))
    }
    override var canBecomeKey: Bool { true }

    /// Builds the panel ahead of its first use, in a quiet moment, so that ⌘K answers at once.
    func warmUp() { if !isVisible { search.reset(); contentView?.layoutSubtreeIfNeeded() } }

    func toggle(over window: NSWindow?) {
        if isVisible { close(); return }
        appearance = window?.appearance
        search.reset()
        if let w = window {
            let f = w.frame
            setFrameOrigin(NSPoint(x: (f.midX - frame.width / 2).rounded(), y: (f.maxY - frame.height - min(130, f.height * 0.14) + Self.margin).rounded()))
            w.addChildWindow(self, ordered: .above)
        }
        makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [search] in search.preview.wake() }   // the first time, after the panel is up
    }
    override func close() { parent?.removeChildWindow(self); orderOut(nil) }
    override func resignKey() { super.resignKey(); if isVisible { close() } }

    override func sendEvent(_ e: NSEvent) {
        // Keys first go to the input method while it is composing: Return picks a candidate, not a document.
        let composing = (firstResponder as? NSTextView)?.hasMarkedText() ?? false
        if e.type == .keyDown, !composing {
            switch e.keyCode {
            case 125: search.move(1); return
            case 126: search.move(-1); return
            case 36, 76: if let i = search.selected { choose(i, reveal: e.modifierFlags.contains(.command)) }; return
            case 53: close(); return
            case 40 where e.modifierFlags.contains(.command), 35 where e.modifierFlags.contains(.command): close(); return
            default: break
            }
        }
        super.sendEvent(e)
    }

    private func choose(_ item: QuickSearch.Item, reveal: Bool = false) {
        let query = search.query
        close()
        switch item {
        case .doc(let d): reveal ? DocActions.reveal(d) : AppModel.shared.open(d)
        case .hit(let h): reveal ? DocActions.reveal(h.doc) : AppModel.shared.open(h.doc, query: query, line: h.line)
        }
    }
}

@MainActor
final class QuickSearch: ObservableObject {
    enum Item: Identifiable {
        case doc(Doc), hit(ContentHit)
        var id: String { switch self { case .doc(let d): "d" + d.path; case .hit(let h): "h" + h.doc.path } }
        var doc: Doc { switch self { case .doc(let d): d; case .hit(let h): h.doc } }
    }
    struct Group: Identifiable { let title: String; let items: [Item]; var id: String { title } }

    @Published var query = "" { didSet { if query != oldValue { run() } } }
    @Published private(set) var groups: [Group] = []
    @Published private(set) var selectedID: String? { didSet { if selectedID != oldValue { preview.show(selected, query: query) } } }
    @Published var focus = 0
    private var generation = Generation()

    /// Lets a running scan notice that a newer query has replaced it.
    private final class Generation: @unchecked Sendable { private let lock = NSLock(); private var cancelled = false
        func cancel() { lock.withLock { cancelled = true } }
        var isCancelled: Bool { lock.withLock { cancelled } }
    }

    private var items: [Item] { groups.flatMap(\.items) }
    var selected: Item? { items.first { $0.id == selectedID } }

    let preview = Preview()

    func reset() { query = ""; run(); focus += 1; preview.restyle(); preview.show(selected, query: "") }
    func move(_ d: Int) {
        let all = items
        guard !all.isEmpty else { return }
        let i = all.firstIndex { $0.id == selectedID } ?? 0
        selectedID = all[min(max(i + d, 0), all.count - 1)].id
    }
    func hover(_ id: String) { selectedID = id }

    private func run() {
        generation.cancel()
        let token = Generation()
        generation = token
        let model = AppModel.shared
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty {
            let recent = Array(model.docs(in: .recent).filter { $0.path != model.current?.path }.prefix(6))
            let known = Set(recent.map(\.path))
            let fresh = model.snapshot.docs.filter { !known.contains($0.path) && $0.path != model.current?.path }.prefix(8)
            publish([Group(title: "最近阅读", items: recent.map(Item.doc)), Group(title: "最近更新", items: fresh.map(Item.doc))])
            return
        }
        let docs = model.snapshot.docs
        let names = NameSearch.search(q, docs: docs, keys: model.keys, limit: 8)
        let named = Group(title: "文档", items: names.map(Item.doc))
        publish([named] + groups.filter { $0.title == "正文" && !$0.items.isEmpty }, keep: false)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let hits = ContentSearch.search(q, docs: docs, limit: 30) { token.isCancelled }
            DispatchQueue.main.async { [weak self] in
                guard !token.isCancelled else { return }
                self?.publish([named, Group(title: "正文", items: hits.map(Item.hit))], keep: true)
            }
        }
    }

    private func publish(_ g: [Group], keep: Bool = false) {
        groups = g.filter { !$0.items.isEmpty }
        if !keep || selected == nil { selectedID = items.first?.id }
    }
}

/// A second, small reader that follows the selection. It never counts as reading: nothing is marked or remembered.
@MainActor
final class Preview {
    /// Made when the panel is opened for the first time: until then a web page of its own would only take up memory.
    private(set) var reader: WebReader?
    let box = ThemedView()
    private var token = 0
    private var style: (Theme, Typography)?
    private var waiting: (item: QuickSearch.Item, query: String)?

    init() { box.layer?.cornerRadius = 12; box.layer?.cornerCurve = .continuous; box.layer?.masksToBounds = true }

    func wake() {
        guard reader == nil else { return }
        let r = WebReader(), web = r.webView
        web.unregisterDraggedTypes()
        web.setAccessibilityLabel("预览")
        web.frame = box.bounds; web.autoresizingMask = [.width, .height]
        box.addSubview(web)
        reader = r
        restyle()
        if let w = waiting { waiting = nil; show(w.item, query: w.query) }
    }

    func restyle() {
        guard let reader else { return }
        let m = AppModel.shared
        var type = m.prefs.type
        type.size = 13; type.lineHeight = 1.65; type.measure = 560
        guard style?.0 != m.theme || style?.1 != type else { return }
        style = (m.theme, type)
        reader.setStyle(theme: m.theme, type: type, outline: false)
        reader.setOptions(breaks: m.prefs.keepLineBreaks, remoteImages: false)
    }

    func show(_ item: QuickSearch.Item?, query: String) {
        token += 1
        guard let item else { return }
        guard let reader else { waiting = (item, query); return }
        let token = token, doc = item.doc
        // Arrow keys held down should not render every document on the way.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.07) { [weak self] in
            guard self?.token == token else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                // The first pages are enough to recognise a document; a hit further down needs the whole text.
                let whole = if case .hit = item { true } else { doc.size < 300_000 }
                let data = whole ? try? Data(contentsOf: doc.url) : try? FileHandle(forReadingFrom: doc.url).read(upToCount: 60_000)
                let source = data.map(Markdown.decode) ?? ""
                DispatchQueue.main.async { [weak self] in
                    guard let self, token == self.token else { return }
                    var r = AppModel.shared.request(doc, source)
                    r.next = nil
                    if case .hit(let h) = item { r.query = query; r.line = h.line }
                    reader.show(r)
                }
            }
        }
    }
}

private struct PreviewPane: NSViewRepresentable {
    let preview: Preview
    func makeNSView(context: Context) -> NSView { preview.box }
    func updateNSView(_ v: NSView, context: Context) { (v as? ThemedView)?.color = Theme.color(AppModel.shared.theme.bg) }
}

struct QuickOpenView: View {
    @ObservedObject var search: QuickSearch
    @ObservedObject var model: AppModel
    let choose: (QuickSearch.Item) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let theme = model.theme
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .medium)).foregroundStyle(.secondary)
                TextField("标题、文件、项目或正文", text: $search.query)
                    .textFieldStyle(.plain).font(.system(size: 19)).focused($focused)
            }
            .padding(.horizontal, 20).frame(height: 58)
            Rectangle().fill(Color(hex: theme.line)).frame(height: 1)
            if search.groups.isEmpty {
                VStack(spacing: 6) {
                    Text(search.query.isEmpty ? "资料库还是空的" : "没有找到“\(search.query)”").font(Font(theme.titleFont(17, model.prefs.type))).foregroundStyle(Color(hex: theme.text))
                    if !search.query.isEmpty { Text("可以试试拼音首字母，或正文里的一个词").font(.system(size: 12.5)).foregroundStyle(Color(hex: theme.text3)) }
                }
                .frame(maxWidth: .infinity, minHeight: 130)
            } else {
                HStack(spacing: 0) {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 1) {
                                ForEach(search.groups) { g in
                                    Text(g.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(hex: theme.text3))
                                        .padding(.leading, 12).padding(.top, 12).padding(.bottom, 5)
                                    ForEach(g.items) { item in
                                        QuickRow(item: item, query: search.query, model: model, selected: item.id == search.selectedID)
                                            .id(item.id)
                                            .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
                                            .onTapGesture { choose(item) }
                                            .onContinuousHover { if case .active = $0, NSEvent.mouseMoved { search.hover(item.id) } }
                                    }
                                }
                            }
                            .padding(.horizontal, 8).padding(.bottom, 8)
                        }
                        .onChange(of: search.selectedID) { _, id in if let id { proxy.scrollTo(id) } }
                    }
                    .frame(width: 400)
                    PreviewPane(preview: search.preview).padding([.top, .trailing], 10).padding(.leading, 2)
                }
                .frame(height: QuickOpenPanel.size.height - 58 - 1 - 34)
                HStack(spacing: 16) {
                    hint("↑↓", "选择", theme); hint("↩", "打开", theme); hint("⌘↩", "在访达中显示", theme)
                    Spacer()
                }
                .padding(.horizontal, 20).frame(height: 34)
            }
        }
        .background(Color(hex: theme.raised).opacity(theme.isDark ? 0.72 : 0.80))
        .clipShape(.rect(cornerRadius: 20))
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .shadow(color: .black.opacity(theme.isDark ? 0.5 : 0.22), radius: 28, y: 14)
        .padding(QuickOpenPanel.margin)
        .frame(maxHeight: .infinity, alignment: .top)
        .tint(Color(hex: theme.accent))
        .onChange(of: search.focus, initial: true) { focused = true }
    }

    private func hint(_ key: String, _ what: String, _ theme: Theme) -> some View {
        HStack(spacing: 5) { Text(key).fontWeight(.semibold).foregroundStyle(Color(hex: theme.text2)); Text(what).foregroundStyle(Color(hex: theme.text3)) }.font(.system(size: 11))
    }
}

private struct QuickRow: View {
    let item: QuickSearch.Item, query: String
    @ObservedObject var model: AppModel
    let selected: Bool
    private var theme: Theme { model.theme }

    var body: some View {
        let d = item.doc
        HStack(spacing: 12) {
            Image(nsImage: CoverArt.thumbImage(d.kind, model.tint(d), theme, CGSize(width: 26, height: 34)))
            VStack(alignment: .leading, spacing: 2) {
                Text(marked(d.title)).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                switch item {
                case .doc: Text(place(d)).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                case .hit(let h): Text(marked(near(h.snippet))).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            if case .hit(let h) = item {
                Text([model.projectTitle(d), h.count > 1 ? "\(h.count) 处" : nil].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(.tertiary)
            } else {
                Text(RelativeDate.string(d.modified, short: true)).font(.system(size: 11)).monospacedDigit().foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 12).frame(height: 48)
        .background(selected ? Color(hex: theme.accent).opacity(theme.isDark ? 0.22 : 0.12) : .clear, in: .rect(cornerRadius: 11))
        .contentShape(Rectangle())
    }

    /// Where a document lives, in words: project, kind, then the path inside the project.
    private func place(_ d: Doc) -> String {
        guard let project = model.projectTitle(d) else { return d.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") }
        var name = d.fileName
        if let root = d.projectPath, d.path.hasPrefix(root + "/") { name = String(d.path.dropFirst(root.count + 1)) }
        return [project, d.kind == .document ? nil : d.kind.name, name].compactMap { $0 }.joined(separator: " · ")
    }

    /// Starts the snippet close to the match: the row is too short for what comes before it.
    private func near(_ s: String) -> String {
        guard let term = query.split(whereSeparator: \.isWhitespace).first, let r = s.range(of: String(term), options: .caseInsensitive) else { return s }
        let before = s.distance(from: s.startIndex, to: r.lowerBound)
        guard before > 12 else { return s }
        var i = s.index(r.lowerBound, offsetBy: -8)
        while i < r.lowerBound, s[i].isASCII, s[i].isLetter || s[i].isNumber, i > s.startIndex, s[s.index(before: i)].isLetter { i = s.index(after: i) }  // no half words
        return "…" + s[i...].trimmingCharacters(in: .whitespaces)
    }

    private func marked(_ s: String) -> AttributedString {
        var a = AttributedString(s)
        for term in query.split(whereSeparator: \.isWhitespace) {
            var from = a.startIndex
            while from < a.endIndex, let r = a[from...].range(of: String(term), options: .caseInsensitive) {
                a[r].foregroundColor = Color(hex: theme.accent)
                a[r].inlinePresentationIntent = .stronglyEmphasized
                from = r.upperBound
            }
        }
        return a
    }
}

extension NSEvent {
    /// Hover only follows a moving pointer, so arrow keys are not undone by a resting one.
    fileprivate static var mouseMoved: Bool { NSApp.currentEvent?.type == .mouseMoved }
}
extension Color { init(hex: UInt32) { self.init(nsColor: Theme.color(hex)) } }
