// Development only: serves the app's web folder and the native API over HTTP so the game can be
// run in a desktop browser against the real Swift engine. Not part of the iOS app.
//   Tools/dev-server.sh [port]
import Foundation
#if canImport(Glibc)
import Glibc
let streamType = Int32(SOCK_STREAM.rawValue)
#else
import Darwin
let streamType = SOCK_STREAM
#endif

signal(SIGPIPE, SIG_IGN)
let arguments = CommandLine.arguments
guard arguments.count >= 4, let port = UInt16(arguments[2]) else { fatalError("usage: DevServer <web folder> <port> <storage folder>") }
let web = URL(fileURLWithPath: arguments[1], isDirectory: true).standardizedFileURL
let storage = URL(fileURLWithPath: arguments[3], isDirectory: true)
let router = Router(engine: NativeEngine(), store: KeyValueStore(folder: storage.appendingPathComponent("storage")))
router.onExport = { name, data in
    let safe = name.replacingOccurrences(of: "/", with: "_")
    try? data.write(to: storage.appendingPathComponent("export-" + safe))
}

func respond(_ fd: Int32, _ r: Router.Response) {
    var out = Data("HTTP/1.1 \(r.status) X\r\nContent-Type: \(r.mime)\r\nContent-Length: \(r.body.count)\r\nCache-Control: no-store\r\n\r\n".utf8)
    out.append(r.body)
    out.withUnsafeBytes { p in
        var sent = 0
        while sent < p.count { let n = write(fd, p.baseAddress! + sent, p.count - sent); if n <= 0 { return }; sent += n }
    }
}

func serve(_ fd: Int32) {
    defer { close(fd) }
    var buffer = Data(), chunk = [UInt8](repeating: 0, count: 65536)
    func more() -> Bool { let n = read(fd, &chunk, chunk.count); if n <= 0 { return false }; buffer.append(contentsOf: chunk[0..<n]); return true }
    while true {
        var end = buffer.range(of: Data("\r\n\r\n".utf8))
        while end == nil { if !more() { return }; end = buffer.range(of: Data("\r\n\r\n".utf8)) }
        let head = String(decoding: buffer[buffer.startIndex..<end!.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        buffer = Data(buffer[end!.upperBound...])
        let length = head.first { $0.lowercased().hasPrefix("content-length:") }.flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
        while buffer.count < length { if !more() { return } }
        let body = Data(buffer.prefix(length)); buffer = Data(buffer.dropFirst(length))
        let target = head[0].split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        guard let url = URLComponents(string: target) else { respond(fd, .init(status: 400)); continue }
        if url.path.hasPrefix("/native/") {
            var q: [String: String] = [:]
            for i in url.queryItems ?? [] { q[i.name] = i.value }
            let done = DispatchSemaphore(value: 0)
            router.handle(String(url.path.dropFirst(8)), query: q, body: body) { respond(fd, $0); done.signal() }
            done.wait()
            continue
        }
        let file = web.appendingPathComponent(url.path == "/" ? "index.html" : url.path).standardizedFileURL
        guard file.path.hasPrefix(web.path), var data = try? Data(contentsOf: file) else { respond(fd, .init(status: 404)); continue }
        let html = file.pathExtension == "html"
        if html && url.queryItems?.contains(where: { $0.name == "js" }) != true {
            data = Data("<script>window.__MELLOR_NATIVE__={cores:6,memoryGB:6}</script>".utf8) + data
        }
        respond(fd, .init(mime: html ? "text/html; charset=utf-8" : file.pathExtension == "js" ? "text/javascript" : "application/octet-stream", body: data))
    }
}

let listener = socket(AF_INET, streamType, 0)
var yes: Int32 = 1
setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
var address = sockaddr_in()
address.sin_family = sa_family_t(AF_INET); address.sin_port = port.bigEndian; address.sin_addr.s_addr = inet_addr("127.0.0.1")
let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
guard bound == 0, listen(listener, 64) == 0 else { fatalError("port \(port) is not available") }
print("http://127.0.0.1:\(port)/  (add ?js for the original JavaScript engine)")
fflush(stdout)
while true { let fd = accept(listener, nil, nil); if fd >= 0 { let t = Thread { serve(fd) }; t.stackSize = 1 << 20; t.start() } }
