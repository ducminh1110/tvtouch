import XCTest
@testable import CaptureKit

final class FormatSelectorTests: XCTestCase {
    let formats = [FormatInfo(index: 0, width: 1920, height: 1080, maxFps: 30, fullRange420: true),
                   FormatInfo(index: 1, width: 1920, height: 1080, maxFps: 60, fullRange420: true),
                   FormatInfo(index: 2, width: 1280, height: 720, maxFps: 60, fullRange420: true),
                   FormatInfo(index: 3, width: 1920, height: 1080, maxFps: 60, fullRange420: false)]

    func testSelection() throws {
        XCTAssertEqual(try XCTUnwrap(CaptureFormatSelector.select(formats, quality: .standard)).format.index, 1)
        XCTAssertEqual(try XCTUnwrap(CaptureFormatSelector.select(formats, quality: .fast)).format.index, 1, "no 720p120 → standard")
        let r = try XCTUnwrap(CaptureFormatSelector.select(formats, quality: .thermalReduced))
        XCTAssertEqual(r.format.index, 2); XCTAssertEqual(r.fps, 30)
        let fast = formats + [FormatInfo(index: 4, width: 1280, height: 720, maxFps: 120, fullRange420: true)]
        XCTAssertEqual(try XCTUnwrap(CaptureFormatSelector.select(fast, quality: .fast)).format.index, 4)
    }
}
