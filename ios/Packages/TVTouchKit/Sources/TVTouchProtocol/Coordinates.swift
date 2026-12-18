// Coordinate conversions between normalized display space and the u16 wire format
// (protocol.md §5 "Toạ độ", spec §6.3).

/// Normalized ↔ u16 conversion used on the wire.
public enum Coordinates {
    /// `u16 = round(clamp(v, 0, 1) × 65535)` with round-half-up, exactly like the
    /// reference generator (`floor(v·65535 + 0.5)`).
    @inline(__always)
    public static func toU16(_ v: Double) -> UInt16 {
        guard v.isFinite else { return 0 }
        let c = min(max(v, 0), 1)
        return UInt16((c * 65535 + 0.5).rounded(.down))
    }

    /// `v = u16 / 65535`.
    @inline(__always)
    public static func fromU16(_ u: UInt16) -> Double { Double(u) / 65535 }

    /// Host-side mapping (spec §6.3): `px = bounds.x + u16/65535 × bounds.width`.
    /// Provided for tests and diagnostics only; the Sensor never needs host pixels.
    public static func toPixels(u: UInt16, origin: Double, extent: Double) -> Double {
        origin + Double(u) / 65535 * extent
    }
}
