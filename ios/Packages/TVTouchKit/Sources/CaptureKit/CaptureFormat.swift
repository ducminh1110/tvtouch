import Foundation
import CalibrationKit

/// A capture format candidate (platform-neutral description of an `AVCaptureDevice.Format`).
public struct FormatInfo: Sendable, Hashable {
    public var index: Int
    public var width: Int
    public var height: Int
    public var maxFps: Double
    public var fullRange420: Bool
    public init(index: Int, width: Int, height: Int, maxFps: Double, fullRange420: Bool) {
        self.index = index; self.width = width; self.height = height; self.maxFps = maxFps; self.fullRange420 = fullRange420
    }
}

/// Capture quality requested by the app (spec §3 "Camera", thermal fallback).
public enum CaptureQuality: String, Sendable {
    /// 1920×1080 @ 60.
    case standard
    /// 1280×720 @ 120 ("Chế độ nhanh").
    case fast
    /// 1280×720 @ 30 (thermal .serious).
    case thermalReduced

    var target: (w: Int, h: Int, fps: Double) {
        switch self {
        case .standard: return (1920, 1080, 60)
        case .fast: return (1280, 720, 120)
        case .thermalReduced: return (1280, 720, 30)
        }
    }
}

/// Picks the format and frame rate: exact size, 420f, highest fps ≤ target; fast mode falls
/// back to standard when 720p120 is unavailable.
public enum CaptureFormatSelector {
    public static func select(_ formats: [FormatInfo], quality: CaptureQuality) -> (format: FormatInfo, fps: Double)? {
        let t = quality.target
        let exact = formats.filter { $0.fullRange420 && $0.width == t.w && $0.height == t.h && $0.maxFps >= t.fps - 0.5 }
        if let f = exact.min(by: { $0.maxFps < $1.maxFps }) { return (f, t.fps) }
        if quality == .fast { return select(formats, quality: .standard) }
        let sameSize = formats.filter { $0.fullRange420 && $0.width == t.w && $0.height == t.h }
        if let f = sameSize.max(by: { $0.maxFps < $1.maxFps }) { return (f, min(t.fps, f.maxFps)) }
        return nil
    }
}
