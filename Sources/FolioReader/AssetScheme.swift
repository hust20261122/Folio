import Foundation
import UniformTypeIdentifiers
import WebKit
import FolioCore

/// Serves `folio://app/…` (bundled page) and `folio://file/?d=…&p=…` (pictures and media next to a document).
/// Only image, audio and video files are ever handed to the page.
final class AssetScheme: NSObject, WKURLSchemeHandler {
    var allowRemoteImages = false
    private let resources: URL
    private var active = Set<ObjectIdentifier>()
    private let queue = DispatchQueue(label: "folio.assets", qos: .userInitiated, attributes: .concurrent)

    init(resources: URL) { self.resources = resources }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        active.insert(ObjectIdentifier(task))
        guard let url = task.request.url else { return finish(task, .failure(URLError(.badURL))) }
        let range = task.request.value(forHTTPHeaderField: "Range")
        let remote = allowRemoteImages
        queue.async { [resources] in
            let result = Result { try AssetScheme.load(url, range: range, resources: resources, remote: remote) }
            DispatchQueue.main.async { self.finish(task, result) }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) { active.remove(ObjectIdentifier(task)) }

    private func finish(_ task: any WKURLSchemeTask, _ result: Result<(HTTPURLResponse, Data), Error>) {
        guard active.remove(ObjectIdentifier(task)) != nil else { return }
        switch result {
        case .success(let (response, data)):
            task.didReceive(response)
            task.didReceive(data)
            task.didFinish()
        case .failure(let error): task.didFailWithError(error)
        }
    }

    private static func load(_ url: URL, range: String?, resources: URL, remote: Bool) throws -> (HTTPURLResponse, Data) {
        let file: URL
        var data: Data
        if url.host() == "app" {
            let name = url.path(percentEncoded: false).drop { $0 == "/" }
            file = resources.appendingPathComponent(String(name)).standardizedFileURL
            guard file.path.hasPrefix(resources.standardizedFileURL.path + "/") else { throw URLError(.noPermissionsToReadFile) }
            data = try Data(contentsOf: file, options: .mappedIfSafe)
            if name == "reader.html" {
                data = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "{{REMOTE}}", with: remote ? " https: http:" : "").utf8)
            }
        } else {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            // URLSearchParams writes spaces as "+", which URLComponents leaves alone.
            func value(_ n: String) -> String? {
                guard let raw = url.query(percentEncoded: true)?.split(separator: "&").first(where: { $0.hasPrefix(n + "=") }) else { return items.first { $0.name == n }?.value }
                return raw.dropFirst(n.count + 1).replacingOccurrences(of: "+", with: " ").removingPercentEncoding
            }
            let dir = value("d") ?? "/"
            guard let path = value("w").map({ Links.attachment($0, from: dir) }) ?? value("p").map({ Links.resolve($0, from: dir) }) ?? nil else { throw URLError(.fileDoesNotExist) }
            file = URL(fileURLWithPath: path)
            guard let type = UTType(filenameExtension: file.pathExtension),
                  type.conforms(to: .image) || type.conforms(to: .audiovisualContent) else { throw URLError(.noPermissionsToReadFile) }
            data = try Data(contentsOf: file, options: .mappedIfSafe)
        }

        var headers = [
            "Content-Type": mime(file), "Cache-Control": url.host() == "app" ? "no-cache" : "max-age=3600",
            "Accept-Ranges": "bytes", "X-Content-Type-Options": "nosniff",
        ]
        var status = 200
        if let range, let m = range.wholeMatch(of: #/bytes=(\d+)-(\d*)/#), let from = Int(m.1), from < data.count {
            let to = min(Int(m.2) ?? data.count - 1, data.count - 1)
            headers["Content-Range"] = "bytes \(from)-\(to)/\(data.count)"
            data = data.subdata(in: from..<(to + 1))
            status = 206
        }
        headers["Content-Length"] = String(data.count)
        return (HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!, data)
    }

    private static func mime(_ f: URL) -> String {
        switch f.pathExtension.lowercased() {
        case "html": "text/html; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "js": "text/javascript; charset=utf-8"
        case "woff2": "font/woff2"
        default: UTType(filenameExtension: f.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        }
    }
}
