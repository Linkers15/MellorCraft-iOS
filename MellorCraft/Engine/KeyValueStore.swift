import Foundation

/// Backs the page's `localStorage` with one file per key. Unlike WebKit's own store it has no
/// 5 MB quota (large worlds hit it), and it is included in device backups.
final class KeyValueStore {
    private let folder: URL
    private let lock = NSLock()
    private var values: [String: String] = [:]
    private let disk = DispatchQueue(label: "storage")

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for f in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "kv" {
            if let key = KeyValueStore.decode(f.deletingPathExtension().lastPathComponent), let v = try? String(contentsOf: f, encoding: .utf8) { values[key] = v }
        }
    }

    /// File names are hex so any key is safe on disk; long keys are refused by `set`.
    private static func encode(_ k: String) -> String { k.utf8.map { String(format: "%02x", $0) }.joined() }
    private static func decode(_ s: String) -> String? {
        let c = Array(s.utf8)
        guard c.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        for i in stride(from: 0, to: c.count, by: 2) {
            guard let b = UInt8(String(decoding: c[i...i + 1], as: UTF8.self), radix: 16) else { return nil }
            bytes.append(b)
        }
        return String(bytes: bytes, encoding: .utf8)
    }

    func json() -> Data {
        lock.lock(); defer { lock.unlock() }
        return (try? JSONSerialization.data(withJSONObject: values)) ?? Data("{}".utf8)
    }

    /// nil removes the key. Returns false when the key cannot be stored.
    @discardableResult func set(_ key: String, _ value: String?) -> Bool {
        let name = KeyValueStore.encode(key)
        guard !key.isEmpty, name.count <= 240 else { return false }
        lock.lock(); values[key] = value; lock.unlock()
        let url = folder.appendingPathComponent(name + ".kv")
        disk.async {
            if let v = value { try? Data(v.utf8).write(to: url, options: .atomic) } else { try? FileManager.default.removeItem(at: url) }
        }
        return true
    }
    /// Blocks until everything written so far is on disk.
    func flush() { disk.sync {} }
}
