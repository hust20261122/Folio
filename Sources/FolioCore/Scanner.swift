import Foundation

/// Finds Markdown files under a folder, skipping what nobody wants to read:
/// dependencies, build products, caches, app bundles.
public struct Scanner: Sendable {
    public struct File: Sendable { public var path: String; public var modified: Date; public var created: Date; public var size: Int }

    public static let defaultIgnored: Set<String> = [
        "node_modules", "bower_components", "vendor", "pods", "carthage", "site-packages", "dist-packages", "venv", "env", "__pycache__",
        "build", "dist", "out", "target", "deriveddata", "library", "third_party", "thirdparty", "external", "coverage", "tmp", "temp",
        // inside agent homes
        "builtin", "cache", "caches", "marketplaces", "extensions", "worktrees", "shell-snapshots", "file-history", "telemetry", "statsig",
    ]
    /// Hidden folders are skipped unless they hold agent output or project docs.
    static let visibleHidden: Set<String> = Set(Agent.all.flatMap { $0.folders.filter { $0.hasPrefix(".") } } + [".agents", ".github", ".ai"])
    static let bundles: Set<String> = ["app", "framework", "bundle", "xcodeproj", "xcworkspace", "xcassets", "photoslibrary", "musiclibrary", "lproj", "plugin", "appex", "dsym"]

    public var ignored: Set<String>
    public init(extraIgnored: [String] = []) {
        ignored = Scanner.defaultIgnored.union(extraIgnored.map { $0.lowercased() })
    }

    public func skips(directory name: String) -> Bool {
        let n = name.lowercased()
        if n.hasPrefix(".") { return !Scanner.visibleHidden.contains(n) }
        if ignored.contains(n) { return true }
        if let dot = n.lastIndex(of: "."), Scanner.bundles.contains(String(n[n.index(after: dot)...])) { return true }
        return false
    }

    /// Whether a path found by the file watcher belongs to the library.
    public func accepts(path: String, root: String) -> Bool {
        guard path.hasPrefix(root + "/"), Markdown.isMarkdown(path) else { return false }
        let parts = path.dropFirst(root.count + 1).split(separator: "/")
        return !parts.dropLast().contains { skips(directory: String($0)) }
    }

    public func scan(root: String) -> [File] {
        var found: [File] = []
        var stack = [root]
        while let dir = stack.popLast() {
            guard let d = opendir(dir) else { continue }
            defer { closedir(d) }
            let fd = dirfd(d)
            while let entry = readdir(d) {
                let type = Int32(entry.pointee.d_type)
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
                }
                if type == DT_DIR {
                    if name == "." || name == ".." || skips(directory: name) { continue }
                    stack.append(dir + "/" + name)
                } else if type == DT_REG || type == DT_LNK, Markdown.isMarkdown(name) {
                    var st = Darwin.stat()
                    guard fstatat(fd, name, &st, 0) == 0, st.st_mode & S_IFMT == S_IFREG else { continue }
                    found.append(File(path: dir + "/" + name, stat: st))
                }
            }
        }
        return found
    }

    public static func info(path: String) -> File? {
        var st = Darwin.stat()
        guard fstatat(AT_FDCWD, path, &st, 0) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
        return File(path: path, stat: st)
    }
}

extension Scanner.File {
    init(path: String, stat st: Darwin.stat) {
        func date(_ t: timespec) -> Date { Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_nsec) / 1e9) }
        self.init(path: path, modified: date(st.st_mtimespec), created: date(st.st_birthtimespec), size: Int(st.st_size))
    }
}
