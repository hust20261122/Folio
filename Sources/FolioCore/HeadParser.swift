import Foundation

/// Reads a title and a one-paragraph excerpt from the first kilobytes of a file.
public enum HeadParser {
    public struct Head: Sendable { public var title: String?; public var excerpt: String; public var properties: [String: String] }

    static let window = 24 * 1024

    public static func read(path: String) -> Head {
        guard let handle = FileHandle(forReadingAtPath: path) else { return Head(title: nil, excerpt: "", properties: [:]) }
        defer { try? handle.close() }
        var data = (try? handle.read(upToCount: window)) ?? Data()
        if data.count == window { // do not cut a character in half
            while let last = data.last, last & 0xC0 == 0x80 { data.removeLast() }
            if let last = data.last, last >= 0xC0 { data.removeLast() }
        }
        return parse(Markdown.decode(data))
    }

    public static func parse(_ text: String) -> Head {
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)[...]
        var props: [String: String] = [:]
        if let first = lines.first, first.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().prefix(200).firstIndex(where: { let t = $0.trimmingCharacters(in: .whitespaces); return t == "---" || t == "..." }) {
            for line in lines[(lines.startIndex + 1)..<end] {
                guard let colon = line.firstIndex(of: ":"), let c = line.first, !c.isWhitespace, c != "#", c != "-" else { continue }
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                props[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = value
            }
            lines = lines[(end + 1)...]
        }

        var title: String?, fallback: String?, excerpt = "", fence: Substring?, inComment = false
        for (i, raw) in zip(lines.indices, lines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let f = fence { if line.hasPrefix(f) { fence = nil }; continue }
            if line.hasPrefix("```") || line.hasPrefix("~~~") { fence = line.prefix(3); continue }
            if inComment { if line.contains("-->") { inComment = false }; continue }
            if line.hasPrefix("<!--") { inComment = !line.contains("-->"); continue }
            if line.isEmpty { if excerpt.count > 60 { break }; continue }

            if line.hasPrefix("#") {
                let level = line.prefix(while: { $0 == "#" }).count
                let rest = line.dropFirst(level)
                if level <= 6, rest.isEmpty || rest.first!.isWhitespace {
                    let t = strip(String(rest).trimmingCharacters(in: CharacterSet(charactersIn: " #")))
                    if level == 1, title == nil { title = t } else if fallback == nil, excerpt.isEmpty { fallback = t }
                    continue
                }
            }
            if title == nil, let h = line.range(of: #"<h1[^>]*>(.+?)</h1>"#, options: [.regularExpression, .caseInsensitive]) {
                title = strip(String(line[h])); continue
            }
            if title == nil, i + 1 < lines.endIndex, excerpt.isEmpty {
                let under = lines[i + 1].trimmingCharacters(in: .whitespaces)
                if under.count >= 3, under.allSatisfy({ $0 == "=" }) { title = strip(line); continue }
            }
            if line.allSatisfy({ "-=*_ |:+".contains($0) }) || line.hasPrefix("|") || line.hasPrefix("$$") || line.hasPrefix("[^") { continue }
            let t = strip(line)
            if t.isEmpty { continue }
            excerpt += (excerpt.isEmpty ? "" : " ") + t
            if excerpt.count > 180 { break }
        }
        let named = props["title"] ?? props["name"]
        let described = props["description"] ?? props["summary"]
        if let d = described, d.count > 2, !d.hasPrefix(">"), !d.hasPrefix("|") { excerpt = d }
        return Head(title: [named, title].compactMap { $0 }.first { !$0.isEmpty } , excerpt: String(excerpt.prefix(200)), properties: props)
    }

    /// Markdown → plain text, for one line.
    static func strip(_ s: String) -> String {
        var t = s
        if t.contains("<") { t = t.replacingOccurrences(of: #"</?[a-zA-Z][^>]*>"#, with: "", options: .regularExpression) }
        if t.contains("[") {
            t = t.replacingOccurrences(of: #"!\[[^\]]*\]\([^)]*\)"#, with: "", options: .regularExpression)
            t = t.replacingOccurrences(of: #"!?\[\[(?:[^\]|]*\|)?([^\]]+)\]\]"#, with: "$1", options: .regularExpression)
            t = t.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            t = t.replacingOccurrences(of: #"\[\^[^\]]+\]"#, with: "", options: .regularExpression)
            t = t.replacingOccurrences(of: #"^\[![\w-]+\][+-]?\s*"#, with: "", options: .regularExpression)
        }
        t = t.replacingOccurrences(of: #"^(?:>\s*)+|^(?:[-*+]|\d+[.)])\s+(?:\[[ xX]\]\s+)?"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\*\*|__|~~|==|`"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?<![\w*])\*(?=\S)([^*]+)\*(?![\w*])"#, with: "$1", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespaces)
    }
}
