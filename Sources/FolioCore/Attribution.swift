import Foundation

/// Works out which agent and which project a file belongs to.
///
/// An agent is only named when the place or the file says so: an agent's own home folder, a folder
/// named after it, its instruction file, front matter, or a folder the user tagged by hand.
/// A project that merely *contains* a CLAUDE.md does not turn every note in it into Claude's work.
public final class Attribution {
    private let home: String
    private let roots: [String]
    private let tags: [(path: String, agent: String)]
    private var projects: [String: (name: String, path: String)?] = [:]
    private var decoded: [String: String?] = [:]
    private let fm = FileManager.default
    /// Judge by names alone. Listing a folder such as Documents blocks until the user has answered the system's question.
    private let namesOnly: Bool

    private static let markers: Set<String> = [
        "package.swift", "package.json", "pyproject.toml", "cargo.toml", "go.mod", "pom.xml", "build.gradle", "gemfile", "composer.json",
        "claude.md", "agents.md", "gemini.md", ".claude", ".cursor", ".obsidian",
    ]

    public init(home: String, roots: [String], tags: [String: String], namesOnly: Bool = false) {
        self.namesOnly = namesOnly
        self.home = home
        self.roots = roots.sorted { $0.count > $1.count }
        self.tags = tags.map { ($0.key, $0.value) }.sorted { $0.path.count > $1.path.count }
    }

    public func attribute(path: String, properties: [String: String]) -> (agent: String?, project: String?, projectPath: String?, kind: DocKind) {
        let dir = (path as NSString).deletingLastPathComponent
        let file = (path as NSString).lastPathComponent
        let kind = Attribution.kind(path: path, file: file)
        let agentHome = agentHome(of: path)
        let project = agentHome != nil ? homeProject(dir: dir) : project(of: dir)
        return (agent(path: path, file: file, home: agentHome, properties: properties), project?.name, project?.path, kind)
    }

    // MARK: Agent

    private func agentHome(of path: String) -> String? {
        guard path.hasPrefix(home + "/") else { return nil }
        let rel = path.dropFirst(home.count + 1)
        return Agent.all.first { $0.homes.contains { rel.hasPrefix($0 + "/") } }?.id
    }

    private func agent(path: String, file: String, home agentHome: String?, properties: [String: String]) -> String? {
        if let tag = tags.first(where: { path.hasPrefix($0.path + "/") }) { return tag.agent.isEmpty ? nil : tag.agent }
        for key in ["agent", "generator", "generated_by", "author", "model", "source"] {
            if let v = properties[key]?.lowercased(), let a = Agent.all.first(where: { v.contains($0.id) }) { return a.id }
        }
        if let agentHome { return agentHome }
        if let a = Agent.byInstruction[file.lowercased()] { return a }
        let root = roots.first { path.hasPrefix($0 + "/") } ?? home
        // Include the root's own name: the library may have been added at `~/work/claude`.
        let base = (root as NSString).deletingLastPathComponent
        let parts = path.dropFirst(base.count).split(separator: "/").dropLast()
        for part in parts.reversed() { if let a = Agent.byFolder[part.lowercased()] { return a } }
        return nil
    }

    // MARK: Project

    /// `~/.claude/projects/-Users-me-code-app/memory/x.md` belongs to the project `app`.
    private func homeProject(dir: String) -> (name: String, path: String)? {
        let parts = dir.split(separator: "/").map(String.init)
        guard let i = parts.firstIndex(of: "projects"), i + 1 < parts.count, parts[i + 1].hasPrefix("-") else { return nil }
        let key = parts[i + 1]
        if decoded[key] == nil, !namesOnly { decoded[key] = .some(decode(key)) }
        guard let path = decoded[key] ?? nil else {
            return (key.split(separator: "-").last.map(String.init) ?? key, dir)
        }
        return ((path as NSString).lastPathComponent, path)
    }

    /// The folder name replaced every `/` (and `.`, `_`, …) with `-`; find the path that really exists.
    private func decode(_ key: String) -> String? {
        let tokens = key.dropFirst().components(separatedBy: "-")
        func walk(_ base: String, _ rest: ArraySlice<String>) -> String? {
            if rest.isEmpty { return base.isEmpty ? nil : base }
            guard let entries = try? fm.contentsOfDirectory(atPath: base.isEmpty ? "/" : base) else { return nil }
            var name = ""
            for n in rest.indices {
                name += (n == rest.startIndex ? "" : "-") + rest[n]
                if name.isEmpty { continue }
                for entry in entries where Attribution.encode(entry) == name {
                    if let hit = walk(base + "/" + entry, rest[(n + 1)...]) { return hit }
                }
            }
            return nil
        }
        return walk("", tokens[...])
    }
    private static func encode(_ s: String) -> String {
        String(String.UnicodeScalarView(s.precomposedStringWithCanonicalMapping.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? $0 : "-" }))
    }

    /// Nearest git repository, else the outermost folder that looks like a project, else the first
    /// folder below the library root that is not just an agent's name.
    private func project(of dir: String) -> (name: String, path: String)? {
        if let hit = projects[dir] { return hit }
        let root = roots.first { dir == $0 || dir.hasPrefix($0 + "/") } ?? (dir as NSString).deletingLastPathComponent
        var chain: [String] = []
        var d = dir
        while d.count > root.count { chain.append(d); d = (d as NSString).deletingLastPathComponent }
        var outer: String?
        for c in chain + [root] where !namesOnly {
            if fm.fileExists(atPath: c + "/.git") { outer = c; break }
            if let names = try? fm.contentsOfDirectory(atPath: c), names.contains(where: { Attribution.markers.contains($0.lowercased()) }) { outer = c }
        }
        let pick = outer ?? chain.reversed().first { Agent.byFolder[($0 as NSString).lastPathComponent.lowercased()] == nil }
        let result = pick.map { (name: ($0 as NSString).lastPathComponent, path: $0) }
        projects[dir] = .some(result)
        return result
    }

    // MARK: Kind

    static func kind(path: String, file: String) -> DocKind {
        let f = file.lowercased()
        let stem = (f as NSString).deletingPathExtension
        if Agent.byInstruction[f] != nil || f.hasSuffix(".mdc") || f == "conventions.md" { return .instruction }
        let p = path.lowercased()
        if p.contains("/memory/") || p.contains("/memories/") || f == "memory.md" { return .memory }
        if f == "skill.md" || p.contains("/skills/") { return .skill }
        if stem == "readme" || stem.hasPrefix("readme.") || stem.hasPrefix("readme_") || stem.hasPrefix("readme-") { return .readme }
        if ["changelog", "history", "releases", "release-notes", "更新日志"].contains(stem) { return .changelog }
        func has(_ words: [String]) -> Bool { words.contains { stem.contains($0) } }
        if p.contains("/plans/") || has(["plan", "todo", "roadmap", "task", "计划", "方案", "待办", "路线图"]) { return .plan }
        if has(["design", "spec", "architecture", "prd", "rfc", "adr", "设计", "架构", "规格", "需求"]) { return .design }
        if has(["report", "analysis", "research", "review", "walkthrough", "summary", "audit", "报告", "分析", "调研", "总结", "复盘"]) || p.contains("/分析/") { return .report }
        return .document
    }
}
