import XCTest
import TVTouchProtocol
@testable import Diagnostics

final class DiagnosticsTests: XCTestCase {
    func testLoggerRedactsAndRotates() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let log = JSONLogger(directory: dir, maxBytes: 400, maxFiles: 3)
        log.log("info", "paired", ["hostId": .string("abc"), "secret": .string("TOPSECRET")])
        let text = try String(contentsOf: log.currentFile, encoding: .utf8)
        XCTAssertFalse(text.contains("TOPSECRET"))
        XCTAssertTrue(text.contains("<redacted>"))
        for i in 0..<40 { log.log("info", "tick", ["i": .number(Double(i))]) }
        XCTAssertEqual(log.files.count, 3)
        try? FileManager.default.removeItem(at: dir)
    }

    func testPerformanceAndRules() {
        var m = PerformanceMonitor()
        for i in 0..<61 { m.record(frameTimeSec: Double(i) / 60, processingMs: 5) }
        XCTAssertEqual(m.fps, 60, accuracy: 0.01)
        XCTAssertEqual(m.meanProcessingMs, 5)
        XCTAssertEqual(PerformanceMonitor.thermalLevel(rawValue: 2), .serious)
        XCTAssertTrue(PerformanceMonitor.batteryWarning(level: 0.15, charging: false))
        XCTAssertFalse(PerformanceMonitor.batteryWarning(level: 0.15, charging: true))
    }
}
