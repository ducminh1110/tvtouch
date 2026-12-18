import Foundation
import CoreVideo
import CalibrationKit
import TouchEngine
import HandTracking
import CaptureKit
import TVTouchProtocol

/// Runs hand pose + `TouchPipeline` off the main actor (spec §3 "Xử lý mỗi khung hình").
actor PipelineActor {
    private var pipeline: TouchPipeline
    private let hands = VisionHandPoseProvider()
    private let estimator = ContactPointEstimator()
    /// Latest fingertips mapped to the screen without touch-offset (calibration crosses).
    private(set) var latestPointer: (point: Point2, timeUs: UInt64)?
    private var roi: Rect2?

    init(config: TouchConfig) {
        pipeline = TouchPipeline(config: config, contactEstimator: ContactPointEstimator())
    }

    func setConfig(_ c: TouchConfig) { pipeline.setConfig(c) }

    func setProfile(_ p: CalibrationProfile?, config: TouchConfig) {
        pipeline.setCalibration(p.flatMap { PipelineCalibration(profile: $0) })
        if let q = p?.screenQuad.expanded(by: config.roiExpandFrac) {
            roi = q.boundingBox
        } else {
            roi = nil
        }
    }

    func releaseAll() { pipeline.releaseAll() }
    func reset() { pipeline.reset() }

    /// Processes one camera frame and returns the output and the processing time.
    func process(_ frame: CapturedFrame, depth: (any DepthSampler)?) -> (PipelineOutput, Double) {
        let t0 = ContinuousClock.now
        let candidates = (try? hands.fingertips(pixelBuffer: frame.pixelBuffer, roi: roi)) ?? []
        if let cal = pipeline.calibration,
           let idx = candidates.filter({ $0.finger == .index }).max(by: { $0.confidence < $1.confidence }),
           let n = cal.mapper.toScreen(estimator.contactPoint(for: idx)) {
            latestPointer = (n, frame.timestampUs)
        }
        let out = pipeline.process(timestampUs: frame.timestampUs, candidates: candidates,
                                   luma: PixelBufferLuma(frame.pixelBuffer), depth: depth)
        let c = (ContinuousClock.now - t0).components
        let ms = Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
        return (out, ms)
    }
}
