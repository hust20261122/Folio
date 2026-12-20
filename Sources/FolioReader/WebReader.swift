import AppKit
import WebKit
import FolioCore

/// Position inside a document: index of the top block and its offset from the top edge.
public struct ReadingPosition: Codable, Equatable, Sendable {
    public var block: Int, offset: Double, progress: Double
    public init(block: Int, offset: Double, progress: Double) { self.block = block; self.offset = offset; self.progress = progress }
}

public struct RenderRequest {
    public var path: String
    public var title: String
    public var source: String
    public var agentName: String?, agentColor: UInt32?, project: String?, kind: String?
    /// Offered at the end of the page.
    public var next: Next?
    public struct Next { public let path: String, title: String, label: String
        public init(path: String, title: String, label: String) { self.path = path; self.title = title; self.label = label }
    }
    public var modified: Date?
    public var position: ReadingPosition?
    public var query: String?, line: Int?, hash: String?
    public init(path: String, title: String, source: String) { self.path = path; self.title = title; self.source = source }
}

public struct RenderStats { public let milliseconds: Double, first: Double, parse: Double, blocks: Int, words: Int, minutes: Int }

/// The one long-lived web view every document is shown in.
@MainActor
public final class WebReader: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply {
    public enum Link { case url(String, newWindow: Bool), wiki(String, hash: String, newWindow: Bool) }

    public let webView: ReaderWebView
    public var onRendered: ((String, RenderStats) -> Void)?
    /// The first screens are there; a long document is still being completed.
    public var onShown: ((String) -> Void)?
    public var onScroll: ((String, ReadingPosition) -> Void)?
    public var onLink: ((Link) -> Void)?
    public var onFind: ((_ index: Int, _ total: Int) -> Void)?
    public var onOutline: ((Int) -> Void)?
    public var onEscape: (() -> Void)?
    public var onOpen: ((String) -> Void)?
    public var resolveWiki: (([String], String) -> [String: Bool])?

    private let scheme: AssetScheme
    private var ready = false
    private var queued: [() -> Void] = []
    private var style: [String: Any] = [:]
    private var last: RenderRequest?
    private var breaks = false

    /// `Contents/Resources/web` in the app; the source tree during development.
    public nonisolated static var resources: URL {
        if let r = Bundle.main.resourceURL?.appendingPathComponent("web"), FileManager.default.fileExists(atPath: r.path) { return r }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/web").standardizedFileURL
    }

    public override init() {
        scheme = AssetScheme(resources: WebReader.resources)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(scheme, forURLScheme: "folio")
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        webView = ReaderWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 900), configuration: config)
        super.init()
        config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "folio")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsMagnification = false
        webView.allowsLinkPreview = false
        reload()
    }

    private func reload() {
        ready = false
        webView.load(URLRequest(url: URL(string: "folio://app/reader.html")!))
    }

    private func whenReady(_ body: @escaping () -> Void) { if ready { body() } else { queued.append(body) } }

    private func call(_ js: String, _ args: [String: Any] = [:]) {
        whenReady { [webView] in
            webView.callAsyncJavaScript(js, arguments: args, in: nil, in: .page) { result in
                if case .failure(let e) = result { NSLog("Folio page error: %@", String(describing: e)) }
            }
        }
    }

    // MARK: Documents

    public func show(_ r: RenderRequest) {
        last = r
        call("await folio.load(p)", ["p": payload(r)])
    }

    /// Same document, new content: patches the page in place.
    public func update(_ r: RenderRequest) {
        guard last?.path == r.path else { return show(r) }
        last = r
        call("await folio.update(p)", ["p": payload(r)])
    }

    public func clear() { last = nil; call("folio.clear()") }

    private func payload(_ r: RenderRequest) -> [String: Any] {
        var byline: [String: Any] = [:]
        if let a = r.agentName { byline["agent"] = a; byline["color"] = Theme.css(r.agentColor ?? 0x888888) }
        if let p = r.project { byline["project"] = p }
        if let k = r.kind { byline["kind"] = k }
        if let m = r.modified {
            byline["modified"] = RelativeDate.string(m)
            byline["modifiedFull"] = m.formatted(date: .long, time: .shortened)
        }
        var p: [String: Any] = [
            "path": r.path, "dir": (r.path as NSString).deletingLastPathComponent, "title": r.title, "source": r.source,
            "byline": byline, "breaks": breaks, "remoteImages": scheme.allowRemoteImages,
            "version": Int(r.modified?.timeIntervalSince1970 ?? 0),
        ]
        if let n = r.next { p["next"] = ["path": n.path, "title": n.title, "label": n.label] }
        if let s = r.position { p["scroll"] = ["i": s.block, "dy": s.offset] }
        if let q = r.query { p["query"] = q }
        if let l = r.line { p["line"] = l }
        if let h = r.hash, !h.isEmpty { p["hash"] = h }
        return p
    }

    // MARK: Style

    public func setStyle(theme: Theme, type: Typography, outline: Bool) {
        webView.underPageBackgroundColor = Theme.color(theme.bg)
        style = [
            "theme": theme.id, "dark": theme.isDark, "serif": type.bodySerif(in: theme), "serifHead": type.headSerif(in: theme), "outline": outline ? "auto" : "hidden",
            "vars": theme.variables.merging(type.variables(for: theme)) { $1 },
        ]
        if ready { call("folio.setStyle(s)", ["s": style]) }
    }

    public func setOptions(breaks: Bool, remoteImages: Bool) {
        let rerender = self.breaks != breaks, reloadPage = scheme.allowRemoteImages != remoteImages
        self.breaks = breaks
        scheme.allowRemoteImages = remoteImages
        if reloadPage { reload() }   // the page's content policy is fixed at load time
        if (rerender || reloadPage), let last { show(last) }
    }

    // MARK: Commands

    public func find(_ q: String) { call("folio.find(q)", ["q": q]) }
    public func findStep(_ d: Int) { call("folio.findStep(d)", ["d": d]) }
    public func clearFind() { call("folio.clearFind()") }
    public func scrollPage(_ d: Int) { call("folio.scrollPage(d)", ["d": d]) }
    public func jump(_ hash: String) { call("folio.jump(h)", ["h": hash]) }

    // MARK: Messages from the page

    public func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
        guard let m = message.body as? [String: Any], let type = m["type"] as? String else { return replyHandler(nil, nil) }
        func num(_ k: String) -> Double { (m[k] as? NSNumber)?.doubleValue ?? 0 }
        func str(_ k: String) -> String { m[k] as? String ?? "" }
        var reply: Any?
        switch type {
        case "ready":
            ready = true
            if !style.isEmpty { call("folio.setStyle(s)", ["s": style]) }
            let jobs = queued
            queued = []
            jobs.forEach { $0() }
        case "shown": onShown?(str("path"))
        case "rendered":
            onRendered?(str("path"), RenderStats(milliseconds: num("ms"), first: num("first"), parse: num("parse"), blocks: Int(num("blocks")), words: Int(num("total")), minutes: Int(num("minutes"))))
        case "scroll": onScroll?(str("path"), ReadingPosition(block: Int(num("i")), offset: num("dy"), progress: num("progress")))
        case "link":
            let new = m["newWindow"] as? Bool ?? false
            if let w = m["wiki"] as? String { onLink?(.wiki(w, hash: str("hash"), newWindow: new)) } else { onLink?(.url(str("href"), newWindow: new)) }
        case "resolve": reply = resolveWiki?(m["names"] as? [String] ?? [], str("dir"))
        case "copy":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(str("text"), forType: .string)
        case "find": onFind?(Int(num("index")), Int(num("total")))
        case "outline": onOutline?(Int(num("count")))
        case "escape": onEscape?()
        case "open": onOpen?(str("path"))
        default: break
        }
        replyHandler(reply, nil)
    }

    // MARK: Navigation: the page never leaves itself

    public func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.request.url?.absoluteString == "folio://app/reader.html" ? .allow : .cancel)
    }
    public func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures f: WKWindowFeatures) -> WKWebView? { nil }
    public func webViewWebContentProcessDidTerminate(_ w: WKWebView) {
        reload()
        if let last { show(last) }
    }
}

/// Keeps the parts of the standard context menu that make sense for a reader.
public final class ReaderWebView: WKWebView {
    public var extraMenuItems: (() -> [NSMenuItem])?
    private static let unwanted = ["Reload", "GoBack", "GoForward", "Download", "OpenLink", "OpenImage", "OpenMedia", "OpenFrame", "CopyImage", "CopyLink"]

    public override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        for item in menu.items {
            let id = item.identifier?.rawValue ?? ""
            if id != "WKMenuItemIdentifierCopyImage", ReaderWebView.unwanted.contains(where: { id.hasPrefix("WKMenuItemIdentifier" + $0) }) { menu.removeItem(item) }
        }
        if let extra = extraMenuItems?(), !extra.isEmpty {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            extra.forEach(menu.addItem)
        }
    }
}

public enum RelativeDate {
    /// 刚刚 · 12 分钟前 · 今天 14:20 · 昨天 09:05 · 12月3日 · 2025年8月1日
    public static func string(_ d: Date, now: Date = Date(), short: Bool = false) -> String {
        let s = now.timeIntervalSince(d), cal = Calendar.current
        if s >= 0, s < 60 { return "刚刚" }
        if s >= 0, s < 3600 { return "\(Int(s / 60)) 分钟前" }
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: d)
        let clock = String(format: "%02d:%02d", c.hour!, c.minute!)
        if cal.isDate(d, inSameDayAs: now) { return short ? clock : "今天 " + clock }
        if let y = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(d, inSameDayAs: y) { return short ? "昨天" : "昨天 " + clock }
        if c.year == cal.component(.year, from: now) { return "\(c.month!)月\(c.day!)日" }
        return "\(c.year!)年\(c.month!)月\(c.day!)日"
    }
}
