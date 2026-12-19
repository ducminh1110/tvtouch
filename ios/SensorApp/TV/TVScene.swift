import SwiftUI
import UIKit
import CalibrationKit
import TVTouchProtocol

/// Scene delegate of the external (AirPlay or cable) display, role
/// `UISceneSession.Role.windowExternalDisplayNonInteractive` (iOS 16+): the TV shows our own
/// full-screen content instead of mirroring the phone
/// (https://developer.apple.com/documentation/uikit/presenting-content-on-a-connected-display).
final class TVSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        TVDisplayModel.shared.note("scene connected")
        guard let ws = scene as? UIWindowScene else { return }
        let w = UIWindow(windowScene: ws)
        let tv = TVDisplayModel.shared
        w.rootViewController = UIHostingController(rootView: TVRootView().environment(tv))
        w.isHidden = false
        window = w
        let n = ws.screen.nativeBounds.size
        let px = CGSize(width: max(n.width, n.height), height: min(n.width, n.height))   // TVs are landscape
        // The TV scene can connect before the main scene has built AppModel (mirroring already
        // on at launch): leave the size for AppModel.init to pick up.
        tv.pendingConnectSize = px
        Task { @MainActor in
            guard let app = AppModel.current else { return }
            tv.pendingConnectSize = nil
            app.tvConnected(sizePx: px)
        }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        window = nil
        TVDisplayModel.shared.pendingConnectSize = nil
        Task { @MainActor in AppModel.current?.tvDisconnected() }
    }
}

/// Supplies the external-display scene before iOS 27 (the system connected it automatically
/// and asked `application(_:configurationForConnecting:options:)`).
final class TVAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if session.role == .windowExternalDisplayNonInteractive {
            let cfg = UISceneConfiguration(name: "TV", sessionRole: session.role)   // Info.plist manifest entry
            cfg.delegateClass = TVSceneDelegate.self
            TVDisplayModel.shared.note("scene requested")
            return cfg
        }
        return UISceneConfiguration(name: nil, sessionRole: session.role)
    }
}

/// iOS 27+: "your app receives a scene with the windowExternalDisplayNonInteractive role only
/// after it registers a scene accessory" — without it iOS 27 just mirrors the phone on the TV
/// (Apple, "Presenting content on a connected display").
///
/// The CI builds with the iOS 26 SDK (Xcode 26.6), which has no `UISceneAccessory`, so the
/// registration goes through the Objective-C runtime with the documented Objective-C names:
/// `+[UISceneAccessory externalNonInteractiveSceneAccessoryWithConfiguration:]` and
/// `-[UIViewController registerSceneAccessory:]` (iOS 27.0). On iOS 16–26 the classes do not
/// exist and `TVAppDelegate` supplies the scene as before. Replace with the Swift API
/// (`registerSceneAccessory(.externalNonInteractive(sceneConfiguration:))`) once CI has Xcode 27.
struct TVAccessoryRegistrar: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController { RegistrarController() }
    func updateUIViewController(_ vc: UIViewController, context: Context) {}

    final class RegistrarController: UIViewController {
        /// The `UISceneAccessoryRegistration`; kept for as long as this controller lives.
        private var registration: AnyObject?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
            guard #available(iOS 27, *) else { return }
            let configuration = UISceneConfiguration(name: nil, sessionRole: .windowExternalDisplayNonInteractive)
            configuration.delegateClass = TVSceneDelegate.self
            guard let cls = NSClassFromString("UISceneAccessory") as AnyObject? else {
                Self.log("UISceneAccessory missing")
                return
            }
            let make = NSSelectorFromString("externalNonInteractiveSceneAccessoryWithConfiguration:")
            let register = NSSelectorFromString("registerSceneAccessory:")
            guard cls.responds(to: make), responds(to: register),
                  let accessory = cls.perform(make, with: configuration)?.takeUnretainedValue() else {
                Self.log("scene accessory selectors missing")
                return
            }
            registration = perform(register, with: accessory)?.takeUnretainedValue()
            Self.log(registration == nil ? "registerSceneAccessory returned nil" : "registered")
        }

        private static func log(_ msg: String) {
            Task { @MainActor in TVDisplayModel.shared.accessoryState = msg }
            Task { @MainActor in AppModel.current?.logger.log("info", "tv_accessory", ["state": .string(msg)]) }
        }
    }
}

/// Shows calibration patterns on the TV itself (no Host needed). `calib_shown` is returned
/// after the frame has had time to reach the TV: AirPlay adds a delay we cannot observe, so we
/// wait `settleMs` (DECISIONS.md D2).
struct TVCalibrationDisplay: CalibrationDisplay {
    let settleMs: Int

    func begin(mode: CalibrationMode) async throws {}

    func show(_ request: CalibShow) async throws -> CalibShown {
        let size = await MainActor.run { () -> CGSize in
            TVDisplayModel.shared.pattern = request
            return TVDisplayModel.shared.sizePx
        }
        try await Task.sleep(for: .milliseconds(settleMs))
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        return CalibShown(requestId: 0, shownAt: nowMs, pattern: request.pattern,
                          widthPx: Int(size.width), heightPx: Int(size.height))
    }

    func hide() async throws { await MainActor.run { TVDisplayModel.shared.pattern = nil } }
    func report(_ result: CalibResult) async throws {}
}
