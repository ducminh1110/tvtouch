import Foundation
import TVTouchProtocol

/// A rectangle in TV-normalized coordinates (0...1 of width and height, top-left origin).
public struct NRect: Sendable, Equatable, Codable {
    public var x: Double, y: Double, w: Double, h: Double
    public init(_ x: Double, _ y: Double, _ w: Double, _ h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }
    public func contains(_ px: Double, _ py: Double) -> Bool { px >= x && px <= x + w && py >= y && py <= y + h }
    public var midX: Double { x + w / 2 }
    public var midY: Double { y + h / 2 }
    public func insetBy(_ dx: Double, _ dy: Double) -> NRect { NRect(x + dx, y + dy, w - 2 * dx, h - 2 * dy) }
}

public enum TVSettingKey: String, Sendable, Codable, CaseIterable {
    case realTouch, touchVisuals, showRings, hoverCursor, fastMode, sensitivity
}

public enum TVFormField: Int, Sendable, Codable, CaseIterable { case name, host, port, user, password }

public enum TVRemoteKey: String, Sendable, Equatable { case backspace, enter, tab, escape }

/// Something a TV control does when tapped.
public enum TVAction: Sendable, Equatable {
    case openMenu, closePanel
    case openSettings, openComputers, openForm
    case connect(UUID), deleteComputer(UUID), disconnect
    case recalibrate, togglePause, remoteKeyboard
    case setDetectMode(Int)
    case toggle(TVSettingKey)
    case slider(TVSettingKey)
    case focusField(TVFormField)
    case key(String), keyBackspace, keyEnter, keyShift, keySymbols, keyHide
    case submitForm
    case ball
}

/// One drawable, hit-testable control. Text values are localization keys unless `verbatim`.
public struct TVElement: Sendable, Equatable {
    public enum Style: Sendable, Equatable { case normal, primary, destructive }
    public enum Kind: Sendable, Equatable {
        case scrim
        case panel
        case title(String)
        case label(String, verbatim: Bool)
        case button(String, icon: String, style: Style)
        case toggle(String, on: Bool)
        case segmented([String], selected: Int, index: Int)
        case slider(String, value: Double)
        case field(String, value: String, secure: Bool, focused: Bool)
        case item(String, subtitle: String, selected: Bool)
        case key(String, highlighted: Bool)
        case ball
        /// 0…1 progress bar.
        case progress(Double)
    }
    public var id: String
    public var kind: Kind
    public var frame: NRect
    public var action: TVAction?
    public init(_ id: String, _ kind: Kind, _ frame: NRect, _ action: TVAction? = nil) {
        self.id = id; self.kind = kind; self.frame = frame; self.action = action
    }
}

/// A saved computer as shown on the TV.
public struct TVComputer: Sendable, Equatable {
    public var id: UUID
    public var title: String
    public var subtitle: String
    public init(id: UUID, title: String, subtitle: String) { self.id = id; self.title = title; self.subtitle = subtitle }
}

/// Settings mirrored from the app (the app is the source of truth).
public struct TVSettings: Sendable, Equatable {
    public var detectMode: DetectMode = .auto
    public var sensitivity: Double = 0.5
    public var realTouch = true
    public var touchVisuals = true
    public var showRings = true
    public var hoverCursor = false
    public var fastMode = false
    public init() {}
    public func flag(_ k: TVSettingKey) -> Bool {
        switch k {
        case .realTouch: realTouch
        case .touchVisuals: touchVisuals
        case .showRings: showRings
        case .hoverCursor: hoverCursor
        case .fastMode: fastMode
        case .sensitivity: sensitivity > 0.5
        }
    }
}

public struct TVConnectForm: Sendable, Equatable {
    public var name = ""
    public var host = ""
    public var port = "3389"
    public var user = ""
    public var password = ""
    public var focused: TVFormField? = .host
    public init() {}
    public subscript(f: TVFormField) -> String {
        get { switch f { case .name: name; case .host: host; case .port: port; case .user: user; case .password: password } }
        set {
            switch f {
            case .name: name = newValue
            case .host: host = newValue
            case .port: port = String(newValue.filter(\.isNumber).prefix(5))
            case .user: user = newValue
            case .password: password = newValue
            }
        }
    }
}

public struct TVKeyboardState: Sendable, Equatable {
    public enum Target: Sendable, Equatable { case form, remote }
    public var target: Target
    public var shift = false
    public var symbols = false
    public init(target: Target) { self.target = target }
}

/// First-run guide shown on the TV while it cannot be touched yet (no calibration).
public enum TVSetup: Sendable, Equatable {
    /// Waiting for the iPhone to be placed: the TV shows the 4 QR corners, `cornersSeen` of them are in view.
    case place(cornersSeen: Int)
    /// Calibration running; `stepKey` is a localization key.
    case calibrating(stepKey: String, fraction: Double)
    /// Touch the highlighted cross (`index` of `of`).
    case touchTest(index: Int, of: Int)
    case done(rmsPx: Double)
    /// Calibration failed: `hint` is already localized text; retrying in `retryIn` seconds.
    case failed(hint: String, retryIn: Int)
}

/// Everything the TV interface shows (pure value, rendered by the app, laid out by `TVLayout`).
public struct TVUIState: Sendable, Equatable {
    public enum Panel: Sendable, Equatable { case none, menu, settings, computers, form }
    public var panel: Panel = .computers
    public var ballCenter = (x: 0.95, y: 0.82)
    public var keyboard: TVKeyboardState?
    public var form = TVConnectForm()
    public var computers: [TVComputer] = []
    public var settings = TVSettings()
    /// Localization key of the connection status line.
    public var statusKey = "tv.status.notConnected"
    public var connectedName: String?
    public var remoteConnected = false
    public var paused = false
    public var realTouchActive = false
    /// Form validation message key.
    public var errorKey: String?
    /// Non-nil while the TV guides placement and calibration (the normal interface is hidden).
    public var setup: TVSetup?
    public init() {}

    public var isModal: Bool { panel != .none || keyboard != nil }

    public static func == (a: TVUIState, b: TVUIState) -> Bool {
        a.panel == b.panel && a.ballCenter == b.ballCenter && a.keyboard == b.keyboard && a.form == b.form
            && a.computers == b.computers && a.settings == b.settings && a.statusKey == b.statusKey
            && a.connectedName == b.connectedName && a.remoteConnected == b.remoteConnected && a.paused == b.paused
            && a.realTouchActive == b.realTouchActive && a.errorKey == b.errorKey && a.setup == b.setup
    }
}

/// What the app must do in response to TV interaction.
public enum TVEffect: Sendable, Equatable {
    case connect(UUID)
    case connectNew(name: String, host: String, port: Int, user: String, password: String)
    case deleteComputer(UUID)
    case disconnect
    case recalibrate
    case togglePause
    case setDetectMode(DetectMode)
    case setSensitivity(Double)
    case setFlag(TVSettingKey, Bool)
    case remoteText(String)
    case remoteKey(TVRemoteKey)
}
