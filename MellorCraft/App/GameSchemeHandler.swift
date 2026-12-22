import Foundation
import WebKit

/// Serves the bundled page and the engine's API on mellorcraft://localhost/.
/// WebKit calls this on the main thread and requires replies there too.
final class GameSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "mellorcraft"
    private let router: Router
    private let folders: [URL]
    private var active = Set<ObjectIdentifier>()
    private let files = DispatchQueue(label: "files", qos: .userInitiated)

    init(router: Router, folders: [URL]) {
        self.router = router
        self.folders = folders
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        active.insert(ObjectIdentifier(task))
        let finish: (Router.Response) -> Void = { [weak self] response in
            DispatchQueue.main.async { self?.send(response, to: task, url: url) }
        }
        if url.path.hasPrefix("/native/") {
            var query: [String: String] = [:]
            for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] { query[item.name] = item.value }
            router.handle(String(url.path.dropFirst("/native/".count)), query: query, body: GameSchemeHandler.body(of: task.request), reply: finish)
        } else {
            files.async { [folders] in finish(GameSchemeHandler.file(url.lastPathComponent, in: folders)) }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        // Replying to a stopped task raises an exception.
        active.remove(ObjectIdentifier(task))
    }

    private func send(_ r: Router.Response, to task: WKURLSchemeTask, url: URL) {
        guard active.remove(ObjectIdentifier(task)) != nil else { return }
        let headers = ["Content-Type": r.mime, "Content-Length": String(r.body.count), "Cache-Control": "no-store"]
        guard let response = HTTPURLResponse(url: url, statusCode: r.status, httpVersion: "HTTP/1.1", headerFields: headers) else { return }
        task.didReceive(response)
        task.didReceive(r.body)
        task.didFinish()
    }

    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { return data }
            data.append(contentsOf: buffer[0..<n])
        }
    }

    /// Files are looked up by name only, so a request can never leave these folders.
    private nonisolated static func file(_ name: String, in folders: [URL]) -> Router.Response {
        for folder in folders {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(name), options: .mappedIfSafe) else { continue }
            let mime: String
            switch (name as NSString).pathExtension.lowercased() {
            case "html": mime = "text/html; charset=utf-8"
            case "js": mime = "text/javascript; charset=utf-8"
            case "mp3": mime = "audio/mpeg"
            default: mime = "application/octet-stream"
            }
            return Router.Response(mime: mime, body: data)
        }
        return Router.Response(status: 404, mime: "text/plain")
    }
}
