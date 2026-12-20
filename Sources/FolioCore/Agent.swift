import Foundation

/// A coding agent whose Markdown output Folio recognises.
public struct Agent: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    /// Per-user directories, relative to the home folder.
    public let homes: [String]
    /// Directory names that mark a folder as this agent's workspace (`~/Documents/claude/…`).
    public let folders: Set<String>
    /// Files that instruct this agent.
    public let instructions: Set<String>
    public let symbol: String
    public let color: UInt32

    public static let all: [Agent] = [
        Agent(id: "claude", name: "Claude", homes: [".claude"], folders: ["claude", ".claude", "claude-code"],
              instructions: ["claude.md", "claude.local.md"], symbol: "asterisk", color: 0xD97757),
        Agent(id: "gemini", name: "Gemini", homes: [".gemini"], folders: ["gemini", ".gemini", "antigravity", ".antigravity"],
              instructions: ["gemini.md"], symbol: "sparkle", color: 0x4C8DF6),
        Agent(id: "codex", name: "Codex", homes: [".codex"], folders: ["codex", ".codex"],
              instructions: ["agents.md", "agents.override.md"], symbol: "hexagon", color: 0x10A37F),
        Agent(id: "cursor", name: "Cursor", homes: [".cursor"], folders: ["cursor", ".cursor"],
              instructions: [".cursorrules"], symbol: "cursorarrow", color: 0x7C7F88),
        Agent(id: "copilot", name: "Copilot", homes: [".copilot"], folders: ["copilot", ".copilot"],
              instructions: ["copilot-instructions.md"], symbol: "airplane", color: 0x8957E5),
        Agent(id: "opencode", name: "OpenCode", homes: [".config/opencode", ".opencode"], folders: ["opencode", ".opencode"],
              instructions: [], symbol: "chevron.left.forwardslash.chevron.right", color: 0xC9A227),
        Agent(id: "windsurf", name: "Windsurf", homes: [".codeium/windsurf", ".windsurf"], folders: ["windsurf", ".windsurf"],
              instructions: [".windsurfrules"], symbol: "wind", color: 0x09B6A2),
        Agent(id: "kiro", name: "Kiro", homes: [".kiro"], folders: ["kiro", ".kiro"],
              instructions: [], symbol: "cloud", color: 0x9046FF),
        Agent(id: "qwen", name: "Qwen", homes: [".qwen"], folders: ["qwen", ".qwen"],
              instructions: ["qwen.md"], symbol: "circle.hexagongrid", color: 0x615CED),
        Agent(id: "kimi", name: "Kimi", homes: [".kimi"], folders: ["kimi", ".kimi"],
              instructions: [], symbol: "moon", color: 0x3C7BFA),
        Agent(id: "trae", name: "Trae", homes: [".trae", ".trae-cn"], folders: ["trae", ".trae"],
              instructions: [], symbol: "square.stack.3d.up", color: 0xE5484D),
        Agent(id: "droid", name: "Droid", homes: [".factory"], folders: ["droid", ".factory"],
              instructions: [], symbol: "gearshape", color: 0xEE6018),
        Agent(id: "openclaw", name: "OpenClaw", homes: [".openclaw"], folders: ["openclaw", ".openclaw"],
              instructions: ["soul.md"], symbol: "pawprint", color: 0xD64545),
    ]

    private static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    static let byFolder = Dictionary(all.flatMap { a in a.folders.map { ($0, a.id) } }, uniquingKeysWith: { a, _ in a })
    static let byInstruction = Dictionary(all.flatMap { a in a.instructions.map { ($0, a.id) } }, uniquingKeysWith: { a, _ in a })

    public static func find(_ id: String?) -> Agent? { id.flatMap { byID[$0] } }
}
