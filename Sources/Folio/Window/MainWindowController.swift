import AppKit
import Combine
import SwiftUI
import FolioCore
import FolioReader

@MainActor
final class MainWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate {
    let reader: ReaderViewController
    let list: DocListViewController
    private let model: AppModel
    private let split = FolioSplit()
    private var sidebarItem, listItem, readerItem: NSSplitViewItem
    private var bag = Set<AnyCancellable>()
    private weak var starItem: NSToolbarItem?

    init(model: AppModel) {
        self.model = model
        reader = ReaderViewController(model: model)
        list = DocListViewController(model: model)
        let sidebar = NSHostingController(rootView: SidebarView(model: model))
        sidebar.sizingOptions = []
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        listItem = NSSplitViewItem(contentListWithViewController: list)
        readerItem = NSSplitViewItem(viewController: reader)

        let window = FolioWindow(contentRect: NSRect(x: 0, y: 0, width: 1360, height: 880),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init(window: window)

        sidebarItem.minimumThickness = 196; sidebarItem.maximumThickness = 320; sidebarItem.preferredThicknessFraction = 0.16
        listItem.minimumThickness = 264; listItem.maximumThickness = 440; listItem.preferredThicknessFraction = 0.22
        listItem.canCollapse = true; listItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        readerItem.minimumThickness = 420
        [sidebarItem, listItem, readerItem].forEach(split.addSplitViewItem)
        split.leaveFocusMode = { [weak self] in
            guard let self, self.isFocusMode else { return false }
            self.toggleFocusMode()
            return true
        }
        split.splitView.autosaveName = "FolioSplit"
        split.splitView.isVertical = true

        window.contentViewController = split
        window.title = "Folio"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 560, height: 420)
        window.delegate = self
        window.collectionBehavior = [.fullScreenPrimary]
        window.setContentSize(NSSize(width: 1360, height: 880))
        window.center()
        let restored = window.setFrameUsingName("FolioMain")
        window.setFrameAutosaveName("FolioMain")
        if !restored {
            window.layoutIfNeeded()
            split.splitView.setPosition(224, ofDividerAt: 0)
            split.splitView.setPosition(224 + 316, ofDividerAt: 1)
        }

        let toolbar = NSToolbar(identifier: "FolioToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        listItem.publisher(for: \.isCollapsed).sink { [weak self] hidden in
            let items = self?.window?.toolbar?.items ?? []
            for i in items where [ID.filter, ID.listSeparator].contains(i.itemIdentifier) { i.isHidden = hidden }
            items.first { $0.itemIdentifier == .flexibleSpace }?.isHidden = hidden  // what follows moves up to the sidebar
        }.store(in: &bag)
        // 今日 and shelves with a single document have no list.
        listItem.isCollapsed = true
        Publishers.CombineLatest(model.$collection, model.$snapshot).map { [model] _ in model }.receive(on: DispatchQueue.main)
            .map(\.needsList).removeDuplicates().sink { [weak self] wanted in
                guard let self, self.listItem.isCollapsed == wanted, !(wanted && self.focused) else { return }
                self.listItem.isCollapsed = !wanted
            }.store(in: &bag)
        // Choosing a shelf only makes sense with the panes in view (a folder dropped in focus mode, for example).
        model.$collection.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in if let self, self.focused { self.toggleFocusMode() } }.store(in: &bag)

        model.$theme.sink { [weak window] t in
            window?.appearance = NSAppearance(named: t.isDark ? .darkAqua : .aqua)
            window?.backgroundColor = Theme.color(t.bg)
        }.store(in: &bag)
        Publishers.CombineLatest(model.$current, model.$isHome).sink { [weak window] d, home in
            window?.title = home ? "今日" : d?.title ?? "Folio"
            window?.representedURL = nil
        }.store(in: &bag)
        Publishers.CombineLatest4(model.$current, model.$favorites, model.$canGoBack, model.$isHome).receive(on: DispatchQueue.main).sink { [weak self] _ in self?.refreshToolbar() }.store(in: &bag)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Focus mode

    private var focused = false
    /// Hiding the sidebar where there is no list amounts to the same thing.
    var isFocusMode: Bool { sidebarItem.isCollapsed && listItem.isCollapsed }
    func toggleFocusMode() {
        let on = !isFocusMode, hideList = on || !model.needsList
        focused = on
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0.22
            c.allowsImplicitAnimation = true
            sidebarItem.animator().isCollapsed = on
            listItem.animator().isCollapsed = hideList
        }
        if on { window?.makeFirstResponder(model.reader.webView) }
    }

    // MARK: Toolbar

    private enum ID {
        static let filter = NSToolbarItem.Identifier("filter"), listSeparator = NSToolbarItem.Identifier("listSeparator")
        static let nav = NSToolbarItem.Identifier("nav"), crumb = NSToolbarItem.Identifier("crumb"), search = NSToolbarItem.Identifier("search")
        static let appearance = NSToolbarItem.Identifier("appearance"), star = NSToolbarItem.Identifier("star"), more = NSToolbarItem.Identifier("more")
    }
    func toolbarDefaultItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, ID.filter, ID.listSeparator, ID.nav, ID.crumb, .flexibleSpace, ID.search, ID.appearance, ID.star, ID.more]
    }
    func toolbarAllowedItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(t) }

    func toolbar(_ t: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        func button(_ label: String, _ symbol: String, _ action: Selector, tip: String) -> NSToolbarItem {
            let i = NSToolbarItem(itemIdentifier: id)
            i.label = label; i.toolTip = tip; i.isBordered = true
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            i.target = self; i.action = action
            return i
        }
        switch id {
        case ID.listSeparator: return NSTrackingSeparatorToolbarItem(identifier: id, splitView: split.splitView, dividerIndex: 1)
        case ID.filter:
            let i = NSMenuToolbarItem(itemIdentifier: id)
            i.label = "排序与筛选"; i.toolTip = "排序与筛选"; i.showsIndicator = false
            i.image = NSImage(systemSymbolName: "line.3.horizontal.decrease", accessibilityDescription: "排序与筛选")
            i.menu = list.filterMenu
            return i
        case ID.nav:
            let g = NSToolbarItemGroup(itemIdentifier: id, images: [
                NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: "后退")!, NSImage(systemSymbolName: "chevron.forward", accessibilityDescription: "前进")!,
            ], selectionMode: .momentary, labels: ["后退", "前进"], target: self, action: #selector(navigate(_:)))
            g.label = "前往"
            g.isNavigational = false
            return g
        case ID.crumb:
            let i = NSToolbarItem(itemIdentifier: id)
            i.label = "位置"
            let host = NSHostingView(rootView: BreadcrumbView(model: model))
            host.sizingOptions = [.intrinsicContentSize]
            host.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            i.view = host
            i.isBordered = false
            i.visibilityPriority = .low
            return i
        case ID.search: return button("快速打开", "magnifyingglass", #selector(quickOpen), tip: "快速打开（⌘K）")
        case ID.appearance: return button("外观", "textformat.size", #selector(showAppearance(_:)), tip: "主题与排版")
        case ID.star:
            let i = button("收藏", "star", #selector(toggleStar), tip: "收藏（⌘D）")
            starItem = i
            return i
        case ID.more:
            let i = NSMenuToolbarItem(itemIdentifier: id)
            i.label = "更多"; i.toolTip = "更多"; i.showsIndicator = false
            i.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "更多")
            let menu = NSMenu()
            menu.delegate = moreMenu
            i.menu = menu
            return i
        default: return nil
        }
    }
    private lazy var moreMenu = MenuBuilder { [model] in model.reading.map { DocActions.menu(for: $0, includeState: false) } ?? [] }

    private func refreshToolbar() {
        if let g = window?.toolbar?.items.first(where: { $0.itemIdentifier == ID.nav }) as? NSToolbarItemGroup {
            g.autovalidates = false
            g.subitems[0].isEnabled = model.canGoBack
            g.subitems[1].isEnabled = model.canGoForward
        }
        for i in window?.toolbar?.items ?? [] where [ID.star, ID.more].contains(i.itemIdentifier) { i.isHidden = model.reading == nil }
        let on = model.reading.map { model.favorites.contains($0.path) } ?? false
        starItem?.image = NSImage(systemSymbolName: on ? "star.fill" : "star", accessibilityDescription: "收藏")
        starItem?.toolTip = on ? "取消收藏（⌘D）" : "收藏（⌘D）"
    }

    @objc private func navigate(_ g: NSToolbarItemGroup) { model.go(g.selectedIndex == 0 ? -1 : 1) }
    @objc private func quickOpen() { QuickOpenPanel.shared.toggle(over: window) }
    @objc private func toggleStar() { if let d = model.reading { model.toggleFavorite(d.path) } }
    @objc private func showAppearance(_ sender: NSToolbarItem) {
        if appearancePopover.isShown { appearancePopover.performClose(nil) } else { appearancePopover.show(relativeTo: sender) }
    }
    private lazy var appearancePopover: NSPopover = {
        let pop = NSPopover()
        pop.behavior = .transient
        let host = NSHostingController(rootView: AppearancePanel(model: model))
        host.sizingOptions = [.preferredContentSize]
        pop.contentViewController = host
        pop.hasFullSizeContent = true  // the palette's own colour reaches into the arrow
        model.$theme.sink { [weak pop] t in pop?.appearance = NSAppearance(named: t.isDark ? .darkAqua : .aqua) }.store(in: &bag)
        return pop
    }()

    func windowDidBecomeKey(_ n: Notification) { model.reader.webView.needsDisplay = true }
}

private final class FolioSplit: NSSplitViewController {
    /// In focus mode the sidebar button brings back both panes, not just the first.
    var leaveFocusMode: () -> Bool = { false }
    override func toggleSidebar(_ sender: Any?) { if !leaveFocusMode() { super.toggleSidebar(sender) } }
}

/// Accepts files and folders dropped anywhere on the window.
final class FolioWindow: NSWindow, NSDraggingDestination {
    override init(contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        registerForDraggedTypes([.fileURL])
    }
    private func urls(_ s: any NSDraggingInfo) -> [URL] {
        (s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
            .filter { $0.hasDirectoryPath || Markdown.isMarkdown($0.path) }
    }
    func draggingEntered(_ s: any NSDraggingInfo) -> NSDragOperation { urls(s).isEmpty ? [] : .link }
    func performDragOperation(_ s: any NSDraggingInfo) -> Bool {
        let u = urls(s)
        guard !u.isEmpty else { return false }
        (NSApp.delegate as? AppDelegate)?.application(NSApp, open: u)
        return true
    }
}

@MainActor
final class MenuBuilder: NSObject, NSMenuDelegate {
    private let build: () -> [NSMenuItem]
    init(_ build: @escaping () -> [NSMenuItem]) { self.build = build }
    func menuNeedsUpdate(_ m: NSMenu) { m.removeAllItems(); build().forEach(m.addItem) }
}

/// project › folder › file, quiet, in the toolbar. Click to reveal.
struct BreadcrumbView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        if let d = model.reading {
            Button { DocActions.reveal(d) } label: {
                HStack(spacing: 5) {
                    ForEach(Array(parts(d).enumerated()), id: \.offset) { i, p in
                        if i > 0 { Image(systemName: "chevron.compact.right").font(.system(size: 9)).foregroundStyle(.tertiary) }
                        Text(p).foregroundStyle(i == parts(d).count - 1 ? .secondary : .tertiary)
                    }
                }
                .font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(d.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") + "\n点按在访达中显示")
            .frame(maxWidth: 380, alignment: .leading)
            .padding(.horizontal, 6)
        } else { Text(" ").font(.system(size: 12)) }
    }
    private func parts(_ d: Doc) -> [String] {
        if d.path == AppModel.guide { return ["使用说明"] }
        var out: [String] = []
        if let p = model.projectTitle(d) { out.append(p) }
        if let pp = d.projectPath, d.directory.hasPrefix(pp + "/") {
            let mid = d.directory.dropFirst(pp.count + 1).split(separator: "/").map(String.init)
            out += mid.count > 2 ? ["…", mid.last!] : mid
        }
        return out + [d.fileName]
    }
}
