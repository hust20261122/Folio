import Foundation

// MARK: - Finding a document by name

/// Precomputed, folded text of one document for the quick-open matcher.
public struct SearchKey: Sendable {
    let title: [UInt16], file: [UInt16], place: [UInt16], pinyin: [UInt16], initials: [UInt16]
    let source: String

    public init(_ d: Doc) {
        source = d.title
        title = Array(d.title.lowercased().utf16)
        file = Array(d.fileName.lowercased().utf16)
        place = Array(([d.project, Agent.find(d.agent)?.name].compactMap { $0 }.joined(separator: " ")).lowercased().utf16)
        if d.title.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
            let m = NSMutableString(string: d.title)
            CFStringTransform(m, nil, kCFStringTransformMandarinLatin, false)
            CFStringTransform(m, nil, kCFStringTransformStripDiacritics, false)
            let syllables = (m as String).lowercased().split { !$0.isLetter && !$0.isNumber }
            pinyin = Array(syllables.joined().utf16)
            initials = Array(syllables.compactMap { $0.first }.map(String.init).joined().utf16)
        } else { pinyin = []; initials = [] }
    }
}

public enum NameSearch {
    /// fzf-style subsequence score; nil when `q` does not match. Rewards runs, word starts and short targets.
    static func score(_ q: [UInt16], _ t: [UInt16]) -> Int? {
        guard !q.isEmpty, q.count <= t.count else { return nil }
        if let at = find(q, in: t) {
            return 100 + q.count * 12 + (at == 0 ? 50 : boundary(t, at) ? 30 : 0) - min(30, (t.count - q.count) / 2)
        }
        var score = 0, i = 0, last = -2, gaps = 0
        for (j, c) in t.enumerated() where i < q.count && c == q[i] {
            score += j == last + 1 ? 10 : boundary(t, j) ? 8 : 1
            if last >= 0 { gaps += j - last - 1 }
            last = j; i += 1
        }
        guard i == q.count else { return nil }
        let s = score - gaps
        return s > q.count * 3 ? s : nil
    }
    private static func boundary(_ t: [UInt16], _ i: Int) -> Bool {
        guard i > 0 else { return true }
        let p = t[i - 1]
        return !(p >= 97 && p <= 122) && !(p >= 48 && p <= 57) && p < 0x2E80 || t[i] >= 0x2E80
    }
    private static func find(_ q: [UInt16], in t: [UInt16]) -> Int? {
        guard q.count <= t.count else { return nil }
        outer: for s in 0...(t.count - q.count) where t[s] == q[0] {
            for k in 1..<max(1, q.count) where t[s + k] != q[k] { continue outer }
            return s
        }
        return nil
    }

    public static func search(_ query: String, docs: [Doc], keys: [String: SearchKey], limit: Int) -> [Doc] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace).map { Array($0.utf16) }
        guard !terms.isEmpty else { return [] }
        let ascii = terms.map { $0.allSatisfy { $0 < 128 } }
        let now = Date()
        var scored: [(Int, Int)] = []
        for (i, d) in docs.enumerated() {
            guard let key = keys[d.path] else { continue }
            var total = 0, all = true
            for (n, t) in terms.enumerated() {
                var best = score(t, key.title).map { $0 + 20 } ?? Int.min
                if let s = score(t, key.file) { best = max(best, s + 10) }
                if let s = score(t, key.place) { best = max(best, s - 10) }
                if ascii[n], t.count > 1, !key.initials.isEmpty {
                    if let s = find(t, in: key.initials) { best = max(best, 90 + t.count * 10 + (s == 0 ? 30 : 0)) }
                    if let s = find(t, in: key.pinyin) { best = max(best, 80 + t.count * 6 + (s == 0 ? 30 : 0)) }
                }
                if best == Int.min { all = false; break }
                total += best
            }
            guard all else { continue }
            let days = now.timeIntervalSince(d.modified) / 86400
            total += days < 1 ? 24 : days < 7 ? 14 : days < 30 ? 6 : 0
            scored.append((total, i))
        }
        return scored.sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }.prefix(limit).map { docs[$0.1] }
    }
}

// MARK: - Finding text inside documents

public struct ContentHit: Identifiable, Sendable {
    public let doc: Doc
    public let line: Int
    public let snippet: String
    public let count: Int
    public var id: String { doc.path }
}

/// Greps the files themselves in parallel. There is no text index to build, store or let go stale;
/// a personal library is read from the file cache in a few milliseconds.
public enum ContentSearch {
    public static func search(_ query: String, docs: [Doc], limit: Int = 60, isCancelled: @escaping @Sendable () -> Bool = { false }) -> [ContentHit] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace).map { Array($0.utf8) }
        guard !terms.isEmpty else { return [] }
        let foldCase = terms.contains { $0.contains { $0 >= 97 && $0 <= 122 } }
        var results = [(score: Int, hit: ContentHit)?](repeating: nil, count: docs.count)
        results.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            let chunk = 32
            DispatchQueue.concurrentPerform(iterations: (docs.count + chunk - 1) / chunk) { c in
                if isCancelled() { return }
                for i in (c * chunk)..<min(docs.count, (c + 1) * chunk) { out[i] = match(docs[i], terms, foldCase) }
            }
        }
        if isCancelled() { return [] }
        return results.compactMap { $0 }.sorted { $0.score != $1.score ? $0.score > $1.score : $0.hit.doc.modified > $1.hit.doc.modified }
            .prefix(limit).map(\.hit)
    }

    private static func match(_ doc: Doc, _ terms: [[UInt8]], _ foldCase: Bool) -> (score: Int, hit: ContentHit)? {
        guard doc.size < 32 << 20, let data = try? Data(contentsOf: doc.url, options: .mappedIfSafe), !data.isEmpty else { return nil }
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> (score: Int, hit: ContentHit)? in
            var folded: [UInt8] = []
            var base = raw.baseAddress!
            let n = raw.count
            if foldCase {
                folded = [UInt8](unsafeUninitializedCapacity: n) { out, count in
                    let src = raw.bindMemory(to: UInt8.self)
                    for i in 0..<n { let b = src[i]; out[i] = b &+ (b >= 65 && b <= 90 ? 32 : 0) }
                    count = n
                }
            }
            return folded.withUnsafeBytes { f -> (score: Int, hit: ContentHit)? in
                if foldCase { base = f.baseAddress! }
                var first = n, count = 0
                for (k, t) in terms.enumerated() {
                    guard let hit = memmem(base, n, t, t.count) else { return nil }
                    let at = base.distance(to: UnsafeRawPointer(hit))
                    if k == 0 {
                        first = at
                        var p = at
                        while count < 99, let h = memmem(base + p, n - p, t, t.count) { count += 1; p = base.distance(to: UnsafeRawPointer(h)) + t.count }
                    }
                }
                let bytes = raw.bindMemory(to: UInt8.self)
                var line = 1
                for i in 0..<first where bytes[i] == 10 { line += 1 }
                var s = first, e = first
                while s > 0, bytes[s - 1] != 10, first - s < 120 { s -= 1 }
                while e < n, bytes[e] != 10, e - first < 360 { e += 1 }
                while s < first, bytes[s] & 0xC0 == 0x80 { s += 1 }
                while e > first, e < n, bytes[e] & 0xC0 == 0x80 { e -= 1 }
                let cut = s > 0 && bytes[s - 1] != 10
                let text = HeadParser.strip(String(decoding: UnsafeRawBufferPointer(rebasing: raw[s..<e]), as: UTF8.self)
                    .trimmingCharacters(in: CharacterSet(charactersIn: " \t#|")))
                let title = doc.title.lowercased()
                let inTitle = terms.filter { title.contains(String(decoding: $0, as: UTF8.self)) }.count
                let hit = ContentHit(doc: doc, line: line, snippet: (cut ? "…" : "") + text, count: count)
                return (inTitle * 40 + min(count, 30), hit)
            }
        }
    }
}
