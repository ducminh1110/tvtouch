import Foundation
import CalibrationKit
import Transport
import TVTouchProtocol

/// `CalibrationDisplay` over the TCP control channel (protocol.md calib_* messages).
struct ChannelCalibrationDisplay: CalibrationDisplay {
    let channel: ControlChannel
    func begin(mode: CalibrationMode) async throws { _ = try await channel.send(CalibStart(mode: mode)) }
    func show(_ request: CalibShow) async throws -> CalibShown { try await channel.show(request) }
    func hide() async throws { _ = try await channel.send(CalibHide()) }
    func report(_ result: CalibResult) async throws { _ = try await channel.send(result) }
}

/// Test-cross taps: waits until the index fingertip dwells (600 ms within 2 % of the screen)
/// near the target and returns its mean position.
struct PointerCrossTaps: CrossTapSource {
    let pipeline: PipelineActor

    func waitForTap(target: Point2, mapper: ScreenMapper, timeout: Duration) async throws -> Point2? {
        let deadline = ContinuousClock.now + timeout
        var window: [(Point2, UInt64)] = []
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
            guard let p = await pipeline.latestPointer, p.point.distance(to: target) < 0.12 else { window.removeAll(); continue }
            if let last = window.last, last.1 == p.timeUs { continue }
            if let first = window.first, first.0.distance(to: p.point) > 0.02 { window.removeAll() }
            window.append((p.point, p.timeUs))
            if let first = window.first, p.timeUs - first.1 >= 600_000 {
                return window.map(\.0).reduce(.zero, +) / Double(window.count)
            }
        }
        return nil
    }
}
