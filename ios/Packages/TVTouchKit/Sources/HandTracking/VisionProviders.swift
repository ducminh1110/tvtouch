#if canImport(Vision) && canImport(CoreVideo)
import Foundation
import Vision
import CoreVideo
import CoreGraphics
import CalibrationKit
import TouchEngine

/// Hand pose via `VNDetectHumanHandPoseRequest` (spec §3 step 3).
// Source: https://developer.apple.com/documentation/vision/vndetecthumanhandposerequest
public final class VisionHandPoseProvider: @unchecked Sendable {
    private let request: VNDetectHumanHandPoseRequest
    public var minConfidence: Float = 0.3

    public init() {
        request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 2
    }

    private static let joints: [(VNHumanHandPoseObservation.JointName, VNHumanHandPoseObservation.JointName, FingerKind)] = [
        (.thumbTip, .thumbIP, .thumb), (.indexTip, .indexDIP, .index), (.middleTip, .middleDIP, .middle),
        (.ringTip, .ringDIP, .ring), (.littleTip, .littleDIP, .little),
    ]

    /// Runs on the camera queue; `roi` in px (top-left origin).
    public func fingertips(pixelBuffer: CVPixelBuffer, roi: Rect2?) throws -> [FingertipCandidate] {
        let w = CVPixelBufferGetWidth(pixelBuffer), h = CVPixelBufferGetHeight(pixelBuffer)
        if let roi {
            let r = ContactPointEstimator.visionROI(roi, width: w, height: h)
            // Source: https://developer.apple.com/documentation/vision/vnimagebasedrequest/regionofinterest
            request.regionOfInterest = CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height)
        } else {
            request.regionOfInterest = CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        try handler.perform([request])
        var out: [FingertipCandidate] = []
        for (hand, obs) in (request.results ?? []).enumerated() {
            // recognizedPoints are normalized to the full image even with a regionOfInterest.
            let points = try obs.recognizedPoints(.all)
            for (tipName, dipName, finger) in Self.joints {
                guard let tip = points[tipName], tip.confidence >= minConfidence else { continue }
                let tipPx = ContactPointEstimator.visionToImage(x: tip.location.x, y: tip.location.y, width: w, height: h)
                var dipPx: Point2?
                if let dip = points[dipName], dip.confidence >= minConfidence {
                    dipPx = ContactPointEstimator.visionToImage(x: dip.location.x, y: dip.location.y, width: w, height: h)
                }
                out.append(FingertipCandidate(handId: hand, finger: finger, tipPx: tipPx, dipPx: dipPx, confidence: Double(tip.confidence)))
            }
        }
        return out
    }
}

/// QR detection via `VNDetectBarcodesRequest` for calibration and auto-framing.
// Source: https://developer.apple.com/documentation/vision/vndetectbarcodesrequest
public struct VisionQRReader: QRCodeReader {
    public init() {}

    public func detectQRCodes(in image: GrayImage) async throws -> [DetectedQRCode] {
        guard let cg = Self.cgImage(image) else { return [] }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
        let w = image.width, h = image.height
        return (request.results ?? []).compactMap { b in
            guard let payload = b.payloadStringValue else { return nil }
            let f = { (p: CGPoint) in ContactPointEstimator.visionToImage(x: p.x, y: p.y, width: w, height: h) }
            return DetectedQRCode(payload: payload, corners: [f(b.topLeft), f(b.topRight), f(b.bottomRight), f(b.bottomLeft)])
        }
    }

    static func cgImage(_ img: GrayImage) -> CGImage? {
        let data = Data(img.pixels) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: img.width, height: img.height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: img.bytesPerRow,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// Drift registration via `VNHomographicImageRegistrationRequest` on border thumbnails.
// Source: https://developer.apple.com/documentation/vision/vnhomographicimageregistrationrequest
public struct VisionRegistration: ImageRegistrar {
    public init() {}

    public func translation(reference: GrayImage, current: GrayImage) async throws -> Point2? {
        guard let ref = VisionQRReader.cgImage(reference), let cur = VisionQRReader.cgImage(current) else { return nil }
        let request = VNHomographicImageRegistrationRequest(targetedCGImage: cur, options: [:])
        try VNImageRequestHandler(cgImage: ref, options: [:]).perform([request])
        guard let obs = request.results?.first as? VNImageHomographicAlignmentObservation else { return nil }
        let m = obs.warpTransform
        // Translation part of the 3×3 (column-major simd_float3x3).
        return Point2(Double(m.columns.2.x / m.columns.2.z), Double(m.columns.2.y / m.columns.2.z))
    }
}
#endif
