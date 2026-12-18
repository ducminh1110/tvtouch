import XCTest
import TVTouchProtocol
@testable import TVInterface
import CalibrationKit

final class TVInterfaceTests: XCTestCase {
    private func pt(_ id: UInt8, _ s: TouchPointState, _ x: Double, _ y: Double) -> TouchPointRecord {
        TouchPointRecord(id: id, state: s, x: UInt16(x * 65535), y: UInt16(y * 65535), confidence: 255, hoverMm: 255, sizeMm10: 100)
    }
    private func centre(_ e: [TVElement], _ id: String) -> (Double, Double) {
        let f = e.first { $0.id == id }!.frame
        return (f.midX, f.midY)
    }

    func testBallTapOpensMenuAndMenuOpensSettings() {
        var s = TVUIState(); s.panel = .none; s.remoteConnected = true
        var r = TVInputRouter(aspect: 16.0 / 9)
        var e = TVLayout.elements(s, aspect: 16.0 / 9)
        let (bx, by) = centre(e, "ball")
        var out = r.route([pt(0, .down, bx, by)], elements: e, modal: s.isModal, remoteEnabled: true)
        XCTAssertTrue(out.remote.isEmpty)
        out = r.route([pt(0, .up, bx, by)], elements: e, modal: s.isModal, remoteEnabled: true)
        XCTAssertEqual(out.events, [.tap(.ball)])
        _ = TVController.handle(out.events[0], state: &s)
        XCTAssertEqual(s.panel, .menu)
        e = TVLayout.elements(s, aspect: 16.0 / 9)
        let (sx, sy) = centre(e, "menu.0")
        _ = r.route([pt(1, .down, sx, sy)], elements: e, modal: true, remoteEnabled: true)
        out = r.route([], elements: e, modal: true, remoteEnabled: true)   // lifted (missing)
        XCTAssertEqual(out.events, [.tap(.openSettings)])
    }

    func testDragOnDesktopGoesToRemoteEvenOverBallLater() {
        let s = { var s = TVUIState(); s.panel = .none; s.remoteConnected = true; return s }()
        var r = TVInputRouter(aspect: 16.0 / 9)
        let e = TVLayout.elements(s, aspect: 16.0 / 9)
        let (bx, by) = centre(e, "ball")
        XCTAssertEqual(r.route([pt(0, .down, 0.5, 0.5)], elements: e, modal: false, remoteEnabled: true).remote.count, 1)
        let o = r.route([pt(0, .move, bx, by)], elements: e, modal: false, remoteEnabled: true)
        XCTAssertEqual(o.remote.count, 1)
        XCTAssertTrue(o.events.isEmpty)
    }

    func testBallDragMovesIt() {
        var s = TVUIState(); s.panel = .none
        var r = TVInputRouter(aspect: 16.0 / 9)
        let e = TVLayout.elements(s, aspect: 16.0 / 9)
        let (bx, by) = centre(e, "ball")
        _ = r.route([pt(0, .down, bx, by)], elements: e, modal: false, remoteEnabled: false)
        let o = r.route([pt(0, .move, 0.5, 0.3)], elements: e, modal: false, remoteEnabled: false)
        XCTAssertEqual(o.events.count, 1)
        _ = TVController.handle(o.events[0], state: &s)
        XCTAssertEqual(s.ballCenter.x, 0.5, accuracy: 0.001)
        XCTAssertTrue(r.route([pt(0, .up, 0.5, 0.3)], elements: e, modal: false, remoteEnabled: false).events.isEmpty)
    }

    func testFormTypingAndSubmitClearsPassword() {
        var s = TVUIState()
        _ = TVController.handle(.tap(.openForm), state: &s)
        XCTAssertEqual(s.keyboard?.target, .form)
        for c in "10.0.0.5" { _ = TVController.handle(.tap(.key(String(c))), state: &s) }
        XCTAssertEqual(s.form.host, "10.0.0.5")
        _ = TVController.handle(.tap(.keyEnter), state: &s)   // → port
        _ = TVController.handle(.tap(.keyEnter), state: &s)   // → user
        _ = TVController.handle(.tap(.keyShift), state: &s)
        for c in "an" { _ = TVController.handle(.tap(.key(String(c))), state: &s) }
        XCTAssertEqual(s.form.user, "an")                       // layout uppercases; reducer stores what the key sends
        _ = TVController.handle(.tap(.focusField(.password)), state: &s)
        _ = TVController.handle(.tap(.key("x")), state: &s)
        let eff = TVController.handle(.tap(.submitForm), state: &s)
        XCTAssertEqual(eff, [.connectNew(name: "", host: "10.0.0.5", port: 3389, user: "an", password: "x")])
        XCTAssertEqual(s.form.password, "")
        XCTAssertNil(s.keyboard)
    }

    func testRemoteKeyboardAndSettings() {
        var s = TVUIState(); s.panel = .none; s.remoteConnected = true
        _ = TVController.handle(.tap(.remoteKeyboard), state: &s)
        XCTAssertEqual(TVController.handle(.tap(.key("a")), state: &s), [.remoteText("a")])
        XCTAssertEqual(TVController.handle(.tap(.keyBackspace), state: &s), [.remoteKey(.backspace)])
        XCTAssertEqual(TVController.handle(.tap(.setDetectMode(2)), state: &s), [.setDetectMode(.dwell)])
        XCTAssertEqual(TVController.handle(.tap(.toggle(.showRings)), state: &s), [.setFlag(.showRings, false)])
        XCTAssertEqual(TVController.handle(.slider(.sensitivity, 0.8), state: &s), [.setSensitivity(0.8)])
    }

    func testLayoutStaysOnScreenForCommonAspects() {
        var s = TVUIState()
        for panel in [TVUIState.Panel.menu, .settings, .computers, .form] {
            s.panel = panel
            s.keyboard = panel == .form ? TVKeyboardState(target: .form) : nil
            s.computers = (0..<8).map { TVComputer(id: UUID(), title: "PC \($0)", subtitle: "10.0.0.\($0)") }
            for a in [16.0 / 9, 4.0 / 3, 21.0 / 9] {
                for e in TVLayout.elements(s, aspect: a) {
                    XCTAssertGreaterThanOrEqual(e.frame.x, -1e-9, "\(e.id) \(panel)")
                    XCTAssertGreaterThanOrEqual(e.frame.y, -1e-9, "\(e.id) \(panel)")
                    XCTAssertLessThanOrEqual(e.frame.x + e.frame.w, 1 + 1e-9, "\(e.id) \(panel)")
                    XCTAssertLessThanOrEqual(e.frame.y + e.frame.h, 1 + 1e-9, "\(e.id) \(panel)")
                }
            }
        }
    }

    func testNothingHidesUnderTheKeyboard() {
        var s = TVUIState()
        _ = TVController.handle(.tap(.openForm), state: &s)
        let e = TVLayout.elements(s, aspect: 16.0 / 9)
        let kbTop = e.first { $0.id == "kb.bg" }!.frame.y
        for el in e where !el.id.hasPrefix("kb.") && el.id != "scrim" {
            XCTAssertLessThanOrEqual(el.frame.y + el.frame.h, kbTop + 1e-9, el.id)
        }
    }

    func testRemapAndFit() {
        let f = TVInputRouter.fit(width: 1920, height: 1080, aspect: 16.0 / 9)
        XCTAssertEqual(f, NRect(0, 0, 1, 1))
        let g = TVInputRouter.fit(width: 1440, height: 1080, aspect: 16.0 / 9)
        XCTAssertEqual(g.w, 0.75, accuracy: 1e-9)
        let p = TVInputRouter.remap([pt(0, .down, 0.5, 0.5), pt(1, .down, 0.0, 0.5)], content: g)
        XCTAssertEqual(Double(p[0].x) / 65535, 0.5, accuracy: 1e-4)
        XCTAssertEqual(p[1].x, 0)
    }

    func testPatternMatchesProtocolGeometry() {
        let q = PatternLayout.qrLayout(width: 1920, height: 1080, nonce: "a1b2c3d4", qrSize: nil)
        XCTAssertEqual(q[0].x, 21.6, accuracy: 1e-9)
        XCTAssertEqual(q[2].x, 1920 - 21.6 - 129.6, accuracy: 1e-9)
        XCTAssertEqual(q[1].payload, "TVT1:TR:1920x1080:a1b2c3d4")
        let dots = PatternLayout.build(CalibShow(pattern: .dots, on: false, nonce: "x", points: [NormalizedPoint(x: 0.5, y: 0.5)]), width: 100, height: 100)
        XCTAssertEqual(dots.count, 1)  // background only
        XCTAssertFalse(PatternLayout.checker(width: 1920, height: 1080).isEmpty)
    }

    func testSetupGuideHidesInterfaceAndAvoidsPatterns() {
        var s = TVUIState()
        s.setup = .place(cornersSeen: 2)
        XCTAssertTrue(TVLayout.elements(s, aspect: 16.0 / 9).isEmpty)
        let band = TVLayout.setupBand
        // Clear of the QR corners, the dot rows and the crosses (with their size at 16:9).
        let a = 16.0 / 9
        for y in CalibrationPattern.dotYs {
            let r = 0.02 * a / 2
            XCTAssertTrue(y + r < band.y || y - r > band.y + band.h, "dot row \(y)")
        }
        for p in TouchOffsetTable.crossPoints {
            let half = 0.04 * a / 2
            XCTAssertTrue(p.y + half < band.y || p.y - half > band.y + band.h, "cross \(p)")
        }
        XCTAssertGreaterThan(band.y, 0.02 + 0.12)
        for step in [TVSetup.place(cornersSeen: 3), .calibrating(stepKey: "k", fraction: 0.5), .touchTest(index: 1, of: 5),
                     .done(rmsPx: 0.8), .failed(hint: "x", retryIn: 3)] {
            for e in TVLayout.setupElements(step) {
                XCTAssertGreaterThanOrEqual(e.frame.y, band.y - 1e-9, "\(step) \(e.id)")
                XCTAssertLessThanOrEqual(e.frame.y + e.frame.h, band.y + band.h + 1e-9, "\(step) \(e.id)")
            }
        }
    }
}
