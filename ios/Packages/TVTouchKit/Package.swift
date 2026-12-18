// swift-tools-version:6.0
//
// TVTouchKit — the platform-neutral core of the TVTouch Sensor iPhone app (spec §3, §8.1).
//
// Every module is its own target with its own test target and none imports SwiftUI.
// Pure modules (TVTouchProtocol, TouchEngine, CalibrationKit, Diagnostics core, the
// pure halves of Transport/HandTracking/DepthKit) build and test on Linux; Apple-only
// code is wrapped in `#if canImport(...)` (and `os(iOS)` where the API is iOS-only).
//
// Crypto: on Apple platforms we use CryptoKit (system framework, no third-party code on
// iOS, spec §3 "Không bắt buộc thư viện bên thứ ba"). On Linux only, the manifest adds
// apple/swift-crypto, whose `Crypto` module mirrors the CryptoKit API, so that the
// crypto test vectors run in Linux CI too. Xcode/iOS never sees this dependency.
// See ios/DECISIONS-ios.md (I2).

import PackageDescription

var packageDependencies: [Package.Dependency] = []
var transportDependencies: [Target.Dependency] = ["TVTouchProtocol"]
#if os(Linux)
packageDependencies.append(.package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"4.0.0"))
transportDependencies.append(.product(name: "Crypto", package: "swift-crypto"))
#endif

/// Targets whose code is fully compiled and tested on Linux use the Swift 6 language mode.
let swift6: [SwiftSetting] = [.swiftLanguageMode(.v6)]

/// Targets that contain Apple-framework code which cannot be compiled on the Linux dev box
/// use Swift 5 mode with *complete* strict-concurrency checking: every data-race diagnostic
/// is still reported (as a warning) by CI on macOS, but an SDK annotation difference cannot
/// break the IPA build. See DECISIONS-ios.md (I3).
let swift5Strict: [SwiftSetting] = [
    .swiftLanguageMode(.v5),
    .enableExperimentalFeature("StrictConcurrency"),
]

let package = Package(
    name: "TVTouchKit",
    defaultLocalization: "vi",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "TVTouchProtocol", targets: ["TVTouchProtocol"]),
        .library(name: "Transport", targets: ["Transport"]),
        .library(name: "TouchEngine", targets: ["TouchEngine"]),
        .library(name: "CalibrationKit", targets: ["CalibrationKit"]),
        .library(name: "CaptureKit", targets: ["CaptureKit"]),
        .library(name: "DepthKit", targets: ["DepthKit"]),
        .library(name: "HandTracking", targets: ["HandTracking"]),
        .library(name: "Diagnostics", targets: ["Diagnostics"]),
        .library(name: "DirectControl", targets: ["DirectControl"]),
        .library(name: "TVInterface", targets: ["TVInterface"]),
        .executable(name: "tvtouch-replay", targets: ["tvtouch-replay"]),
    ],
    dependencies: packageDependencies,
    targets: [
        // MARK: Library targets
        .target(name: "TVTouchProtocol", swiftSettings: swift6),
        .target(name: "Transport", dependencies: transportDependencies, swiftSettings: swift5Strict),
        .target(name: "CalibrationKit", dependencies: ["TVTouchProtocol"], swiftSettings: swift6),
        .target(name: "TouchEngine", dependencies: ["TVTouchProtocol", "CalibrationKit"], swiftSettings: swift6),
        .target(name: "HandTracking", dependencies: ["TouchEngine", "CalibrationKit"], swiftSettings: swift5Strict),
        .target(name: "CaptureKit", dependencies: ["CalibrationKit", "TVTouchProtocol"], swiftSettings: swift5Strict),
        .target(name: "DepthKit", dependencies: ["CalibrationKit", "TouchEngine"], swiftSettings: swift5Strict),
        .target(name: "Diagnostics", dependencies: ["TVTouchProtocol", "TouchEngine", "CalibrationKit"], swiftSettings: swift6),
        .target(name: "ReplayCore",
                dependencies: ["TVTouchProtocol", "TouchEngine", "CalibrationKit", "HandTracking", "Diagnostics"],
                swiftSettings: swift6),
        .target(name: "DirectControl", dependencies: ["TVTouchProtocol", "CalibrationKit"], swiftSettings: swift6),
        .target(name: "TVInterface", dependencies: ["TVTouchProtocol"], swiftSettings: swift6),
        .executableTarget(name: "tvtouch-replay", dependencies: ["ReplayCore"], swiftSettings: swift6),
        // Shared helpers for test targets only (locates protocol/test-vectors). Not a product.
        .target(name: "TVTouchTestSupport", dependencies: ["TVTouchProtocol"], swiftSettings: swift6),

        // MARK: Test targets
        .testTarget(name: "TVTouchProtocolTests", dependencies: ["TVTouchTestSupport", "TVTouchProtocol"], swiftSettings: swift6),
        .testTarget(name: "TransportTests", dependencies: ["TVTouchTestSupport", "Transport", "TVTouchProtocol"], swiftSettings: swift6),
        .testTarget(name: "CalibrationKitTests", dependencies: ["TVTouchTestSupport", "CalibrationKit", "TVTouchProtocol"], swiftSettings: swift6),
        .testTarget(name: "TouchEngineTests", dependencies: ["TVTouchTestSupport", "TouchEngine", "CalibrationKit", "TVTouchProtocol", "ReplayCore"], swiftSettings: swift6),
        .testTarget(name: "HandTrackingTests", dependencies: ["TVTouchTestSupport", "HandTracking", "TouchEngine", "CalibrationKit"], swiftSettings: swift6),
        .testTarget(name: "CaptureKitTests", dependencies: ["TVTouchTestSupport", "CaptureKit", "CalibrationKit"], swiftSettings: swift6),
        .testTarget(name: "DepthKitTests", dependencies: ["TVTouchTestSupport", "DepthKit", "CalibrationKit"], swiftSettings: swift6),
        .testTarget(name: "ReplayCoreTests", dependencies: ["TVTouchTestSupport", "ReplayCore", "CalibrationKit", "TouchEngine"], swiftSettings: swift6),
        .testTarget(name: "DirectControlTests", dependencies: ["DirectControl", "CalibrationKit", "TVTouchProtocol"], swiftSettings: swift6),
        .testTarget(name: "TVInterfaceTests", dependencies: ["TVInterface", "TVTouchProtocol", "CalibrationKit"], swiftSettings: swift6),
        .testTarget(name: "DiagnosticsTests", dependencies: ["TVTouchTestSupport", "Diagnostics", "TouchEngine", "TVTouchProtocol"], swiftSettings: swift6),
    ]
)
