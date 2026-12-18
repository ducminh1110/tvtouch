import Foundation
import TVTouchProtocol

/// A user interaction with the TV interface, produced by `TVInputRouter`.
public enum TVUIEvent: Sendable, Equatable {
    case tap(TVAction)
    case slider(TVSettingKey, Double)
    case ballMoved(x: Double, y: Double)
}

/// Splits camera touches between the TV interface (ball, menus, keyboard) and the remote
/// computer. A touch belongs to whatever it first landed on until it lifts, like UIKit's
/// hit-testing, so a drag that starts on the desktop never triggers a TV button and vice versa.
public struct TVInputRouter: Sendable {
    public struct Output: Sendable, Equatable {
        /// Touches for the computer, still in TV-normalized 0...65535 coordinates.
        public var remote: [TouchPointRecord] = []
        public var events: [TVUIEvent] = []
        /// Element under a hovering or pressing finger (for highlight).
        public var hotElement: String?
        /// Every finger on the TV (TV-normalized 0...1) for local touch rings.
        public var rings: [(id: UInt8, x: Double, y: Double, touching: Bool)] = []
        public static func == (a: Output, b: Output) -> Bool { a.remote == b.remote && a.events == b.events && a.hotElement == b.hotElement }
    }

    private enum Capture: Sendable {
        case remote
        case ui(id: String, action: TVAction, frame: NRect, startX: Double, startY: Double, moved: Bool)
        case scrim(moved: Bool)
    }

    /// Movement (fraction of TV height) that turns a tap into a drag (≈ 6 mm on a 55" TV).
    public var slop = 0.009
    public var aspect: Double
    private var captures: [UInt8: Capture] = [:]

    public init(aspect: Double) { self.aspect = aspect }

    public mutating func reset() { captures = [:] }

    /// - Parameters:
    ///   - remoteEnabled: forward touches to the computer (connected, not paused, no modal).
    public mutating func route(_ points: [TouchPointRecord], elements: [TVElement], modal: Bool, remoteEnabled: Bool) -> Output {
        var out = Output()
        var seen = Set<UInt8>()
        for p in points {
            seen.insert(p.id)
            let x = Double(p.x) / 65535, y = Double(p.y) / 65535
            let touching = p.state == .down || p.state == .move
            out.rings.append((p.id, x, y, touching))
            let hit = elements.last { $0.action != nil && $0.frame.contains(x, y) }

            switch (captures[p.id], p.state) {
            case (nil, .hover):
                // Hover: highlight UI, else let the computer see it (cursor / hover feedback).
                if let hit, hit.id != "scrim" || modal { out.hotElement = hit.id }
                else if remoteEnabled && !modal { out.remote.append(p) }
            case (nil, .up):
                break
            case (nil, _):
                if let hit, hit.id == "scrim" { captures[p.id] = .scrim(moved: false) }
                else if let hit, let action = hit.action {
                    captures[p.id] = .ui(id: hit.id, action: action, frame: hit.frame, startX: x, startY: y, moved: false)
                    out.hotElement = hit.id
                    if case .slider(let key) = action { out.events.append(.slider(key, sliderValue(x, hit.frame))) }
                } else if remoteEnabled && !modal {
                    captures[p.id] = .remote
                    out.remote.append(p)
                }
            case (.remote?, let st):
                out.remote.append(p)
                if st == .up || st == .hover { captures[p.id] = nil }
            case (.scrim(let moved)?, let st):
                if st == .up || st == .hover {
                    captures[p.id] = nil
                    if !moved { out.events.append(.tap(.closePanel)) }
                }
            case (.ui(let id, let action, let frame, let sx, let sy, var moved)?, let st):
                let dist = hypot((x - sx) * aspect, y - sy)
                if dist > slop { moved = true }
                out.hotElement = id
                if case .slider(let key) = action, touching { out.events.append(.slider(key, sliderValue(x, frame))) }
                if case .ball = action, moved, touching { out.events.append(.ballMoved(x: clamp(x, 0.03, 0.97), y: clamp(y, 0.05, 0.95))) }
                if st == .up || st == .hover {
                    captures[p.id] = nil
                    let inside = frame.insetBy(-0.01 / aspect, -0.01).contains(x, y)
                    if !moved || (inside && !isDraggable(action)) {
                        if case .slider = action {} else { out.events.append(.tap(action)) }
                    }
                } else {
                    captures[p.id] = .ui(id: id, action: action, frame: frame, startX: sx, startY: sy, moved: moved)
                }
            }
        }
        // Fingers missing from a full-state frame have lifted.
        for (id, c) in captures where !seen.contains(id) {
            if case .remote = c {} else if case .ui(_, let action, _, _, _, let moved) = c, !moved, !isDraggable(action) {
                out.events.append(.tap(action))
            }
            captures[id] = nil
        }
        return out
    }

    private func isDraggable(_ a: TVAction) -> Bool {
        if case .ball = a { return true }
        if case .slider = a { return true }
        return false
    }

    private func sliderValue(_ x: Double, _ f: NRect) -> Double { clamp((x - f.x) / max(1e-6, f.w), 0, 1) }
    private func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(max(v, lo), hi) }

    /// Maps TV-normalized touches into the remote picture shown at `content` (aspect-fit
    /// letterbox), returning desktop-normalized touches. Points in the bars are clamped.
    public static func remap(_ points: [TouchPointRecord], content: NRect) -> [TouchPointRecord] {
        guard content.w > 0, content.h > 0 else { return points }
        return points.map { p in
            var q = p
            let x = (Double(p.x) / 65535 - content.x) / content.w
            let y = (Double(p.y) / 65535 - content.y) / content.h
            q.x = UInt16((min(max(x, 0), 1) * 65535).rounded())
            q.y = UInt16((min(max(y, 0), 1) * 65535).rounded())
            return q
        }
    }

    /// Aspect-fit rectangle of a `w`×`h` picture on a TV of `aspect`.
    public static func fit(width w: Int, height h: Int, aspect: Double) -> NRect {
        guard w > 0, h > 0 else { return NRect(0, 0, 1, 1) }
        let pa = Double(w) / Double(h)
        if pa >= aspect { let hh = aspect / pa; return NRect(0, (1 - hh) / 2, 1, hh) }
        let ww = pa / aspect
        return NRect((1 - ww) / 2, 0, ww, 1)
    }
}

/// Applies TV interface events to `TVUIState` and tells the app what to do.
public enum TVController {
    public static func handle(_ e: TVUIEvent, state s: inout TVUIState) -> [TVEffect] {
        switch e {
        case let .ballMoved(x, y):
            s.ballCenter = (x, y)
            return []
        case let .slider(key, v):
            if key == .sensitivity { s.settings.sensitivity = v; return [.setSensitivity(v)] }
            return []
        case let .tap(a):
            return tap(a, &s)
        }
    }

    static func tap(_ a: TVAction, _ s: inout TVUIState) -> [TVEffect] {
        s.errorKey = nil
        switch a {
        case .ball, .openMenu:
            if s.isModal { s.panel = .none; s.keyboard = nil } else { s.panel = .menu }
        case .closePanel:
            if s.keyboard != nil && s.panel == .form { s.keyboard = nil }
            else { s.panel = s.remoteConnected ? .none : .computers; s.keyboard = nil }
        case .openSettings: s.panel = .settings; s.keyboard = nil
        case .openComputers: s.panel = .computers; s.keyboard = nil
        case .openForm:
            s.form = TVConnectForm()
            s.panel = .form
            s.keyboard = TVKeyboardState(target: .form)
        case .connect(let id):
            s.panel = .none; s.keyboard = nil
            return [.connect(id)]
        case .deleteComputer(let id):
            s.computers.removeAll { $0.id == id }
            return [.deleteComputer(id)]
        case .disconnect:
            s.panel = .computers; s.keyboard = nil
            return [.disconnect]
        case .recalibrate:
            s.panel = .none; s.keyboard = nil
            return [.recalibrate]
        case .togglePause:
            s.paused.toggle()
            s.panel = .none
            return [.togglePause]
        case .remoteKeyboard:
            s.panel = .none
            s.keyboard = TVKeyboardState(target: .remote)
        case .setDetectMode(let i):
            let m: DetectMode = [.auto, .touch, .dwell][min(max(i, 0), 2)]
            s.settings.detectMode = m
            return [.setDetectMode(m)]
        case .toggle(let k):
            let v = !s.settings.flag(k)
            switch k {
            case .realTouch: s.settings.realTouch = v
            case .touchVisuals: s.settings.touchVisuals = v
            case .showRings: s.settings.showRings = v
            case .hoverCursor: s.settings.hoverCursor = v
            case .fastMode: s.settings.fastMode = v
            case .sensitivity: break
            }
            return [.setFlag(k, v)]
        case .slider: break
        case .focusField(let f):
            s.form.focused = f
            s.keyboard = TVKeyboardState(target: .form)
        case .key(let ch):
            guard var kb = s.keyboard else { return [] }
            let shiftOnce = kb.shift
            if shiftOnce { kb.shift = false; s.keyboard = kb }
            switch kb.target {
            case .form:
                if let f = s.form.focused { s.form[f] = s.form[f] + ch }
            case .remote:
                return [.remoteText(ch)]
            }
        case .keyBackspace:
            guard let kb = s.keyboard else { return [] }
            switch kb.target {
            case .form: if let f = s.form.focused, !s.form[f].isEmpty { s.form[f] = String(s.form[f].dropLast()) }
            case .remote: return [.remoteKey(.backspace)]
            }
        case .keyEnter:
            guard let kb = s.keyboard else { return [] }
            switch kb.target {
            case .remote: return [.remoteKey(.enter)]
            case .form:
                if let f = s.form.focused, let i = TVFormField.allCases.firstIndex(of: f), i + 1 < TVFormField.allCases.count {
                    s.form.focused = TVFormField.allCases[i + 1]
                } else {
                    return tap(.submitForm, &s)
                }
            }
        case .keyShift: s.keyboard?.shift.toggle()
        case .keySymbols: s.keyboard?.symbols.toggle()
        case .keyHide: s.keyboard = nil
        case .submitForm:
            let host = s.form.host.trimmingCharacters(in: .whitespaces)
            let user = s.form.user.trimmingCharacters(in: .whitespaces)
            let port = Int(s.form.port) ?? 0
            if host.isEmpty || host.contains(" ") { s.errorKey = "direct.error.host"; s.form.focused = .host; return [] }
            if !(1...65535).contains(port) { s.errorKey = "direct.error.port"; s.form.focused = .port; return [] }
            if user.isEmpty { s.errorKey = "direct.error.user"; s.form.focused = .user; return [] }
            if s.form.password.isEmpty { s.errorKey = "direct.error.password"; s.form.focused = .password; return [] }
            let eff = TVEffect.connectNew(name: s.form.name, host: host, port: port, user: user, password: s.form.password)
            s.form = TVConnectForm()   // never keep the password in UI state
            s.panel = .none
            s.keyboard = nil
            return [eff]
        }
        return []
    }
}
