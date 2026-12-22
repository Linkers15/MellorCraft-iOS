import Foundation

/// JavaScript `ToInt32`, needed because the original seeds its permutation table with
/// products that exceed 2^53 and therefore depend on double rounding.
@inline(__always) func jsToInt32(_ v: Double) -> Int32 {
    guard v.isFinite else { return 0 }
    let m = fmod(v.rounded(.towardZero), 4294967296.0)
    return Int32(truncatingIfNeeded: Int64(m))
}

/// JavaScript `Math.round`.
@inline(__always) func jsRound(_ v: Double) -> Double { floor(v + 0.5) }
@inline(__always) func ifloor(_ v: Double) -> Int { Int(floor(v)) }
@inline(__always) func floorDiv(_ a: Int, _ b: Int) -> Int {
    let q = a / b
    return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
}

/// Exact port of the game's SimplexNoise class.
final class SimplexNoise {
    private let p: UnsafeMutablePointer<Int>

    init(seed: Double) {
        p = .allocate(capacity: 512)
        var perm = [Int](0..<256)
        var n = seed
        for i in stride(from: 255, to: 0, by: -1) {
            n = Double(jsToInt32(n * 1103515245 + 12345) & 0x7fffffff)
            perm.swapAt(i, Int(n) % (i + 1))
        }
        for i in 0..<512 { p[i] = perm[i & 255] }
    }
    deinit { p.deallocate() }

    private static let F2 = 0.5 * (3.0.squareRoot() - 1)
    private static let G2 = (3 - 3.0.squareRoot()) / 6
    private let F2 = SimplexNoise.F2, G2 = SimplexNoise.G2

    @inline(__always) private func grad2(_ h: Int, _ x: Double, _ y: Double) -> Double {
        let hh = h & 7
        let u = hh < 4 ? x : y, v = hh < 4 ? y : x
        return ((hh & 1) != 0 ? -u : u) + ((hh & 2) != 0 ? -2 * v : 2 * v)
    }

    func noise2D(_ x: Double, _ y: Double) -> Double {
        let s = (x + y) * F2
        let fi = floor(x + s), fj = floor(y + s)
        let t = (fi + fj) * G2
        let x0 = x - (fi - t), y0 = y - (fj - t)
        let i1 = x0 > y0 ? 1 : 0, j1 = 1 - i1
        let x1 = x0 - Double(i1) + G2, y1 = y0 - Double(j1) + G2
        let x2 = x0 - 1 + 2 * G2, y2 = y0 - 1 + 2 * G2
        let ii = Int(fi) & 255, jj = Int(fj) & 255
        var n0 = 0.0, n1 = 0.0, n2 = 0.0
        var t0 = 0.5 - x0 * x0 - y0 * y0
        if t0 >= 0 { t0 *= t0; n0 = t0 * t0 * grad2(p[ii + p[jj]], x0, y0) }
        var t1 = 0.5 - x1 * x1 - y1 * y1
        if t1 >= 0 { t1 *= t1; n1 = t1 * t1 * grad2(p[ii + i1 + p[jj + j1]], x1, y1) }
        var t2 = 0.5 - x2 * x2 - y2 * y2
        if t2 >= 0 { t2 *= t2; n2 = t2 * t2 * grad2(p[ii + 1 + p[jj + 1]], x2, y2) }
        return 70 * (n0 + n1 + n2)
    }

    @inline(__always) private func grad3(_ h: Int, _ x: Double, _ y: Double, _ z: Double) -> Double {
        let hh = h & 15
        let u = hh < 8 ? x : y
        let v = hh < 4 ? y : (hh == 12 || hh == 14 ? x : z)
        return ((hh & 1) != 0 ? -u : u) + ((hh & 2) != 0 ? -v : v)
    }

    func noise3D(_ x: Double, _ y: Double, _ z: Double) -> Double {
        let F3 = 1.0 / 3.0, G3 = 1.0 / 6.0
        let s = (x + y + z) * F3
        let fi = floor(x + s), fj = floor(y + s), fk = floor(z + s)
        let t = (fi + fj + fk) * G3
        let x0 = x - (fi - t), y0 = y - (fj - t), z0 = z - (fk - t)
        let i1, j1, k1, i2, j2, k2: Int
        if x0 >= y0 {
            if y0 >= z0 { (i1, j1, k1, i2, j2, k2) = (1, 0, 0, 1, 1, 0) }
            else if x0 >= z0 { (i1, j1, k1, i2, j2, k2) = (1, 0, 0, 1, 0, 1) }
            else { (i1, j1, k1, i2, j2, k2) = (0, 0, 1, 1, 0, 1) }
        } else {
            if y0 < z0 { (i1, j1, k1, i2, j2, k2) = (0, 0, 1, 0, 1, 1) }
            else if x0 < z0 { (i1, j1, k1, i2, j2, k2) = (0, 1, 0, 0, 1, 1) }
            else { (i1, j1, k1, i2, j2, k2) = (0, 1, 0, 1, 1, 0) }
        }
        let x1 = x0 - Double(i1) + G3, y1 = y0 - Double(j1) + G3, z1 = z0 - Double(k1) + G3
        let x2 = x0 - Double(i2) + 2 * G3, y2 = y0 - Double(j2) + 2 * G3, z2 = z0 - Double(k2) + 2 * G3
        let x3 = x0 - 1 + 3 * G3, y3 = y0 - 1 + 3 * G3, z3 = z0 - 1 + 3 * G3
        let ii = Int(fi) & 255, jj = Int(fj) & 255, kk = Int(fk) & 255
        var n0 = 0.0, n1 = 0.0, n2 = 0.0, n3 = 0.0
        var t0 = 0.6 - x0 * x0 - y0 * y0 - z0 * z0
        if t0 >= 0 { t0 *= t0; n0 = t0 * t0 * grad3(p[ii + p[jj + p[kk]]], x0, y0, z0) }
        var t1 = 0.6 - x1 * x1 - y1 * y1 - z1 * z1
        if t1 >= 0 { t1 *= t1; n1 = t1 * t1 * grad3(p[ii + i1 + p[jj + j1 + p[kk + k1]]], x1, y1, z1) }
        var t2 = 0.6 - x2 * x2 - y2 * y2 - z2 * z2
        if t2 >= 0 { t2 *= t2; n2 = t2 * t2 * grad3(p[ii + i2 + p[jj + j2 + p[kk + k2]]], x2, y2, z2) }
        var t3 = 0.6 - x3 * x3 - y3 * y3 - z3 * z3
        if t3 >= 0 { t3 *= t3; n3 = t3 * t3 * grad3(p[ii + 1 + p[jj + 1 + p[kk + 1]]], x3, y3, z3) }
        return 32 * (n0 + n1 + n2 + n3)
    }

    func octave(_ x: Double, _ y: Double, _ oct: Int, _ pers: Double) -> Double {
        var total = 0.0, freq = 1.0, amp = 1.0, mx = 0.0
        for _ in 0..<oct { total += noise2D(x * freq, y * freq) * amp; mx += amp; amp *= pers; freq *= 2 }
        return total / mx
    }

    func octave3D(_ x: Double, _ y: Double, _ z: Double, _ oct: Int, _ pers: Double) -> Double {
        var total = 0.0, freq = 1.0, amp = 1.0, mx = 0.0
        for _ in 0..<oct { total += noise3D(x * freq, y * freq, z * freq) * amp; mx += amp; amp *= pers; freq *= 2 }
        return total / mx
    }
}

/// Fixed-size direct-mapped cache keyed by a coordinate pair. No hashing of strings, no
/// allocation per lookup, bounded memory: this replaces the JS `Map` keyed by "x,z".
struct ColumnCache<V> {
    private var kx: [Double], kz: [Double], vals: [V?]
    private let mask: Int
    init(bits: Int) {
        let n = 1 << bits
        mask = n - 1
        kx = Array(repeating: .nan, count: n); kz = kx; vals = Array(repeating: nil, count: n)
    }
    @inline(__always) private func slot(_ x: Double, _ z: Double) -> Int {
        var h = x.bitPattern &* 0x9E3779B97F4A7C15
        h = (h ^ (h >> 29)) &+ z.bitPattern &* 0xC2B2AE3D27D4EB4F
        h ^= h >> 32
        return Int(truncatingIfNeeded: (h &* 0x9E3779B97F4A7C15) >> 40) & mask
    }
    @inline(__always) func get(_ x: Double, _ z: Double) -> V? {
        let s = slot(x, z)
        return kx[s] == x && kz[s] == z ? vals[s] : nil
    }
    @inline(__always) mutating func set(_ x: Double, _ z: Double, _ v: V) {
        let s = slot(x, z); kx[s] = x; kz[s] = z; vals[s] = v
    }
}

/// Unbounded-key cache for sparse structure cells; cleared when it grows large.
struct CellCache<V> {
    struct Key: Hashable { var a: Int, b: Int, c: Int = 0, d: Int = 0 }
    private var d: [Key: V] = [:]
    let limit: Int
    init(limit: Int = 20000) { self.limit = limit }
    subscript(_ k: Key) -> V? {
        get { d[k] }
        set { if d.count > limit { d.removeAll(keepingCapacity: true) }; d[k] = newValue }
    }
}
