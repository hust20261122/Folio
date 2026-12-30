#if DEBUG
import AppKit
import WebKit
import FolioCore
import FolioReader

/// Checks of the real window on a made-up library: links are clicked in the page, then the list and the sidebar are looked at.
///
///     FOLIO_CHECK=1 swift run Folio
@MainActor
enum WindowChecks {
    static var wanted: Bool { ProcessInfo.processInfo.environment["FOLIO_CHECK"] != nil }
    private static var failed = 0, count = 0
    private static var window: MainWindowController!
    private static var model: AppModel { .shared }
    private static let home = (FileManager.default.temporaryDirectory.path as NSString).standardizingPath + "/folio-window-\(ProcessInfo.processInfo.processIdentifier)"
    private static func at(_ p: String) -> String { home + "/Documents/" + p }

    static func run() {
        // Before anything asks for the model, so that nothing of the user's is read or written.
        setenv("FOLIO_HOME", home, 1); setenv("FOLIO_STATE", home + "/state", 1)
        NSApplication.shared.setActivationPolicy(.prohibited)
        write()
        window = MainWindowController(model: model)
        // The system keeps a window with a title bar on the screen; this one is not to be seen there.
        window.window?.alphaValue = 0
        window.window?.ignoresMouseEvents = true
        window.window?.setFrame(NSRect(x: 0, y: 0, width: 1360, height: 860), display: false)
        window.window?.orderBack(nil)
        let web = model.reader.webView, awake = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if let f = class_getMethodImplementation(object_getClass(web), awake), web.responds(to: awake) {
            unsafeBitCast(f, to: (@convention(c) (AnyObject, Selector, Bool) -> Void).self)(web, awake, false)
        }
        // SwiftUI only describes its views when somebody seems to be listening.
        NSApplication.shared.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        model.start()
        Task { @MainActor in
            await until("the library is read") { model.snapshot.isComplete }
            await links()
            finish(failed == 0 ? "✓ \(count) window checks passed" : "\(failed) of \(count) window checks failed")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 50) { failed += 1; finish("✗ timed out") }
        NSApplication.shared.run()
    }
    private static func finish(_ s: String) {
        print(s)
        try? FileManager.default.removeItem(atPath: home)
        exit(failed == 0 ? 0 : 1)
    }

    private static func write() {
        func file(_ p: String, _ s: String, age: Double) {
            let url = URL(fileURLWithPath: at(p))
            try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try! Data(s.utf8).write(to: url)
            try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age * 3600)], ofItemAtPath: url.path)
        }
        for p in ["alpha", "beta", "solo"] { try! FileManager.default.createDirectory(atPath: at(p) + "/.git", withIntermediateDirectories: true) }
        // Enough newer projects to push the others under 其余 N 个项目.
        for i in 1...12 {
            try! FileManager.default.createDirectory(atPath: at("p\(i)") + "/.git", withIntermediateDirectories: true)
            for n in ["a", "b"] { file("p\(i)/\(n).md", "# P\(i) \(n)", age: 0.5) }
        }
        file("alpha/README.md", "# Alpha\n\n[far](notes/38.md) [wiki]([[x]]) [[31]] [beta](../beta/plan.md) [solo](../solo/README.md) [case](NOTES/36.MD) [outside](../../Outside/free.md) [loose](../散篇.md)", age: 1)
        for i in 1...40 { file("alpha/notes/\(i).md", "# Note \(i)\n\n[home](../README.md) [beta](../../beta/plan.md)", age: Double(i) * 30) }
        file("beta/README.md", "# Beta\n\n[plan](plan.md)", age: 2)
        file("beta/plan.md", "# The plan\n\n[readme](README.md) [alpha](../alpha/README.md) [solo](../solo/README.md)", age: 900)
        file("solo/README.md", "# Solo\n\n[beta](../beta/README.md)", age: 3)
        file("散篇.md", "# Loose\n\n[alpha](alpha/README.md)", age: 700)
        file("../Outside/free.md", "# Free\n\n[alpha](../Documents/alpha/README.md)", age: 4)
    }

    // MARK: Looking and clicking

    private static var table: NSTableView { window.list.view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first! }
    private static var listShown: Bool { (window.contentViewController as! NSSplitViewController).splitViewItems[1].isCollapsed == false }
    /// The marked row, by its document, and whether it can be seen.
    private static var marked: (path: String, seen: Bool)? {
        let t = table, i = t.selectedRow
        guard i >= 0, let cell = t.view(atColumn: 0, row: i, makeIfNecessary: true), let scroll = t.enclosingScrollView else { return nil }
        var room = scroll.contentView.bounds
        room.origin.y += scroll.contentInsets.top; room.size.height -= scroll.contentInsets.top + scroll.contentInsets.bottom
        return (cell.toolTip ?? "?", room.contains(t.rect(ofRow: i).insetBy(dx: 0, dy: 1)))
    }
    /// The marked row of the sidebar, asked the way VoiceOver does.
    private static var sidebar: (name: String, seen: Bool)? {
        let host = (window.contentViewController as! NSSplitViewController).splitViewItems[0].viewController.view
        // Its elements answer the questions without declaring the protocol.
        func ask(_ e: NSObject, _ getter: String, _ key: String) -> Any? { e.responds(to: NSSelectorFromString(getter)) ? e.value(forKey: key) : nil }
        func find(_ e: NSObject) -> (String, NSRect)? {
            if ask(e, "isAccessibilitySelected", "accessibilitySelected") as? Bool == true, let name = ask(e, "accessibilityLabel", "accessibilityLabel") as? String, !name.isEmpty,
               let frame = ask(e, "accessibilityFrame", "accessibilityFrame") as? NSRect { return (name, frame) }
            for case let c as NSObject in ask(e, "accessibilityChildren", "accessibilityChildren") as? [Any] ?? [] { if let hit = find(c) { return hit } }
            return nil
        }
        guard let (name, frame) = find(host) else { return nil }
        let room = host.window!.convertToScreen(host.convert(host.bounds, to: nil))
        return (name, room.insetBy(dx: 0, dy: 30).contains(frame))
    }
    private static func expect(_ ok: Bool, _ what: String, _ detail: @autoclosure () -> String = "") {
        count += 1
        if !ok { failed += 1; print("✗ \(what)  \(detail())") }
    }
    private static func until(_ what: String, _ done: () async -> Bool) async {
        for _ in 0..<150 { if await done() { return }; try? await Task.sleep(for: .milliseconds(20)) }
        expect(false, what, "still not after 3 s")
    }
    private static func js(_ s: String) async -> String { (try? await model.reader.webView.callAsyncJavaScript(s, arguments: [:], in: nil, contentWorld: .page) as? String) ?? "" }
    private static func arrive(_ path: String) async {
        await until("\(short(path)) is open") { guard model.reading?.path == path else { return false }; return await js("return document.querySelector('#doc h1')?.textContent ?? ''") == model.current?.title }
        try? await Task.sleep(for: .milliseconds(60))
    }
    private static func open(_ p: String, in s: Shelf) async {
        model.kind = nil
        model.choose(s)
        if let d = model.snapshot.docs.first(where: { $0.path == at(p) }) { model.open(d) }
        await arrive(at(p))
    }
    private static func click(_ text: String, to path: String) async {
        let found = await js("const a = [...document.querySelectorAll('#doc a')].find((a) => a.textContent == '\(text)'); a?.click(); return a ? 'yes' : ''")
        expect(found == "yes", "the link “\(text)” is in \(short(model.current?.path ?? ""))")
        await arrive(path)
    }
    private static func short(_ p: String) -> String { p.replacingOccurrences(of: home + "/", with: "") }
    /// The document that is read is the marked and visible row of the list called `shelf`.
    private static func follows(_ what: String, _ path: String, _ shelf: Shelf) {
        let m = marked
        expect(model.collection == shelf, "\(what): the shelf", "\(model.collection)")
        expect(m?.path == path, "\(what): the marked row", m.map { short($0.path) } ?? "none")
        expect(m?.seen == true, "\(what): the marked row is in view")
        expect(listShown == model.needsList, "\(what): the list is there when it is needed")
    }

    // MARK: Links

    private static func links() async {
        let alpha = Shelf.project(path: at("alpha"), agent: nil), beta = Shelf.project(path: at("beta"), agent: nil), solo = Shelf.project(path: at("solo"), agent: nil)
        let readme = at("alpha/README.md"), plan = at("beta/plan.md")

        // The list in view has the target: only the mark moves.
        await open("alpha/README.md", in: .all)
        follows("a click in the list", readme, .all)
        await click("far", to: at("alpha/notes/38.md")); follows("far down the same list", at("alpha/notes/38.md"), .all)
        await click("home", to: readme); follows("and up again", readme, .all)
        await click("31", to: at("alpha/notes/31.md")); follows("[[31]]", at("alpha/notes/31.md"), .all)
        await open("alpha/README.md", in: alpha)
        await click("case", to: at("alpha/notes/36.md")); follows("a name in other letters", at("alpha/notes/36.md"), alpha)

        let side = sidebar
        expect(side?.name.hasPrefix("Alpha") == true && side?.seen == true, "the sidebar marks the project", "\(String(describing: side))")

        // It does not: the list becomes the target's project, and going back brings the old one.
        await open("alpha/README.md", in: alpha)
        await click("beta", to: plan); follows("into another project", plan, beta)
        model.go(-1); await arrive(readme); follows("back", readme, alpha)
        model.go(1); await arrive(plan); follows("forward", plan, beta)
        await open("alpha/notes/38.md", in: .folder(at("alpha/notes")))
        await click("home", to: readme); follows("out of a folder", readme, alpha)
        model.go(-1); await arrive(at("alpha/notes/38.md")); follows("back into the folder", at("alpha/notes/38.md"), .folder(at("alpha/notes")))

        model.toggleFavorite(readme)
        await open("alpha/README.md", in: .favorites)
        await click("far", to: at("alpha/notes/38.md")); follows("out of 收藏", at("alpha/notes/38.md"), alpha)
        model.go(-1); await arrive(readme); follows("back to 收藏", readme, .favorites)

        for d in model.snapshot.docs where [readme, at("alpha/notes/38.md")].contains(d.path) { model.setUnread(d, true) }
        await open("alpha/README.md", in: .unread)
        await click("far", to: at("alpha/notes/38.md")); follows("within 新产出", at("alpha/notes/38.md"), .unread)
        await click("home", to: readme); follows("to one of 新产出 that is read by now", readme, .unread)
        await click("beta", to: plan); follows("out of 新产出", plan, beta)
        model.go(-1); await arrive(readme); follows("back to 新产出", readme, .unread)

        // A row whose document has been marked as read is still a row of this list.
        let far = at("alpha/notes/30.md"), row = { (0..<table.numberOfRows).first { table.view(atColumn: 0, row: $0, makeIfNecessary: true)?.toolTip == far } }
        model.choose(.all)
        model.setUnread(model.snapshot.docs.first { $0.path == far }!, true)
        model.choose(.unread)
        await until("the new one is listed") { row() != nil }
        model.setUnread(model.snapshot.docs.first { $0.path == far }!, false)
        if let i = row() { table.selectRowIndexes([i], byExtendingSelection: false) }
        await arrive(far); follows("a click on a row that is read by now", far, .unread)

        await open("beta/plan.md", in: .all)
        model.kind = .plan
        await click("alpha", to: readme); follows("past the filter", readme, .all)
        expect(model.kind == nil, "a filter that hides the document is dropped")

        // Projects of one document have no list.
        await open("solo/README.md", in: solo)
        expect(!listShown, "no list for a single document")
        await click("beta", to: at("beta/README.md")); follows("from a single document into a project", at("beta/README.md"), beta)
        await open("beta/plan.md", in: beta)
        await click("solo", to: at("solo/README.md"))
        expect(model.collection == solo && !listShown, "to a single document", "\(model.collection)")

        // Neither project nor library.
        await open("alpha/README.md", in: alpha)
        await click("loose", to: at("散篇.md")); follows("to a document without a project", at("散篇.md"), .all)
        await open("alpha/README.md", in: alpha)
        let free = home + "/Outside/free.md"
        await click("outside", to: free); follows("out of the library", free, .recent)

        // Reading from 今日 stays free of lists, and so does focus mode.
        model.showHome()
        model.open(path: readme); await arrive(readme)
        await click("beta", to: plan)
        expect(model.collection == .today && !listShown, "from 今日 there is still no list", "\(model.collection)")
        await open("alpha/README.md", in: alpha)
        window.toggleFocusMode()
        await until("focus mode is on") { window.isFocusMode }
        await click("beta", to: plan)
        expect(window.isFocusMode, "a link does not end focus mode")
        window.toggleFocusMode()
        await until("the list is back") { listShown }
        follows("after focus mode", plan, beta)

        // In a low window the sidebar has to scroll to the project, which is not among its first ten.
        let frame = window.window!.frame
        window.window!.setFrame(NSRect(x: 0, y: 0, width: 1360, height: 440), display: true)
        await open("散篇.md", in: .all)
        await click("alpha", to: readme)
        await open("alpha/README.md", in: .favorites)
        await click("beta", to: plan)
        await until("the sidebar comes along") { sidebar?.name.hasPrefix("Beta") == true && sidebar?.seen == true }
        follows("in a low window", plan, beta)
        window.window!.setFrame(frame, display: true)

        // What the user picks is not taken back.
        await open("beta/plan.md", in: beta)
        model.choose(alpha)
        try? await Task.sleep(for: .milliseconds(80))
        expect(model.collection == alpha && model.current?.path == plan && marked == nil, "a shelf without the open document stays", "\(model.collection)")
        model.showHome()
        model.choose(.favorites); await arrive(plan)
        expect(model.collection == .favorites, "from 今日 to a shelf without the open document", "\(model.collection)")
    }
}
#endif
