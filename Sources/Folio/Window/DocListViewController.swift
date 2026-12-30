import AppKit
import Combine
import SwiftUI
import FolioCore
import FolioReader

/// The middle pane. A plain NSTableView with hand-drawn cells: instant with thousands of documents.
@MainActor
final class DocListViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row: Equatable { case title, header(String), doc(Doc) }

    private let model: AppModel
    private let table = ListTable()
    private let scroll = NSScrollView()
    private var rows: [Row] = [.title]
    private var bag = Set<AnyCancellable>()
    private var syncing = false
    private lazy var empty: NSHostingView<EmptyNote> = { let v = NSHostingView(rootView: EmptyNote(model: model, note: nil)); v.isHidden = true; return v }()
    private(set) lazy var filterMenu: NSMenu = { let m = NSMenu(); m.delegate = filterBuilder; return m }()
    private lazy var filterBuilder = MenuBuilder { [weak self] in self?.filterItems() ?? [] }

    init(model: AppModel) { self.model = model; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = ThemedView()
        let column = NSTableColumn(identifier: .init("doc"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .regular
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.allowsEmptySelection = true
        table.floatsGroupRows = false
        table.setAccessibilityLabel("文档列表")
        table.onSpace = { [model] back in model.reader.scrollPage(back ? -1 : 1) }
        table.onReturn = { [model, weak self] in self?.view.window?.makeFirstResponder(model.reader.webView) }
        let menu = NSMenu()
        menu.delegate = rowMenu
        table.menu = menu
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        empty.translatesAutoresizingMaskIntoConstraints = false
        empty.sizingOptions = [.intrinsicContentSize]
        root.addSubview(scroll)
        root.addSubview(empty)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: root.topAnchor), scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            empty.leadingAnchor.constraint(equalTo: root.leadingAnchor), empty.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            empty.centerYAnchor.constraint(equalTo: root.centerYAnchor, constant: -30),
        ])
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let scope = Publishers.CombineLatest4(model.$collection, model.$kind, model.$sort, model.$snapshot.map { $0.docs })
        scope.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.rebuild() }.store(in: &bag)
        model.$favorites.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in if self?.model.collection == .favorites { self?.rebuild() } }.store(in: &bag)
        model.$collection.removeDuplicates().dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.scrollToTop() }.store(in: &bag)
        model.$current.map { $0?.path }.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] path in
            guard let self else { return }
            // A document read for the first time joins 最近阅读 at once; known ones keep their place under the pointer.
            if self.model.collection == .recent, !self.rows.contains(where: { if case .doc(let d) = $0 { d.path == path } else { false } }) { self.rebuild() }
            self.syncSelection(reveal: true)
        }.store(in: &bag)
        model.arrived.receive(on: DispatchQueue.main).sink { [weak self] in self?.syncSelection(reveal: true) }.store(in: &bag)
        model.$unread.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.refreshVisible() }.store(in: &bag)
        Publishers.CombineLatest3(model.$theme, model.$tints, model.$prefs.map(\.type.face).removeDuplicates()).receive(on: DispatchQueue.main).sink { [weak self] t, _, _ in
            guard let self else { return }
            (self.view as? ThemedView)?.color = Theme.color(t.list)
            self.refreshVisible()
        }.store(in: &bag)
        // "12 分钟前" has to keep moving.
        Timer.publish(every: 60, tolerance: 20, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            if self?.view.window?.occlusionState.contains(.visible) == true { self?.refreshVisible() }
        }.store(in: &bag)
    }

    // MARK: Data

    private func rebuild() {
        guard model.collection != .today else { return }
        var docs = model.docs(in: model.collection)
        if let k = model.kind { docs = docs.filter { $0.kind == k } }
        var next: [Row] = [.title]
        let dated: ((Doc) -> Date)?
        switch model.sort {
        case _ where model.collection == .recent: dated = { [model] in model.lastOpened($0) ?? $0.modified }
        case .modified: dated = \.modified
        case .created: docs.sort { $0.created > $1.created }; dated = \.created
        case .title: docs.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }; dated = nil
        }
        var last = ""
        let sections = DateSections()
        for d in docs {
            if let dated { let s = sections.name(dated(d)); if s != last { next.append(.header(s)); last = s } }
            next.append(.doc(d))
        }
        say(docs.isEmpty && model.snapshot.isComplete ? emptyNote : nil)
        if docs.isEmpty, !model.snapshot.isComplete {
            // Only worth saying when it takes noticeably long, that is, while macOS waits for an answer.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, !self.model.snapshot.isComplete, self.rows.count <= 1 else { return }
                self.say(self.emptyNote)
            }
        }
        guard next != rows else { refreshVisible(); return }
        rows = next
        syncing = true
        table.reloadData()
        syncing = false
        syncSelection(reveal: false)
    }

    private func say(_ note: EmptyNote.Note?) { if note == nil, empty.isHidden { return }; empty.rootView = EmptyNote(model: model, note: note); empty.isHidden = note == nil }
    private func denied(_ path: String) -> Bool {
        if let d = opendir(path) { closedir(d); return false }
        return errno == EPERM || errno == EACCES
    }

    private var emptyNote: EmptyNote.Note {
        let refused = EmptyNote.Note("lock", "没有权限读取", "打开“系统设置 › 隐私与安全性 › 文件与文件夹”，允许 Folio 访问")
        if let k = model.kind { return .init(k.symbol, "没有“\(k.name)”", "这里没有这一类的文档", button: ("显示全部类型", { [model] in model.kind = nil })) }
        if !model.snapshot.isComplete { return .init("hourglass", "正在整理资料库", "如果系统询问能否访问“文稿”，请点“允许”") }
        switch model.collection {
        case .unread: return .init("checkmark.circle", "都读过了", "agent 写出新文档时，会先出现在这里")
        case .favorites: return .init("star", "还没有收藏", "读到想留下的文档，按 ⌘D")
        case .recent: return .init("clock", "还没有读过的", "打开过的文档会按时间排在这里")
        case .all where model.roots.contains(where: denied): return refused
        case .folder(let path) where denied(path): return refused
        default: return .init("doc.text", "没有 Markdown", "把文件夹拖进窗口，就能加入资料库")
        }
    }

    private func syncSelection(reveal: Bool) {
        let path = model.current?.path
        let i = rows.firstIndex { if case .doc(let d) = $0 { d.path == path } else { false } }
        syncing = true
        if let i { if table.selectedRow != i { table.selectRowIndexes([i], byExtendingSelection: false) }; if reveal { show(row: i) } }
        else { table.deselectAll(nil) }
        syncing = false
    }
    /// A row in sight stays where it is; one from far away comes to the middle, with its neighbours around it.
    private func show(row i: Int) {
        let clip = scroll.contentView, row = table.rect(ofRow: i), top = scroll.contentInsets.top, height = clip.bounds.height - top - scroll.contentInsets.bottom
        let room = NSRect(x: row.minX, y: clip.bounds.minY + top, width: row.width, height: height)
        if room.contains(row) { return }
        if room.intersects(row) || height < row.height { table.scrollRowToVisible(i); return }
        let last = max(-top, table.frame.height - clip.bounds.height + scroll.contentInsets.bottom)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(max(row.midY - height / 2 - top, -top), last).rounded()))
        scroll.reflectScrolledClipView(clip)
    }
    private func scrollToTop() { table.scrollRowToVisible(0); scroll.contentView.scroll(to: NSPoint(x: 0, y: -scroll.contentInsets.top)); scroll.reflectScrolledClipView(scroll.contentView) }

    private func refreshVisible() {
        table.enumerateAvailableRowViews { row, i in
            row.needsDisplay = true
            if let v = row.view(atColumn: 0) as? NSView, i < rows.count { configure(v, rows[i]) }
        }
    }

    // MARK: Table

    func numberOfRows(in t: NSTableView) -> Int { rows.count }
    func tableView(_ t: NSTableView, heightOfRow r: Int) -> CGFloat {
        switch rows[r] {
        case .title: 66
        case .header: 34
        case .doc: 78
        }
    }
    func tableView(_ t: NSTableView, shouldSelectRow r: Int) -> Bool { if case .doc = rows[r] { true } else { false } }
    func tableView(_ t: NSTableView, rowViewForRow r: Int) -> NSTableRowView? { DocRowView() }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row r: Int) -> NSView? {
        let id: String, v: NSView
        switch rows[r] {
        case .title: id = "title"; v = t.makeView(withIdentifier: .init(id), owner: nil) ?? ListTitleView()
        case .header: id = "header"; v = t.makeView(withIdentifier: .init(id), owner: nil) ?? ListHeaderView()
        case .doc: id = "doc"; v = t.makeView(withIdentifier: .init(id), owner: nil) ?? DocCellView()
        }
        v.identifier = .init(id)
        configure(v, rows[r])
        return v
    }
    private func configure(_ v: NSView, _ row: Row) {
        let theme = model.theme
        switch row {
        case .title:
            let docs = rows.compactMap { if case .doc(let d) = $0 { d } else { nil } }
            var tint: Tint?, parts = [model.kind?.name, docs.isEmpty ? nil : "\(docs.count) 篇"].compactMap { $0 }
            if case .project(let path, _) = model.collection {
                tint = model.tint(path: path)
                let by = Set(docs.compactMap(\.agent)); parts += Agent.all.filter { by.contains($0.id) }.map(\.name)
            }
            (v as? ListTitleView)?.set(title: model.title(of: model.collection), detail: parts.joined(separator: " · "), tint: tint, theme: theme, type: model.prefs.type)
        case .header(let s): (v as? ListHeaderView)?.set(s, theme: theme)
        case .doc(let d):
            let date = model.collection == .recent ? (model.lastOpened(d) ?? d.modified) : model.sort == .created ? d.created : d.modified
            let inside = if case .project = model.collection { true } else { false }
            (v as? DocCellView)?.set(d, date: date, unread: model.unread.contains(d.path), project: inside ? nil : model.projectTitle(d), tint: model.tint(d), theme: theme)
        }
    }

    func tableViewSelectionDidChange(_ n: Notification) {
        guard !syncing, table.selectedRow >= 0, case .doc(let d) = rows[table.selectedRow] else { return }
        model.open(d, stay: true)   // a row may outlive what brought it here, such as being unread
    }

    // MARK: Menus

    private lazy var rowMenu = MenuBuilder { [weak self] in
        guard let self, self.table.clickedRow >= 0, case .doc(let d) = self.rows[self.table.clickedRow] else { return [] }
        return DocActions.menu(for: d)
    }

    private func filterItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = [.sectionHeader(title: "排序")]
        for s in SortOrder.allCases {
            let i = DocActions.item(s.name, nil) { [model] in model.sort = s }
            i.state = model.sort == s ? .on : .off
            items.append(i)
        }
        items += [.separator(), .sectionHeader(title: "类型")]
        let all = DocActions.item("全部", nil) { [model] in model.kind = nil }
        all.state = model.kind == nil ? .on : .off
        items.append(all)
        let counts = Dictionary(grouping: model.docs(in: model.collection), by: \.kind).mapValues(\.count)
        for k in DocKind.allCases where (counts[k] ?? 0) > 0 || model.kind == k {
            let i = DocActions.item(k.name, k.symbol) { [model] in model.kind = model.kind == k ? nil : k }
            i.state = model.kind == k ? .on : .off
            i.badge = NSMenuItemBadge(count: counts[k] ?? 0)
            items.append(i)
        }
        items += [.separator(), DocActions.item("全部标记为已读", "checkmark.circle") { [model] in model.markAllRead(model.docs(in: model.collection)) }]
        return items
    }
}

/// 今天 / 昨天 / 本周 / 本月 / 11月 / 2025年
private struct DateSections {
    private let cal = Calendar.current, now = Date()
    func name(_ d: Date) -> String {
        if cal.isDateInToday(d) || d > now { return "今天" }
        if cal.isDateInYesterday(d) { return "昨天" }
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: now)).day ?? 0
        if days < 7 { return "过去 7 天" }
        if days < 30 { return "过去 30 天" }
        let c = cal.dateComponents([.year, .month], from: d)
        return c.year == cal.component(.year, from: now) ? "\(c.month!)月" : "\(c.year!)年"
    }
}

// MARK: - Views

final class ThemedView: NSView {
    var color: NSColor = .clear { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = color.cgColor }
    override func makeBackingLayer() -> CALayer { CALayer() }
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError() }
}

final class ListTable: NSTableView {
    var onSpace: ((Bool) -> Void)?, onReturn: (() -> Void)?
    override func keyDown(with e: NSEvent) {
        switch e.charactersIgnoringModifiers {
        case " ": onSpace?(e.modifierFlags.contains(.shift))
        case "\r": onReturn?()
        default: super.keyDown(with: e)
        }
    }
}

private final class DocRowView: NSTableRowView {
    override var isEmphasized: Bool { get { true } set {} }
    override func drawSelection(in dirty: NSRect) {
        Theme.color(AppModel.shared.theme.selectedRow).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 1), xRadius: 10, yRadius: 10).fill()
    }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

private func label(_ size: CGFloat, _ weight: NSFont.Weight = .regular, lines: Int = 1) -> NSTextField {
    let f = NSTextField(labelWithString: "")
    f.font = .systemFont(ofSize: size, weight: weight)
    f.maximumNumberOfLines = lines
    f.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
    f.cell?.truncatesLastVisibleLine = true
    f.allowsDefaultTighteningForTruncation = false
    return f
}

private final class ListTitleView: NSView {
    private let title = label(20, .bold), detail = label(12)
    private var tint: Tint?, theme = Theme.all[0]
    override init(frame: NSRect) { super.init(frame: frame); addSubview(title); addSubview(detail) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    func set(title t: String, detail d: String, tint: Tint?, theme: Theme, type: Typography) {
        title.stringValue = t; detail.stringValue = d
        title.font = theme.titleFont(20, type)
        title.textColor = Theme.color(theme.text); detail.textColor = Theme.color(theme.text3)
        self.tint = tint; self.theme = theme
        needsLayout = true; needsDisplay = true
    }
    private var tile: NSRect { NSRect(x: 20, y: 12, width: 38, height: 38) }
    override func draw(_ dirty: NSRect) {
        if let tint, let c = NSGraphicsContext.current?.cgContext { CoverArt.tile(title.stringValue, tint, theme, in: tile, c) }
    }
    override func layout() {
        super.layout()
        let x: CGFloat = tint == nil ? 18 : tile.maxX + 10
        title.frame = NSRect(x: x, y: 8, width: bounds.width - x - 18, height: 28)
        detail.frame = NSRect(x: x, y: 36, width: bounds.width - x - 18, height: 16)
    }
}

private final class ListHeaderView: NSView {
    private let text = label(11, .semibold)
    override init(frame: NSRect) { super.init(frame: frame); addSubview(text) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    func set(_ s: String, theme: Theme) { text.stringValue = s; text.textColor = Theme.color(theme.text3) }
    override func layout() { super.layout(); text.frame = NSRect(x: 20, y: 13, width: bounds.width - 40, height: 15) }
}

/// A small cover, the title, what it is about, where it belongs.
private final class DocCellView: NSView {
    private let title = label(13.5, .semibold, lines: 2), time = label(11), excerpt = label(12), meta = label(11)
    private let dot = CALayer(), agent = CALayer()
    private var kind = DocKind.document, tint = Tint.none, theme = Theme.all[0]
    private static let spacing: NSParagraphStyle = { let p = NSMutableParagraphStyle(); p.lineSpacing = 1; p.lineBreakMode = .byWordWrapping; return p }()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        [title, time, excerpt, meta].forEach(addSubview)
        time.alignment = .right
        [dot, agent].forEach { layer?.addSublayer($0); $0.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull()] }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func set(_ d: Doc, date: Date, unread: Bool, project: String?, tint: Tint, theme: Theme) {
        title.attributedStringValue = NSAttributedString(string: d.title, attributes: [
            .font: NSFont.systemFont(ofSize: 13.5, weight: .semibold), .foregroundColor: Theme.color(theme.text), .paragraphStyle: DocCellView.spacing,
        ])
        time.stringValue = RelativeDate.string(date, short: true)
        time.textColor = Theme.color(theme.text3)
        excerpt.stringValue = d.excerpt
        excerpt.textColor = Theme.color(theme.text2)
        var parts = [project, d.kind == .document ? nil : d.kind.name].compactMap { $0 }
        if !d.fileName.hasPrefix(d.title), parts.count < 2 { parts.append(d.fileName) }
        meta.stringValue = parts.joined(separator: " · ")
        meta.textColor = Theme.color(theme.text3)
        dot.isHidden = !unread
        dot.backgroundColor = Theme.color(theme.accent).cgColor
        let a = Agent.find(d.agent)
        agent.isHidden = a == nil
        agent.backgroundColor = a.map { Theme.color($0.color).cgColor }
        kind = d.kind; self.tint = tint; self.theme = theme
        toolTip = d.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        setAccessibilityLabel("\(d.title)，\(parts.joined(separator: "，"))\(unread ? "，未读" : "")")
        needsLayout = true; needsDisplay = true
    }

    private var cover: NSRect { NSRect(x: 20, y: 12, width: 40, height: 54) }
    override func draw(_ dirty: NSRect) { if let c = NSGraphicsContext.current?.cgContext { CoverArt.thumb(kind, tint, theme, in: cover, c) } }

    override func layout() {
        super.layout()
        let x = cover.maxX + 12, w = bounds.width - x - 18
        // A long title takes the place of the excerpt.
        let long = (title.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: w + 4, height: 100)).height ?? 0) > 24
        title.frame = NSRect(x: x - 2, y: long ? 10 : 12, width: w + 4, height: long ? 36 : 18)
        excerpt.isHidden = long || excerpt.stringValue.isEmpty
        excerpt.frame = NSRect(x: x - 2, y: 31, width: w + 4, height: 16)
        let y: CGFloat = excerpt.isHidden && !long ? 34 : 51, tw = ceil(time.cell?.cellSize.width ?? 0) + 4
        let mark: CGFloat = agent.isHidden ? 0 : 11
        agent.frame = CGRect(x: x, y: y + 4.5, width: 6, height: 6); agent.cornerRadius = 3
        meta.frame = NSRect(x: x - 2 + mark, y: y, width: w - mark - tw - 4, height: 15)
        time.frame = NSRect(x: bounds.width - 18 - tw + 2, y: y, width: tw, height: 15)
        dot.frame = CGRect(x: 9, y: cover.midY - 3, width: 6, height: 6); dot.cornerRadius = 3
    }
}

/// What an empty list says: what belongs here and how it gets here.
struct EmptyNote: View {
    struct Note { let symbol: String, title: String, text: String, button: (String, () -> Void)?
        init(_ symbol: String, _ title: String, _ text: String, button: (String, () -> Void)? = nil) { self.symbol = symbol; self.title = title; self.text = text; self.button = button }
    }
    let model: AppModel
    let note: Note?
    // Nearly always empty: then it follows nothing.
    var body: some View { if let note { Words(model: model, note: note) } }

    private struct Words: View {
        @ObservedObject var model: AppModel
        let note: Note
        var body: some View {
            let theme = model.theme
            VStack(spacing: 0) {
                Image(systemName: note.symbol).font(.system(size: 22, weight: .light)).foregroundStyle(Color(hex: theme.accent))
                    .frame(width: 60, height: 60).background(Color(hex: theme.accent).opacity(0.10), in: .circle)
                Text(note.title).font(Font(theme.titleFont(17, model.prefs.type))).foregroundStyle(Color(hex: theme.text)).padding(.top, 16)
                Text(note.text).font(.system(size: 12.5)).lineSpacing(4).foregroundStyle(Color(hex: theme.text2)).multilineTextAlignment(.center).padding(.top, 6)
                if let b = note.button { Button(b.0, action: b.1).buttonStyle(.link).font(.system(size: 12.5)).tint(Color(hex: theme.accent)).padding(.top, 12) }
            }
            .frame(maxWidth: 220).frame(maxWidth: .infinity).padding(.horizontal, 16)
            .accessibilityElement(children: .contain)
        }
    }
}
