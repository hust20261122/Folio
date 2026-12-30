import Foundation

/// Resolves links and images written in a document to real files. Never touches the network.
public enum Links {
    /// `./a.png`, `/abs/b.png`, `~/c.png`, `file:///d.png`, or a path relative to a parent folder
    /// (agents often write paths relative to the repository root).
    public static func resolve(_ raw: String, from dir: String) -> String? {
        var p = raw
        if p.lowercased().hasPrefix("file:"), let u = URL(string: p) { p = u.path }
        let candidates = [p, p.removingPercentEncoding ?? p].flatMap { c -> [String] in
            var bare = c
            if let cut = bare.firstIndex(where: { $0 == "#" || $0 == "?" }) { bare = String(bare[..<cut]) }
            return bare == c ? [c] : [c, bare]
        }
        for c in candidates where !c.isEmpty {
            if c.hasPrefix("~/") { if let f = file(NSHomeDirectory() + c.dropFirst(1)) { return f }; continue }
            if c.hasPrefix("/"), let f = file(c) { return f }
            let rel = c.drop { $0 == "/" }
            var d = dir
            for _ in 0..<8 {
                if let f = file(d + "/" + rel) { return f }
                let up = (d as NSString).deletingLastPathComponent
                if up == d || up == "/" || up == NSHomeDirectory() { break }
                d = up
            }
        }
        return nil
    }

    private static func file(_ p: String) -> String? {
        let std = (p as NSString).standardizingPath
        return FileManager.default.fileExists(atPath: std) ? std : nil
    }

    /// The path as it is on the disk: names in their own letters, no symbolic links.
    public static func real(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return (String(cString: p) as NSString).standardizingPath
    }

    /// The file a link names, with or without its `.md`.
    public static func neighbour(_ raw: String, from dir: String) -> String? {
        resolve(raw, from: dir) ?? resolve(raw + ".md", from: dir)
    }

    /// `[[Note]]` / `[[folder/Note]]`: prefer the same vault, then the closest folder.
    public static func wiki(_ name: String, from dir: String, docs: [Doc]) -> Doc? {
        let want = name.lowercased()
        let stem = Markdown.isMarkdown(want) ? (want as NSString).deletingPathExtension : want
        let hits = docs.filter {
            let p = ($0.path.lowercased() as NSString).deletingPathExtension
            return p == stem || p.hasSuffix("/" + stem)
        }
        let pool = hits.isEmpty ? docs.filter { $0.title.lowercased() == stem } : hits
        return pool.max { shared($0.directory, dir) < shared($1.directory, dir) }
    }
    private static func shared(_ a: String, _ b: String) -> Int {
        zip(a.split(separator: "/"), b.split(separator: "/")).prefix { $0 == $1 }.count
    }

    /// `![[photo.png]]`: attachments may live anywhere in the vault (or next door, outside one).
    public static func attachment(_ name: String, from dir: String) -> String? {
        if let direct = resolve(name, from: dir) { return direct }
        var top = (dir as NSString).deletingLastPathComponent, d = dir
        for _ in 0..<8 {
            if FileManager.default.fileExists(atPath: d + "/.obsidian") { top = d; break }
            let up = (d as NSString).deletingLastPathComponent
            if up == d || up == NSHomeDirectory() { break }
            d = up
        }
        let want = (name as NSString).lastPathComponent.lowercased()
        guard let walker = FileManager.default.enumerator(atPath: top) else { return nil }
        var seen = 0
        for case let rel as String in walker {
            seen += 1
            if seen > 60_000 { break }
            let last = (rel as NSString).lastPathComponent
            if last.hasPrefix(".") || Scanner.defaultIgnored.contains(last.lowercased()) { walker.skipDescendants(); continue }
            if last.lowercased() == want { return top + "/" + rel }
        }
        return nil
    }
}
