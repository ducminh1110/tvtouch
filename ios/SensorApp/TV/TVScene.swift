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
        guard let ws = scene as? UIWindowScene else { return }
        let w = UIWindow(windowScene: ws)
        let tv = TVDisplayModel.shared
        w.rootViewController = UIHostingController(rootView: TVRootView().environment(tv))
        w.isHidden = false
        window = w
        let n = ws.screen.nativeBounds.size
        let px = CGSize(width: max(n.width, n.height), height: min(n.width, n.height))   // TVs are landscape
        Task { @MainActor in AppModel.current?.tvConnected(sizePx: px) }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        window = nil
        Task { @MainActor in AppModel.current?.tvDisconnected() }
    }
}

/// Supplies the external-display scene before iOS 27 (the system connected it automatically
/// and asked `application(_:configurationForConnecting:options:)`).
final class TVAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let cfg = UISceneConfiguration(name: nil, sessionRole: session.role)
        if session.role == .windowExternalDisplayNonInteractive { cfg.delegateClass = TVSceneDelegate.self }
        return cfg
    }
}

/// iOS 27+: "your app receives a scene with the windowExternalDisplayNonInteractive role only
/// after it registers a scene accessory" — `UISceneAccessory.externalNonInteractive` registered
/// on a view controller of the main interface (same Apple article). Compiled only with an SDK
/// that has the API (Xcode 27, Swift 6.3 or later).
struct TVAccessoryRegistrar: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController { RegistrarController() }
    func updateUIViewController(_ vc: UIViewController, context: Context) {}

    final class RegistrarController: UIViewController {
        private var registration: AnyObject?
        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
            // TODO(iOS 27 SDK): the SDK in Xcode 26 has no UISceneAccessory, and no compiler
            // version check tells the SDKs apart (DECISIONS.md D2). When building with the iOS 27
            // SDK, enable:
            //   if #available(iOS 27, *) {
            //       let configuration = UISceneConfiguration(name: nil, sessionRole: .windowExternalDisplayNonInteractive)
            //       configuration.delegateClass = TVSceneDelegate.self
            //       registration = registerSceneAccessory(UISceneAccessory.externalNonInteractive(sceneConfiguration: configuration))
            //   }
            _ = registration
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
