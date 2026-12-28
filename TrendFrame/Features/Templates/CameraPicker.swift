import AVFoundation
import SwiftUI
import UIKit

/// Thin wrapper around `UIImagePickerController` for taking a photo.
/// The Simulator has no camera, so callers should check `CameraPicker.isAvailable`.
struct CameraPicker: UIViewControllerRepresentable {
    var onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    static var isAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraDevice = .rear
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage {
                parent.onImage(image)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

/// The camera, or how to turn it on when TrendFrame isn't allowed to use it (the system's picker
/// would only show black).
struct CameraPage: View {
    var onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var allowed: Bool?

    var body: some View {
        Group {
            switch allowed {
            case true?: CameraPicker(onImage: onImage)
            case false?: blocked
            case nil: Color.black
            }
        }
        .ignoresSafeArea()
        .task { allowed = await AVCaptureDevice.requestAccess(for: .video) }
    }

    private var blocked: some View {
        ContentUnavailableView {
            Label("Camera is off", systemImage: "camera")
        } description: {
            Text("Allow Camera for TrendFrame in Settings, or choose a photo instead.").foregroundStyle(Color.muted)
        } actions: {
            PrimaryButton(title: "Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            Button { dismiss() } label: { Text("Close").frame(minWidth: 88, minHeight: 44).contentShape(Rectangle()) }
        }
        .background(Color.paper)
    }
}
