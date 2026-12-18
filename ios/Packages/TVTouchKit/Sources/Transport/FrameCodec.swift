import Foundation

/// TCP framing (protocol.md §3.1): `u32be length ‖ body`. Plaintext frames carry JSON; encrypted
/// frames carry `nonce ‖ ciphertext ‖ tag`. `length` must not exceed 1 048 576.
public enum FrameCodec {
    public static let maxFrameLength = 1_048_576

    public enum FrameError: Error, Sendable, Equatable {
        case tooLarge(Int)
        case empty
    }

    /// `u32be(len) ‖ body`.
    public static func frame(_ body: [UInt8]) throws -> [UInt8] {
        guard !body.isEmpty else { throw FrameError.empty }
        guard body.count <= maxFrameLength else { throw FrameError.tooLarge(body.count) }
        let n = UInt32(body.count)
        return [UInt8(n >> 24), UInt8(truncatingIfNeeded: n >> 16), UInt8(truncatingIfNeeded: n >> 8),
                UInt8(truncatingIfNeeded: n)] + body
    }
}

/// Incremental frame splitter for a TCP byte stream.
public struct FrameDecoder: Sendable {
    private var buffer: [UInt8] = []
    private var readIndex = 0

    public init() {}

    /// Number of buffered bytes not yet returned as frames.
    public var bufferedByteCount: Int { buffer.count - readIndex }

    /// Appends received bytes.
    public mutating func append<S: Sequence>(_ bytes: S) where S.Element == UInt8 {
        buffer.append(contentsOf: bytes)
    }

    /// Returns the next complete frame body, `nil` when more bytes are needed.
    /// Throws `tooLarge` when the peer announces a frame above 1 MiB (the caller closes the connection).
    public mutating func nextFrame() throws -> [UInt8]? {
        guard bufferedByteCount >= 4 else { compactIfNeeded(); return nil }
        let i = readIndex
        let len = Int(buffer[i]) << 24 | Int(buffer[i + 1]) << 16 | Int(buffer[i + 2]) << 8 | Int(buffer[i + 3])
        guard len > 0 else { throw FrameCodec.FrameError.empty }
        guard len <= FrameCodec.maxFrameLength else { throw FrameCodec.FrameError.tooLarge(len) }
        guard bufferedByteCount >= 4 + len else { compactIfNeeded(); return nil }
        let body = Array(buffer[(i + 4)..<(i + 4 + len)])
        readIndex += 4 + len
        compactIfNeeded()
        return body
    }

    private mutating func compactIfNeeded() {
        if readIndex > 0 && (readIndex >= 4096 || readIndex == buffer.count) {
            buffer.removeFirst(readIndex)
            readIndex = 0
        }
    }
}
