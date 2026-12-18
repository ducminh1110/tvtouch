import Foundation
import CalibrationKit

/// A remote-desktop computer controlled directly from the iPhone, without TVTouch Host.
/// The password is never stored here: the app keeps it in the Keychain under `keychainAccount`.
public struct DirectTarget: Sendable, Codable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var host: String
    public var port: Int
    /// `user`, `DOMAIN\user` or `user@domain`.
    public var username: String
    public var desktopWidth: Int
    public var desktopHeight: Int
    /// TV diagonal for millimetre thresholds (spec §4.3); nil = assume 55".
    public var diagonalInch: Double?
    /// SHA-256 of the server certificate the user accepted (trust on first use).
    public var pinnedCertSHA256: String?

    public init(id: UUID = UUID(), name: String = "", host: String, port: Int = 3389, username: String,
                desktopWidth: Int = 1920, desktopHeight: Int = 1080, diagonalInch: Double? = nil,
                pinnedCertSHA256: String? = nil) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.desktopWidth = desktopWidth
        self.desktopHeight = desktopHeight
        self.diagonalInch = diagonalInch
        self.pinnedCertSHA256 = pinnedCertSHA256
    }

    public var keychainAccount: String { "rdp:\(id.uuidString)" }
    public var displayName: String { name.isEmpty ? host : name }

    /// Validates user input; returns a localizable key of the first problem, or nil.
    public static func validate(host: String, port: Int, username: String) -> String? {
        let h = host.trimmingCharacters(in: .whitespaces)
        if h.isEmpty || h.contains(" ") || h.contains("/") { return "direct.error.host" }
        if !(1...65535).contains(port) { return "direct.error.port" }
        if username.trimmingCharacters(in: .whitespaces).isEmpty { return "direct.error.user" }
        return nil
    }

    /// Splits `DOMAIN\user` / `user@domain` into (user, domain).
    public static func splitUser(_ s: String) -> (user: String, domain: String?) {
        if let i = s.firstIndex(of: "\\") {
            return (String(s[s.index(after: i)...]), String(s[..<i]))
        }
        return (s, nil)
    }
}

/// Builds a calibration profile from four TV corners picked on the camera preview.
/// Direct mode has no Host to draw QR/dot patterns on the TV, so the user (helped by
/// rectangle detection) marks the corners; the homography is exact for 4 points (DLT).
public enum ManualCornerCalibration {
    /// - Parameter corners: camera pixels in order top-left, top-right, bottom-right, bottom-left
    ///   *of the TV picture as the user sees it*.
    public static func profile(corners: [Point2], cameraWidth: Int, cameraHeight: Int,
                               target: DirectTarget, optics: OpticsSnapshot,
                               orientation: String = "landscapeRight", videoRotationAngle: Double = 0,
                               referenceThumbnail: GrayImage? = nil, thumbnailScale: Int = 8,
                               borderMean: Double = 0) -> CalibrationProfile? {
        guard corners.count == 4 else { return nil }
        let quad = Quad(topLeft: corners[0], topRight: corners[1], bottomRight: corners[2], bottomLeft: corners[3])
        guard isConvex(corners), quad.area > 0.01 * Double(cameraWidth * cameraHeight) else { return nil }
        let w = Double(target.desktopWidth), h = Double(target.desktopHeight)
        let screen = [Point2(0, 0), Point2(w, 0), Point2(w, h), Point2(0, h)]
        guard let H = Homography.dlt(from: screen, to: corners) else { return nil }
        let thumb = referenceThumbnail ?? GrayImage(width: 1, height: 1, pixels: [0])
        return CalibrationProfile(hostId: "rdp:\(target.id.uuidString)", displayId: "rdp",
                                  displayWidthPx: target.desktopWidth, displayHeightPx: target.desktopHeight,
                                  diagonalInch: target.diagonalInch ?? 55, cameraWidth: cameraWidth, cameraHeight: cameraHeight,
                                  orientation: orientation, videoRotationAngle: videoRotationAngle, optics: optics,
                                  screenToCamera: H, correctionGrid: nil, touchOffset: nil, screenQuad: quad,
                                  rmsPx: 0, dotsFound: 4, dotsTotal: 4, referenceThumbnail: thumb,
                                  referenceThumbnailScale: thumbnailScale, referenceBorderMean: borderMean)
    }

    /// True when the 4 points (in order) form a convex, non-self-intersecting quadrilateral.
    public static func isConvex(_ p: [Point2]) -> Bool {
        guard p.count == 4 else { return false }
        var sign = 0.0
        for i in 0..<4 {
            let a = p[i], b = p[(i + 1) % 4], c = p[(i + 2) % 4]
            let cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
            if abs(cross) < 1e-9 { return false }
            if sign == 0 { sign = cross } else if (cross > 0) != (sign > 0) { return false }
        }
        return true
    }
}
