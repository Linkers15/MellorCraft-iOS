import Foundation

/// Builds complete 16x248x16 chunks that are byte-identical to the web game's `generateChunk`.
final class Generator: Terrain {
    struct Chunk { var blocks: [UInt8]; var maxY: Int }

    private struct Mega { var cx, cz, cy, rx, rz, ry, ca, sa: Double }
    private struct Deep { var x, y, z, rx, ry, rz: Double }
    private struct Ravine { var ax, az, abx, abz, denom, width, depth, slope, undergroundTop: Double; var cx, cz: Double; var surfaceOpen, underground: Bool }
    private struct RavineRange { var bottom, top: Int; var surfaceOpen: Bool }
    private struct Dungeon { var cx, cz, baseY: Int }
    private enum Kind { case mansion, outpost, cabin }
    private struct Site { var kind: Kind; var cx, cz, radius, baseY: Int; var wood, planks: UInt8 }

    private lazy var structures = Structures(self)
    private var megaCache = CellCache<Mega?>(), deepCache = CellCache<Deep?>(), ravineCache = CellCache<Ravine?>()
    private var dungeonCache = CellCache<Dungeon?>(), siteCache = CellCache<Site?>(), nodeCache = CellCache<Int>()
    private var treeSpotCache = CellCache<(x: Int, z: Int)?>()

    // MARK: Caves

    private func mega(_ x: Int, _ z: Int) -> Mega? {
        let key = CellCache<Mega?>.Key(a: x, b: z)
        if let m = megaCache[key] { return m }
        func h(_ salt: Int) -> Double { coordHash(x, z, salt, seed + salt * 1597) }
        var m: Mega?
        if h(1180) < 0.26 {
            let a = h(1187) * Double.pi * 2
            m = Mega(cx: Double(x * 320 + 55) + h(1181) * 210, cz: Double(z * 320 + 55) + h(1182) * 210,
                     cy: Double(WORLD_Y_ORIGIN + 15) + h(1183) * 30, rx: 56 + h(1184) * 40, rz: 50 + h(1185) * 44,
                     ry: 20 + h(1186) * 16, ca: cos(a), sa: sin(a))
        }
        megaCache[key] = .some(m)
        return m
    }
    private func deep(_ x: Int, _ z: Int) -> Deep? {
        let key = CellCache<Deep?>.Key(a: x, b: z)
        if let d = deepCache[key] { return d }
        func h(_ salt: Int) -> Double { coordHash(x, z, salt, seed) }
        let d: Deep? = h(6012) > 0.30 ? nil : Deep(x: Double(x * 168 + 32) + h(6013) * 104, y: 15 + h(6018) * 20,
            z: Double(z * 168 + 32) + h(6014) * 104, rx: 22 + h(6015) * 24, ry: 10 + h(6017) * 10, rz: 23 + h(6016) * 22)
        deepCache[key] = .some(d)
        return d
    }
    private func isCave(_ x: Double, _ vy: Int, _ z: Double) -> Bool {
        if vy <= 2 || vy > 145 + WORLD_Y_ORIGIN { return false }
        let y = Double(vy - WORLD_Y_ORIGIN), n = caveNoise
        let main = n.octave3D(x * 0.017, y * 0.016, z * 0.017, 3, 0.52)
        // Every other test needs main > 0.185, so most voxels stop after one lookup.
        if main <= 0.185 { return false }
        if main > 0.415 + max(0, (y - 105) / 80) * 0.08 { return true }
        let chamber = n.octave3D(x * 0.008 + 300, y * 0.010, z * 0.008 - 300, 2, 0.56)
        if main > 0.225 && chamber > 0.535 { return true }
        if main > 0.290 && n.octave3D(x * 0.026 - 700, y * 0.014, z * 0.026 + 700, 2, 0.5) > 0.615 { return true }
        return chamber > 0.46 && n.octave3D(x * 0.012 + 1200, y * 0.012, z * 0.012 - 1200, 2, 0.54) > 0.54
    }
    private func isMegaCave(_ x: Double, _ vy: Int, _ z: Double, _ deeps: [Deep], _ megas: [Mega]) -> Bool {
        if vy <= 3 || vy >= 105 + WORLD_Y_ORIGIN { return false }
        let y = Double(vy)
        if vy <= 55 { for d in deeps {
            if abs(x - d.x) >= d.rx || abs(z - d.z) >= d.rz || abs(y - d.y) >= d.ry { continue }
            let a = (x - d.x) / d.rx, b = (y - d.y) / d.ry, c = (z - d.z) / d.rz
            if a * a + b * b + c * c < 1 { return true }
        } }
        for c in megas {
            let dx = x - c.cx, dz = z - c.cz, dy = y - c.cy
            let rx = dx * c.ca + dz * c.sa, rz = -dx * c.sa + dz * c.ca
            if abs(rx) > c.rx * 1.85 || abs(rz) > c.rz * 1.85 || abs(dy) > c.ry * 1.6 { continue }
            let warp = caveNoise.noise3D(x * 0.014 + c.cx * 0.07, y * 0.022 + 113, z * 0.014 - c.cz * 0.09)
            let second = caveNoise.noise3D(x * 0.024 + 913, y * 0.013 - 274, z * 0.024 - 633)
            let wx = rx + c.rx * warp * 0.19, wz = rz + c.rz * second * 0.17, wy = dy + c.ry * (warp - second) * 0.12
            let edge = warp * 0.24 + second * 0.13
            if (wx * wx) / (c.rx * c.rx) + (wz * wz) / (c.rz * c.rz) + (wy * wy) / (c.ry * c.ry) <= 1 + edge { return true }
            let lx = wx - c.rx * 0.42, lz = wz + c.rz * 0.18, ly = wy - c.ry * 0.08
            let qx = c.rx * 0.62, qz = c.rz * 0.58, qy = c.ry * 0.78
            if (lx * lx) / (qx * qx) + (lz * lz) / (qz * qz) + (ly * ly) / (qy * qy) <= 1 + edge * 0.7 { return true }
        }
        return false
    }

    private func ravine(_ x: Int, _ z: Int) -> Ravine? {
        let key = CellCache<Ravine?>.Key(a: x, b: z)
        if let r = ravineCache[key] { return r }
        func h(_ salt: Int) -> Double { coordHash(x, z, salt, seed + salt * 977) }
        var r: Ravine?
        if h(901) <= 0.22 {
            let cx = Double(x * 112 + 12) + h(902) * 88, cz = Double(z * 112 + 12) + h(903) * 88
            let a = h(904) * Double.pi * 2, half = (55 + h(905) * 95) * 0.5
            let ax = cx - cos(a) * half, az = cz - sin(a) * half
            let abx = cx + cos(a) * half - ax, abz = cz + sin(a) * half - az
            r = Ravine(ax: ax, az: az, abx: abx, abz: abz, denom: abx * abx + abz * abz, width: 2.8 + h(906) * 6.8,
                       depth: 18 + h(907) * 35, slope: h(911) < 0.78 ? 10 + h(912) * 32 : 0,
                       undergroundTop: Double(WORLD_Y_ORIGIN + 30) + h(910) * 28, cx: Double(x), cz: Double(z),
                       surfaceOpen: h(908) < 0.62, underground: h(909) < 0.22)
        }
        ravineCache[key] = .some(r)
        return r
    }
    private func ravineRange(_ ix: Int, _ iz: Int, _ height: Int) -> RavineRange? {
        let bx = floorDiv(ix, 112), bz = floorDiv(iz, 112), x = Double(ix), z = Double(iz)
        var best: RavineRange?
        for ox in -1...1 { for oz in -1...1 {
            guard let r = ravine(bx + ox, bz + oz) else { continue }
            let t = clamp(r.denom > 0 ? ((x - r.ax) * r.abx + (z - r.az) * r.abz) / r.denom : 0, 0, 1)
            let dist = hypot(x - (r.ax + r.abx * t), z - (r.az + r.abz * t))
            if dist > r.width { continue }
            let w = r.width * max(0.12, pow(sin(Double.pi * t), 0.72))
            if dist > w { continue }
            let top = r.underground ? r.undergroundTop : Double(height + (r.surfaceOpen ? 2 : -2))
            let inset = pow(dist / max(0.1, w), 1.7) * (r.depth * 0.70)
            let bottom = top - r.depth + (t - 0.5) * r.slope + inset + ravineNoise.noise2D(x * 0.055 + r.cx * 3, z * 0.055 + r.cz * 3) * 2.5
            let range = RavineRange(bottom: max(WORLD_Y_ORIGIN + 2, ifloor(bottom)), top: max(WORLD_Y_ORIGIN + 4, ifloor(top)),
                                    surfaceOpen: r.surfaceOpen && !r.underground)
            if best == nil || range.bottom < best!.bottom { best = range }
        } }
        return best
    }

    // MARK: Ores

    private static let veinOffsets: [(Int, Int, Int)] = [(0, 0, 0), (1, 0, 0), (0, 0, 1), (0, 1, 0), (-1, 0, 0), (0, 0, -1), (0, -1, 0), (1, 1, 0), (-1, 0, 1), (0, 1, -1)]
    private func vein(_ x: Int, _ y: Int, _ z: Int, _ s: Int, _ chance: Double, _ lo: Int, _ hi: Int) -> Bool {
        let cx = x >> 3, cy = y >> 3, cz = z >> 3
        if coordHash(cx, cy, cz, s) >= chance { return false }
        func h(_ i: Int) -> Double { coordHash(cx, cy, cz, s + i) }
        var dx = (x - cx * 8 - 2 - ifloor(h(1) * 4)) * (h(4) < 0.5 ? -1 : 1)
        let dy = (y - cy * 8 - 2 - ifloor(h(2) * 4)) * (h(5) < 0.5 ? -1 : 1)
        var dz = (z - cz * 8 - 2 - ifloor(h(3) * 4)) * (h(6) < 0.5 ? -1 : 1)
        if abs(dx) > 1 || abs(dy) > 1 || abs(dz) > 1 { return false }
        if h(7) < 0.5 { swap(&dx, &dz) }
        let count = lo + ifloor(h(8) * Double(hi - lo + 1))
        for i in 0..<count where Generator.veinOffsets[i] == (dx, dy, dz) { return true }
        return false
    }
    private func rock(_ ix: Int, _ vy: Int, _ iz: Int) -> UInt8 {
        let x = Double(ix), z = Double(iz), y = Double(vy - WORLD_Y_ORIGIN), n = oreNoise
        if vy > 1 {
            if y < 16 && n.noise3D(x * 0.3 + 200, y * 0.3, z * 0.3 + 200) > 0.97 { return B.melloriteOre }
            if y < 24 {
                let depth = y < 0 ? max(2, 16 + y * 0.2) : y
                if n.noise3D(x * 0.25 + 150, y * 0.25, z * 0.25 + 150) > 0.915 + clamp((depth - 6) / 18, 0, 1) * 0.082 { return B.diamondOre }
            }
            if y < 30 && n.noise3D(x * 0.18 + 100, y * 0.18, z * 0.18 + 100) > 0.88
                && n.noise3D(x * 0.5 + 100, y * 0.5, z * 0.5 + 100) > 0.3 { return B.goldOre }
            if vein(ix, vy, iz, 4101, 0.54, 3, 10) { return B.ironOre }
            if vein(ix, vy, iz, 4102, 0.25, 3, 8) { return B.coalOre }
        }
        let d = clamp((20 - y) / 52, 0, 1)
        if d > 0 && coordHash(ix, vy, iz, seed + 8302) < d * d * (3 - 2 * d) { return B.deepslate }
        let v = Double(vy)
        let a = n.noise3D(x * 0.052 + 423, v * 0.052 - 117, z * 0.052 + 731)
        if abs(a) <= 0.66 { return B.stone }
        let b = n.noise3D(x * 0.075 - 511, v * 0.075 + 227, z * 0.075 - 293)
        return a > 0.66 && b > 0.12 ? B.granite : a < -0.66 && b < -0.12 ? B.diorite : B.stone
    }

    // MARK: Structure placement

    private func chance(_ key: String, _ normal: Double) -> Double {
        cfg.kind == .normal ? normal : clamp((cfg.structures[key] ?? 0) / 100, 0, 1)
    }
    private func surfaceHeight(_ x: Int, _ z: Int, _ r: Int) -> Int {
        var m = WORLD_HEIGHT - 1
        for sx in [-r, 0, r] { for sz in [-r, 0, r] { m = min(m, height(x + sx, z + sz)) } }
        return m
    }
    private func dungeon(_ x: Int, _ z: Int) -> Dungeon? {
        let key = CellCache<Dungeon?>.Key(a: x, b: z)
        if let d = dungeonCache[key] { return d }
        var result: Dungeon?
        if coordHash(x, z, 760) < chance("dungeon", 0.20) {
            let cx = x * 56 + 10 + ifloor(coordHash(x, z, 761) * 36), cz = z * 56 + 10 + ifloor(coordHash(x, z, 762) * 36)
            var ocean = false
            for sx in [-4, 0, 4] { for sz in [-4, 0, 4] {
                let b = biome(cx + sx, cz + sz)
                if b == Biome.ocean || b == Biome.deepOcean { ocean = true }
            } }
            let top = ocean ? 0 : surfaceHeight(cx, cz, 4) - 9
            if !ocean && top >= 5 {
                result = Dungeon(cx: cx, cz: cz, baseY: WORLD_Y_ORIGIN + 4 + ifloor(coordHash(x, z, 763) * Double(max(1, top - WORLD_Y_ORIGIN - 3))))
            }
        }
        dungeonCache[key] = .some(result)
        return result
    }
    private func site(_ kind: Kind, _ x: Int, _ z: Int) -> Site? {
        let grid: Int, p: Double, salt: Int, radius: Int, allowed: [Int]
        switch kind {
        case .mansion: (grid, p, salt, radius, allowed) = (128, chance("mansion", 0.05), 610, 15, [Biome.forest, Biome.flowerForest])
        case .outpost: (grid, p, salt, radius, allowed) = (128, chance("outpost", 0.05), 620, 4, [Biome.plains, Biome.savanna, Biome.forest, Biome.flowerForest])
        case .cabin: (grid, p, salt, radius, allowed) = (64, chance("cabin", 0.075), 630, 3, [Biome.mountainsLow, Biome.mountainsMid, Biome.mountainsHigh, Biome.taiga])
        }
        if p <= 0 || coordHash(x, z, salt) >= p { return nil }
        let key = CellCache<Site?>.Key(a: x, b: z, c: salt)
        if let s = siteCache[key] { return s }
        let margin = radius + 4, span = Double(max(1, grid - margin * 2))
        let cx = x * grid + margin + ifloor(coordHash(x, z, salt + 1) * span), cz = z * grid + margin + ifloor(coordHash(x, z, salt + 2) * span)
        let b = biome(cx, cz)
        var s: Site?
        if cfg.kind != .normal || allowed.contains(b) {
            let (wood, planks): (UInt8, UInt8) = b == Biome.savanna ? (B.acaciaWood, B.acaciaPlanks) : b == Biome.taiga ? (B.spruceWood, B.sprucePlanks)
                : b == Biome.jungle ? (B.jungleWood, B.junglePlanks) : (B.wood, B.planks)
            s = Site(kind: kind, cx: cx, cz: cz, radius: radius, baseY: height(cx, cz), wood: wood, planks: planks)
        }
        siteCache[key] = .some(s)
        return s
    }
    /// Structures whose footprint touches the chunk, highest priority first.
    private func sites(_ x0: Int, _ z0: Int) -> [Site] {
        var out: [Site] = []
        for (kind, grid) in [(Kind.mansion, 128), (.outpost, 128), (.cabin, 64)] {
            for x in (floorDiv(x0, grid) - 1)...(floorDiv(x0 + 15, grid) + 1) { for z in (floorDiv(z0, grid) - 1)...(floorDiv(z0 + 15, grid) + 1) {
                guard let s = site(kind, x, z) else { continue }
                if s.cx + s.radius >= x0 && s.cx - s.radius <= x0 + 15 && s.cz + s.radius >= z0 && s.cz - s.radius - 4 <= z0 + 15 { out.append(s) }
            } }
        }
        return out
    }
    private func nodeY(_ x: Int, _ z: Int) -> Int {
        if let y = nodeCache[.init(a: x, b: z)] { return y }
        let safe = surfaceHeight(x * 16, z * 16, 7) - 16
        let y = safe >= 8 ? min(WORLD_Y_ORIGIN + 10 + ifloor(coordHash(x, z, 0) * 7) * 3, safe) : -999
        nodeCache[.init(a: x, b: z)] = y
        return y
    }

    // MARK: Chunks

    func generate(_ cx: Int, _ cz: Int, dim: Int) -> Chunk {
        var blocks = [UInt8](repeating: 0, count: CHUNK_BYTES)
        let maxY = blocks.withUnsafeMutableBufferPointer { b -> Int in
            switch dim {
            case 2: arena(b.baseAddress!, cx, cz); return 55
            case 1: alt(b.baseAddress!, cx, cz); return ALT_WORLD_HEIGHT - 1
            default: return overworld(b.baseAddress!, cx, cz)
            }
        }
        return Chunk(blocks: blocks, maxY: maxY)
    }

    private func arena(_ out: UnsafeMutablePointer<UInt8>, _ cx: Int, _ cz: Int) {
        for x in 0..<16 { for z in 0..<16 {
            let wx = Double(cx * 16 + x), wz = Double(cz * 16 + z), dist = hypot(wx, wz)
            if dist > 35 { continue }
            let top = 48 + ifloor(noise.noise2D(wx * 0.1, wz * 0.1) * 2), bottom = max(1, 48 - ifloor(25 - dist * 0.7))
            for y in stride(from: bottom, through: top, by: 1) { out[voxelIndex(x, y, z)] = y == top ? B.redStone : B.stone }
        } }
    }

    private func mazeAt(_ wx: Int, _ wz: Int) -> (cx: Int, cz: Int, baseY: Int)? {
        let bx = floorDiv(wx, 64), bz = floorDiv(wz, 64)
        for ox in -1...1 { for oz in -1...1 {
            let x = bx + ox, z = bz + oz
            if posRand(x * 15, z * 15) <= 0.70 { continue }
            let cx = x * 64 + 25 + ifloor(posRand(x, z, 6) * 15), cz = z * 64 + 25 + ifloor(posRand(x, z, 7) * 15)
            let dx = wx - cx, dz = wz - cz
            if (abs(dx) <= 20 && abs(dz) <= 20) || (abs(dx) <= 1 && dz >= -24 && dz < -20) {
                return (cx, cz, 4 + ifloor(clamp(posRand(cx, cz, 556), 0, 0.999999) * 20))
            }
        } }
        return nil
    }
    private func shrineAt(_ wx: Int, _ wz: Int) -> (cx: Int, cz: Int, baseY: Int)? {
        // Shrines sit at the centre of a 32-block cell and reach two blocks out.
        let x = floorDiv(wx, 32), z = floorDiv(wz, 32), cx = x * 32 + 16, cz = z * 32 + 16
        if abs(wx - cx) > 2 || abs(wz - cz) > 2 || posRand(x * 25, z * 25) <= 0.70 { return nil }
        for sx in [-5, 0, 5] { for sz in [-5, 0, 5] where mazeAt(cx + sx, cz + sz) != nil { return nil } }
        return (cx, cz, 7 + ifloor(clamp(posRand(cx, cz, 555), 0, 0.999999) * 34))
    }

    private func alt(_ out: UnsafeMutablePointer<UInt8>, _ cx: Int, _ cz: Int) {
        let top = ALT_WORLD_HEIGHT - 1
        var open = [Bool](repeating: false, count: ALT_WORLD_HEIGHT + 2)
        for x in 0..<16 { for z in 0..<16 {
            let ix = cx * 16 + x, iz = cz * 16 + z, wx = Double(ix), wz = Double(iz)
            let maze = mazeAt(ix, iz), shrine = maze == nil ? shrineAt(ix, iz) : nil
            let region = altBiome(ix, iz)
            let threshold = caveNoise.noise2D(wx * 0.0023 + 710, wz * 0.0023 - 710) * 0.065 + caveNoise.noise2D(wx * 0.006 - 410, wz * 0.006 + 410) * 0.018
            for y in 1..<top { open[y] = caveNoise.octave3D(wx * 0.04, Double(y) * 0.04, wz * 0.04, 3, 0.5) > threshold }
            for y in 0...top {
                let i = voxelIndex(x, y, z)
                if y == 0 || y == top { out[i] = B.bedrock; continue }
                if let s = shrine, y - s.baseY >= -5 && y - s.baseY < 5 {
                    let ly = y - s.baseY, ax = abs(ix - s.cx), az = abs(iz - s.cz)
                    out[i] = ly < 0 ? B.cobble : ly == 0 ? B.brick : ly == 1 && ax == 1 && az == 1 ? B.bossFrame : ly == 1 && ax == 2 && az == 2 ? B.torch : B.air
                    continue
                }
                if let m = maze, y >= m.baseY && y - m.baseY <= 15 {
                    out[i] = structures.maze(m.cx, m.cz, ix - m.cx + 20, iz - m.cz + 20, y - m.baseY)
                    continue
                }
                if open[y] { continue }
                let fy = Double(y)
                func gold() -> Bool { oreNoise.noise3D(wx * 0.18 + 100, fy * 0.18, wz * 0.18 + 100) > 0.88 }
                if region == 2 { out[i] = open[y + 1] ? B.grass : open[y + 2] ? B.dirt : B.stone }
                else if oreNoise.noise3D(wx * 0.1, fy * 0.1, wz * 0.1) > 0.60 { out[i] = B.dirt }
                else if region == 1 {
                    out[i] = oreNoise.noise3D(wx * 0.25 + 150, fy * 0.25, wz * 0.25 + 150) > 0.95 ? B.diamondOre : gold() ? B.goldOre : B.blueStone
                } else { out[i] = gold() ? B.goldOre : B.redStone }
            }
        } }
    }

    private func overworld(_ out: UnsafeMutablePointer<UInt8>, _ cx: Int, _ cz: Int) -> Int {
        let normal = cfg.kind == .normal, flat = cfg.kind == .flat
        let caves = normal || cfg.caves, ravines = normal || cfg.ravines
        let shaftChance = normal ? 0.5 : clamp(cfg.mineshafts / 100, 0, 1)
        let x0 = cx * 16, z0 = cz * 16
        var maxY = 1
        let siteList = sites(x0, z0)
        var dungeons: [Dungeon] = [], megas: [Mega] = [], deeps: [Deep] = []
        for x in (floorDiv(x0, 56) - 1)...(floorDiv(x0 + 15, 56) + 1) { for z in (floorDiv(z0, 56) - 1)...(floorDiv(z0 + 15, 56) + 1) {
            if let d = dungeon(x, z), d.cx + 4 >= x0, d.cx - 4 <= x0 + 15, d.cz + 4 >= z0, d.cz - 4 <= z0 + 15 { dungeons.append(d) }
        } }
        // 320 and 168 cells are multiples of 8, not 16, so 168 cells can change inside a chunk.
        for ox in -1...1 { for oz in -1...1 { if let m = mega(floorDiv(x0, 320) + ox, floorDiv(z0, 320) + oz) { megas.append(m) } } }
        for x in (floorDiv(x0, 168) - 1)...(floorDiv(x0 + 15, 168) + 1) { for z in (floorDiv(z0, 168) - 1)...(floorDiv(z0 + 15, 168) + 1) {
            if let d = deep(x, z) { deeps.append(d) }
        } }
        func region(_ x: Int, _ z: Int) -> Bool { coordHash(floorDiv(x, 4), floorDiv(z, 4), 50) <= shaftChance }
        func edgeX(_ x: Int, _ z: Int) -> Bool { region(x, z) && coordHash(x, z, 2) < 0.52 }
        func edgeZ(_ x: Int, _ z: Int) -> Bool { region(x, z) && coordHash(x, z, 3) < 0.52 }

        for x in 0..<16 { for z in 0..<16 {
            let wx = x0 + x, wz = z0 + z, fx = Double(wx), fz = Double(wz)
            let bio = biome(wx, wz), h = height(wx, wz)
            let hydro = normal ? hydrology(fx, fz) : nil
            let marine = bio == Biome.ocean || bio == Biome.deepOcean
            let sandy = marine || bio == Biome.river || bio == Biome.lake || bio == Biome.beach
            let wet = hydro?.wet ?? (marine && h < WATER_SURFACE_Y)
            let waterTop = hydro?.kind == .lake ? LAKE_SURFACE_Y : WATER_SURFACE_Y
            let waterway = wet || (hydro != nil && hydro!.kind != .land)
            let gorge = waterway || !ravines ? nil : ravineRange(wx, wz, h)
            let s = siteList.first { s in
                let dx = abs(wx - s.cx), dz = wz - s.cz
                return (dx <= s.radius && abs(dz) <= s.radius) || (s.kind == .mansion && dx <= 1 && dz >= -19 && dz < -15)
            }
            let dun = marine ? nil : dungeons.first { abs(wx - $0.cx) <= 4 && abs(wz - $0.cz) <= 4 }

            let nx = (wx + 8) >> 4, nz = (wz + 8) >> 4, dnx = wx - nx * 16, dnz = wz - nz * 16
            let inX = abs(dnz) <= 1, inZ = abs(dnx) <= 1
            var shaftY = -999, shaft = false
            func ramp(_ y0: Int, _ y1: Int, _ local: Int) {
                if local >= 0 && local <= 12 && y0 >= 8 && y1 >= 8 {
                    shaftY = Int(jsRound(Double(y0) + Double(y1 - y0) * (Double(local) / 12))); shaft = true
                }
            }
            if inX && inZ {
                if edgeX(nx, nz) || edgeX(nx - 1, nz) || edgeZ(nx, nz) || edgeZ(nx, nz - 1) { shaftY = nodeY(nx, nz); shaft = shaftY >= 8 }
            } else if inX {
                let e = dnx > 0 ? nx : nx - 1
                if edgeX(e, nz) { ramp(nodeY(e, nz), nodeY(e + 1, nz), wx - (e * 16 + 2)) }
            } else if inZ {
                let e = dnz > 0 ? nz : nz - 1
                if edgeZ(nx, e) { ramp(nodeY(nx, e), nodeY(nx, e + 1), wz - (e * 16 + 2)) }
            }
            let buried = shaft && shaftY + 4 <= h - 11
            var top = h
            if let g = gorge { top = max(top, g.top) }
            if let d = dun { top = max(top, d.baseY + 5) }
            if buried { top = max(top, shaftY + 4) }
            if let s = s { top = max(top, s.baseY + (s.kind == .mansion ? 11 : s.kind == .cabin ? 8 : 9)) }
            maxY = max(maxY, min(WORLD_HEIGHT - 1, top + 16))
            let below = s?.kind == .mansion ? 10 : s?.kind == .cabin ? 5 : 7, above = s?.kind == .mansion ? 12 : s?.kind == .cabin ? 9 : 10

            for y in 0...min(WORLD_HEIGHT - 1, max(1, top)) {
                let i = voxelIndex(x, y, z)
                if y == 0 && !flat { out[i] = B.bedrock; continue }
                if let d = dun, y >= d.baseY && y <= d.baseY + 5 {
                    let ly = y - d.baseY, dx = wx - d.cx, dz = wz - d.cz
                    if ly == 0 || ly == 5 || abs(dx) == 4 || abs(dz) == 4 { out[i] = B.cobble }
                    else if ly == 1 && dx == 0 && dz == 0 { out[i] = B.zombieSpawner }
                    else if ly == 1 && dx == 2 && dz == 2 { out[i] = Structures.storageLoot(coordHash(d.cx, d.cz, 764)) }
                    else { out[i] = B.air }
                    continue
                }
                let inSite = s != nil && y - s!.baseY >= -below && y - s!.baseY < above
                let inGorge = gorge != nil && y >= gorge!.bottom && y <= gorge!.top
                if buried && !inSite {
                    let ly = y - shaftY
                    if y > 6 && ly >= 1 && ly <= 4 {
                        let beam = (inX && !inZ && wx % 6 == 0 && (abs(dnz) == 1 || ly == 4)) || (inZ && !inX && wz % 6 == 0 && (abs(dnx) == 1 || ly == 4))
                        out[i] = beam ? B.wood : B.air
                        continue
                    }
                    if ly == 0 && inGorge { out[i] = B.planks; continue }
                }
                if !inSite && (y < h - 1 || (inGorge && gorge!.surfaceOpen && y <= h)) {
                    if inGorge || (caves && y < h - (waterway ? 12 : 3) && (isCave(fx, y, fz) || isMegaCave(fx, y, fz, deeps, megas))) {
                        out[i] = B.air
                        continue
                    }
                }
                if let s = s {
                    let ly = y - s.baseY
                    if ly >= 0 && ly < above { out[i] = siteBlock(s, wx - s.cx, wz - s.cz, ly); continue }
                    if ly < 0 && ly >= -below && y >= h { out[i] = B.cobble; continue }
                }
                if flat { out[i] = flatBlock(y) }
                else if y < h - 4 { out[i] = rock(wx, y, wz) }
                else if y <= h {
                    if sandy || bio == Biome.desertCactus || bio == Biome.desertBarren { out[i] = B.sand }
                    else if bio == Biome.badlands { out[i] = y < h && y % 5 == 0 ? B.terracotta : B.redSand }
                    else if y < h { out[i] = B.dirt }
                    else { out[i] = (bio >= Biome.mountainsLow && bio <= Biome.snowyPlains) ? B.snow : B.grass }
                }
            }

            if wet {
                for y in stride(from: h + 1, through: min(waterTop, WORLD_HEIGHT - 1), by: 1) where out[voxelIndex(x, y, z)] == B.air {
                    out[voxelIndex(x, y, z)] = B.waterSource
                }
                maxY = max(maxY, waterTop + 1)
                if h + 3 < waterTop {
                    let roll = coordHash(wx, wz, 73511, seed)
                    if roll < 0.155 {
                        let kelp = roll < 0.044 && h + 6 < waterTop
                        for layer in stride(from: 1, through: kelp ? min(4, waterTop - h - 2) : 1, by: 1) {
                            let i = voxelIndex(x, h + layer, z)
                            if out[i] != B.waterSource { break }
                            out[i] = kelp ? B.kelp : B.seagrass
                        }
                    }
                }
            }
            if !sandy { decorate(out, cx, cz, x, z, bio, h, hasSite: s != nil) }
        } }
        return min(WORLD_HEIGHT - 1, max(1, maxY))
    }

    private func siteBlock(_ s: Site, _ dx: Int, _ dz: Int, _ ly: Int) -> UInt8 {
        let ax = abs(dx), az = abs(dz)
        switch s.kind {
        case .mansion: return structures.mansion(s.cx, s.cz, dx + 15, dz + 15, ly, s.planks, s.wood)
        case .cabin:
            if ly == 0 { return s.planks }
            if ly >= 5 {
                let roof = 5 + max(0, 3 - az)
                if ly == roof { return ly == 8 ? s.wood : dz < 0 ? B.oakStairsS : B.oakStairsN }
                return ax == 3 && ly < roof ? s.planks : B.air
            }
            if ax == 3 || az == 3 {
                if dz == -3 && dx == 0 && ly <= 2 { return B.air }
                if ax == 3 && az == 3 { return B.cobble }
                return ly == 2 && ((az == 3 && ax == 1) || (ax == 3 && az == 1)) ? B.glass : s.planks
            }
            if ly == 1 && dz == 2 {
                if dx == 2 { return B.beds[ifloor(coordHash(s.cx, s.cz, 9197, seed) * Double(B.beds.count))] }
                if dx == -2 { return B.craftingTable }
            }
            return B.air
        case .outpost:
            if ly == 0 { return B.cobble }
            if ly == 9 { return s.planks }
            if (ax == 4 || az == 4) && !(dz == -4 && dx == 0 && ly < 3) { return ly == 4 || ly == 8 ? s.planks : s.wood }
            if ly == 1 && ax == 2 && az == 2 { return Structures.oreLoot(coordHash(s.cx, s.cz, 650 + (dx > 0 ? 1 : 0) + (dz > 0 ? 2 : 0))) }
            return B.air
        }
    }

    // MARK: Decoration

    private func plainsTreeSpot(_ cx: Int, _ cz: Int) -> (x: Int, z: Int)? {
        let gx = floorDiv(cx, 3), gz = floorDiv(cz, 3), key = CellCache<(x: Int, z: Int)?>.Key(a: gx, b: gz)
        if let s = treeSpotCache[key] { return s }
        var plains: [(Int, Int)] = []
        for x in 0..<3 { for z in 0..<3 where biome((gx * 3 + x) * 16 + 8, (gz * 3 + z) * 16 + 8) == Biome.plains { plains.append((x, z)) } }
        var result: (x: Int, z: Int)?
        if !plains.isEmpty {
            func o(_ s: Int) -> Int { 4 + ifloor(coordHash(gx, gz, s) * 8) }
            let offsets = [(8, 8), (o(931), o(932)), (o(933), o(934))], start = ifloor(coordHash(gx, gz, 930) * Double(plains.count))
            search: for i in 0..<plains.count {
                let c = plains[(start + i) % plains.count]
                for off in offsets {
                    let x = (gx * 3 + c.0) * 16 + off.0, z = (gz * 3 + c.1) * 16 + off.1
                    if uniform(x, z, 2, Biome.plains) { result = (x, z); break search }
                }
            }
        }
        treeSpotCache[key] = .some(result)
        return result
    }
    private func uniform(_ x: Int, _ z: Int, _ r: Int, _ b: Int) -> Bool {
        for dx in -r...r { for dz in -r...r where biome(x + dx, z + dz) != b { return false } }
        return true
    }

    private static let forestFlowers: [UInt8] = [B.whiteFlower, B.pinkFlower, B.purpleFlower, B.blueFlower, B.lightGrayFlower]
    private static let plainsFlowers: [UInt8] = [B.redFlower, B.yellowFlower, B.whiteFlower, B.grayFlower]
    private static let savannaFlowers: [UInt8] = [B.orangeFlower, B.yellowFlower, B.redFlower, B.brownFlower]
    private static let jungleFlowers: [UInt8] = [B.redFlower, B.orangeFlower, B.purpleFlower, B.blueFlower, B.blackFlower]
    private static let allFlowers: [UInt8] = Array(73...83)

    private func decorate(_ out: UnsafeMutablePointer<UInt8>, _ cx: Int, _ cz: Int, _ x: Int, _ z: Int, _ bio: Int, _ h: Int, hasSite: Bool) {
        let ground = out[voxelIndex(x, h, z)]
        if hasSite || ground == B.air || B.isLiquid(ground) || h + 16 >= WORLD_HEIGHT || x < 2 || x > 13 || z < 2 || z > 13 { return }
        let wx = cx * 16 + x, wz = cz * 16 + z
        tree(out, cx, cz, x, z, wx, wz, bio, h)
        if bio == Biome.desertCactus && posRand(wx, wz) < 0.014 {
            for y in 1...(2 + ifloor(posRand(wx, wz, 100) * 3)) where h + y < WORLD_HEIGHT { out[voxelIndex(x, h + y, z)] = B.cactus }
        }
        guard ground == B.grass, out[voxelIndex(x, h + 1, z)] == B.air else { return }
        let odds: Double, flowers: [UInt8]
        switch bio {
        case Biome.flowerForest: (odds, flowers) = (0.34, Generator.allFlowers)
        case Biome.forest: (odds, flowers) = (0.0030, Generator.forestFlowers)
        case Biome.plains: (odds, flowers) = (0.0025, Generator.plainsFlowers)
        case Biome.savanna: (odds, flowers) = (0.0015, Generator.savannaFlowers)
        case Biome.jungle: (odds, flowers) = (0.0020, Generator.jungleFlowers)
        default: return
        }
        if posRand(wx, wz, 301) < odds {
            // Noise can dip just below -1; the web game then stores `undefined`, i.e. air.
            let pick = min(flowers.count - 1, ifloor(posRand(wx, wz, 302) * Double(flowers.count)))
            if pick >= 0 { out[voxelIndex(x, h + 1, z)] = flowers[pick] }
        }
    }

    private func tree(_ out: UnsafeMutablePointer<UInt8>, _ cx: Int, _ cz: Int, _ x: Int, _ z: Int, _ wx: Int, _ wz: Int, _ bio: Int, _ h: Int) {
        let odds: Double, footprint: Int, wood: UInt8, leaf: UInt8
        switch bio {
        case Biome.forest: (odds, footprint, wood, leaf) = (0.092, 2, B.wood, B.leaves)
        case Biome.flowerForest: (odds, footprint, wood, leaf) = (0.062, 2, B.wood, B.leaves)
        case Biome.plains: (odds, footprint, wood, leaf) = (1, 2, B.wood, B.leaves)
        case Biome.taiga: (odds, footprint, wood, leaf) = (0.080, 2, B.spruceWood, B.spruceLeaves)
        case Biome.mountainsLow: (odds, footprint, wood, leaf) = (0.035 * (1 - smoothstep(103, 122, Double(h - WORLD_Y_ORIGIN))), 2, B.spruceWood, B.spruceLeaves)
        case Biome.jungle: (odds, footprint, wood, leaf) = (0.095, 3, B.jungleWood, B.jungleLeaves)
        case Biome.savanna: (odds, footprint, wood, leaf) = (0.004, 3, B.acaciaWood, B.acaciaLeaves)
        default: return
        }
        if bio == Biome.plains || bio == Biome.savanna {
            if x < 4 || x >= 12 || z < 4 || z >= 12 { return }
        } else {
            let choices = Double(max(1, 16 - footprint - 8 - footprint + 1))
            let sx = footprint + ifloor(coordHash(cx, 0, cz, 910 + bio) * choices), sz = footprint + ifloor(coordHash(cx, 0, cz, 930 + bio) * choices)
            if x < sx || x >= sx + 8 || z < sz || z >= sz + 8 { return }
        }
        if bio == Biome.plains {
            guard let s = plainsTreeSpot(cx, cz), s.x == wx && s.z == wz else { return }
        } else if posRand(wx, wz) >= odds { return }
        if !uniform(wx, wz, footprint, bio) { return }

        func put(_ lx: Int, _ ly: Int, _ lz: Int) {
            let tx = x + lx, tz = z + lz
            if tx >= 0 && tx < 16 && tz >= 0 && tz < 16 && h + ly < WORLD_HEIGHT { out[voxelIndex(tx, h + ly, tz)] = wood }
        }
        func leaves(_ lx: Int, _ ly: Int, _ lz: Int) {
            let tx = x + lx, tz = z + lz
            if tx < 0 || tx >= 16 || tz < 0 || tz >= 16 || h + ly >= WORLD_HEIGHT || biome(wx + lx, wz + lz) != bio { return }
            let i = voxelIndex(tx, h + ly, tz)
            if out[i] == B.air || B.isWater(out[i]) { out[i] = leaf }
        }
        switch bio {
        case Biome.taiga, Biome.mountainsLow:
            let trunk = 7 + ifloor(posRand(wx, wz, 50) * 3)
            for y in 1...trunk { put(0, y, 0) }
            for layer in 0...5 {
                let r = layer < 2 ? 1 : (layer < 5 ? 2 : 1)
                for lx in -r...r { for lz in -r...r where abs(lx) + abs(lz) <= r + 1 { leaves(lx, trunk + 1 - layer, lz) } }
            }
            leaves(0, trunk + 2, 0)
        case Biome.savanna:
            let trunk = 5 + ifloor(posRand(wx, wz, 51) * 2), bend = posRand(wx, wz, 52) < 0.5 ? -1 : 1
            for y in 1..<trunk { put(0, y, 0) }
            put(bend, trunk, 0); put(bend * 2, trunk, 0)
            for lx in -3...3 { for lz in -2...2 where Double(lx * lx) / 9 + Double(lz * lz) / 4 <= 1.25 { leaves(bend * 2 + lx, trunk + 1, lz) } }
            for lx in -2...2 { for lz in -1...1 { leaves(bend * 2 + lx, trunk + 2, lz) } }
        case Biome.jungle:
            let trunk = 10 + ifloor(posRand(wx, wz, 55) * 4)
            for y in 1...trunk { put(0, y, 0) }
            for by in [trunk - 4, trunk - 2] {
                let dx = coordHash(wx, by, wz, 56) < 0.5 ? -1 : 1, dz = coordHash(wx, by, wz, 57) < 0.5 ? -1 : 1
                put(dx, by, 0); put(dx * 2, by, dz)
                for lx in -1...1 { for lz in -1...1 { leaves(dx * 2 + lx, by + 1, dz + lz) } }
            }
            for lx in -3...3 { for lz in -3...3 { for ly in 0...2 where hypot(Double(lx), Double(lz)) <= 3.3 - Double(ly) * 0.6 { leaves(lx, trunk + ly, lz) } } }
            leaves(0, trunk + 3, 0)
        default:
            let trunk = 5 + ifloor(posRand(wx, wz, 58) * 3)
            for y in 1...trunk { put(0, y, 0) }
            for lx in -2...2 { for lz in -2...2 { for ly in -1...2 where abs(lx) + abs(lz) <= 3 { leaves(lx, trunk + ly, lz) } } }
        }
    }
}
