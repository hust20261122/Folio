import AppKit
import WebKit
import FolioCore
import FolioReader

/// Renders one document exactly as the app does and writes a PNG.
enum Snapshotter {
    static func run(input: String, output: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        MainActor.assumeIsolated {
            let path = URL(fileURLWithPath: input).standardizedFileURL.path
            guard let data = FileManager.default.contents(atPath: path) else { fail("cannot read \(path)") }
            let source = Markdown.decode(data)
            let width = Double(option("width") ?? "") ?? 920, height = Double(option("height") ?? "") ?? 1000
            let reader = WebReader()
            let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: height), styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = reader.webView
            window.orderBack(nil)
            var type = Typography()
            if args.contains("--serif") { type.face = .serif } else if args.contains("--sans") { type.face = .sans }
            guard let theme = Theme.find(option("theme") ?? "snow") else { fail("unknown theme; one of: " + Theme.all.map(\.id).joined(separator: " ")) }
            window.backgroundColor = Theme.color(theme.bg)
            reader.setStyle(theme: theme, type: type, outline: true)
            var r = RenderRequest(path: path, title: ((path as NSString).lastPathComponent as NSString).deletingPathExtension, source: source)
            let info = Scanner.info(path: path)
            let a = Attribution(home: NSHomeDirectory(), roots: [], tags: [:]).attribute(path: path, properties: [:])
            r.agentName = Agent.find(a.agent)?.name ?? "Claude"; r.agentColor = Agent.find(a.agent ?? "claude")?.color
            r.kind = a.kind == .document ? nil : a.kind.name
            if let n = option("next") { r.next = .init(path: n, title: n, label: "同项目的下一篇") }
            r.project = a.project; r.modified = info?.modified
            r.line = option("line").flatMap(Int.init); r.query = option("find")
            reader.onRendered = { _, s in
                print(String(format: "rendered in %.1f ms (first screen %.1f, parse %.1f), %d blocks, %d words", s.milliseconds, s.first, s.parse, s.blocks, s.words))
                DispatchQueue.main.asyncAfter(deadline: .now() + (Double(option("wait") ?? "") ?? 0.7)) {
                    let js = option("js") ?? "null"
                    reader.webView.callAsyncJavaScript("document.head.insertAdjacentHTML('beforeend', '<style>*,::before,::after{animation:none!important;transition:none!important}</style>'); return await (async () => { \(js.contains("return") ? js : "return (" + js + ")") })()", arguments: [:], in: nil, in: .page) { result in
                        if option("js") != nil { print("js →", result) }
                        let finish = {
                            reader.webView.takeSnapshot(with: nil) { image, error in
                                guard let image, let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { fail("snapshot failed: \(String(describing: error))") }
                                try! png.write(to: URL(fileURLWithPath: output))
                                exit(0)
                            }
                        }
                        if args.contains("--full") {
                            reader.webView.evaluateJavaScript("document.getElementById('doc').getBoundingClientRect().bottom + scrollY + 60") { h, _ in
                                window.setContentSize(NSSize(width: width, height: min(9000, (h as? Double) ?? height)))
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: finish)
                            }
                        } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: finish) }
                    }
                }
            }
            reader.show(r)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { fail("timed out") }
        app.run()
    }
}
