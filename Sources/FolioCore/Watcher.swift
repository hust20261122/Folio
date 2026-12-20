import Foundation
import CoreServices

/// FSEvents, coalesced: reports changed Markdown files, or a folder that has to be rescanned.
public final class Watcher {
    public struct Change: Sendable { public var files: Set<String>; public var folders: Set<String> }

    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "folio.watcher", qos: .utility)
    private let handler: (Change) -> Void
    /// FSEvents reports real paths; the library keeps the ones the user chose.
    private var aliases: [(real: String, shown: String)] = []

    public init(_ handler: @escaping (Change) -> Void) { self.handler = handler }
    deinit { stop() }

    public func watch(_ paths: [String]) {
        stop()
        guard !paths.isEmpty else { return }
        aliases = paths.compactMap { p in
            guard let r = realpath(p, nil) else { return nil }
            defer { free(r) }
            let real = String(cString: r)
            return real == p ? nil : (real, p)
        }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, rawPaths, flags, _ in
            let watcher = Unmanaged<Watcher>.fromOpaque(info!).takeUnretainedValue()
            let paths = unsafeBitCast(rawPaths, to: NSArray.self)
            var change = Change(files: [], folders: [])
            for i in 0..<count {
                guard let raw = paths[i] as? String else { continue }
                let path = watcher.shown(raw)
                let f = Int(flags[i])
                if f & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged) != 0 { change.folders.insert(path); continue }
                if f & kFSEventStreamEventFlagItemIsDir != 0 {
                    // Creating or touching a folder says nothing new; moving or deleting one moves its files silently.
                    if f & (kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemRemoved) != 0 { change.folders.insert(path) }
                } else if Markdown.isMarkdown(path) {
                    change.files.insert(path)
                }
            }
            if !change.files.isEmpty || !change.folders.isEmpty { watcher.handler(change) }
        }
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot
        guard let s = FSEventStreamCreate(nil, callback, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25, FSEventStreamCreateFlags(flags)) else { return }
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
        stream = s
    }

    private func shown(_ path: String) -> String {
        for a in aliases where path == a.real || path.hasPrefix(a.real + "/") { return a.shown + path.dropFirst(a.real.count) }
        return path
    }

    public func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s)
        stream = nil
    }
}
