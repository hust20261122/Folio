import AppKit
import SwiftUI
import FolioCore
import FolioReader

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: MainWindowController!
    private var model: AppModel { .shared }
    private var pendingFiles: [URL] = []

    nonisolated override init() { super.init() }

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.mainMenu = MainMenu.build(self)
        window = MainWindowController(model: model)
        window.showWindow(nil)
        NSApp.activate()
        let files = pendingFiles
        pendingFiles = []
        if !files.isEmpty { openFiles(files) }
        model.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { QuickOpenPanel.shared.warmUp() }
    }

    func application(_ a: NSApplication, open urls: [URL]) {
        if window == nil { pendingFiles += urls } else { openFiles(urls) }
    }
    private func openFiles(_ urls: [URL]) {
        for u in urls where u.isFileURL {
            var dir: ObjCBool = false
            FileManager.default.fileExists(atPath: u.path, isDirectory: &dir)
            if dir.boolValue { model.addRoot(u.path) } else if Markdown.isMarkdown(u.path) { model.open(path: u.path) }
        }
        window.showWindow(nil)
    }

    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { window.showWindow(nil) }
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ n: Notification) { model.store.save() }
    func applicationSupportsSecureRestorableState(_ a: NSApplication) -> Bool { true }

    // MARK: Menu commands

    @objc func showSettings(_ s: Any?) { SettingsWindow.show() }
    @objc func addFolder(_ s: Any?) { model.chooseFolder() }
    @objc func openFile(_ s: Any?) {
        let p = NSOpenPanel()
        p.allowedContentTypes = Markdown.extensions.compactMap { .init(filenameExtension: $0) }
        p.allowsMultipleSelection = false
        if p.runModal() == .OK, let u = p.url { model.open(path: u.path) }
    }
    @objc func refresh(_ s: Any?) { model.refresh() }
    @objc func quickOpen(_ s: Any?) { QuickOpenPanel.shared.toggle(over: window.window) }
    @objc func goBack(_ s: Any?) { model.go(-1) }
    @objc func goForward(_ s: Any?) { model.go(1) }
    @objc func goHome(_ s: Any?) { model.showHome() }
    @objc func goNext(_ s: Any?) { model.openNext() }
    @objc func toggleFavorite(_ s: Any?) { if let d = model.reading { model.toggleFavorite(d.path) } }
    @objc func reveal(_ s: Any?) { if let d = model.reading { DocActions.reveal(d) } }
    @objc func copyPath(_ s: Any?) { if let d = model.reading { DocActions.copyPath(d) } }
    @objc func copySource(_ s: Any?) { if let d = model.reading { DocActions.copySource(d) } }
    @objc func zoomIn(_ s: Any?) { model.zoom(1) }
    @objc func zoomOut(_ s: Any?) { model.zoom(-1) }
    @objc func zoomReset(_ s: Any?) { model.zoom(nil) }
    @objc func toggleOutline(_ s: Any?) { model.prefs.outline.toggle() }
    @objc func toggleFocus(_ s: Any?) { window.toggleFocusMode() }
    @objc func find(_ s: Any?) { window.reader.showFind() }
    @objc func findNext(_ s: Any?) { window.reader.step(1) }
    @objc func findPrevious(_ s: Any?) { window.reader.step(-1) }
    @objc func selectTheme(_ s: NSMenuItem) { if let t = s.representedObject as? String, let theme = Theme.find(t) { model.pick(theme) } }
    @objc func showGuide(_ s: Any?) { model.open(path: AppModel.guide) }
}

extension AppDelegate: NSMenuItemValidation {
    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        switch i.action {
        case #selector(goBack): return model.canGoBack
        case #selector(goForward): return model.canGoForward
        case #selector(toggleFavorite):
            i.title = model.reading.map { model.favorites.contains($0.path) } == true ? "取消收藏" : "收藏"
            return model.reading != nil
        case #selector(reveal), #selector(copyPath), #selector(copySource), #selector(find): return model.reading != nil
        case #selector(goNext): return model.reading.flatMap(model.next) != nil
        case #selector(findNext), #selector(findPrevious): return model.findTotal > 0
        case #selector(toggleOutline): i.state = model.prefs.outline ? .on : .off
        case #selector(toggleFocus): i.state = window?.isFocusMode == true ? .on : .off
        case #selector(selectTheme): i.state = i.representedObject as? String == model.theme.id ? .on : .off
        default: break
        }
        return true
    }
}
