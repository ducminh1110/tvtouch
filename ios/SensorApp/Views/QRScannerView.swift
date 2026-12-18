import SwiftUI
import AVFoundation

/// Pairing-QR scanner using `AVCaptureMetadataOutput` (.qr). Chosen over DataScannerViewController
/// because it works on every iOS 17 iPhone (DataScanner needs A12+ and the Neural Engine) and
/// needs no VisionKit availability checks (DECISIONS-ios I6).
// Source: https://developer.apple.com/documentation/avfoundation/avcapturemetadataoutput
struct QRScannerView: UIViewControllerRepresentable {
    var onCode: (String) -> Void
    var onCancel: () -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        let c = ScannerController()
        c.onCode = onCode
        c.onCancel = onCancel
        return c
    }

    func updateUIViewController(_ vc: ScannerController, context: Context) {}

    final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onCode: ((String) -> Void)?
        var onCancel: (() -> Void)?
        private let session = AVCaptureSession()
        private var delivered = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            if let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
               let input = try? AVCaptureDeviceInput(device: dev), session.canAddInput(input) {
                session.addInput(input)
                let out = AVCaptureMetadataOutput()
                if session.canAddOutput(out) {
                    session.addOutput(out)
                    out.setMetadataObjectsDelegate(self, queue: .main)
                    out.metadataObjectTypes = [.qr]
                }
            }
            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            let cancel = UIButton(type: .system)
            cancel.setTitle(String(localized: "common.cancel"), for: .normal)
            cancel.addAction(UIAction { [weak self] _ in self?.onCancel?() }, for: .touchUpInside)
            cancel.frame = CGRect(x: 20, y: 20, width: 120, height: 44)
            view.addSubview(cancel)
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            view.layer.sublayers?.first { $0 is AVCaptureVideoPreviewLayer }?.frame = view.bounds
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            let s = session
            DispatchQueue.global(qos: .userInitiated).async { s.startRunning() }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            session.stopRunning()
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard !delivered, let code = objects.compactMap({ $0 as? AVMetadataMachineReadableCodeObject }).first?.stringValue,
                  code.lowercased().hasPrefix("tvtouch:") else { return }
            delivered = true
            onCode?(code)
        }
    }
}
