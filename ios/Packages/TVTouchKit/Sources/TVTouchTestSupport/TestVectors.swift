import Foundation
import TVTouchProtocol

/// Locates and loads the shared JSON test vectors in `<repo>/protocol/test-vectors`
/// (spec §8.1: the same files are used by the Swift and C# test suites).
public enum TestVectors {
    public enum LoadError: Error, CustomStringConvertible {
        case notFound(String)
        public var description: String {
            switch self {
            case .notFound(let s): return "test vector not found: \(s)"
            }
        }
    }

    /// Walks up from this source file until a directory containing `protocol/test-vectors` is found.
    public static func directory(file: StaticString = #filePath) throws -> URL {
        var url = URL(fileURLWithPath: "\(file)").deletingLastPathComponent()
        for _ in 0..<12 {
            let candidate = url.appendingPathComponent("protocol/test-vectors", isDirectory: true)
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        if let env = ProcessInfo.processInfo.environment["TVTOUCH_TEST_VECTORS"] {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        throw LoadError.notFound("protocol/test-vectors (searched upwards from \(file))")
    }

    /// Raw bytes of `<name>` (e.g. `"udp_packets.json"`).
    public static func data(_ name: String) throws -> Data {
        let url = try directory().appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { throw LoadError.notFound(url.path) }
        return try Data(contentsOf: url)
    }

    /// Parsed JSON (`[String: Any]`) of `<name>`.
    public static func json(_ name: String) throws -> [String: Any] {
        let obj = try JSONSerialization.jsonObject(with: data(name))
        guard let dict = obj as? [String: Any] else { throw LoadError.notFound("\(name) is not an object") }
        return dict
    }

    /// Decodes `<name>` with `JSONDecoder` into `T`.
    public static func decode<T: Decodable>(_ type: T.Type, from name: String) throws -> T {
        try JSONDecoder().decode(T.self, from: data(name))
    }

    /// Hex → bytes, failing loudly.
    public static func bytes(_ hex: String) -> [UInt8] {
        guard let b = Hex.decode(hex) else { fatalError("bad hex in test vector: \(hex)") }
        return b
    }
}
