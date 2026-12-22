import Foundation

/// The page-facing API, independent of transport: the app serves it through WKURLSchemeHandler,
/// the development server over HTTP.
final class Router {
    struct Response { var status = 200; var mime = "application/octet-stream"; var body = Data() }
    let engine: NativeEngine
    let store: KeyValueStore
    /// Called with a file the player exported.
    var onExport: ((String, Data) -> Void)?
    private var lastWorld = 0
    private let lock = NSLock()

    init(engine: NativeEngine, store: KeyValueStore) { self.engine = engine; self.store = store }

    /// `path` excludes the "/native/" prefix.
    func handle(_ path: String, query q: [String: String], body: Data, reply: @escaping (Response) -> Void) {
        func int(_ k: String) -> Int { Int(q[k] ?? "") ?? 0 }
        func binary(_ d: Data?) { reply(d.map { Response(body: $0) } ?? Response(status: 409)) }
        func json(_ o: [String: Any]) { reply(Response(mime: "application/json", body: (try? JSONSerialization.data(withJSONObject: o)) ?? Data())) }
        switch path {
        case "world":
            guard let j = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any], let tables = (j["tables"] as? [String: Any]).flatMap(BlockTables.init(json:)),
                  let seed = (j["seed"] as? NSNumber)?.doubleValue, abs(seed) <= 9007199254740991, seed == seed.rounded() else { reply(Response(status: 400)); return }
            lock.lock(); lastWorld += 1; let id = lastWorld; lock.unlock()
            engine.start(.init(id: id, seed: Int(seed), config: GenConfig(json: j["worldGen"] as? [String: Any] ?? [:]), tables: tables))
            json(["world": id, "threads": engine.threadCount])
        case "chunk":
            let cx = int("x"), cz = int("z"), dim = int("d")
            guard abs(cx) < 1 << 27, abs(cz) < 1 << 27, (0...2).contains(dim) else { reply(Response(status: 400)); return }
            engine.generate(world: int("w"), cx: cx, cz: cz, dim: dim, blocking: q["sync"] == "1", reply: binary)
        case "mesh": engine.mesh(world: int("w"), body: body, urgent: q["urgent"] == "1", reply: binary)
        case "storage": reply(Response(mime: "application/json", body: store.json()))
        case "store": reply(Response(status: store.set(q["key"] ?? "", q["remove"] == "1" ? nil : String(decoding: body, as: UTF8.self)) ? 200 : 400))
        case "export": onExport?(q["name"] ?? "MellorCraft.json", body); json(["ok": true])
        default: reply(Response(status: 404))
        }
    }
}
