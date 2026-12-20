import Foundation

/// A folder somebody works in, with everything written about it, whichever agent wrote it.
public struct Project: Identifiable, Hashable, Sendable {
    public let path: String
    /// What its README calls it; the folder name when there is none or it is a whole sentence.
    public let title: String
    public let count: Int
    public let latest: Date
    public var id: String { path }

    /// Most recently touched first. `docs` must be sorted newest first.
    public static func all(in docs: [Doc]) -> [Project] {
        var order: [String] = [], groups: [String: [Doc]] = [:]
        for d in docs {
            guard let p = d.projectPath else { continue }
            if groups[p] == nil { order.append(p) }
            groups[p, default: []].append(d)
        }
        return order.map { p in
            let docs = groups[p]!
            let readme = docs.first { $0.kind == .readme && $0.directory == p && $0.fileName.lowercased() == "readme.md" }
            return Project(path: p, title: readme.flatMap { name(from: $0.title) } ?? docs[0].project ?? (p as NSString).lastPathComponent,
                           count: docs.count, latest: docs[0].modified)
        }
    }

    /// "DualPDF：双栏阅读器" → "DualPDF". Nil when what is left is no name.
    public static func name(from title: String) -> String? {
        var s = title
        for mark in ["——", " — ", " – ", " - ", "：", ": ", " · ", " | ", "｜", "（", " ("] { if let r = s.range(of: mark) { s = String(s[..<r.lowerBound]) } }
        s = s.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        let width = s.unicodeScalars.reduce(0) { $0 + ($1.value < 0x2E80 ? 1 : 2) }
        return (2...20).contains(width) && s.lowercased() != "readme" ? s : nil
    }
}
