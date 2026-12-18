import Foundation
import TVTouchProtocol

/// Mouse button used by `PointerAction`.
public enum PointerButton: Sendable, Equatable { case left, right }

/// A desktop-level input action for a remote-desktop session (RDP slow-path input).
/// Coordinates are remote desktop pixels; wheel values are in 1/120 notch units
/// (WHEEL_DELTA = 120, positive vertical = scroll up / away from user, positive horizontal = right).
public enum PointerAction: Sendable, Equatable {
    case move(x: Int, y: Int)
    case button(PointerButton, down: Bool, x: Int, y: Int)
    case wheel(vertical: Int, horizontal: Int, x: Int, y: Int)
    case control(down: Bool)
}

/// Tunables for direct (no-Host) control. Defaults follow spec §4.4 E / §6.4 macOS mouse mode.
public struct PointerEmulatorConfig: Sendable, Equatable, Codable {
    /// Touch slop as a fraction of the desktop width (≈ 4 mm on a 55" TV whose width ≈ 1210 mm).
    public var slopFrac: Double = 0.0035
    /// Still hold that becomes a right click (spec: "Giữ yên 600 ms thành chuột phải").
    public var longPressMs: Double = 600
    /// Max duration of a two-finger tap (→ right click).
    public var twoFingerTapMs: Double = 300
    /// Finger travel (fraction of desktop height) per wheel notch.
    public var scrollNotchFrac: Double = 0.03
    /// Relative change of finger distance that sends one Ctrl+wheel zoom step (spec: 15 %).
    public var pinchStep: Double = 0.15
    /// Natural scrolling: content follows the fingers like on a phone.
    public var naturalScroll: Bool = true
    /// Move the cursor while a finger hovers (spec §6.4 hover option).
    public var hoverMovesCursor: Bool = true
    public init() {}
}

/// Turns full-state touch frames (the same `TouchPointRecord`s the Sensor sends to a Host)
/// into mouse/wheel actions for a remote desktop that has no touch support.
///
/// Gestures: 1 finger tap → left click; 1 finger drag → left drag; 1 finger still for
/// `longPressMs` → right click; 2 fingers moving → wheel scroll; 2 fingers pinch → Ctrl+wheel
/// zoom; 2 finger tap → right click; hover → cursor move.
public struct PointerEmulator: Sendable {
    public var config: PointerEmulatorConfig
    public private(set) var desktopWidth: Int
    public private(set) var desktopHeight: Int

    private enum Phase: Sendable {
        case idle
        case pending(start: (Double, Double), t0: Double)
        case dragging
        case twoFinger(t0: Double, lastCentroid: (Double, Double), baseDistance: Double, accX: Double, accY: Double, moved: Bool)
        /// Gesture finished (e.g. long press fired); wait until every finger lifts.
        case consumed
    }

    private var phase: Phase = .idle
    private var last: (x: Int, y: Int)?
    private var lastHover: (x: Int, y: Int)?

    public init(desktopWidth: Int, desktopHeight: Int, config: PointerEmulatorConfig = PointerEmulatorConfig()) {
        self.desktopWidth = max(1, desktopWidth)
        self.desktopHeight = max(1, desktopHeight)
        self.config = config
    }

    public mutating func resize(width: Int, height: Int) {
        desktopWidth = max(1, width)
        desktopHeight = max(1, height)
    }

    /// Releases anything held (pause, disconnect, app to background).
    public mutating func releaseAll() -> [PointerAction] {
        var out: [PointerAction] = []
        if case .dragging = phase, let l = last { out.append(.button(.left, down: false, x: l.x, y: l.y)) }
        phase = .idle
        return out
    }

    /// Feeds one frame. `timeMs` is a monotonic time in milliseconds.
    public mutating func process(points: [TouchPointRecord], timeMs t: Double) -> [PointerAction] {
        let contacts = points.filter { $0.state == .down || $0.state == .move }.sorted { $0.id < $1.id }
        var out: [PointerAction] = []

        switch phase {
        case .idle:
            if let c = contacts.first {
                let p = px(c)
                out += moveIfNeeded(p)
                phase = contacts.count >= 2 ? startTwo(contacts, t) : .pending(start: (Double(p.x), Double(p.y)), t0: t)
            } else if config.hoverMovesCursor, let h = points.first(where: { $0.state == .hover }) {
                let p = px(h)
                if lastHover.map({ $0 != p }) ?? true { out += moveIfNeeded(p); lastHover = p }
            }

        case let .pending(start, t0):
            if contacts.count >= 2 {
                phase = startTwo(contacts, t0)
            } else if let c = contacts.first {
                let p = px(c)
                let d = hypot(Double(p.x) - start.0, Double(p.y) - start.1)
                if d > config.slopFrac * Double(desktopWidth) {
                    let s = (Int(start.0.rounded()), Int(start.1.rounded()))
                    out.append(.button(.left, down: true, x: s.0, y: s.1))
                    out += moveIfNeeded(p, force: true)
                    phase = .dragging
                } else if t - t0 >= config.longPressMs {
                    let s = (Int(start.0.rounded()), Int(start.1.rounded()))
                    out.append(.button(.right, down: true, x: s.0, y: s.1))
                    out.append(.button(.right, down: false, x: s.0, y: s.1))
                    phase = .consumed
                }
            } else {
                let s = (Int(start.0.rounded()), Int(start.1.rounded()))
                out.append(.button(.left, down: true, x: s.0, y: s.1))
                out.append(.button(.left, down: false, x: s.0, y: s.1))
                phase = .idle
            }

        case .dragging:
            if let c = contacts.first {
                out += moveIfNeeded(px(c))
            } else {
                let l = last ?? (0, 0)
                out.append(.button(.left, down: false, x: l.x, y: l.y))
                phase = .idle
            }

        case .twoFinger(let t0, let lc, let base, var accX, var accY, var moved):
            if contacts.count >= 2 {
                let (cen, dist) = centroidAndDistance(contacts)
                let at = (Int(cen.0.rounded()), Int(cen.1.rounded()))
                var newBase = base
                if base > 1, abs(dist / base - 1) >= config.pinchStep {
                    out.append(.control(down: true))
                    out.append(.wheel(vertical: dist > base ? 120 : -120, horizontal: 0, x: at.0, y: at.1))
                    out.append(.control(down: false))
                    newBase = dist
                    moved = true
                    accX = 0; accY = 0
                } else {
                    let sign: Double = config.naturalScroll ? 1 : -1
                    accX += (cen.0 - lc.0) * sign
                    accY += (cen.1 - lc.1) * sign
                    let notch = max(1, config.scrollNotchFrac * Double(desktopHeight))
                    let ny = Int(accY / notch), nx = Int(accX / notch)
                    if ny != 0 || nx != 0 {
                        // Natural: fingers down → content down → scroll up (positive).
                        // Fingers right → content right → scroll left (negative horizontal).
                        out.append(.wheel(vertical: ny * 120, horizontal: -nx * 120, x: at.0, y: at.1))
                        accY -= Double(ny) * notch
                        accX -= Double(nx) * notch
                        moved = true
                    }
                }
                phase = .twoFinger(t0: t0, lastCentroid: cen, baseDistance: newBase, accX: accX, accY: accY, moved: moved)
            } else if contacts.isEmpty {
                if !moved, t - t0 <= config.twoFingerTapMs + config.longPressMs, let l = last {
                    out.append(.button(.right, down: true, x: l.x, y: l.y))
                    out.append(.button(.right, down: false, x: l.x, y: l.y))
                }
                phase = .idle
            } else if !moved && t - t0 > config.twoFingerTapMs {
                phase = .consumed
            }
            // One finger left of two: keep the gesture until everything lifts.

        case .consumed:
            if contacts.isEmpty { phase = .idle }
        }
        if contacts.isEmpty && !points.contains(where: { $0.state == .hover }) { lastHover = nil }
        return out
    }

    // MARK: Helpers

    private func px(_ p: TouchPointRecord) -> (x: Int, y: Int) {
        let x = Int((Double(p.x) / 65535 * Double(desktopWidth)).rounded())
        let y = Int((Double(p.y) / 65535 * Double(desktopHeight)).rounded())
        return (min(max(0, x), desktopWidth - 1), min(max(0, y), desktopHeight - 1))
    }

    private mutating func moveIfNeeded(_ p: (x: Int, y: Int), force: Bool = false) -> [PointerAction] {
        if !force, let l = last, l == p { return [] }
        last = p
        return [.move(x: p.x, y: p.y)]
    }

    private func centroidAndDistance(_ c: [TouchPointRecord]) -> ((Double, Double), Double) {
        let a = px(c[0]), b = px(c[1])
        let cen = ((Double(a.x) + Double(b.x)) / 2, (Double(a.y) + Double(b.y)) / 2)
        return (cen, hypot(Double(a.x - b.x), Double(a.y - b.y)))
    }

    private func startTwo(_ c: [TouchPointRecord], _ t0: Double) -> Phase {
        let (cen, dist) = centroidAndDistance(c)
        return .twoFinger(t0: t0, lastCentroid: cen, baseDistance: dist, accX: 0, accY: 0, moved: false)
    }
}
