import AppKit
import FolioCore

/// Commands on one document, shared by the list, the reader and the menu bar. None of them changes the file.
@MainActor
enum DocActions {
    static func reveal(_ d: Doc) { NSWorkspace.shared.activateFileViewerSelecting([d.url]) }
    static func copyPath(_ d: Doc) { copy(d.path) }
    static func copySource(_ d: Doc) { if let data = try? Data(contentsOf: d.url) { copy(Markdown.decode(data)) } }
    private static func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    static func menu(for d: Doc, includeState: Bool = true) -> [NSMenuItem] {
        let model = AppModel.shared
        var items: [NSMenuItem] = []
        items.append(item(model.favorites.contains(d.path) ? "取消收藏" : "收藏", "star") { model.toggleFavorite(d.path) })
        if includeState {
            let unread = model.unread.contains(d.path)
            items.append(item(unread ? "标记为已读" : "标记为未读", unread ? "circle" : "circle.fill") { model.setUnread(d, !unread) })
        }
        items.append(.separator())
        items.append(item("在访达中显示", "folder") { reveal(d) })
        let open = NSMenuItem(title: "打开方式", action: nil, keyEquivalent: "")
        open.image = NSImage(systemSymbolName: "arrow.up.forward.app", accessibilityDescription: nil)
        open.submenu = openWith(d)
        items.append(open)
        items.append(.separator())
        items.append(item("拷贝路径", "link") { copyPath(d) })
        items.append(item("拷贝 Markdown 原文", "doc.on.doc") { copySource(d) })
        return items
    }

    private static func openWith(_ d: Doc) -> NSMenu {
        let menu = NSMenu()
        let own = Bundle.main.bundleURL.standardizedFileURL
        for app in NSWorkspace.shared.urlsForApplications(toOpen: d.url).prefix(12) where app.standardizedFileURL != own {
            let i = item(FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: ""), nil) {
                NSWorkspace.shared.open([d.url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            }
            let icon = NSWorkspace.shared.icon(forFile: app.path)
            icon.size = NSSize(width: 16, height: 16)
            i.image = icon
            menu.addItem(i)
        }
        if menu.items.isEmpty { menu.addItem(withTitle: "没有其他应用", action: nil, keyEquivalent: "") }
        return menu
    }

    static func item(_ title: String, _ symbol: String?, key: String = "", _ run: @escaping @MainActor () -> Void) -> NSMenuItem {
        let i = ActionItem(title: title, run: run)
        i.keyEquivalent = key
        if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return i
    }
}

final class ActionItem: NSMenuItem {
    private let run: @MainActor () -> Void
    init(title: String, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { MainActor.assumeIsolated { run() } }
}
