import SwiftUI
import AVFoundation
import CoreMedia
import TVTouchProtocol
import CalibrationKit
import TVInterface

/// State of the TV shown over AirPlay (or a cable): remote picture, TV interface, calibration
/// pattern and touch rings. Rendered by `TVRootView` in the external-display scene.
@Observable @MainActor
final class TVDisplayModel {
    static let shared = TVDisplayModel()

    struct Ring: Identifiable, Equatable { var id: UInt8; var x: Double; var y: Double; var touching: Bool }

    /// An external display scene is connected.
    var connected = false
    /// TV size waiting for `AppModel` (the TV scene connected first).
    var pendingConnectSize: CGSize?
    /// TV size in pixels (the external screen's native size).
    var sizePx = CGSize(width: 1920, height: 1080)
    var aspect: Double { Double(sizePx.width) / Double(max(1, sizePx.height)) }

    var ui = TVUIState() { didSet { if ui != oldValue { relayout() } } }
    private(set) var elements: [TVElement] = []
    private(set) var setupElements: [TVElement] = []
    var hot: String?
    var rings: [Ring] = []
    /// Calibration pattern on screen (nil = normal content).
    var pattern: CalibShow?
    /// Where the remote picture sits on the TV (normalized, aspect-fit).
    var contentRect = NRect(0, 0, 1, 1)
    var hasPicture = false
    let video = RemoteVideoSink()

    init() { relayout() }

    func relayout() {
        elements = TVLayout.elements(ui, aspect: aspect)
        setupElements = ui.setup.map(TVLayout.setupElements) ?? []
    }

    func remotePictureSize(_ w: Int, _ h: Int) {
        let r = TVInputRouter.fit(width: w, height: h, aspect: aspect)
        if r != contentRect { contentRect = r }
        if !hasPicture { hasPicture = true }
    }
}

/// Feeds decoded remote frames to an `AVSampleBufferDisplayLayer` from any thread
/// (`sampleBufferRenderer`, iOS 17: "safely enqueue sample buffers from a background thread").
final class RemoteVideoSink: @unchecked Sendable {
    let layer = AVSampleBufferDisplayLayer()
    private let lock = NSLock()
    private var format: CMVideoFormatDescription?
    /// (buffer size, visible size) — the visible picture is the buffer's top-left part.
    private(set) var sizes: (buffer: CGSize, visible: CGSize) = (.zero, .zero)
    var onSizeChange: (@Sendable (CGSize, CGSize) -> Void)?

    init() { layer.videoGravity = .resize }

    func enqueue(_ buffer: CVImageBuffer, visibleWidth: Int, visibleHeight: Int) {
        let bw = CVPixelBufferGetWidth(buffer), bh = CVPixelBufferGetHeight(buffer)
        let newSizes = (CGSize(width: bw, height: bh), CGSize(width: visibleWidth, height: visibleHeight))
        let (fmt, changed): (CMVideoFormatDescription?, Bool) = lock.withLock {
            if format == nil || !CMVideoFormatDescriptionMatchesImageBuffer(format!, imageBuffer: buffer) {
                var f: CMVideoFormatDescription?
                CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &f)
                format = f
            }
            let changed = sizes.buffer != newSizes.0 || sizes.visible != newSizes.1
            sizes = newSizes
            return (format, changed)
        }
        guard let fmt else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: fmt,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return }
        // kCMSampleAttachmentKey_DisplayImmediately: show as soon as possible, ignore the timestamp.
        if let atts = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(atts) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(atts, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        let renderer = layer.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        renderer.enqueue(sample)
        if changed { onSizeChange?(newSizes.0, newSizes.1) }
    }

    func clear() { layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil) }
}
