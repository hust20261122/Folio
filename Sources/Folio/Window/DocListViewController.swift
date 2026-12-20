import AppKit
import Combine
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
    private var emptyLabel = NSTextField(labelWithString: "")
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
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.alignment = .center
        root.addSubview(scroll)
        root.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: root.topAnchor), scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor), emptyLabel.centerYAnchor.constraint(equalTo: root.centerYAnchor, constant: -20),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 24),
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
        model.$unread.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.refreshVisible() }.store(in: &bag)
        model.$theme.receive(on: DispatchQueue.main).sink { [weak self] t in
            guard let self else { return }
            (self.view as? ThemedView)?.color = Theme.color(t.list)
            self.emptyLabel.textColor = Theme.color(t.text3)
            self.refreshVisible()
        }.store(in: &bag)
        // "12 分钟前" has to keep moving.
        Timer.publish(every: 60, tolerance: 20, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            if self?.view.window?.occlusionState.contains(.visible) == true { self?.refreshVisible() }
        }.store(in: &bag)
    }

    // MARK: Data

    private func rebuild() {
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
        emptyLabel.stringValue = docs.isEmpty && model.snapshot.isComplete ? emptyText : ""
        if docs.isEmpty, !model.snapshot.isComplete {
            // Only worth saying when it takes noticeably long, that is, while macOS waits for an answer.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, !self.model.snapshot.isComplete, self.rows.count <= 1 else { return }
                self.emptyLabel.stringValue = self.emptyText
            }
        }
        guard next != rows else { refreshVisible(); return }
        rows = next
        syncing = true
        table.reloadData()
        syncing = false
        syncSelection(reveal: false)
    }

    private static let deniedText = "没有权限读取这个文件夹\n\n打开“系统设置 › 隐私与安全性 ›\n文件与文件夹”，允许 Folio 访问"
    private func denied(_ path: String) -> Bool {
        if let d = opendir(path) { closedir(d); return false }
        return errno == EPERM || errno == EACCES
    }

    private var emptyText: String {
        if model.kind != nil { return "这里没有“\(model.kind!.name)”类的文档" }
        if !model.snapshot.isComplete { return "正在整理资料库…\n\n如果系统询问能否访问“文稿”，\n请点“允许”" }
        switch model.collection {
        case .unread: return "没有新的产出，都读过了"
        case .favorites: return "按 ⌘D 收藏正在读的文档"
        case .recent: return "读过的文档会出现在这里"
        case .all where model.roots.contains(where: denied): return Self.deniedText
        case .folder(let path) where denied(path): return Self.deniedText
        default: return "这里没有 Markdown 文档"
        }
    }

    private func syncSelection(reveal: Bool) {
        let path = model.current?.path
        let i = rows.firstIndex { if case .doc(let d) = $0 { d.path == path } else { false } }
        syncing = true
        if let i { if table.selectedRow != i { table.selectRowIndexes([i], byExtendingSelection: false) }; if reveal { table.scrollRowToVisible(i) } }
        else { table.deselectAll(nil) }
        syncing = false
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
        case .title: 54
        case .header: 32
        case .doc(let d): d.excerpt.isEmpty ? 56 : d.hasShortExcerpt ? 74 : 92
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
            let n = rows.reduce(0) { if case .doc = $1 { $0 + 1 } else { $0 } }
            (v as? ListTitleView)?.set(title: model.title(of: model.collection), detail: (model.kind.map { $0.name + " · " } ?? "") + "\(n) 篇", theme: theme)
        case .header(let s): (v as? ListHeaderView)?.set(s, theme: theme)
        case .doc(let d):
            let date = model.collection == .recent ? (model.lastOpened(d) ?? d.modified) : model.sort == .created ? d.created : d.modified
            (v as? DocCellView)?.set(d, date: date, unread: model.unread.contains(d.path), theme: theme)
        }
    }

    func tableViewSelectionDidChange(_ n: Notification) {
        guard !syncing, table.selectedRow >= 0, case .doc(let d) = rows[table.selectedRow] else { return }
        model.open(d)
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
    override init(frame: NSRect) { super.init(frame: frame); addSubview(title); addSubview(detail) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    func set(title t: String, detail d: String, theme: Theme) {
        title.stringValue = t; detail.stringValue = d
        title.textColor = Theme.color(theme.text); detail.textColor = Theme.color(theme.text3)
        needsLayout = true
    }
    override func layout() {
        super.layout()
        let dw = ceil(detail.cell?.cellSize.width ?? 0) + 4
        let tw = min(ceil(title.cell?.cellSize.width ?? 0) + 4, bounds.width - 36 - dw - 8)
        title.frame = NSRect(x: 18, y: 10, width: tw, height: 26)
        detail.frame = NSRect(x: 18 + tw + 6, y: 17, width: dw, height: 16)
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

private extension Doc {
    /// Fits on one line even in the narrowest list. An estimate is enough and keeps row heights free of text layout.
    var hasShortExcerpt: Bool {
        var w: CGFloat = 0
        for c in excerpt.unicodeScalars { w += c.value < 0x2E80 ? 7 : 12; if w > 224 { return false } }
        return true
    }
}

private final class DocCellView: NSView {
    private let title = label(13.5, .semibold), time = label(11), excerpt = label(12, lines: 2), meta = label(11)
    private let dot = CALayer(), agent = CALayer()
    private var short = false
    private static let spacing: NSParagraphStyle = { let p = NSMutableParagraphStyle(); p.lineSpacing = 2; p.lineBreakMode = .byWordWrapping; return p }()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        [title, time, excerpt, meta].forEach(addSubview)
        time.alignment = .right
        [dot, agent].forEach { layer?.addSublayer($0); $0.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull()] }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func set(_ d: Doc, date: Date, unread: Bool, theme: Theme) {
        title.stringValue = d.title
        title.textColor = Theme.color(theme.text)
        time.stringValue = RelativeDate.string(date, short: true)
        time.textColor = Theme.color(theme.text3)
        excerpt.isHidden = d.excerpt.isEmpty
        short = d.hasShortExcerpt
        excerpt.attributedStringValue = NSAttributedString(string: d.excerpt, attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: Theme.color(theme.text2), .paragraphStyle: DocCellView.spacing,
        ])
        var parts: [String] = []
        if let p = d.project { parts.append(p) }
        if d.kind != .document { parts.append(d.kind.name) }
        if !d.fileName.hasPrefix(d.title) { parts.append(d.fileName) }
        meta.stringValue = parts.joined(separator: " · ")
        meta.textColor = Theme.color(theme.text3)
        dot.isHidden = !unread
        dot.backgroundColor = Theme.color(theme.accent).cgColor
        let a = Agent.find(d.agent)
        agent.isHidden = a == nil
        agent.backgroundColor = a.map { Theme.color($0.color).cgColor }
        toolTip = d.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        setAccessibilityLabel("\(d.title)，\(parts.joined(separator: "，"))\(unread ? "，未读" : "")")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let x: CGFloat = 20, w = bounds.width - 40
        let tw = ceil(time.cell?.cellSize.width ?? 0) + 4
        time.frame = NSRect(x: x + w - tw, y: 12, width: tw, height: 15)
        title.frame = NSRect(x: x - 2, y: 10, width: w - tw - 8, height: 18)
        var y: CGFloat = 31
        if !excerpt.isHidden { excerpt.frame = NSRect(x: x - 2, y: y, width: w + 4, height: short ? 16 : 34); y += short ? 19 : 37 }
        let hasAgent = !agent.isHidden
        agent.frame = CGRect(x: x, y: y + 4.5, width: 6, height: 6); agent.cornerRadius = 3
        meta.frame = NSRect(x: x - 2 + (hasAgent ? 12 : 0), y: y, width: w - (hasAgent ? 12 : 0), height: 15)
        dot.frame = CGRect(x: 10, y: 16, width: 6, height: 6); dot.cornerRadius = 3
    }
}
