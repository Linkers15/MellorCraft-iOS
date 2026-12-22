import Foundation

/// Mansion, maze and loot layouts. Pure functions of the structure centre plus small caches.
final class Structures {
    private unowned let t: Terrain
    private var halls = CellCache<[Bool]>(limit: 512)
    private var ores = CellCache<Set<Int>>(limit: 512)
    private var rooms = CellCache<(Int, Int, Int)>(limit: 1024)
    init(_ terrain: Terrain) { t = terrain }

    static func storageLoot(_ r: Double) -> UInt8 {
        r < 0.02 ? B.melloriteBlock : r < 0.10 ? B.diamondBlock : r < 0.20 ? B.goldBlock : r < 0.50 ? B.ironBlock : B.coalBlock
    }
    static func oreLoot(_ r: Double) -> UInt8 {
        r < 0.02 ? B.melloriteOre : r < 0.10 ? B.diamondOre : r < 0.20 ? B.goldOre : r < 0.50 ? B.ironOre : B.coalOre
    }

    private func layoutParent(_ cx: Int, _ cz: Int, _ x: Int, _ z: Int, _ center: Int, _ salt: Int) -> (Int, Int)? {
        let dx = (center - x).signum(), dz = (center - z).signum()
        if dx == 0 && dz == 0 { return nil }
        if dx != 0 && dz != 0 { return t.coordHash(cx + x, cz + z, salt) < 0.5 ? (x + dx, z) : (x, z + dz) }
        return dx != 0 ? (x + dx, z) : (x, z + dz)
    }

    /// Hallways of one floor: a seeded spanning tree over the rooms plus a few loops.
    private func hallMask(_ cx: Int, _ cz: Int, _ floor: Int, _ n: Int, _ cell: Int, _ center: Int, _ salt: Int, _ excluded: Int = -1) -> [Bool] {
        let key = CellCache<[Bool]>.Key(a: cx, b: cz, c: floor * 100 + n, d: excluded)
        if let m = halls[key] { return m }
        func neighbors(_ id: Int) -> [Int] {
            let x = id % n, z = id / n
            var out: [Int] = []
            if x > 0 { out.append(id - 1) }
            if x < n - 1 { out.append(id + 1) }
            if z > 0 { out.append(id - n) }
            if z < n - 1 { out.append(id + n) }
            return out.filter { $0 != excluded }
        }
        // Insertion order matters for ties, exactly like iterating a JS Set.
        var order = [center * n + center], visited = Set(order), edges: [(Int, Int)] = []
        while visited.count < n * n - (excluded >= 0 ? 1 : 0) {
            var best: (Int, Int)?, bestWeight = Double.infinity
            for id in order { for v in neighbors(id) where !visited.contains(v) {
                let w = t.coordHash(cx + min(id, v) * 37, cz + max(id, v) * 61, salt + floor * 617)
                if w < bestWeight { bestWeight = w; best = (id, v) }
            } }
            guard let b = best else { break }
            edges.append(b); visited.insert(b.1); order.append(b.1)
        }
        for id in 0..<(n * n) where id != excluded { for v in neighbors(id) {
            if v <= id || edges.contains(where: { ($0.0 == id && $0.1 == v) || ($0.0 == v && $0.1 == id) }) { continue }
            if t.coordHash(cx + id * 31, cz + v * 41, salt + floor * 673 + 51) < 0.11 { edges.append((id, v)) }
        } }
        let w = n * cell + 1
        var mask = [Bool](repeating: false, count: w * w)
        for (a, b) in edges {
            let ax = (a % n) * cell + 1, az = (a / n) * cell + 1, bx = (b % n) * cell + 1, bz = (b / n) * cell + 1
            if az == bz { for x in min(ax, bx)...max(ax, bx) { mask[x + az * w] = true } }
            else { for z in min(az, bz)...max(az, bz) { mask[ax + z * w] = true } }
        }
        halls[key] = mask
        return mask
    }

    // MARK: Mansion

    private func mansionLayout(_ cx: Int, _ cz: Int) -> Int { ifloor(t.coordHash(cx, cz, 7339) * 3) }
    private func mansionHall(_ cx: Int, _ cz: Int, _ mx: Int, _ mz: Int, _ floor: Int) -> Bool {
        if mx >= 14 && mx <= 16 && mz >= 0 && mz <= 11 { return true }
        if ((mx >= 11 && mx <= 13) || (mx >= 17 && mx <= 19)) && mz >= 10 && mz <= 29 { return true }
        let central: Bool
        switch mansionLayout(cx, cz) {
        case 0: central = mz >= 11 && mz <= 13 && mx >= 5 && mx <= 25
        case 1: central = mz >= 17 && mz <= 19 && mx >= 5 && mx <= 25
        default: central = ((mz >= 11 && mz <= 13) || (mz >= 23 && mz <= 25)) && mx >= 6 && mx <= 24
        }
        return central || hallMask(cx, cz, floor, 5, 6, 2, 7341)[mx + mz * 31]
    }
    private func mansionOres(_ cx: Int, _ cz: Int, _ floor: Int) -> Set<Int> {
        let key = CellCache<Set<Int>>.Key(a: cx, b: cz, c: floor)
        if let s = ores[key] { return s }
        var choices: [(mx: Int, mz: Int, rank: Double)] = []
        for mx in stride(from: 3, through: 27, by: 6) { for mz in stride(from: 3, through: 27, by: 6) {
            if mx >= 11 && mx <= 19 && mz >= 10 && mz <= 20 { continue }
            if mansionHall(cx, cz, mx, mz, floor) || (mx >= 15 && mx <= 16 && mz >= 12 && mz <= 17) { continue }
            choices.append((mx, mz, t.coordHash(cx + mx * 13, cz + mz * 17, 7763 + floor * 97)))
        } }
        choices.sort { ($0.rank, $0.mx, $0.mz) < ($1.rank, $1.mx, $1.mz) }
        let picked = Set(choices.prefix(15).map { $0.mx * 64 + $0.mz })
        ores[key] = picked
        return picked
    }
    private func roomDoor(_ cx: Int, _ cz: Int, _ ax: Int, _ az: Int, _ bx: Int, _ bz: Int, _ center: Int, _ salt: Int) -> Bool {
        if abs(ax - bx) + abs(az - bz) != 1 { return false }
        if salt == 9247 {
            let s = mazeRoom(cx, cz)
            if (ax == s.0 && az == s.1) || (bx == s.0 && bz == s.1) { return false }
        }
        if let a = layoutParent(cx, cz, ax, az, center, salt), a.0 == bx && a.1 == bz { return true }
        if let b = layoutParent(cx, cz, bx, bz, center, salt), b.0 == ax && b.1 == az { return true }
        return t.coordHash(cx + min(ax, bx), cz + min(az, bz), salt + 17 + (ax != bx ? 300 : 0)) < 0.16
    }

    func mansion(_ cx: Int, _ cz: Int, _ mx: Int, _ mz: Int, _ ly: Int, _ planks: UInt8, _ wood: UInt8) -> UInt8 {
        if ly < 0 || ly > 11 { return B.air }
        if mx >= 14 && mx <= 16 && mz >= -4 && mz < 0 { return ly == 0 ? B.brick : B.air }
        if mx < 0 || mx > 30 || mz < 0 || mz > 30 { return B.air }
        let floor = ly < 6 ? 0 : 1, localY = ly % 6
        let atrium = mx >= 11 && mx <= 19 && mz >= 10 && mz <= 20
        if mx >= 15 && mx <= 16 && mz >= 12 && mz <= 17 {
            let stepY = mz - 11
            return ly < stepY ? planks : ly == stepY ? B.oakStairsS : B.air
        }
        let open = atrium || mansionHall(cx, cz, mx, mz, floor)
        if ly == 0 { return open || mx % 6 == 3 || mz % 6 == 3 ? B.brick : planks }
        if ly == 6 { return open ? planks : B.brick }
        if ly == 11 { return atrium && mx >= 13 && mx <= 17 && mz >= 12 && mz <= 18 ? B.glass : planks }
        let sideX = mx == 0 || mx == 30, sideZ = mz == 0 || mz == 30
        if sideX || sideZ {
            if mz == 0 && mx >= 14 && mx <= 16 && ly <= 3 { return B.air }
            if (localY == 2 || localY == 3) && (sideZ ? (mx > 2 && mx < 28 && mx % 5 == 2) : (mz > 2 && mz < 28 && mz % 5 == 2)) { return B.glass }
            return sideX && sideZ ? wood : planks
        }
        if open {
            if atrium && (mx == 11 || mx == 19) && (mz == 11 || mz == 19) { return wood }
            if ly == 9 && atrium && mx == 15 && mz == 19 { return B.torch }
            if localY == 1 && atrium && (mx == 12 || mx == 18) && (mz == 12 || mz == 18) { return B.craftingTable }
            return B.air
        }
        let u = mx % 6, v = mz % 6, rx = mx / 6, rz = mz / 6
        if u == 0 || v == 0 {
            var door = false
            let salt = 7318 + mansionLayout(cx, cz) + floor * 109
            if u == 0 && v >= 2 && v <= 4 { door = roomDoor(cx, cz, rx - 1, rz, rx, rz, 2, salt) }
            if v == 0 && u >= 2 && u <= 4 { door = roomDoor(cx, cz, rx, rz - 1, rx, rz, 2, salt) }
            return door && localY <= 3 ? B.air : planks
        }
        if localY == 1 {
            if u == 3 && v == 3 && mansionOres(cx, cz, floor).contains(mx * 64 + mz) {
                return Structures.oreLoot(t.coordHash(cx + mx, cz + mz, 7741 + floor * 109))
            }
            if u == 1 && v == 1 && t.coordHash(cx + rx, cz + rz, 7742 + floor * 89) < 0.52 { return B.chest }
            if u == 5 && v == 5 && t.coordHash(cx + rx, cz + rz, 7743 + floor * 89) < 0.35 { return B.craftingTable }
            if u == 2 && v == 1 { return B.brick }
        }
        return localY == 2 && u == 2 && v == 1 ? B.torch : B.air
    }

    // MARK: Alt maze

    private func mazeCentral(_ cx: Int, _ cz: Int, _ mx: Int, _ mz: Int) -> Bool {
        if mx >= 19 && mx <= 21 && mz >= 0 && mz <= 38 { return true }
        let branch = [20, 10, 30][ifloor(t.coordHash(cx, cz, 9266) * 3)]
        return mx >= 5 && mx <= 35 && abs(mz - branch) <= 1
    }
    /// Hidden sealed ore chamber: room x, room z, floor.
    private func mazeRoom(_ cx: Int, _ cz: Int) -> (Int, Int, Int) {
        if let r = rooms[.init(a: cx, b: cz)] { return r }
        var candidates: [(Int, Int)] = []
        for rz in 1...7 { for rx in 1...7 {
            var safe = true
            for u in 0...5 { for v in 0...5 where safe {
                let mx = rx * 5 + u, mz = rz * 5 + v
                if (mx >= 15 && mx <= 25 && mz >= 15 && mz <= 25) || (mx >= 16 && mx <= 24 && mz >= 13 && mz <= 23)
                    || mazeCentral(cx, cz, mx, mz) { safe = false }
            } }
            if safe { candidates.append((rx, rz)) }
        } }
        if candidates.isEmpty { candidates.append((1, 1)) }
        let c = candidates[ifloor(t.coordHash(cx, cz, 99) * Double(candidates.count))]
        let r = (c.0, c.1, ifloor(t.coordHash(cx, cz, 101) * 3))
        rooms[.init(a: cx, b: cz)] = r
        return r
    }

    func maze(_ cx: Int, _ cz: Int, _ mx: Int, _ mz: Int, _ ly: Int) -> UInt8 {
        if ly < 0 || ly > 15 { return B.air }
        if mx >= 19 && mx <= 21 && mz >= -4 && mz < 0 { return ly == 0 ? B.brick : B.air }
        if mx < 0 || mx > 40 || mz < 0 || mz > 40 { return B.air }
        let floor = min(2, ly / 5), y = ly % 5, u = mx % 5, v = mz % 5, roomX = mx / 5, roomZ = mz / 5
        if mx == 0 || mx == 40 || mz == 0 || mz == 40 {
            return mz == 0 && mx >= 19 && mx <= 21 && ly >= 1 && ly <= 3 ? B.air : B.terracotta
        }
        let h = mazeRoom(cx, cz)
        if floor == h.2 && mx >= h.0 * 5 && mx <= h.0 * 5 + 5 && mz >= h.1 * 5 && mz <= h.1 * 5 + 5 {
            if y == 0 { return B.terracotta }
            if u >= 1 && u <= 3 && v >= 1 && v <= 3 { return y == 1 ? B.melloriteOre : B.air }
            return u >= 1 && v >= 1 ? B.air : B.terracotta
        }
        if ly == 15 { return B.terracotta }
        if mz >= 16 && mz <= 20 {
            if mx == 17 || mx == 18 {
                let s = mz - 15
                return ly < s ? B.brick : ly == s ? B.oakStairsS : ly >= 10 ? B.terracotta : B.air
            }
            if mx == 22 || mx == 23 {
                let s = 26 - mz
                if ly >= 5 && ly < s { return ly == 5 ? B.terracotta : B.brick }
                if ly == s { return B.oakStairsN }
                return ly == 0 ? B.terracotta : B.air
            }
        }
        if mx >= 15 && mx <= 25 && mz >= 15 && mz <= 25 {
            if ly == 0 || ly == 5 || ly == 10 { return B.terracotta }
            return (mx == 15 || mx == 25) && (mz == 15 || mz == 25) ? B.brick : B.air
        }
        let reserved = floor == h.2 ? h.1 * 8 + h.0 : -1
        if mazeCentral(cx, cz, mx, mz) || hallMask(cx, cz, floor, 8, 5, 4, 9271, reserved)[mx + mz * 41] {
            return y == 0 ? B.brick : B.air
        }
        if y == 0 { return u == 2 || v == 2 ? B.brick : B.terracotta }
        if u == 0 || v == 0 {
            var open = false
            if u == 0 && v >= 1 && v <= 3 { open = roomDoor(cx, cz, roomX - 1, roomZ, roomX, roomZ, 4, 9247) }
            if v == 0 && u >= 1 && u <= 3 { open = roomDoor(cx, cz, roomX, roomZ - 1, roomX, roomZ, 4, 9247) }
            return open && y <= 3 ? B.air : B.terracotta
        }
        if y == 1 {
            if u == 2 && v == 2 { return Structures.oreLoot(t.coordHash(cx + mx, ly, cz + mz)) }
            if u == 1 && v == 1 && t.coordHash(cx + roomX, cz + roomZ, 7050 + floor) < 0.24 { return B.chest }
            if u == 3 && v == 1 { return B.brick }
        }
        return y == 2 && u == 3 && v == 1 ? B.torch : B.air
    }
}
