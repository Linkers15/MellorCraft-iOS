import Foundation

/// Worker threads that generate and mesh chunks. Each thread owns its own generator and caches,
/// so there is no sharing and no locking inside the hot loops.
final class NativeEngine {
    struct World { var id: Int; var seed: Int; var config: GenConfig; var tables: BlockTables }
    typealias Reply = (Data?) -> Void

    /// Lower value runs first.
    enum Priority: Int { case blockEdit = 0, blocking = 1, mesh = 2, generate = 3 }

    private let lock = NSCondition()
    private struct Job { var world: World; var run: (Context) -> Void; var cancel: () -> Void }
    private var queues: [[Job]] = [[], [], [], []]
    private var world: World?
    let threadCount: Int

    final class Context {
        fileprivate(set) var worldID = -1
        fileprivate(set) var generator: Generator!
        fileprivate var meshTablesID = -1
        fileprivate let mesher = Mesher()
        fileprivate func prepare(_ w: World) {
            if worldID != w.id { generator = Generator(seed: w.seed, config: w.config); worldID = w.id }
        }
    }

    init(threads: Int? = nil) {
        // Leave one core for the page's own script and rendering.
        threadCount = threads ?? max(2, min(6, ProcessInfo.processInfo.activeProcessorCount - 1))
        for i in 0..<threadCount {
            // Thread 0 never takes background generation, so edits always have somewhere to run.
            let t = Thread { [weak self] in self?.run(reserved: i == 0) }
            t.name = "chunk-\(i)"; t.stackSize = 1 << 20; t.qualityOfService = .userInitiated
            t.start()
        }
    }

    private func run(reserved: Bool) {
        let context = Context()
        while true {
            lock.lock()
            var job: Job?
            while job == nil {
                for q in queues.indices where !queues[q].isEmpty && !(reserved && q == Priority.generate.rawValue && threadCount > 1) {
                    job = queues[q].removeFirst(); break
                }
                if job == nil { lock.wait() }
            }
            lock.unlock()
            autoreleasepoolIfAvailable { context.prepare(job!.world); job!.run(context) }
        }
    }

    /// Starts a world. The id must differ for every start so stale requests can be recognised.
    func start(_ w: World) {
        lock.lock()
        let dropped = queues.joined()
        world = w; queues = [[], [], [], []]
        lock.unlock()
        for j in dropped { j.cancel() }
    }

    private func submit(_ id: Int, _ p: Priority, _ reply: @escaping Reply, _ work: @escaping (Context, World) -> Data?) {
        lock.lock()
        guard let w = world, w.id == id else { lock.unlock(); reply(nil); return }
        queues[p.rawValue].append(Job(world: w, run: { reply(work($0, w)) }, cancel: { reply(nil) }))
        lock.broadcast()
        lock.unlock()
    }

    /// Reply: Int32 maxY followed by the 63,488 block bytes.
    func generate(world: Int, cx: Int, cz: Int, dim: Int, blocking: Bool, reply: @escaping Reply) {
        submit(world, blocking ? .blocking : .generate, reply) { c, _ in
            let chunk = c.generator.generate(cx, cz, dim: dim)
            var out = Data(capacity: 4 + CHUNK_BYTES)
            withUnsafeBytes(of: Int32(chunk.maxY).littleEndian) { out.append(contentsOf: $0) }
            out.append(contentsOf: chunk.blocks)
            return out
        }
    }

    func mesh(world: Int, body: Data, urgent: Bool, reply: @escaping Reply) {
        guard let r = MeshRequest(body: body) else { reply(nil); return }
        submit(world, urgent ? .blockEdit : .mesh, reply) { c, w in
            let fresh = c.meshTablesID != w.id
            c.meshTablesID = w.id
            return c.mesher.build(r, tables: w.tables, generator: c.generator, newTables: fresh)
        }
    }
}

@inline(__always) private func autoreleasepoolIfAvailable(_ body: () -> Void) {
    #if canImport(ObjectiveC)
    autoreleasepool(invoking: body)
    #else
    body()
    #endif
}
