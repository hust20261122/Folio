import AppKit
import FolioReader

@MainActor
enum MainMenu {
    static func build(_ d: AppDelegate) -> NSMenu {
        let bar = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let m = NSMenu(title: title), holder = NSMenuItem()
            items.forEach(m.addItem)
            holder.submenu = m
            bar.addItem(holder)
            return m
        }
        func cmd(_ t: String, _ a: Selector, _ k: String = "", _ mods: NSEvent.ModifierFlags = .command, symbol: String? = nil, to target: AnyObject? = d) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k)
            i.keyEquivalentModifierMask = mods
            i.target = target
            if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            return i
        }
        func std(_ t: String, _ a: Selector, _ k: String = "", _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem { cmd(t, a, k, mods, to: nil) }
        let sep = { NSMenuItem.separator() }

        let services = NSMenuItem(title: "服务", action: nil, keyEquivalent: "")
        services.submenu = NSMenu()
        NSApp.servicesMenu = services.submenu
        _ = menu("Folio", [
            std("关于 Folio", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), sep(),
            cmd("设置…", #selector(AppDelegate.showSettings), ",", symbol: "gearshape"), sep(), services, sep(),
            std("隐藏 Folio", #selector(NSApplication.hide(_:)), "h"),
            std("隐藏其他", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            std("全部显示", #selector(NSApplication.unhideAllApplications(_:))), sep(),
            std("退出 Folio", #selector(NSApplication.terminate(_:)), "q"),
        ])
        let alt = cmd("快速打开", #selector(AppDelegate.quickOpen), "p")
        alt.isAlternate = false; alt.isHidden = true; alt.allowsKeyEquivalentWhenHidden = true
        _ = menu("文件", [
            cmd("快速打开…", #selector(AppDelegate.quickOpen), "k", symbol: "magnifyingglass"), alt,
            cmd("打开文件…", #selector(AppDelegate.openFile), "o", symbol: "doc"),
            cmd("添加目录…", #selector(AppDelegate.addFolder), "o", [.command, .shift], symbol: "folder.badge.plus"), sep(),
            cmd("收藏", #selector(AppDelegate.toggleFavorite), "d", symbol: "star"),
            cmd("在访达中显示", #selector(AppDelegate.reveal), "r", [.command, .option], symbol: "folder"),
            cmd("拷贝路径", #selector(AppDelegate.copyPath), "c", [.command, .option], symbol: "link"),
            cmd("拷贝 Markdown 原文", #selector(AppDelegate.copySource), "c", [.command, .shift], symbol: "doc.on.doc"), sep(),
            cmd("重新扫描资料库", #selector(AppDelegate.refresh), "r", symbol: "arrow.clockwise"), sep(),
            std("关闭窗口", #selector(NSWindow.performClose(_:)), "w"),
        ])
        _ = menu("编辑", [
            std("拷贝", #selector(NSText.copy(_:)), "c"), std("粘贴", #selector(NSText.paste(_:)), "v"),
            std("剪切", #selector(NSText.cut(_:)), "x"), std("全选", #selector(NSText.selectAll(_:)), "a"), sep(),
            cmd("页内查找…", #selector(AppDelegate.find), "f", symbol: "text.magnifyingglass"),
            cmd("查找下一个", #selector(AppDelegate.findNext), "g"),
            cmd("查找上一个", #selector(AppDelegate.findPrevious), "g", [.command, .shift]),
        ])
        let themes = NSMenuItem(title: "主题", action: nil, keyEquivalent: "")
        themes.image = NSImage(systemSymbolName: "paintpalette", accessibilityDescription: nil)
        themes.submenu = NSMenu()
        for (i, t) in Theme.all.enumerated() {
            if i == Theme.light.count { themes.submenu!.addItem(sep()) }
            let item = cmd(t.name, #selector(AppDelegate.selectTheme), "\(i + 1)", [.command, .control])
            item.representedObject = t.id
            themes.submenu!.addItem(item)
        }
        _ = menu("显示", [
            cmd("专注阅读", #selector(AppDelegate.toggleFocus), "\\", symbol: "rectangle.center.inset.filled"),
            std("显示或隐藏边栏", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
            cmd("显示目录", #selector(AppDelegate.toggleOutline), "l", [.command, .option]), sep(), themes, sep(),
            cmd("放大文字", #selector(AppDelegate.zoomIn), "+", symbol: "textformat.size.larger"),
            cmd("缩小文字", #selector(AppDelegate.zoomOut), "-", symbol: "textformat.size.smaller"),
            cmd("默认大小", #selector(AppDelegate.zoomReset), "0"), sep(),
            std("进入全屏幕", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        _ = menu("前往", [
            cmd("后退", #selector(AppDelegate.goBack), "[", symbol: "chevron.backward"),
            cmd("前进", #selector(AppDelegate.goForward), "]", symbol: "chevron.forward"), sep(),
            cmd("今日", #selector(AppDelegate.goHome), "h", [.command, .shift], symbol: "sun.horizon"),
            cmd("同项目的下一篇", #selector(AppDelegate.goNext), "\u{F701}", [.command, .option], symbol: "arrow.down.doc"),
        ])
        NSApp.windowsMenu = menu("窗口", [
            std("最小化", #selector(NSWindow.performMiniaturize(_:)), "m"), std("缩放", #selector(NSWindow.performZoom(_:))),
        ])
        NSApp.helpMenu = menu("帮助", [cmd("Folio 使用说明", #selector(AppDelegate.showGuide), "?", symbol: "book")])
        return bar
    }
}
