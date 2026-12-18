import Foundation
import TVTouchProtocol

/// Accepts or rejects a calibration (spec §4.1 step 6) and explains failures.
public struct CalibrationValidator: Sendable {
    public var maxRmsPx: Double
    public var minDots: Int
    /// Below this median on−off contrast the room/screen is too dark (8-bit).
    public var lowContrastPeak: Double = 40
    /// Dots whose blob is this many times larger than expected ⇒ blurry.
    public var blurAreaRatio: Double = 4
    public var minSharpness: Double

    public init(maxRmsPx: Double = 2, minDots: Int = 20, minSharpness: Double = 40) {
        self.maxRmsPx = maxRmsPx
        self.minDots = minDots
        self.minSharpness = minSharpness
    }

    public init(config: TouchConfig) {
        self.init(maxRmsPx: config.calibMaxRmsPx, minDots: config.calibMinDots, minSharpness: config.autoframeMinSharpness)
    }

    public struct Verdict: Sendable, Equatable {
        public var ok: Bool
        public var reason: CalibFailureReason?
        /// Localization key of the user hint (`calib.hint.<reason>`), present on failure.
        public var hintKey: String?
    }

    /// - Parameters:
    ///   - dotsFound/dotsTotal: merged dot count.
    ///   - rmsPx: reprojection RMS of the final homography over the inlier dots.
    ///   - detection: diagnostics of the dot rounds (any round; the last is fine).
    ///   - sharpness: variance of Laplacian over the screen quad.
    public func evaluate(dotsFound: Int, dotsTotal: Int, rmsPx: Double, detection: DotDetectionResult?,
                         sharpness: Double?) -> Verdict {
        if dotsFound >= minDots && rmsPx <= maxRmsPx { return Verdict(ok: true, reason: nil, hintKey: nil) }
        let reason = diagnose(dotsFound: dotsFound, dotsTotal: dotsTotal, rmsPx: rmsPx, detection: detection, sharpness: sharpness)
        return Verdict(ok: false, reason: reason, hintKey: Self.hintKey(for: reason))
    }

    func diagnose(dotsFound: Int, dotsTotal: Int, rmsPx: Double, detection: DotDetectionResult?, sharpness: Double?) -> CalibFailureReason {
        if let d = detection {
            let missing = dotsTotal - dotsFound
            if missing > 0 && d.predictedOutOfFrame.count * 2 >= missing { return .outOfFrame }
            if let s = sharpness, s < minSharpness { return .blurry }
            if d.meanAreaRatio > blurAreaRatio { return .blurry }
            if !d.observations.isEmpty && d.medianPeak < lowContrastPeak { return .lowLight }
            if d.observations.isEmpty && d.lowContrast.count >= dotsTotal / 2 { return .lowLight }
            if missing > 0 { return .occluded }
        }
        if let s = sharpness, s < minSharpness { return .blurry }
        if rmsPx > maxRmsPx { return .blurry }
        return .other
    }

    /// Localization key for the hint of a failure reason.
    public static func hintKey(for reason: CalibFailureReason) -> String { "calib.hint.\(reason.rawValue)" }

    /// Built-in Vietnamese / English hint texts (the app uses Localizable.xcstrings; these are
    /// for logs, the `calib_result.message` sent to the Host, and tests).
    public static func hintText(for reason: CalibFailureReason, vietnamese: Bool) -> String {
        switch (reason, vietnamese) {
        case (.lowLight, true): return "Thiếu sáng: bật đèn phòng hoặc tăng độ sáng tivi."
        case (.lowLight, false): return "Too dark: turn on the room light or raise the TV brightness."
        case (.occluded, true): return "Một số chấm bị che: bỏ tay và vật cản khỏi màn hình."
        case (.occluded, false): return "Some dots are hidden: keep hands and objects away from the screen."
        case (.outOfFrame, true): return "Màn hình nằm ngoài khung: lùi iPhone ra xa hoặc xoay cho tivi vào giữa."
        case (.outOfFrame, false): return "The screen is out of frame: move the iPhone back or turn it to centre the TV."
        case (.blurry, true): return "Ảnh bị nhoè: lau camera, giữ iPhone cố định, tăng khoảng cách."
        case (.blurry, false): return "The image is blurry: clean the camera, keep the iPhone still, increase the distance."
        case (.tooClose, true): return "iPhone quá gần: đặt iPhone xa tivi hơn."
        case (.tooClose, false): return "The iPhone is too close: place it further from the TV."
        case (.other, true): return "Hiệu chuẩn chưa đạt, hãy thử lại."
        case (.other, false): return "Calibration did not pass, please try again."
        }
    }
}
