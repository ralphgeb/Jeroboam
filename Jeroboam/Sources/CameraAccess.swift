import SwiftUI
import AVFoundation

/// The camera only opens when it is allowed (owner, 4 Dec): a refused camera used to show a black screen. Refused -> a pop-up
/// explains that scanning needs the camera, with a button to Settings. `request` is set by the "Take a photo" button.
private struct CameraPickerHost: ViewModifier {
    @Binding var request: Bool
    @Binding var image: UIImage?
    var fullScreen: Bool
    @State private var show = false
    @State private var denied = false

    func body(content: Content) -> some View {
        Group {
            if fullScreen {
                content.fullScreenCover(isPresented: $show) { CameraPicker(image: $image).ignoresSafeArea() }
            } else {
                content.sheet(isPresented: $show) { CameraPicker(image: $image).ignoresSafeArea() }
            }
        }
        .onChange(of: request) { _, asked in
            guard asked else { return }
            request = false
            open()
        }
        .alert("Allow the camera to scan", isPresented: $denied) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            Button("Not now", role: .cancel) {}
        } message: {
            Text("Jero needs your camera to photograph a wine label. Turn on Camera for Jero in Settings, or choose a photo from your library instead.")
        }
    }

    private func open() {
        // no camera (simulator): the picker shows the photo library
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { show = true; return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: show = true
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async { if ok { show = true } else { denied = true } }
            }
        default: denied = true
        }
    }
}

extension View {
    /// The camera for a label photo, asked for first; a pop-up instead of a black screen when it is not allowed.
    func cameraPicker(request: Binding<Bool>, image: Binding<UIImage?>, fullScreen: Bool = false) -> some View {
        modifier(CameraPickerHost(request: request, image: image, fullScreen: fullScreen))
    }
}
