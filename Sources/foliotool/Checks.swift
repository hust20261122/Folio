import Foundation
import JavaScriptCore
import FolioCore
import FolioReader

/// Headless checks: the Markdown dialect in JavaScriptCore, the library on a temporary folder.
enum Checks {
    nonisolated(unsafe) static var failures = 0, count = 0
    static func expect(_ ok: Bool, _ what: String, _ detail: @autoclosure () -> String = "") {
        count += 1
        if !ok { failures += 1; print("✗ \(what)  \(detail())") }
    }

    static func run() -> Bool {
        dialect(); heads(); projects(); typography(); library()
        print(failures == 0 ? "✓ \(count) checks passed" : "\(failures) of \(count) checks failed")
        return failures == 0
    }

    // MARK: Projects and type

    static func projects() {
        let names = ["DualPDF：双栏阅读器": "DualPDF", "星火守卫 · Emberguard —— 设计文档": "星火守卫", "Folio": "Folio", "# Moinitor - a monitor": "Moinitor", "语音 → 知识库": "语音 → 知识库"]
        for (title, want) in names { expect(Project.name(from: title) == want, "project name of \(title)", Project.name(from: title) ?? "nil") }
        for title in ["README", "这是一个用来说明整个项目来龙去脉的很长的标题", "·"] { expect(Project.name(from: title) == nil, "no project name in \(title)") }

        func doc(_ path: String, _ title: String, _ age: Double, _ kind: DocKind, _ project: String?) -> Doc {
            Doc(path: path, title: title, excerpt: "", modified: Date(timeIntervalSince1970: 1e9 - age), created: .distantPast, size: 1, kind: kind, agent: nil,
                project: project.map { ($0 as NSString).lastPathComponent }, projectPath: project)
        }
        let all = Project.all(in: [
            doc("/b/plan.md", "计划", 1, .plan, "/b"), doc("/a/README.md", "甲：说明", 2, .readme, "/a"), doc("/c.md", "散篇", 3, .document, nil),
            doc("/b/sub/README.md", "子目录", 4, .readme, "/b"), doc("/a/x.md", "x", 5, .document, "/a"),
        ])
        expect(all.map(\.path) == ["/b", "/a"], "projects by last change", "\(all.map(\.path))")
        expect(all.map(\.title) == ["b", "甲"], "a project is called what its own README says", "\(all.map(\.title))")
        expect(all.map(\.count) == [2, 2], "documents per project")
    }

    static func typography() {
        func read(_ s: String) -> Typography { try! JSONDecoder().decode(Typography.self, from: Data(s.utf8)) }
        let old = read(#"{"face":"sans","size":18,"lineHeight":1.8,"measure":760,"codeFont":"Menlo"}"#)
        expect(old.face == .auto && old.size == 18 && old.measure == 760 && old.codeFont == "Menlo", "the old default face becomes 随主题, the rest stays")
        expect(read(#"{"face":"serif"}"#).face == .serif, "a chosen Songti stays chosen")
        for f in Typography.Face.allCases {
            var t = Typography(); t.face = f
            let back = try! JSONDecoder().decode(Typography.self, from: JSONEncoder().encode(t))
            expect(back == t, "\(f) survives saving")
        }
        for t in Theme.all {
            expect(Typography().bodySerif(in: t) == t.bodySerif, "\(t.name) sets its own face")
            var fixed = Typography(); fixed.face = .serif
            expect(fixed.bodySerif(in: t) && fixed.headSerif(in: t), "\(t.name) follows a fixed face")
        }
    }

    // MARK: Dialect

    static func dialect() {
        let js = JSContext()!
        js.exceptionHandler = { _, e in expect(false, "JavaScript exception", e?.toString() ?? "") }
        js.evaluateScript("var window = globalThis;")
        for f in ["vendor/markdown-it.min.js", "markdown.js"] {
            js.evaluateScript(try! String(contentsOf: WebReader.resources.appendingPathComponent(f), encoding: .utf8))
        }
        let parse = js.evaluateScript("(s, o) => { const r = FolioMarkdown.parse(s, o); return { html: r.blocks.map(b => b.html).join(''), n: r.blocks.length, lines: r.blocks.map(b => b.line).join(), props: JSON.stringify(r.props), toc: r.headings.map(h => h.level + h.id).join() } }")!
        func r(_ s: String, _ o: [String: Any] = [:]) -> [String: Any] { parse.call(withArguments: [s, o])?.toDictionary() as? [String: Any] ?? [:] }
        func html(_ s: String, has want: String..., not: [String] = [], line: UInt = #line) {
            let h = r(s)["html"] as? String ?? ""
            for w in want { expect(h.contains(w), "\(line): \(s.prefix(40).debugDescription) should contain \(w)", h) }
            for w in not { expect(!h.contains(w), "\(line): \(s.prefix(40).debugDescription) should not contain \(w)", h) }
        }
        // Chinese emphasis and line joining
        html("**重点：**后面的文字", has: "<strong>重点：</strong>后面")
        html("他说**“你好”**是问候", has: "<strong>“你好”</strong>是")
        html("这是**`code`**的用法", has: "<strong><code>code</code></strong>")
        html("请看**[链接](a.md)**。", has: "<strong><a href=\"a.md\">链接</a></strong>")
        html("*斜体（注）*后", has: "<em>斜体（注）</em>后")
        html("snake_case_name", has: "snake_case_name", not: ["<em>"])
        html("2 * 3 * 4", has: "2 * 3 * 4", not: ["<em>"])
        html("中文\n换行", has: "中文换行")
        html("word\nword", has: "word\nword")
        // Math, and what is not math
        html("质能 $E=mc^2$ 方程", has: "data-tex=\"E=mc^2\"")
        html("从 $5 涨到 $10，约 $3/月和$8/月", has: "$5", not: ["class=\"math"])
        html("路径 $HOME/bin:$PATH", has: "$HOME", not: ["class=\"math"])
        html(#"行内 \(a+b\) 与 \[x^2\]"#, has: "data-tex=\"a+b\"", "math-display")
        html("$$\n\\sum_i x_i\n$$", has: "math-block", "\\sum_i x_i")
        html("- 项\n\n  $$\n  a\n  $$", has: "<li>", "math-block")
        html("```math\na^2\n```", has: "math-block")
        html("`$x$` 代码", has: "<code>$x$</code>")
        // Callouts
        html("> [!NOTE]\n> 内容", has: "co-note", "<p>内容</p>")
        html("> [!warning]- 折叠**标题**\n> 正文", has: "<details", "折叠<strong>标题</strong>", not: ["open"])
        html("> [!tip]\n> - a\n> - b", has: "co-tip", "<li>a</li>")
        html("::: tip 标题\n正文\n:::\n\n之后", has: "co-tip", "标题", "<p>之后</p>")
        html("> 普通引用", has: "<blockquote>")
        html("H~2~O 和 x^2^", has: "H<sub>2</sub>O", "x<sup>2</sup>")
        html("这是 ~~删掉~~ 的，约 ~3 到 ~5 天", has: "<s>删掉</s>", "~3 到 ~5")
        html("（默认）：“好”", has: "<span class=\"sq\">）</span>", "<span class=\"sq q\">：</span>")
        html("中文。\n\nPlain “English” text.", has: "<p>中文。</p>", "<p lang=\"en\">Plain")
        html("脚注[^a]。\n\n[^a]: 内容", has: "脚注&#8288;<sup")
        // Footnotes
        html("正文[^1]。\n\n[^1]: 脚注**内容**", has: "id=\"fnref-1\"", "<strong>内容</strong>", "class=\"footnotes\"")
        html("没有定义[^x]", has: "[^x]")
        html("行内^[就地写的脚注]", has: "就地写的脚注")
        // Links
        html("见 [[笔记#章节|别名]] 和 [[另一篇]]", has: "data-wiki=\"笔记#章节\"", ">别名</a>", ">另一篇</a>")
        html("![[图.png|300]]", has: "<img src=\"图.png\"", "width=\"300\"")
        html("README.md 与 https://a.com/b，后文", has: "README.md 与", "href=\"https://a.com/b\"", not: ["http://README.md"])
        // Lists, marks, definitions, emoji
        html("- [x] 完成\n- [ ] 未完成", has: "task done", "class=\"tasks\"", "aria-checked=\"false\"")
        html("==高亮==文字 a == b", has: "<mark>高亮</mark>", "a == b")
        html("术语\n: 定义内容", has: "<dt>术语</dt>", "<dd>定义内容</dd>")
        html(":rocket: 12:30:45 :nope:", has: "🚀", "12:30:45", ":nope:")
        // Code
        html("```ts title=\"a.ts\"\nx\n```", has: "titled", "a.ts", "data-lang=\"ts\"")
        html("```12:40:src/app/a.tsx\nx\n```", has: "src/app/a.tsx · 12–40", "data-lang=\"tsx\"")
        html("```mermaid\ngraph TD\n```", has: "<figure class=\"chart\"")
        for f in ["Mermaid", "mmd", "flowchart", "{mermaid}", "{.mermaid}", "mermaid title=\"x\""] { html("```\(f)\nflowchart LR\n  A --> B\n```", has: "<figure class=\"chart\"") }
        html("::: mermaid\ngraph TD\n  A --> B\n:::\n\n后", has: "<figure class=\"chart\"", "<p>后</p>", not: [":::"])
        html("```graph\n1 2 3\n```\n\n```\ngraph TD\n```", has: "data-lang=\"graph\"", not: ["class=\"chart\""])
        html("```{.python .numberLines}\nx\n```\n\n```{r, echo=FALSE}\ny\n```", has: "data-lang=\"python\"", "data-lang=\"r\"")
        html("颜色 `#4B55C8`", has: "class=\"swatch\"")
        html("```\n<script>alert(1)</script>\n```", has: "&lt;script&gt;")
        html("| a | b |\n|---|--:|\n| 1 | 2 |", has: "<div class=\"table\"><table>", "text-align:right")
        // Structure
        html("<details>\n<summary>S</summary>\n\n**x**\n\n</details>\n\n后", has: "<strong>x</strong>")
        expect(r("<details>\n<summary>S</summary>\n\n**x**\n\n</details>\n\n后")["n"] as? Int == 2, "raw HTML spanning blocks stays in one piece")
        let fm = r("---\ntitle: 标题\ntags: [a, b]\nlist:\n  - x\n  - y\n---\n\n# 一\n\n## 二 二\n\n## 二 二")
        expect(fm["props"] as? String == #"[{"key":"title","value":"标题"},{"key":"tags","list":["a","b"]},{"key":"list","list":["x","y"]}]"#, "front matter", "\(fm["props"] ?? "")")
        expect(fm["toc"] as? String == "1一,2二-二,2二-二-1", "heading ids", "\(fm["toc"] ?? "")")
        expect(fm["lines"] as? String == "9,11,13", "line numbers include front matter", "\(fm["lines"] ?? "")")
        expect((r("---\n\n正文\n\n---")["html"] as? String)?.hasPrefix("<hr>") == true, "a rule is not front matter")
        expect((r("a\nb", ["breaks": true])["html"] as? String)?.contains("<br>") == true, "hard line breaks option")
    }

    // MARK: Titles

    static func heads() {
        func h(_ s: String) -> HeadParser.Head { HeadParser.parse(s) }
        expect(h("# 标题 `x`\n\n正文 **重点** [链接](u)。").title == "标题 x", "title from H1")
        expect(h("# 标题\n\n正文 **重点** [链接](u)。").excerpt == "正文 重点 链接。", "excerpt is plain text", h("# 标题\n\n正文 **重点** [链接](u)。").excerpt)
        expect(h("---\ntitle: FM\n---\n# H").title == "FM", "title from front matter")
        expect(h("```\n# 注释\n```\n# 真标题").title == "真标题", "code is not a title")
        expect(h("<h1 align=\"center\">居中</h1>").title == "居中", "HTML title")
        expect(h("只有正文").title == nil, "no title")
        expect(h("正文[^1]，完。").excerpt == "正文，完。", "footnote marks are dropped", h("正文[^1]，完。").excerpt)
        expect(h("- [ ] 待办 [[a|b]]").excerpt == "待办 b", "list markers are dropped", h("- [ ] 待办 [[a|b]]").excerpt)
    }

    // MARK: Library

    static func library() {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.resolvingSymlinksInPath().path + "/folio-check-\(getpid())"
        defer { try? fm.removeItem(atPath: home) }
        func put(_ p: String, _ s: String) {
            let u = URL(fileURLWithPath: home + "/" + p)
            try! fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try! s.write(to: u, atomically: true, encoding: .utf8)
        }
        put("Documents/claude/my-app/README.md", "# My App\n\n说明文字")
        put("Documents/claude/my-app/node_modules/x/README.md", "# 依赖")
        put("Documents/claude/my-app/docs/设计.md", "# 架构设计\n\n提到 [[读书笔记]]，关键字 Needle。")
        put("Documents/vault/CLAUDE.md", "# 规则")
        put("Documents/vault/笔记/读书笔记.md", "随手记")
        put("Documents/vault/附件/pic one.png", "png")
        put("Documents/gemini/net/plan.md", "# 计划")
        put(".claude/plans/happy-plan.md", "# 一个计划")
        put(".claude/projects/\((home + "/Documents/claude/my-app").map { $0.isASCII && ($0.isLetter || $0.isNumber) ? String($0) : "-" }.joined())/memory/MEMORY.md", "- 记忆")
        put(".claude/plugins/cache/p/SKILL.md", "# 插件")

        let config = LibraryConfig(home: home, roots: [home + "/Documents"])
        let lib = Indexer(config: config, cacheURL: nil)
        let s = lib.scanNow()
        func doc(_ suffix: String) -> Doc? { s.docs.first { $0.path.hasSuffix(suffix) } }
        expect(s.docs.count == 7, "dependencies and caches are skipped", s.docs.map(\.path).joined(separator: "\n"))
        expect(doc("my-app/README.md")?.agent == "claude" && doc("my-app/README.md")?.project == "my-app", "agent from folder name, project after it")
        expect(doc("读书笔记.md")?.agent == nil && doc("读书笔记.md")?.title == "读书笔记", "notes beside a CLAUDE.md stay yours")
        expect(doc("vault/CLAUDE.md")?.agent == "claude" && doc("vault/CLAUDE.md")?.kind == .instruction, "instruction file")
        expect(doc("net/plan.md")?.agent == "gemini" && doc("net/plan.md")?.kind == .plan, "gemini plan")
        expect(doc("memory/MEMORY.md")?.project == "my-app", "memory belongs to its project", doc("memory/MEMORY.md")?.project ?? "nil")
        expect(s.agents.first?.agent.id == "claude", "agent groups")
        // Before access to Documents is granted, docs are judged by name: same agent, a usable project, no folder listed.
        if let m = doc("memory/MEMORY.md") {
            let early = Attribution(home: home, roots: config.roots, tags: [:], namesOnly: true).attribute(path: m.path, properties: [:])
            expect(early.agent == "claude" && early.project == "app" && early.kind == .memory, "early attribution needs no disk access", "\(early)")
        }
        expect(s.folders.first?.children.map(\.name) == ["claude", "gemini", "vault"], "folder tree")
        expect(ContentSearch.search("needle 关键字", docs: s.docs).first?.line == 3, "full text search, all words, any case")
        expect(ContentSearch.search("needle 不存在", docs: s.docs).isEmpty, "every word must match")
        let keys = Dictionary(uniqueKeysWithValues: s.docs.map { ($0.path, SearchKey($0)) })
        expect(NameSearch.search("dsbj", docs: s.docs, keys: keys, limit: 5).first?.title == "读书笔记", "pinyin initials")
        expect(NameSearch.search("my read", docs: s.docs, keys: keys, limit: 5).first?.fileName == "README.md", "project + file name")
        expect(Links.wiki("读书笔记", from: home + "/Documents/claude/my-app/docs", docs: s.docs)?.title == "读书笔记", "wiki link")
        let note = home + "/Documents/claude/my-app/docs"
        try? FileManager.default.createSymbolicLink(atPath: home + "/short", withDestinationPath: note)
        expect(Links.real(home + "/short") == Links.real(note) && Links.real(home + "/DOCUMENTS/Claude/MY-APP/docs")?.hasSuffix("/Documents/claude/my-app/docs") == true, "one path for one file", Links.real(home + "/short") ?? "nil")
        expect(Links.real(home + "/nothing") == nil, "no path for no file")
        expect(Links.attachment("pic one.png", from: home + "/Documents/vault/笔记") != nil, "attachment from a sibling folder")
        expect(Links.resolve("docs/%E8%AE%BE%E8%AE%A1.md#x", from: home + "/Documents/claude/my-app/docs") != nil, "encoded, repository-relative link")
        let tagged = Indexer(config: LibraryConfig(home: home, roots: [home + "/Documents"], tags: [home + "/Documents/vault/笔记": "codex"]), cacheURL: nil).scanNow()
        expect(tagged.docs.first { $0.title == "读书笔记" }?.agent == "codex", "folder tagged by hand")

        // First launch while macOS still asks about Documents: agents' own folders first, everything after the answer
        let answer = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var shown: [Snapshot] = []
        let waiting = Indexer(config: config, cacheURL: nil)
        waiting.willScan = { if $0.hasSuffix("/Documents") { answer.wait() } }
        waiting.onSnapshot = { shown.append($0) }
        waiting.start()
        func until(_ ok: () -> Bool) { let end = Date().addingTimeInterval(3); while !ok(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) } }
        until { !shown.isEmpty }
        expect(shown.count == 1 && !shown[0].isComplete && shown[0].docs.count == 2 && shown[0].agents.first?.count == 2, "agents' folders show while access is pending", "\(shown.map(\.docs.count))")
        answer.signal()
        until { shown.last?.isComplete == true }
        expect(shown.last?.docs == s.docs, "the full library follows, projects judged properly", "\(shown.last?.docs.count ?? -1)")

        // Live updates
        let seen = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var latest = Snapshot()
        lib.onSnapshot = { latest = $0; if $0.docs.contains(where: { $0.title == "新产物" }) { seen.signal() } }
        lib.start()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        put("Documents/claude/my-app/new.md", "# 新产物")
        let deadline = Date().addingTimeInterval(5)
        while seen.wait(timeout: .now()) == .timedOut, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        expect(latest.docs.first?.title == "新产物", "a new file shows up by itself")
    }
}
