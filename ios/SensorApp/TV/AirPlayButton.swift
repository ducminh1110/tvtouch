import SwiftUI
import AVKit

/// System AirPlay picker; video receivers (Apple TV, AirPlay TVs) listed first
/// (`AVRoutePickerView.prioritizesVideoDevices`, iOS 13+). Screen Mirroring from Control Center
/// works too: either way the TV gets TVTouch's own TV scene instead of a mirror of the phone.
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.prioritizesVideoDevices = true
        v.tintColor = .white
        v.activeTintColor = .systemGreen
        return v
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
