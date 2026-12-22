import Foundation

@inline(__always) func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { max(lo, min(hi, v)) }
@inline(__always) func smoothstep(_ e0: Double, _ e1: Double, _ v: Double) -> Double {
    let t = clamp((v - e0) / max(0.000001, e1 - e0), 0, 1)
    return t * t * (3 - 2 * t)
}
@inline(__always) func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

enum HydroKind { case land, lake, lakeBank, beach, ocean, deepOcean }
struct Hydro { var kind: HydroKind; var field: Double; var wet = false; var bank = 0.0; var depth = 1.0 }
struct Climate { var heat: Double; var moist: Double
    /// 0 cold, 1 temperate, 2 hot, 3 marine
    var zone: Int { heat >= 0.70 ? 3 : heat >= -0.08 ? 2 : heat >= -0.55 ? 1 : 0 }
}
struct Peak { var x, z, height, spreadLong, spreadCross, c, s, phaseX, phaseZ: Double }
struct Region { var cx, cz: Double; var peaks: [Peak] }
struct Province { var x, z: Double; var biome, zone: Int }

/// Biome, climate, hydrology and height fields. One instance per worker thread: the caches are not shared.
class Terrain {
    let seed: Int
    let cfg: GenConfig
    let noise, biomeNoise, treeNoise, caveNoise, oreNoise, ravineNoise, continentalNoise: SimplexNoise
    private var climateCache = ColumnCache<Climate>(bits: 14)
    private var hydroCache = ColumnCache<Hydro>(bits: 13)
    private var mountainCache = ColumnCache<Double>(bits: 13)
    private var biomeCache = ColumnCache<Int>(bits: 13)
    private var heightCache = ColumnCache<Int>(bits: 13)
    private var regionCache = CellCache<Region?>()
    private var lakeCache = CellCache<Bool>(limit: 6000)
    private var provinceCache = CellCache<Province>()

    init(seed: Int, config: GenConfig) {
        self.seed = seed; cfg = config
        let s = Double(seed)
        noise = SimplexNoise(seed: s); biomeNoise = SimplexNoise(seed: s + 1000); treeNoise = SimplexNoise(seed: s + 2000)
        caveNoise = SimplexNoise(seed: s + 3000); oreNoise = SimplexNoise(seed: s + 4000); ravineNoise = SimplexNoise(seed: s + 5000)
        continentalNoise = SimplexNoise(seed: s + 7000)
    }

    @inline(__always) final func coordHash(_ x: Int, _ y: Int, _ z: Int, _ seed: Int = 0) -> Double {
        var h = Int32(truncatingIfNeeded: x &+ seed) &* 374761393
        h ^= Int32(truncatingIfNeeded: y &+ seed) &* 668265263
        h ^= Int32(truncatingIfNeeded: z &+ seed) &* 878028967
        h = (h ^ Int32(bitPattern: UInt32(bitPattern: h) >> 13)) &* 1274126177
        return Double(h ^ Int32(bitPattern: UInt32(bitPattern: h) >> 16)) / 4294967296.0 + 0.5
    }
    final func posRand(_ x: Int, _ z: Int, _ off: Double = 0) -> Double {
        (treeNoise.noise2D(Double(x) * 0.1 + off, Double(z) * 0.1 + off) + 1) * 0.5
    }

    final func climate(_ x: Double, _ z: Double) -> Climate {
        if let c = climateCache.get(x, z) { return c }
        let n = biomeNoise
        let wx = n.octave(x * 0.0003333333 + 1813, z * 0.0003333333 - 2341, 2, 0.55) * 100
        let wz = n.octave(x * 0.0003333333 - 3411, z * 0.0003333333 + 4187, 2, 0.55) * 100
        let sx = x + wx, sz = z + wz
        let moist = n.octave(sx * 0.0002933333 - 3893, sz * 0.0002933333 + 5819, 3, 0.55) * 1.3
        let base = n.octave(sx * 0.00024 + 1307, sz * 0.00024 - 2417, 3, 0.55) * 1.55
        let ocean = continentalNoise.octave(sx * 0.00032 + 9167, sz * 0.00032 - 7421, 2, 0.57) * 0.40
        let c = Climate(heat: base + ocean - moist * 0.07, moist: moist)
        climateCache.set(x, z, c)
        return c
    }
    final func oceanField(_ x: Double, _ z: Double) -> Double { 0.205 + (climate(x, z).heat - 0.70) * 3.6 }

    private struct Shape { var broad, detail, ridge: Double }
    private func shape(_ x: Double, _ z: Double) -> Shape {
        Shape(broad: noise.octave(x * 0.006, z * 0.006, 4, 0.52),
              detail: noise.octave(x * 0.022 + 400, z * 0.022 - 400, 3, 0.48),
              ridge: 1 - abs(noise.octave(x * 0.0022 + 1200, z * 0.0022 + 1200, 4, 0.55)))
    }
    private func lowland(_ s: Shape, _ c: Climate) -> Double {
        let cold = smoothstep(0.34, 0.72, -c.heat), hot = smoothstep(0.04, 0.45, c.heat)
        var h = 58 + s.broad * 10 + s.detail * 3 + hot * (2 + s.broad * 3) + smoothstep(0.55, 0.82, -c.moist) * 5
        h = mix(h, 80 + s.broad * 9 + s.detail * 2.2 + (s.ridge - 0.5) * 6, cold)
        return h + hot * smoothstep(0.22, 0.68, c.moist) * 3
    }

    // MARK: Lakes and ocean

    private func lakeViable(_ cx: Int, _ cz: Int, _ sx: Double, _ sz: Double, _ radius: Double) -> Bool {
        if let v = lakeCache[.init(a: cx, b: cz)] { return v }
        var ok = true
        for i in 0..<9 {
            let a = Double(i) * Double.pi / 4
            let x = sx + (i == 8 ? 0 : cos(a) * (radius + 74)), z = sz + (i == 8 ? 0 : sin(a) * (radius + 74))
            if lowland(shape(x, z), climate(x, z)) < 65 || oceanField(x, z) > -0.18 || mountainTarget(x, z) > 94 { ok = false; break }
        }
        lakeCache[.init(a: cx, b: cz)] = ok
        return ok
    }

    final func hydrology(_ x: Double, _ z: Double) -> Hydro {
        if let h = hydroCache.get(x, z) { return h }
        let h = computeHydrology(x, z)
        hydroCache.set(x, z, h)
        return h
    }
    private func computeHydrology(_ x: Double, _ z: Double) -> Hydro {
        let field = oceanField(x, z)
        if field > 0.205 { return Hydro(kind: field > 0.70 ? .deepOcean : .ocean, field: field, wet: true) }
        if field > 0.055 { return Hydro(kind: .beach, field: field, bank: clamp((0.205 - field) / 0.15, 0, 1)) }
        let cell = 270.0, cx = ifloor(x / cell), cz = ifloor(z / cell)
        if field < -0.11 && coordHash(cx, cz, 9017, seed) < 0.30 {
            let centerX = (Double(cx) + 0.5 + (coordHash(cx, cz, 9018, seed) - 0.5) * 0.025) * cell
            let centerZ = (Double(cz) + 0.5 + (coordHash(cx, cz, 9019, seed) - 0.5) * 0.025) * cell
            let radius = 25 + coordHash(cx, cz, 9020, seed) * 34
            if !lakeViable(cx, cz, centerX, centerZ, radius) { return Hydro(kind: .land, field: field) }
            let mountainPenalty = smoothstep(69, 103, mountainTarget(x, z))
            let coastal = smoothstep(-0.20, -0.055, field)
            let warp = biomeNoise.noise2D(x * 0.018 + 37, z * 0.018 - 43) * 5
            let dist = hypot(x - centerX, z - centerZ) + warp + mountainPenalty * 120 + coastal * 100
            if dist < radius { return Hydro(kind: .lake, field: field, wet: true, depth: smoothstep(0, 20, radius - dist)) }
            if dist < radius + 72 { return Hydro(kind: .lakeBank, field: field, bank: (dist - radius) / 72) }
        }
        return Hydro(kind: .land, field: field)
    }

    // MARK: Mountains

    private func region(_ cellX: Int, _ cellZ: Int) -> Region? {
        let key = CellCache<Region?>.Key(a: cellX, b: cellZ)
        if let r = regionCache[key] { return r }
        let r = makeRegion(cellX, cellZ)
        regionCache[key] = .some(r)
        return r
    }
    private func makeRegion(_ cellX: Int, _ cellZ: Int) -> Region? {
        let grid = 420.0
        func mh(_ salt: Int) -> Double { coordHash(cellX, cellZ, salt, seed + salt * 131) }
        if mh(900) >= 0.38 { return nil }
        let cx = Double(cellX) * grid + 70 + mh(901) * (grid - 140), cz = Double(cellZ) * grid + 70 + mh(902) * (grid - 140)
        guard climate(cx, cz).zone == 0 else { return nil }
        let samples: [(Double, Double)] = [(0, 0), (230, 0), (-230, 0), (0, 230), (0, -230), (180, 180), (180, -180), (-180, 180), (-180, -180)]
        guard samples.filter({ climate(cx + $0.0, cz + $0.1).zone == 0 }).count >= 7 else { return nil }
        let chainAngle = mh(903) * Double.pi * 2, chainLength = 155 + mh(904) * 130
        let count = 2 + ifloor(mh(905) * 3)
        let roll = mh(906), maxTier = roll < 0.35 ? 0 : (roll < 0.74 ? 1 : 2)
        var peaks: [Peak] = []
        for i in 0..<count {
            let t = Double(i) / Double(count - 1) - 0.5
            let bend = (mh(920 + i) - 0.5) * 95
            let along = t * chainLength + (mh(930 + i) - 0.5) * 55
            let tier = i == count / 2 ? maxTier : ifloor(mh(940 + i) * Double(maxTier + 1))
            let height = tier == 0 ? 100 + floor(mh(950 + i) * 31) : tier == 1 ? 130 + floor(mh(950 + i) * 31) : 161 + floor(mh(950 + i) * 30)
            let broad = tier == 2 ? 1.28 : (tier == 1 ? 1.12 : 1.0)
            let angle = chainAngle + (mh(980 + i) - 0.5) * 0.95
            peaks.append(Peak(x: cx + cos(chainAngle) * along - sin(chainAngle) * bend,
                              z: cz + sin(chainAngle) * along + cos(chainAngle) * bend, height: height,
                              spreadLong: (70 + mh(960 + i) * 65) * broad, spreadCross: (48 + mh(970 + i) * 48) * broad,
                              c: cos(angle), s: sin(angle), phaseX: mh(990 + i) * 4000, phaseZ: mh(1000 + i) * 4000))
        }
        return Region(cx: cx, cz: cz, peaks: peaks)
    }

    /// Target height of the mountain profile here, or 0 when there is no mountain.
    final func mountainTarget(_ x: Double, _ z: Double) -> Double {
        if let m = mountainCache.get(x, z) { return m }
        let m = computeMountain(x, z)
        mountainCache.set(x, z, m)
        return m
    }
    private func computeMountain(_ x: Double, _ z: Double) -> Double {
        guard climate(x, z).zone == 0 else { return 0 }
        let bx = ifloor(x / 420), bz = ifloor(z / 420)
        let scale = 0.5.squareRoot()
        var best = -Double.infinity
        for ox in -1...1 { for oz in -1...1 {
            guard let r = region(bx + ox, bz + oz) else { continue }
            let sx = r.cx + (x - r.cx) / scale, sz = r.cz + (z - r.cz) / scale
            for p in r.peaks {
                let dx = sx - p.x, dz = sz - p.z
                let along = dx * p.c + dz * p.s, cross = -dx * p.s + dz * p.c
                // Noise moves the outline by at most ~40 blocks; skip peaks that cannot reach q2 <= 8.4.
                if abs(along) > p.spreadLong * 2.9 + 40 || abs(cross) > p.spreadCross * 2.9 + 32 { continue }
                let wa = along + noise.octave((sx + p.phaseX) * 0.0032, (sz - p.phaseZ) * 0.0032, 2, 0.5) * 34
                let wc = cross + noise.octave((sx - p.phaseZ) * 0.0041, (sz + p.phaseX) * 0.0041, 2, 0.5) * 27
                let q2 = (wa * wa) / (p.spreadLong * p.spreadLong) + (wc * wc) / (p.spreadCross * p.spreadCross)
                if q2 > 8.4 { continue }
                var profile = exp(-0.5 * q2)
                let outline = 1 + noise.octave((sx + p.phaseX) * 0.007, (sz + p.phaseZ) * 0.007, 3, 0.52) * 0.16
                profile = clamp(profile * outline, 0, 1)
                best = max(best, 88 + (p.height - 88) * (pow(profile, 0.72) * 0.76 + pow(profile, 3.6) * 0.24))
            }
            for i in 0..<(r.peaks.count - 1) {
                let a = r.peaks[i], b = r.peaks[i + 1]
                let vx = b.x - a.x, vz = b.z - a.z, len2 = vx * vx + vz * vz
                if len2 < 1 { continue }
                let t = clamp(((sx - a.x) * vx + (sz - a.z) * vz) / len2, 0, 1)
                let bend = sin(t * Double.pi) * noise.octave((sx + r.cx) * 0.0045, (sz - r.cz) * 0.0045, 2, 0.5) * 42
                let len = len2.squareRoot()
                let px = a.x + vx * t - (vz / len) * bend, pz = a.z + vz * t + (vx / len) * bend
                let width = 66 + (a.spreadCross + b.spreadCross) * 0.19
                let dist = hypot(sx - px, sz - pz)
                let profile = exp(-0.5 * (dist * dist) / (width * width)) * pow(sin(Double.pi * (0.08 + t * 0.84)), 0.55)
                best = max(best, 90 + (min(a.height, b.height) - 10 - 90) * clamp(profile, 0, 1) * 0.78)
            }
        } }
        return best < 88.5 ? 0 : best
    }

    // MARK: Biomes

    private func province(_ cellX: Int, _ cellZ: Int) -> Province {
        let key = CellCache<Province>.Key(a: cellX, b: cellZ)
        if let p = provinceCache[key] { return p }
        let px = (Double(cellX) + 0.5 + (coordHash(cellX, cellZ, 9101, seed) - 0.5) * 0.54) * 176
        let pz = (Double(cellZ) + 0.5 + (coordHash(cellX, cellZ, 9102, seed) - 0.5) * 0.54) * 176
        let c = climate(px, pz), moist = c.moist, r = coordHash(cellX, cellZ, 9372, seed)
        let biome: Int
        switch c.zone {
        case 3: biome = Biome.ocean
        case 0: biome = r < (moist > 0.02 ? 0.72 : 0.28) ? Biome.taiga : Biome.snowyPlains
        case 1:
            let forest = moist > 0.06 ? 0.77 : moist > -0.12 ? 0.49 : 0.22
            biome = r < forest ? (coordHash(cellX, cellZ, 8151, seed) < 0.095 ? Biome.flowerForest : Biome.forest) : Biome.plains
        default:
            if moist > 0.20 { biome = r < 0.77 ? Biome.jungle : Biome.savanna }
            else if moist > -0.07 { biome = r < 0.38 ? Biome.jungle : Biome.savanna }
            else if moist > -0.27 { biome = r < 0.41 ? Biome.savanna : (r < 0.77 ? Biome.desertCactus : Biome.desertBarren) }
            else { biome = r < 0.34 ? Biome.badlands : (r < 0.67 ? Biome.desertBarren : Biome.desertCactus) }
        }
        let p = Province(x: px, z: pz, biome: biome, zone: c.zone)
        provinceCache[key] = p
        return p
    }

    private func baseBiome(_ x: Double, _ z: Double) -> Int {
        let c = climate(x, z), zone = c.zone
        let px = x + biomeNoise.octave(x * 0.0023 + 1741, z * 0.0023 - 1927, 2, 0.55) * 36
        let pz = z + biomeNoise.octave(x * 0.0023 - 2881, z * 0.0023 + 3653, 2, 0.55) * 36
        let cx = ifloor(px / 176), cz = ifloor(pz / 176)
        var nearest = -1, best = Double.infinity
        for dx in -1...1 { for dz in -1...1 {
            let p = province(cx + dx, cz + dz)
            if p.zone != zone { continue }
            let d = (px - p.x) * (px - p.x) + (pz - p.z) * (pz - p.z)
            if d < best { best = d; nearest = p.biome }
        } }
        if nearest >= 0 { return nearest }
        let r = coordHash(ifloor(x / 176), ifloor(z / 176), 9372, seed)
        if zone == 3 { return Biome.ocean }
        if zone == 0 { return c.moist > 0 ? Biome.taiga : Biome.snowyPlains }
        if zone == 1 { return c.moist > 0 ? Biome.forest : Biome.plains }
        if c.moist > 0.16 { return Biome.jungle }
        if c.moist > -0.09 { return Biome.savanna }
        return c.moist < -0.29 && r < 0.35 ? Biome.badlands : r < 0.55 ? Biome.desertCactus : Biome.desertBarren
    }

    private func customBiome(_ cellX: Int, _ cellZ: Int) -> Int {
        guard let last = cfg.weights.last else { return Biome.plains }
        var r = coordHash(cellX, cellZ, 7021, seed + 9137) * cfg.weights.reduce(0) { $0 + $1.weight }
        for w in cfg.weights { r -= w.weight; if r <= 0 { return w.id } }
        return last.id
    }
    private func customSite(_ cx: Int, _ cz: Int) -> (Double, Double) {
        (Double(cx) * 260 + 260 * (0.16 + 0.68 * coordHash(cx, cz, 7022)), Double(cz) * 260 + 260 * (0.16 + 0.68 * coordHash(cx, cz, 7023)))
    }
    private func nearestCustomBiome(_ x: Double, _ z: Double) -> Int {
        let bx = ifloor(x / 260), bz = ifloor(z / 260)
        var best = Double.infinity, biome = Biome.plains
        for ox in -1...1 { for oz in -1...1 {
            let s = customSite(bx + ox, bz + oz), dx = x - s.0, dz = z - s.1, d = dx * dx + dz * dz
            if d < best { best = d; biome = customBiome(bx + ox, bz + oz) }
        } }
        return biome
    }
    private func biomeHeight(_ b: Int, _ s: Shape) -> Double {
        let rough = s.detail * 3 + (s.ridge - 0.5) * 5, broad = s.broad, detail = s.detail
        switch b {
        case Biome.ocean: return 48 + broad * 4 + detail * 1.3
        case Biome.deepOcean: return 26 + broad * 4 + detail * 1.3
        case Biome.beach: return 64 + broad * 2 + detail * 0.6
        case Biome.forest, Biome.flowerForest: return 62 + broad * 9 + detail * 3
        case Biome.savanna: return 64 + broad * 10 + detail * 3
        case Biome.jungle: return 67 + broad * 11 + detail * 4
        case Biome.taiga, Biome.snowyPlains: return 78 + broad * 10 + detail * 3 + (s.ridge - 0.5) * 6
        case Biome.desertBarren: return 61 + broad * 8 + detail * 2
        case Biome.desertCactus: return 63 + broad * 9 + detail * 2.5
        case Biome.badlands: return 72 + broad * 13 + detail * 5
        case Biome.mountainsLow: return 112 + broad * 14 + rough * 1.7
        case Biome.mountainsMid: return 143 + broad * 13 + rough * 1.9
        case Biome.mountainsHigh: return 173 + broad * 11 + rough * 2.2
        default: return 59 + broad * 9 + detail * 3
        }
    }
    private func customHeight(_ x: Double, _ z: Double, _ s: Shape) -> Double {
        let bx = ifloor(x / 260), bz = ifloor(z / 260)
        var sum = 0.0, total = 0.0
        for ox in -1...1 { for oz in -1...1 {
            let site = customSite(bx + ox, bz + oz)
            let ratio = hypot(x - site.0, z - site.1) / 190
            let w = exp(-(ratio * ratio * ratio * ratio))
            if w < 0.00005 { continue }
            sum += biomeHeight(customBiome(bx + ox, bz + oz), s) * w; total += w
        } }
        return total <= 0.00001 ? biomeHeight(nearestCustomBiome(x, z), s) : sum / total
    }

    final func flatBlock(_ voxelY: Int) -> UInt8 {
        let y = voxelY - WORLD_Y_ORIGIN
        if y < 0 { return B.air }
        var cursor = 0
        for l in cfg.flatLayers { if y >= cursor && y < cursor + l.count { return l.block }; cursor += l.count }
        return B.air
    }

    final func biome(_ ix: Int, _ iz: Int) -> Int {
        if cfg.kind == .flat { return cfg.flatBiome }
        let x = Double(ix), z = Double(iz)
        if let b = biomeCache.get(x, z) { return b }
        let b = computeBiome(x, z)
        biomeCache.set(x, z, b)
        return b
    }
    private func computeBiome(_ x: Double, _ z: Double) -> Int {
        if cfg.kind == .custom {
            let b = nearestCustomBiome(x, z)
            if (b == Biome.ocean || b == Biome.deepOcean) && customHeight(x, z, shape(x, z)) >= WATER_LEVEL { return Biome.beach }
            return b
        }
        let m = mountainTarget(x, z)
        if m >= 161 { return Biome.mountainsHigh }
        if m >= 130 { return Biome.mountainsMid }
        if m >= 100 { return Biome.mountainsLow }
        let h = hydrology(x, z)
        switch h.kind {
        case .deepOcean: return Biome.deepOcean
        case .ocean: return Biome.ocean
        case .beach: return Biome.beach
        case .lakeBank where h.bank < 0.55: return Biome.beach
        case .lake: return Biome.lake
        default: break
        }
        let b = baseBiome(x, z)
        if b == Biome.ocean || b == Biome.deepOcean { return climate(x, z).moist > 0.08 ? Biome.jungle : Biome.savanna }
        return b
    }

    /// Voxel Y of the terrain surface.
    final func height(_ ix: Int, _ iz: Int) -> Int {
        if cfg.kind == .flat { return cfg.flatHeight + WORLD_Y_ORIGIN }
        let x = Double(ix), z = Double(iz)
        if let h = heightCache.get(x, z) { return h }
        let h = computeHeight(x, z, biome(ix, iz))
        heightCache.set(x, z, h)
        return h
    }
    private func computeHeight(_ x: Double, _ z: Double, _ biome: Int) -> Int {
        let s = shape(x, z)
        if cfg.kind == .custom { return Int(clamp(floor(customHeight(x, z, s)), 8, 190)) + WORLD_Y_ORIGIN }
        var h = lowland(s, climate(x, z))
        let target = mountainTarget(x, z)
        if target > 0 {
            let rough = clamp((target - 92) / 85, 0, 1)
            var d = s.detail * (0.7 + rough * 1.4) + (s.ridge - 0.5) * (0.8 + rough * 1.8)
            d += noise.octave(x * 0.075 + 2700, z * 0.075 - 2700, 2, 0.48) * 2.1 * rough * rough
            let ceiling = target >= 161 ? 190.0 : (target >= 130 ? 160 : 130)
            if d > 0 { d *= clamp((ceiling - target) / 7, 0, 1) }
            h = mix(h, target + d, smoothstep(88, 105, target))
        }
        if biome == Biome.mountainsLow { h = min(h, 130.999) }
        else if biome == Biome.mountainsMid { h = min(h, 160.999) }
        else if biome == Biome.mountainsHigh { h = min(h, 190.999) }
        let y = hydrology(x, z), f = y.field
        switch y.kind {
        case .ocean, .deepOcean:
            if f <= 0.42 { h = mix(49, 44, smoothstep(0.205, 0.42, f)) }
            else if f <= 0.60 { h = mix(44, 31, smoothstep(0.42, 0.60, f)) }
            else if f <= 0.78 { h = mix(31, 19, smoothstep(0.60, 0.78, f)) }
            else { h = mix(19, -10, smoothstep(0.78, 1.55, f)) }
            h = clamp(h + noise.noise2D(x * 0.008 + 281, z * 0.008 - 631) * 0.45, -10, 49)
        case .beach: h = mix(50.3, clamp(h, 52, 58), 1 - smoothstep(0.055, 0.205, f))
        case .lake: h = mix(61.35, 57, y.depth)
        case .lakeBank: h = mix(62.25, h, smoothstep(0, 1, y.bank))
        case .land: if f > -0.23 { h = mix(h, clamp(h, 52, 58), smoothstep(-0.23, 0.055, f)) }
        }
        return Int(clamp(floor(h), -12, 190)) + WORLD_Y_ORIGIN
    }

    /// 0 red, 1 blue, 2 green
    final func altBiome(_ x: Int, _ z: Int) -> Int {
        let v = biomeNoise.octave(Double(x) * 0.005 + 10000, Double(z) * 0.005 + 10000, 3, 0.5)
        return v < -0.3 ? 2 : (v > 0.3 ? 1 : 0)
    }
}
