// Generates the chunks listed in reference.json and compares them with hashes recorded from the
// original JavaScript generator.   Tools/EngineCheck/reference.json is the only argument.
import Foundation

func fnv(_ b: [UInt8]) -> String {
    var h: UInt64 = 0xcbf29ce484222325
    for x in b { h = (h ^ UInt64(x)) &* 0x100000001b3 }
    return String(h, radix: 16)
}

guard CommandLine.arguments.count == 2, let data = FileManager.default.contents(atPath: CommandLine.arguments[1]),
      let worlds = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { fatalError("usage: engine-check reference.json") }
var total = 0, different = 0
let begin = Date()
for w in worlds {
    let g = Generator(seed: w["seed"] as! Int, config: GenConfig(json: w["worldGen"] as! [String: Any]))
    for c in w["chunks"] as! [[Any]] {
        let x = c[0] as! Int, z = c[1] as! Int, dim = c[2] as! Int
        let r = g.generate(x, z, dim: dim)
        total += 1
        if r.maxY != c[3] as! Int || fnv(r.blocks) != c[4] as! String { different += 1; print("differs: seed \(w["seed"]!) chunk \(x),\(z) dimension \(dim)") }
    }
}
print("\(total - different) of \(total) chunks identical to the web version, \(Int(Date().timeIntervalSince(begin) * 1000 / Double(total))) ms each")
exit(different == 0 ? 0 : 1)
