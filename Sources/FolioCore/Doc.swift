import Foundation

/// What a document is for, judged from its name and place.
public enum DocKind: String, Codable, CaseIterable, Sendable {
    case document, plan, design, report, readme, changelog, instruction, memory, skill

    public var name: String {
        switch self {
        case .document: "文档"
        case .plan: "计划"
        case .design: "设计"
        case .report: "报告"
        case .readme: "说明"
        case .changelog: "更新日志"
        case .instruction: "指令"
        case .memory: "记忆"
        case .skill: "技能"
        }
    }

    public var symbol: String {
        switch self {
        case .document: "doc.text"
        case .plan: "checklist"
        case .design: "ruler"
        case .report: "chart.bar.doc.horizontal"
        case .readme: "info.circle"
        case .changelog: "clock.arrow.circlepath"
        case .instruction: "signpost.right"
        case .memory: "brain"
        case .skill: "wand.and.stars"
        }
    }
}

/// One Markdown file in the library.
public struct Doc: Identifiable, Hashable, Codable, Sendable {
    public var path: String
    public var title: String
    public var excerpt: String
    public var modified: Date
    public var created: Date
    public var size: Int
    public var kind: DocKind
    public var agent: String?
    /// Display name and folder of the project the file belongs to.
    public var project: String?
    public var projectPath: String?

    public init(path: String, title: String, excerpt: String, modified: Date, created: Date, size: Int,
                kind: DocKind, agent: String?, project: String?, projectPath: String?) {
        self.path = path; self.title = title; self.excerpt = excerpt; self.modified = modified; self.created = created
        self.size = size; self.kind = kind; self.agent = agent; self.project = project; self.projectPath = projectPath
    }

    public var id: String { path }
    public var url: URL { URL(fileURLWithPath: path) }
    public var fileName: String { (path as NSString).lastPathComponent }
    public var directory: String { (path as NSString).deletingLastPathComponent }

    public static func == (a: Doc, b: Doc) -> Bool {
        a.path == b.path && a.modified == b.modified && a.size == b.size && a.title == b.title && a.agent == b.agent && a.project == b.project
    }
    public func hash(into h: inout Hasher) { h.combine(path) }
}

public enum Markdown {
    public static let extensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "mdx", "mdc"]

    public static func isMarkdown(_ path: String) -> Bool {
        guard let dot = path.utf8.lastIndex(of: UInt8(ascii: ".")) else { return false }
        return extensions.contains(path[path.index(after: dot)...].lowercased())
    }

    /// UTF-8 first, then the encodings Chinese text files still turn up in.
    public static func decode(_ data: Data) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let s = String(data: data, encoding: .utf16) { return s }
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let s = String(data: data, encoding: gb) { return s }
        return String(decoding: data, as: UTF8.self)
    }
}
