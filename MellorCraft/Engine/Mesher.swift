import Foundation

/// Per-block render tables. The page sends these at start-up from its own BLOCK_COLORS /
/// atlas functions, so block appearance has a single source of truth.
struct BlockTables {
    enum Kind: UInt8 { case skip = 0, cube, water, aquatic, flower, sapling, stair, bed, torch, glass }
    /// What each neighbour block reveals: bit 0 cube faces, bit 1 leaf, bit 2 glass faces, bit 3 water faces.
    static let opensCube: UInt8 = 1, isLeaf: UInt8 = 2, opensGlass: UInt8 = 4, opensWater: UInt8 = 8

    var kind = [Kind](repeating: .skip, count: 256)
    var flags = [UInt8](repeating: 0, count: 256)
    var shadow = [Bool](repeating: false, count: 256)
    /// top, side, bottom packed RGBA8 per block.
    var colors = [UInt32](repeating: 0xFFFF_FFFF, count: 256 * 3)
    /// atlas tile per block and face.
    var tiles = [Int](repeating: 0, count: 256 * 6)
    /// stair direction, or fabric block of a bed.
    var extra = [Int](repeating: 0, count: 256)
    var liquid = [Double](repeating: 1, count: 256)
    var tileSize = 16
    var stemTile = 246

    static func pack(_ r: Double, _ g: Double, _ b: Double) -> UInt32 {
        func c(_ v: Double) -> UInt32 { UInt32(clamp(jsRound(v * 255), 0, 255)) }
        return c(r) | c(g) << 8 | c(b) << 16 | 0xFF00_0000
    }

    init?(json j: [String: Any]) {
        func ints(_ k: String, _ n: Int) -> [Int]? {
            guard let a = j[k] as? [NSNumber], a.count == n else { return nil }
            return a.map { $0.intValue }
        }
        func doubles(_ k: String, _ n: Int) -> [Double]? {
            guard let a = j[k] as? [NSNumber], a.count == n else { return nil }
            return a.map { $0.doubleValue }
        }
        guard let k = ints("kind", 256), let f = ints("flags", 256), let s = ints("shadow", 256), let c = doubles("colors", 256 * 9),
              let t = ints("tiles", 256 * 6), let e = ints("extra", 256), let l = doubles("liquid", 256),
              let size = (j["tileSize"] as? NSNumber)?.intValue, let stem = (j["stemTile"] as? NSNumber)?.intValue,
              size > 0, (0..<256).contains(stem), t.allSatisfy({ (0..<256).contains($0) }), e.allSatisfy({ (0..<256).contains($0) }) else { return nil }
        for i in 0..<256 {
            kind[i] = Kind(rawValue: UInt8(clamping: k[i])) ?? .skip
            flags[i] = UInt8(clamping: f[i]); shadow[i] = s[i] != 0
            for p in 0..<3 { colors[i * 3 + p] = BlockTables.pack(c[i * 9 + p * 3], c[i * 9 + p * 3 + 1], c[i * 9 + p * 3 + 2]) }
        }
        tiles = t; extra = e; liquid = l; tileSize = size; stemTile = stem
    }
}

/// 24-byte vertices: position 3xf32, colour 4xu8, normal 4xi8, uv 2xu16 (all normalised except position).
struct VertexBuffer {
    static let stride = 24
    private(set) var bytes: UnsafeMutableRawPointer
    private(set) var count = 0
    private var capacity: Int
    init(capacity: Int) { self.capacity = capacity; bytes = .allocate(byteCount: capacity * VertexBuffer.stride, alignment: 8) }
    func free() { bytes.deallocate() }
    mutating func reset() { count = 0 }
    /// Room for one quad; returns the address of its first vertex.
    @inline(__always) mutating func quad() -> UnsafeMutableRawPointer {
        if count + 4 > capacity {
            let bigger = UnsafeMutableRawPointer.allocate(byteCount: capacity * 2 * VertexBuffer.stride, alignment: 8)
            bigger.copyMemory(from: bytes, byteCount: count * VertexBuffer.stride)
            bytes.deallocate(); bytes = bigger; capacity *= 2
        }
        defer { count += 4 }
        return bytes + count * VertexBuffer.stride
    }
}

struct MeshRequest {
    static let headerBytes = 24, borderBytes = CHUNK * WORLD_HEIGHT
    static let bodyBytes = headerBytes + CHUNK_BYTES + 4 * borderBytes
    /// Int32 header: cx, cz, dim, maxY, neighbour mask, reserved. Then the chunk, then the touching
    /// layers of the -x, +x, -z, +z neighbours, each indexed [along + y * 16].
    var cx, cz, dim, maxY, mask: Int
    var body: Data

    init?(body: Data) {
        guard body.count == MeshRequest.bodyBytes else { return nil }
        self.body = body
        func i32(_ i: Int) -> Int { body.withUnsafeBytes { Int(Int32(littleEndian: $0.loadUnaligned(fromByteOffset: i * 4, as: Int32.self))) } }
        cx = i32(0); cz = i32(1); dim = i32(2); maxY = i32(3); mask = i32(4)
        guard (0...2).contains(dim) else { return nil }
    }
}

final class Mesher {
    private static let S = 18, SY = 18 * 18
    private let volume = UnsafeMutablePointer<UInt8>.allocate(capacity: 18 * 18 * (WORLD_HEIGHT + 2))
    private var opaque = VertexBuffer(capacity: 8192), glass = VertexBuffer(capacity: 2048), torch = VertexBuffer(capacity: 256)
    private var tables: BlockTables?
    private var cubeUV = [UInt32]()
    deinit { volume.deallocate(); opaque.free(); glass.free(); torch.free() }

    /// Corners of each face as x,y,z bits, in the web renderer's winding (0-1-2, 0-2-3).
    private static let corners: [[(Double, Double, Double)]] = [
        [(0, 1, 0), (0, 1, 1), (1, 1, 1), (1, 1, 0)], [(0, 0, 0), (1, 0, 0), (1, 0, 1), (0, 0, 1)],
        [(1, 0, 0), (1, 1, 0), (1, 1, 1), (1, 0, 1)], [(0, 0, 1), (0, 1, 1), (0, 1, 0), (0, 0, 0)],
        [(0, 0, 1), (1, 0, 1), (1, 1, 1), (0, 1, 1)], [(1, 0, 0), (0, 0, 0), (0, 1, 0), (1, 1, 0)]]
    private static let normals: [UInt32] = [0x00_00_7F_00, 0x00_00_81_00, 0x00_00_00_7F, 0x00_00_00_81, 0x00_7F_00_00, 0x00_81_00_00]
    /// u,v selector per vertex for +y/-y/+x, -x, +z, -z faces.
    private static let uvPattern: [[(Bool, Bool)]] = {
        let base = [(false, true), (false, false), (true, false), (true, true)]
        return [base, base, base, [(true, true), (true, false), (false, false), (false, true)],
                [(false, true), (true, true), (true, false), (false, false)], [(true, true), (false, true), (false, false), (true, false)]]
    }()

    private func uv(_ tile: Int, _ face: Int, _ uw: Double, _ vw: Double) -> (UInt32, UInt32, UInt32, UInt32) {
        let size = Double(tables!.tileSize), atlas = size * 16
        let us = clamp(jsRound(abs(uw) * 16), 1, 16) / 16, vs = clamp(jsRound(abs(vw) * 16), 1, 16) / 16
        let ox = Double(tile % 16) * size, oy = Double(tile / 16) * size
        func q(_ v: Double) -> UInt32 { UInt32(clamp(jsRound(v / atlas * 65535), 0, 65535)) }
        let x0 = q(ox + 0.5), x1 = q(ox + 0.5 + (size - 1) * us), y0 = q(oy + 0.5), y1 = q(oy + 0.5 + (size - 1) * vs)
        func at(_ i: Int) -> UInt32 { let p = Mesher.uvPattern[face][i]; return (p.0 ? x1 : x0) | (p.1 ? y1 : y0) << 16 }
        return (at(0), at(1), at(2), at(3))
    }

    @inline(__always)
    private func vertex(_ p: UnsafeMutableRawPointer, _ i: Int, _ x: Double, _ y: Double, _ z: Double, _ color: UInt32, _ normal: UInt32, _ uv: UInt32) {
        let v = p + i * VertexBuffer.stride
        v.storeBytes(of: Float(x), as: Float.self); v.storeBytes(of: Float(y), toByteOffset: 4, as: Float.self)
        v.storeBytes(of: Float(z), toByteOffset: 8, as: Float.self); v.storeBytes(of: color, toByteOffset: 12, as: UInt32.self)
        v.storeBytes(of: normal, toByteOffset: 16, as: UInt32.self); v.storeBytes(of: uv, toByteOffset: 20, as: UInt32.self)
    }

    private func face(_ out: inout VertexBuffer, _ f: Int, _ x: Double, _ y: Double, _ z: Double, _ sx: Double, _ sy: Double, _ sz: Double, _ color: UInt32, _ tile: Int) {
        let t = f < 2 ? uv(tile, f, sx, sz) : f < 4 ? uv(tile, f, sz, sy) : uv(tile, f, sx, sy)
        let c = Mesher.corners[f], n = Mesher.normals[f], p = out.quad()
        vertex(p, 0, x + c[0].0 * sx, y + c[0].1 * sy, z + c[0].2 * sz, color, n, t.0)
        vertex(p, 1, x + c[1].0 * sx, y + c[1].1 * sy, z + c[1].2 * sz, color, n, t.1)
        vertex(p, 2, x + c[2].0 * sx, y + c[2].1 * sy, z + c[2].2 * sz, color, n, t.2)
        vertex(p, 3, x + c[3].0 * sx, y + c[3].1 * sy, z + c[3].2 * sz, color, n, t.3)
    }

    private struct Tint { var top, side, bottom: UInt32
        init(_ t: UInt32, _ s: UInt32, _ b: UInt32) { top = t; side = s; bottom = b }
        init(_ r: Double, _ g: Double, _ b: Double) { top = BlockTables.pack(r, g, b); side = top; bottom = top }
    }
    private func box(_ out: inout VertexBuffer, _ x0: Double, _ y0: Double, _ z0: Double, _ x1: Double, _ y1: Double, _ z1: Double, _ c: Tint, _ block: Int, tile: Int? = nil) {
        for f in 0..<6 {
            face(&out, f, x0, y0, z0, x1 - x0, y1 - y0, z1 - z0, f == 0 ? c.top : f == 1 ? c.bottom : c.side, tile ?? tables!.tiles[block * 6 + f])
        }
    }

    /// Copies the chunk and its neighbours' touching layers into an 18x18x250 volume, so the
    /// face loop needs no bounds checks or neighbour lookups.
    private func fill(_ r: MeshRequest, _ height: Int, _ generator: Generator) {
        let S = Mesher.S, SY = Mesher.SY, v = volume
        memset(v, 0, SY * (WORLD_HEIGHT + 2))
        r.body.withUnsafeBytes { raw in
            let b = raw.baseAddress! + MeshRequest.headerBytes
            for z in 0..<16 { for y in 0..<height { memcpy(v + 1 + (z + 1) * S + (y + 1) * SY, b + y * 16 + z * 16 * WORLD_HEIGHT, 16) } }
            for side in 0..<4 {
                let layer = (b + CHUNK_BYTES + side * MeshRequest.borderBytes).assumingMemoryBound(to: UInt8.self)
                let known = r.mask & (1 << side) != 0
                for i in 0..<16 {
                    let lx = side == 0 ? 0 : side == 1 ? 17 : i + 1, lz = side == 2 ? 0 : side == 3 ? 17 : i + 1
                    let column = v + lx + lz * S + SY
                    if known { for y in 0..<height { column[y * SY] = layer[i + y * 16] }; continue }
                    // Unloaded neighbour: treat it as rock, or as water above a lake or sea bed.
                    for y in 0..<height { column[y * SY] = B.stone }
                    if r.dim == 0 {
                        let wx = r.cx * 16 + lx - 1, wz = r.cz * 16 + lz - 1, h = generator.hydrology(Double(wx), Double(wz))
                        if h.wet {
                            let top = min(height - 1, h.kind == .lake ? LAKE_SURFACE_Y : WATER_SURFACE_Y)
                            for y in stride(from: generator.height(wx, wz) + 1, through: top, by: 1) { column[y * SY] = B.waterSource }
                        }
                    }
                }
            }
        }
    }

    /// Response: Int32 x 6 (opaque, glass, torch vertex counts, light count, fluid count, reserved),
    /// 256 bytes shadow heights, lights (3xf32), exposed fluid cells (3xi32), then the vertices.
    func build(_ r: MeshRequest, tables t: BlockTables, generator: Generator, newTables: Bool) -> Data {
        if tables == nil || newTables {
            tables = t
            cubeUV = []
            for id in 0..<256 { for f in 0..<6 { let q = uv(t.tiles[id * 6 + f], f, 1, 1); cubeUV += [q.0, q.1, q.2, q.3] } }
        }
        opaque.reset(); glass.reset(); torch.reset()
        let dimHeight = r.dim == 1 ? ALT_WORLD_HEIGHT : WORLD_HEIGHT
        let height = min(dimHeight, max(2, (r.maxY > 0 ? r.maxY : dimHeight - 1) + 2))
        // One layer above the scan is needed for +y neighbours.
        fill(r, min(dimHeight, height + 1), generator)
        let S = Mesher.S, SY = Mesher.SY
        let step = [SY, -SY, 1, -1, S, -S], dx = [0, 0, 1, -1, 0, 0], dz = [0, 0, 0, 0, 1, -1]
        let x0 = Double(r.cx * 16), z0 = Double(r.cz * 16)
        var shadow = [UInt8](repeating: 0, count: 256), lights: [Float] = [], fluid: [Int32] = []
        let planks = Int(B.planks), leaves = Int(B.leaves), wool = Int(B.whiteWool)
        func tint(_ id: Int) -> Tint { Tint(t.colors[id * 3], t.colors[id * 3 + 1], t.colors[id * 3 + 2]) }
        let waterTint = Tint(BlockTables.pack(0.055, 0.23, 0.37), BlockTables.pack(0.035, 0.14, 0.25), BlockTables.pack(0.015, 0.07, 0.15))
        let glassTint = Tint(BlockTables.pack(0.86, 0.96, 1.0), BlockTables.pack(0.70, 0.88, 0.95), BlockTables.pack(0.62, 0.76, 0.82))

        t.kind.withUnsafeBufferPointer { kinds in t.flags.withUnsafeBufferPointer { flags in t.colors.withUnsafeBufferPointer { colors in cubeUV.withUnsafeBufferPointer { uvs in
            for z in 0..<16 { for y in 0..<height { for x in 0..<16 {
                let cell = volume + x + 1 + (z + 1) * S + (y + 1) * SY
                let id = Int(cell[0])
                let kind = kinds[id]
                if kind == .skip { continue }
                if t.shadow[id] { shadow[x + z * 16] = UInt8(max(Int(shadow[x + z * 16]), min(255, y + 1))) }
                let wx = x0 + Double(x), wy = Double(y), wz = z0 + Double(z)
                switch kind {
                case .cube:
                    let leaf = flags[id] & BlockTables.isLeaf != 0
                    for f in 0..<6 {
                        let n = flags[Int(cell[step[f]])]
                        if n & BlockTables.opensCube == 0 && (leaf || n & BlockTables.isLeaf == 0) { continue }
                        let color = colors[id * 3 + (f == 0 ? 0 : f == 1 ? 2 : 1)], normal = Mesher.normals[f]
                        let p = opaque.quad(), u = (id * 6 + f) * 4
                        Mesher.corners[f].withUnsafeBufferPointer { c in
                            for i in 0..<4 { vertex(p, i, wx + c[i].0, wy + c[i].1, wz + c[i].2, color, normal, uvs[u + i]) }
                        }
                    }
                case .water, .aquatic:
                    if kind == .aquatic {
                        let kelp = id == Int(B.kelp), c = kelp ? Tint(0.10, 0.44, 0.24) : Tint(0.24, 0.66, 0.33)
                        let w = (generator.coordHash(r.cx * 16 + x, r.cz * 16 + z, 73512 + y, generator.seed) - 0.5) * 0.2
                        if kelp {
                            box(&opaque, wx + 0.46 + w * 0.35, wy + 0.02, wz + 0.46, wx + 0.54 + w * 0.35, wy + 0.98, wz + 0.54, c, leaves)
                            box(&opaque, wx + 0.30, wy + 0.33, wz + 0.47, wx + 0.70, wy + 0.43, wz + 0.53, c, leaves)
                            box(&opaque, wx + 0.47, wy + 0.56, wz + 0.30, wx + 0.53, wy + 0.66, wz + 0.70, c, leaves)
                        } else {
                            box(&opaque, wx + 0.33 + w * 0.18, wy + 0.02, wz + 0.47, wx + 0.41 + w * 0.18, wy + 0.84, wz + 0.53, c, leaves)
                            box(&opaque, wx + 0.49 - w * 0.12, wy + 0.02, wz + 0.45, wx + 0.57 - w * 0.12, wy + 0.78, wz + 0.55, c, leaves)
                            box(&opaque, wx + 0.60 + w * 0.12, wy + 0.02, wz + 0.47, wx + 0.68 + w * 0.12, wy + 0.72, wz + 0.53, c, leaves)
                        }
                    }
                    let top = t.liquid[id]
                    for f in 0..<6 {
                        let n = cell[step[f]]
                        if f > 1 && n == B.air && r.dim == 0 && fluid.count < 96 {
                            fluid += [Int32(r.cx * 16 + x + dx[f]), Int32(y), Int32(r.cz * 16 + z + dz[f])]
                        }
                        if B.isWater(n) { if f != 0 || t.liquid[Int(n)] >= top { continue } }
                        else if f != 1 && flags[Int(n)] & BlockTables.opensWater == 0 { continue }
                        face(&glass, f, wx, wy, wz, 1, top, 1, f == 0 ? waterTint.top : f == 1 ? waterTint.bottom : waterTint.side, t.tiles[id * 6 + f])
                    }
                case .glass:
                    for f in 0..<6 where flags[Int(cell[step[f]])] & BlockTables.opensGlass != 0 {
                        face(&glass, f, wx, wy, wz, 1, 1, 1, f == 0 ? glassTint.top : f == 1 ? glassTint.bottom : glassTint.side, t.tiles[id * 6 + f])
                    }
                case .flower:
                    let stem = Tint(BlockTables.pack(0.16, 0.48, 0.12), BlockTables.pack(0.12, 0.40, 0.09), BlockTables.pack(0.10, 0.32, 0.07)), c = tint(id)
                    box(&opaque, wx + 0.475, wy + 0.02, wz + 0.475, wx + 0.525, wy + 0.58, wz + 0.525, stem, id, tile: t.stemTile)
                    box(&opaque, wx + 0.32, wy + 0.50, wz + 0.43, wx + 0.68, wy + 0.68, wz + 0.57, c, id)
                    box(&opaque, wx + 0.43, wy + 0.50, wz + 0.32, wx + 0.57, wy + 0.68, wz + 0.68, c, id)
                    box(&opaque, wx + 0.43, wy + 0.60, wz + 0.43, wx + 0.57, wy + 0.76, wz + 0.57, c, id)
                case .sapling:
                    let stem = Tint(BlockTables.pack(0.42, 0.30, 0.14), BlockTables.pack(0.34, 0.22, 0.10), BlockTables.pack(0.28, 0.18, 0.08)), c = tint(id)
                    box(&opaque, wx + 0.46, wy + 0.02, wz + 0.46, wx + 0.54, wy + 0.55, wz + 0.54, stem, id)
                    box(&opaque, wx + 0.28, wy + 0.35, wz + 0.42, wx + 0.72, wy + 0.53, wz + 0.58, c, id)
                    box(&opaque, wx + 0.42, wy + 0.48, wz + 0.28, wx + 0.58, wy + 0.68, wz + 0.72, c, id)
                    box(&opaque, wx + 0.34, wy + 0.62, wz + 0.36, wx + 0.66, wy + 0.80, wz + 0.64, c, id)
                case .stair:
                    let d = t.extra[id], c = tint(id)
                    box(&opaque, wx, wy, wz, wx + 1, wy + 0.5, wz + 1, c, id)
                    box(&opaque, wx + (d == 1 ? 0.5 : 0), wy + 0.5, wz + (d == 2 ? 0.5 : 0), wx + (d == 3 ? 0.5 : 1), wy + 1, wz + (d == 0 ? 0.5 : 1), c, id)
                case .bed:
                    box(&opaque, wx + 0.06, wy + 0.02, wz + 0.06, wx + 0.94, wy + 0.27, wz + 0.94, tint(planks), planks)
                    box(&opaque, wx + 0.05, wy + 0.28, wz + 0.06, wx + 0.95, wy + 0.55, wz + 0.94, tint(id), t.extra[id])
                    box(&opaque, wx + 0.09, wy + 0.56, wz + 0.09, wx + 0.91, wy + 0.62, wz + 0.34, tint(wool), wool)
                case .torch:
                    let stick = Tint(BlockTables.pack(0.72, 0.47, 0.18), BlockTables.pack(0.47, 0.27, 0.09), BlockTables.pack(0.30, 0.16, 0.05))
                    let flame = Tint(BlockTables.pack(1.0, 0.98, 0.62), BlockTables.pack(1.0, 0.64, 0.16), BlockTables.pack(0.92, 0.38, 0.08))
                    box(&torch, wx + 0.43, wy + 0.02, wz + 0.43, wx + 0.57, wy + 0.72, wz + 0.57, stick, id)
                    box(&torch, wx + 0.38, wy + 0.70, wz + 0.38, wx + 0.62, wy + 0.94, wz + 0.62, flame, id)
                    lights += [Float(wx + 0.5), Float(wy + 0.86), Float(wz + 0.5)]
                case .skip: break
                }
            } } }
        } } } }

        var out = Data(capacity: 24 + 256 + lights.count * 4 + fluid.count * 4 + (opaque.count + glass.count + torch.count) * VertexBuffer.stride)
        for v in [opaque.count, glass.count, torch.count, lights.count / 3, fluid.count / 3, 0] { withUnsafeBytes(of: Int32(v).littleEndian) { out.append(contentsOf: $0) } }
        out.append(contentsOf: shadow)
        lights.withUnsafeBytes { out.append(contentsOf: $0) }
        fluid.withUnsafeBytes { out.append(contentsOf: $0) }
        for b in [opaque, glass, torch] where b.count > 0 { out.append(b.bytes.assumingMemoryBound(to: UInt8.self), count: b.count * VertexBuffer.stride) }
        return out
    }
}
