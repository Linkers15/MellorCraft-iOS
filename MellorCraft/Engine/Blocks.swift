import Foundation

let CHUNK = 16, WORLD_HEIGHT = 248, WORLD_Y_ORIGIN = 48, ALT_WORLD_HEIGHT = 50
let CHUNK_BYTES = CHUNK * CHUNK * WORLD_HEIGHT
let WATER_LEVEL = 50.0, WATER_SURFACE_Y = 98, LAKE_SURFACE_Y = 110

@inline(__always) func voxelIndex(_ x: Int, _ y: Int, _ z: Int) -> Int { x + y * CHUNK + z * CHUNK * WORLD_HEIGHT }

/// Block ids. Values are the save-file format, so they must match the web game.
enum B {
    static let air: UInt8 = 0, grass: UInt8 = 1, dirt: UInt8 = 2, stone: UInt8 = 3, wood: UInt8 = 4, leaves: UInt8 = 5
    static let sand: UInt8 = 6, snow: UInt8 = 8, cactus: UInt8 = 9, planks: UInt8 = 10, cobble: UInt8 = 11, torch: UInt8 = 12
    static let craftingTable: UInt8 = 13, coalOre: UInt8 = 14, ironOre: UInt8 = 15, goldOre: UInt8 = 16, diamondOre: UInt8 = 17
    static let coalBlock: UInt8 = 18, ironBlock: UInt8 = 19, goldBlock: UInt8 = 20, diamondBlock: UInt8 = 21
    static let chest: UInt8 = 23, glass: UInt8 = 24, brick: UInt8 = 25, melloriteOre: UInt8 = 26, melloriteBlock: UInt8 = 27
    static let redSand: UInt8 = 28, terracotta: UInt8 = 29, redStone: UInt8 = 32, bedrock: UInt8 = 33, blueStone: UInt8 = 34
    static let bossFrame: UInt8 = 35, activeBossPortal: UInt8 = 36, waterSource: UInt8 = 38, waterFlow1: UInt8 = 39
    static let waterFlow2: UInt8 = 40, waterFlow3: UInt8 = 41, lavaSource: UInt8 = 42, lavaFlow3: UInt8 = 45
    static let zombieSpawner: UInt8 = 46, respawnBlock: UInt8 = 48, oakSapling: UInt8 = 49, acaciaWood: UInt8 = 50
    static let acaciaLeaves: UInt8 = 51, acaciaPlanks: UInt8 = 52, acaciaSapling: UInt8 = 53, spruceWood: UInt8 = 54
    static let spruceLeaves: UInt8 = 55, sprucePlanks: UInt8 = 56, spruceSapling: UInt8 = 57, jungleWood: UInt8 = 58
    static let jungleLeaves: UInt8 = 59, junglePlanks: UInt8 = 60, jungleSapling: UInt8 = 61, whiteWool: UInt8 = 62, redWool: UInt8 = 68
    static let redFlower: UInt8 = 73, orangeFlower: UInt8 = 74, yellowFlower: UInt8 = 75, blueFlower: UInt8 = 76
    static let whiteFlower: UInt8 = 77, pinkFlower: UInt8 = 78, purpleFlower: UInt8 = 79, lightGrayFlower: UInt8 = 80
    static let grayFlower: UInt8 = 81, blackFlower: UInt8 = 82, brownFlower: UInt8 = 83, granite: UInt8 = 84, diorite: UInt8 = 85
    static let oakStairsN: UInt8 = 89, oakStairsS: UInt8 = 91, deepslate: UInt8 = 157, seagrass: UInt8 = 173, kelp: UInt8 = 174
    static let waterFlow4: UInt8 = 158, waterFlow7: UInt8 = 161, waterFalling: UInt8 = 175
    static let beds: [UInt8] = [93, 94, 95, 96, 97, 98, 99, 153, 154, 155, 156]

    @inline(__always) static func isWater(_ b: UInt8) -> Bool {
        (b >= 38 && b <= 41) || (b >= 158 && b <= 161) || (b >= 173 && b <= 175)
    }
    @inline(__always) static func isLava(_ b: UInt8) -> Bool { b >= 42 && b <= 45 }
    @inline(__always) static func isLiquid(_ b: UInt8) -> Bool { isWater(b) || isLava(b) }
    @inline(__always) static func isLeaf(_ b: UInt8) -> Bool { b == 5 || b == 51 || b == 55 || b == 59 }
    @inline(__always) static func isSapling(_ b: UInt8) -> Bool { b == 49 || b == 53 || b == 57 || b == 61 }
    @inline(__always) static func isFlower(_ b: UInt8) -> Bool { b >= 73 && b <= 83 }
    @inline(__always) static func isAquaticPlant(_ b: UInt8) -> Bool { b == 173 || b == 174 }
    @inline(__always) static func isPlant(_ b: UInt8) -> Bool { isSapling(b) || isFlower(b) || isAquaticPlant(b) }
    @inline(__always) static func isStair(_ b: UInt8) -> Bool { (b >= 89 && b <= 92) || (b >= 176 && b <= 187) }
    @inline(__always) static func isBed(_ b: UInt8) -> Bool { (b >= 93 && b <= 99) || (b >= 153 && b <= 156) || b == 48 }
}

enum Biome {
    static let plains = 0, desertBarren = 1, desertCactus = 2, forest = 3, mountainsLow = 4, mountainsMid = 5, mountainsHigh = 6
    static let taiga = 7, snowyPlains = 8, badlands = 9, ocean = 10, swamp = 11, jungle = 12, savanna = 13, beach = 14
    static let flowerForest = 15, deepOcean = 16, river = 17, lake = 18
    /// Order of CUSTOM_BIOME_DEFS in the web game; weighted picks depend on it.
    static let custom: [(key: String, id: Int)] = [
        ("PLAINS", 0), ("FOREST", 3), ("FLOWER_FOREST", 15), ("SAVANNA", 13), ("JUNGLE", 12), ("TAIGA", 7),
        ("DESERT_BARREN", 1), ("DESERT_CACTUS", 2), ("BADLANDS", 9), ("SNOWY_PLAINS", 8), ("MOUNTAINS_LOW", 4),
        ("MOUNTAINS_MID", 5), ("MOUNTAINS_HIGH", 6), ("OCEAN", 10), ("DEEP_OCEAN", 16), ("BEACH", 14)]
}

/// Immutable per-world generator settings, decoded from the web game's normalized `worldGen` object.
struct GenConfig {
    enum Kind { case normal, custom, flat }
    var kind = Kind.normal
    var caves = true, ravines = true, mineshafts = 50.0
    var weights: [(id: Int, weight: Double)] = []
    var structures: [String: Double] = [:]
    var flatBiome = Biome.plains
    var flatLayers: [(block: UInt8, count: Int)] = []
    var flatHeight = 0

    init() {}
    init(json j: [String: Any]) {
        func num(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }
        func flag(_ v: Any?) -> Bool { (v as? NSNumber)?.boolValue ?? false }
        switch j["type"] as? String { case "custom": kind = .custom; case "flat": kind = .flat; default: kind = .normal }
        if let f = j["features"] as? [String: Any] {
            caves = flag(f["caves"]); ravines = flag(f["ravines"]); mineshafts = num(f["mineshafts"])
        }
        let biomes = j["biomes"] as? [String: Any] ?? [:]
        for b in Biome.custom {
            guard let s = biomes[b.key] as? [String: Any], flag(s["enabled"]) else { continue }
            let w = max(0, num(s["concentration"]))
            if w > 0 { weights.append((b.id, w)) }
        }
        for (k, v) in j["structures"] as? [String: Any] ?? [:] { structures[k] = num(v) }
        flatBiome = Biome.custom.first { $0.key == j["flatBiome"] as? String }?.id ?? Biome.plains
        for l in j["flatLayers"] as? [[String: Any]] ?? [] {
            flatLayers.append((UInt8(clamping: Int(num(l["blockId"]))), max(0, Int(num(l["count"])))))
        }
        flatHeight = max(0, min(WORLD_HEIGHT - 1, flatLayers.reduce(0) { $0 + $1.count } - 1))
    }
}
