import AppKit
import SwiftUI
import FolioCore
import FolioReader

/// ⌘K. Names first (titles, files, projects, pinyin), then text inside the documents.
@MainActor
final class QuickOpenPanel: NSPanel {
    static let shared = QuickOpenPanel()
    private let search = QuickSearch()
    /// Room around the card for its shadow.
    static let margin: CGFloat = 48

    private init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 640 + Self.margin * 2, height: 480 + Self.margin * 2), styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: true)
        isFloatingPanel = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false  // losing key status closes it (see resignKey)
        animationBehavior = .utilityWindow
        contentView = NSHostingView(rootView: QuickOpenView(search: search, model: .shared, choose: { [weak self] in self?.choose($0) }))
    }
    override var canBecomeKey: Bool { true }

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
    @Published private(set) var selectedID: String?
    @Published var focus = 0
    private var generation = Generation()

    /// Lets a running scan notice that a newer query has replaced it.
    private final class Generation: @unchecked Sendable { private let lock = NSLock(); private var cancelled = false
        func cancel() { lock.withLock { cancelled = true } }
        var isCancelled: Bool { lock.withLock { cancelled } }
    }

    private var items: [Item] { groups.flatMap(\.items) }
    var selected: Item? { items.first { $0.id == selectedID } }

    func reset() { query = ""; run(); focus += 1 }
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
                Text(search.query.isEmpty ? "资料库还是空的" : "没有找到“\(search.query)”")
                    .font(.system(size: 13)).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 90)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(search.groups) { g in
                                Text(g.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                                    .padding(.leading, 12).padding(.top, 10).padding(.bottom, 5)
                                ForEach(g.items) { item in
                                    QuickRow(item: item, query: search.query, theme: theme, selected: item.id == search.selectedID)
                                        .id(item.id)
                                        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
                                        .onTapGesture { choose(item) }
                                        .onContinuousHover { if case .active = $0, NSEvent.mouseMoved { search.hover(item.id) } }
                                }
                            }
                        }
                        .padding(.horizontal, 8).padding(.bottom, 8)
                    }
                    .frame(maxHeight: 420).fixedSize(horizontal: false, vertical: true)
                    .onChange(of: search.selectedID) { _, id in if let id { proxy.scrollTo(id) } }
                }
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
}

private struct QuickRow: View {
    let item: QuickSearch.Item, query: String, theme: Theme, selected: Bool

    var body: some View {
        let d = item.doc
        HStack(spacing: 11) {
            Group {
                if let a = Agent.find(d.agent) { AgentGlyph(agent: a, size: 14) }
                else { Image(systemName: d.kind.symbol).font(.system(size: 13)).foregroundStyle(.secondary) }
            }
            .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(marked(d.title)).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                switch item {
                case .doc: Text(place(d)).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                case .hit(let h): Text(marked(h.snippet)).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            if case .hit(let h) = item {
                Text([d.project, h.count > 1 ? "\(h.count) 处" : nil].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(.tertiary)
            } else {
                Text(RelativeDate.string(d.modified, short: true)).font(.system(size: 11)).monospacedDigit().foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 12).frame(height: 46)
        .background(selected ? Color(hex: theme.accent).opacity(theme.isDark ? 0.22 : 0.12) : .clear, in: .rect(cornerRadius: 11))
        .contentShape(Rectangle())
    }

    /// Where a document lives, in words: project, kind, then the path inside the project.
    private func place(_ d: Doc) -> String {
        guard let project = d.project else { return d.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") }
        var name = d.fileName
        if let root = d.projectPath, d.path.hasPrefix(root + "/") { name = String(d.path.dropFirst(root.count + 1)) }
        return [project, d.kind == .document ? nil : d.kind.name, name].compactMap { $0 }.joined(separator: " · ")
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
