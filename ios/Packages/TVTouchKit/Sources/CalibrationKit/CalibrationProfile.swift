import Foundation

/// The physical camera chosen by the auto-framer (docs/AUTOFRAME.md; virtual multi-cam devices
/// are deliberately not used, DECISIONS A1).
public enum CameraLens: String, Sendable, Codable, CaseIterable {
    /// `.builtInUltraWideCamera`
    case ultraWide
    /// `.builtInWideAngleCamera`
    case wide
    /// `.builtInLiDARDepthCamera` (wide camera + LiDAR)
    case lidarWide
}

/// Locked white-balance gains.
public struct WhiteBalanceGains: Sendable, Hashable, Codable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

/// Optical state captured at calibration time and restored on the next launch.
public struct OpticsSnapshot: Sendable, Hashable, Codable {
    public var lens: CameraLens
    public var zoomFactor: Double
    /// `nil` when the lens is fixed-focus.
    public var lensPosition: Double?
    public var exposureDurationS: Double?
    public var iso: Double?
    public var wbGains: WhiteBalanceGains?

    public init(lens: CameraLens, zoomFactor: Double, lensPosition: Double? = nil, exposureDurationS: Double? = nil,
                iso: Double? = nil, wbGains: WhiteBalanceGains? = nil) {
        self.lens = lens
        self.zoomFactor = zoomFactor
        self.lensPosition = lensPosition
        self.exposureDurationS = exposureDurationS
        self.iso = iso
        self.wbGains = wbGains
    }
}

/// Everything saved after a successful calibration (spec §4.1 step 9 + docs/AUTOFRAME.md extras).
public struct CalibrationProfile: Sendable, Codable, Equatable {
    public static let currentVersion = 1

    public var version: Int = CalibrationProfile.currentVersion
    public var createdAt: Date
    // Host / display
    public var hostId: String
    public var displayId: String
    public var displayWidthPx: Int
    public var displayHeightPx: Int
    public var diagonalInch: Double?
    // Camera
    public var cameraWidth: Int
    public var cameraHeight: Int
    /// Interface orientation the frames were delivered in (`landscapeRight` / `landscapeLeft`).
    public var orientation: String
    /// `AVCaptureConnection.videoRotationAngle` used.
    public var videoRotationAngle: Double
    public var optics: OpticsSnapshot
    // Geometry
    /// Display pixels → camera pixels.
    public var screenToCamera: Homography
    public var correctionGrid: CorrectionGrid?
    public var touchOffset: TouchOffsetTable?
    /// Screen outline in camera pixels.
    public var screenQuad: Quad
    // Quality
    public var rmsPx: Double
    public var dotsFound: Int
    public var dotsTotal: Int
    // Drift reference (border region only matters, see DriftMonitor)
    /// Downscaled grayscale reference frame (PGM bytes, base64 in JSON).
    public var referenceThumbnailPGM: Data
    /// Downscale factor of the thumbnail relative to the camera frame.
    public var referenceThumbnailScale: Int
    /// Mean luma of the border region at calibration time (light-change detection).
    public var referenceBorderMean: Double
    /// Screen plane from LiDAR (`a·x + b·y + c·z + d = 0`, metres, camera frame), if measured.
    public var lidarPlane: [Double]?

    public init(createdAt: Date = Date(), hostId: String, displayId: String, displayWidthPx: Int, displayHeightPx: Int,
                diagonalInch: Double?, cameraWidth: Int, cameraHeight: Int, orientation: String, videoRotationAngle: Double,
                optics: OpticsSnapshot, screenToCamera: Homography, correctionGrid: CorrectionGrid?,
                touchOffset: TouchOffsetTable?, screenQuad: Quad, rmsPx: Double, dotsFound: Int, dotsTotal: Int,
                referenceThumbnail: GrayImage, referenceThumbnailScale: Int, referenceBorderMean: Double,
                lidarPlane: [Double]? = nil) {
        self.createdAt = createdAt
        self.hostId = hostId
        self.displayId = displayId
        self.displayWidthPx = displayWidthPx
        self.displayHeightPx = displayHeightPx
        self.diagonalInch = diagonalInch
        self.cameraWidth = cameraWidth
        self.cameraHeight = cameraHeight
        self.orientation = orientation
        self.videoRotationAngle = videoRotationAngle
        self.optics = optics
        self.screenToCamera = screenToCamera
        self.correctionGrid = correctionGrid
        self.touchOffset = touchOffset
        self.screenQuad = screenQuad
        self.rmsPx = rmsPx
        self.dotsFound = dotsFound
        self.dotsTotal = dotsTotal
        self.referenceThumbnailPGM = referenceThumbnail.pgmData()
        self.referenceThumbnailScale = referenceThumbnailScale
        self.referenceBorderMean = referenceBorderMean
        self.lidarPlane = lidarPlane
    }

    /// The decoded reference thumbnail.
    public var referenceThumbnail: GrayImage? { try? GrayImage(pgm: referenceThumbnailPGM) }

    /// Camera → screen mapping helper.
    public var mapper: ScreenMapper? {
        ScreenMapper(screenToCamera: screenToCamera, displayWidthPx: Double(displayWidthPx),
                     displayHeightPx: Double(displayHeightPx), correctionGrid: correctionGrid)
    }
}

/// Maps camera pixels to normalized display coordinates (homography + optional residual grid).
public struct ScreenMapper: Sendable {
    public let screenToCamera: Homography
    public let cameraToScreen: Homography
    public let displayWidthPx: Double
    public let displayHeightPx: Double
    public let correctionGrid: CorrectionGrid?

    public init?(screenToCamera: Homography, displayWidthPx: Double, displayHeightPx: Double, correctionGrid: CorrectionGrid? = nil) {
        guard let inv = screenToCamera.inverse, displayWidthPx > 0, displayHeightPx > 0 else { return nil }
        self.screenToCamera = screenToCamera
        self.cameraToScreen = inv
        self.displayWidthPx = displayWidthPx
        self.displayHeightPx = displayHeightPx
        self.correctionGrid = correctionGrid
    }

    /// Camera px → normalized screen (0..1 inside the display; may fall outside).
    @inline(__always)
    public func toScreen(_ cam: Point2) -> Point2? {
        guard let s = cameraToScreen.apply(cam) else { return nil }
        let n = Point2(s.x / displayWidthPx, s.y / displayHeightPx)
        return correctionGrid?.apply(n) ?? n
    }

    /// Normalized screen → camera px (homography only; the grid correction is < 1 px).
    @inline(__always)
    public func toCamera(_ n: Point2) -> Point2? {
        screenToCamera.apply(Point2(n.x * displayWidthPx, n.y * displayHeightPx))
    }

    /// Screen outline in camera px.
    public var screenQuad: Quad? {
        guard let a = toCamera(Point2(0, 0)), let b = toCamera(Point2(1, 0)),
              let c = toCamera(Point2(1, 1)), let d = toCamera(Point2(0, 1)) else { return nil }
        return Quad(topLeft: a, topRight: b, bottomRight: c, bottomLeft: d)
    }
}

/// Persists calibration profiles as JSON files (Application Support on iOS).
public struct CalibrationStore: Sendable {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    /// `<Application Support>/TVTouch/Calibration`.
    public static func defaultDirectory() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        return base.appendingPathComponent("TVTouch/Calibration", isDirectory: true)
    }

    private func fileURL(hostId: String, displayId: String) -> URL {
        let safe = { (s: String) in String(s.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }) }
        return directory.appendingPathComponent("\(safe(hostId))__\(safe(displayId)).json")
    }

    public func save(_ profile: CalibrationProfile) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(profile).write(to: fileURL(hostId: profile.hostId, displayId: profile.displayId), options: .atomic)
    }

    public func load(hostId: String, displayId: String) -> CalibrationProfile? {
        guard let d = try? Data(contentsOf: fileURL(hostId: hostId, displayId: displayId)) else { return nil }
        return Self.decode(d)
    }

    public static func decode(_ data: Data) -> CalibrationProfile? {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let p = try? dec.decode(CalibrationProfile.self, from: data), p.version == CalibrationProfile.currentVersion else {
            return nil
        }
        return p
    }

    public func delete(hostId: String, displayId: String) {
        try? FileManager.default.removeItem(at: fileURL(hostId: hostId, displayId: displayId))
    }

    public func all() -> [CalibrationProfile] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { (try? Data(contentsOf: $0)).flatMap(Self.decode) }
    }
}
