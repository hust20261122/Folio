// Developer tool. `foliotool check | page | scan [dir…] | find <words> | grep <words> | bench <n> | snap <in.md> <out.png> [options]`
import AppKit
import FolioCore
import FolioReader

let args = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? { args.firstIndex(of: "--" + name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
func fail(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(1) }
func timed<T>(_ label: String, _ body: () -> T) -> T {
    let t = ContinuousClock.now, r = body(), d = ContinuousClock.now - t
    print(String(format: "%@: %.1f ms", label, Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15))
    return r
}
let home = option("home") ?? NSHomeDirectory()
func library(_ roots: [String]) -> Indexer { Indexer(config: LibraryConfig(home: home, roots: roots.isEmpty ? [home + "/Documents"] : roots), cacheURL: nil) }

switch args.first {
case "check": exit(Checks.run() ? 0 : 1)
case "page": PageChecks.run()

case "scan":
    let roots = args.dropFirst().filter { !$0.hasPrefix("--") && $0 != option("home") }
    let s = timed("scan") { library(Array(roots)).scanNow() }
    print("\(s.docs.count) docs")
    for g in s.agents { print("  \(g.agent.name) \(g.count): " + g.projects.map { "\($0.name)(\($0.count))" }.joined(separator: " ")) }
    func show(_ n: FolderNode, _ depth: Int) { print(String(repeating: "  ", count: depth + 1) + "\(n.name) \(n.count)"); if depth < 2 { n.children.forEach { show($0, depth + 1) } } }
    s.folders.forEach { show($0, 0) }
    for d in s.docs.prefix(60) { print("· \(d.title) | \(d.agent ?? "-") | \(d.project ?? "-") | \(d.kind.name) | \(d.excerpt.prefix(50))") }

case "find", "grep":
    let q = args.dropFirst().joined(separator: " "), docs = library([]).scanNow().docs
    if args[0] == "find" {
        let keys = timed("keys") { Dictionary(uniqueKeysWithValues: docs.map { ($0.path, SearchKey($0)) }) }
        timed("find") { NameSearch.search(q, docs: docs, keys: keys, limit: 12) }.forEach { print("· \($0.title)  \($0.path)") }
    } else {
        timed("grep") { ContentSearch.search(q, docs: docs, limit: 12) }.forEach { print("· \($0.doc.title):\($0.line) ×\($0.count)  \($0.snippet)") }
    }

case "bench":
    let n = args.count > 1 ? Int(args[1]) ?? 5000 : 5000
    let dir = NSTemporaryDirectory() + "folio-bench-\(getpid())"
    let body = String(repeating: "Folio 在本机索引每个 agent 产出的 Markdown，搜索时直接读取文件。The quick brown fox jumps over the lazy dog.\n\n", count: 60)
    DispatchQueue.concurrentPerform(iterations: n) { i in
        let d = dir + "/p\(i % 97)/docs"
        try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        try? "# 文档 \(i) 的标题\n\n\(body)\(i % 500 == 0 ? "needle 针\n" : "")".write(toFile: d + "/n\(i).md", atomically: false, encoding: .utf8)
    }
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let lib = Indexer(config: LibraryConfig(home: dir, roots: [dir]), cacheURL: nil)
    let s = timed("cold scan of \(n) files") { lib.scanNow() }
    _ = timed("rescan, nothing changed") { lib.scanNow() }
    let keys = timed("name index") { Dictionary(uniqueKeysWithValues: s.docs.map { ($0.path, SearchKey($0)) }) }
    print("  →", timed("name search") { NameSearch.search("wd 499", docs: s.docs, keys: keys, limit: 50) }.count)
    print("  →", timed("full text, rare word") { ContentSearch.search("needle", docs: s.docs) }.count)
    print("  →", timed("full text, every file") { ContentSearch.search("markdown 索引", docs: s.docs) }.count)

case "snap":
    guard args.count >= 3 else { fail("snap <in.md> <out.png> [--theme id] [--width n] [--height n] [--line n] [--find q] [--serif] [--full] [--js code]") }
    Snapshotter.run(input: args[1], output: args[2])

default: fail("usage: foliotool check | page | scan | find | grep | bench | snap")
}
