import AVFoundation
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Still capture only. Never request a microphone, write to the camera roll, or
/// use an image URL or metadata returned by the picker.
struct WorkspaceCamera: UIViewControllerRepresentable {
    enum Capture {
        case photo(CGImage, CGImagePropertyOrientation)
        case cancelled
        case unavailable
    }

    let receive: @MainActor (Capture) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(receive: receive) }

    func makeUIViewController(context: Context) -> UIViewController {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
              UIImagePickerController.isSourceTypeAvailable(.camera),
              UIImagePickerController.availableMediaTypes(for: .camera)?.contains(UTType.image.identifier) == true
        else {
            Task { @MainActor in receive(.unavailable) }
            return UIViewController()
        }
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        camera.mediaTypes = [UTType.image.identifier]
        camera.cameraCaptureMode = .photo
        camera.allowsEditing = false
        camera.delegate = context.coordinator
        return camera
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: UIViewController, coordinator: Coordinator) {
        (controller as? UIImagePickerController)?.delegate = nil
    }

    @MainActor final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        private let receive: @MainActor (Capture) -> Void

        init(receive: @escaping @MainActor (Capture) -> Void) {
            self.receive = receive
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            receive(.cancelled)
        }

        func imagePickerController(
            _ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            guard let image = info[.originalImage] as? UIImage, let pixels = image.cgImage else {
                receive(.unavailable)
                return
            }
            let orientation: CGImagePropertyOrientation
            switch image.imageOrientation {
            case .up: orientation = .up
            case .down: orientation = .down
            case .left: orientation = .left
            case .right: orientation = .right
            case .upMirrored: orientation = .upMirrored
            case .downMirrored: orientation = .downMirrored
            case .leftMirrored: orientation = .leftMirrored
            case .rightMirrored: orientation = .rightMirrored
            @unknown default: receive(.unavailable); return
            }
            receive(.photo(pixels, orientation))
        }
    }
}
