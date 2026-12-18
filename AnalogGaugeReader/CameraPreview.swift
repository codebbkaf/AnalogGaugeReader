import AVFoundation
import SwiftUI

/// Live camera picture. The whole picture is visible, so the photo contains exactly what is shown.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let camera: AVCaptureDevice
    let captureRotationChanged: (CGFloat) -> Void

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.show(session, from: camera, captureRotationChanged: captureRotationChanged)
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        private var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        private var coordinator: AVCaptureDevice.RotationCoordinator?
        private var observations: [NSKeyValueObservation] = []

        func show(
            _ session: AVCaptureSession, from camera: AVCaptureDevice,
            captureRotationChanged: @escaping (CGFloat) -> Void
        ) {
            previewLayer.videoGravity = .resizeAspect
            previewLayer.session = session
            let coordinator = AVCaptureDevice.RotationCoordinator(
                device: camera, previewLayer: previewLayer)
            self.coordinator = coordinator
            // The coordinator reports changes on the main queue.
            observations = [
                coordinator.observe(
                    \.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]
                ) { [weak self] coordinator, _ in
                    MainActor.assumeIsolated {
                        self?.rotatePreview(to: coordinator.videoRotationAngleForHorizonLevelPreview)
                    }
                },
                coordinator.observe(
                    \.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]
                ) { coordinator, _ in
                    MainActor.assumeIsolated {
                        captureRotationChanged(coordinator.videoRotationAngleForHorizonLevelCapture)
                    }
                },
            ]
        }

        private func rotatePreview(to angle: CGFloat) {
            guard let connection = previewLayer.connection,
                  connection.isVideoRotationAngleSupported(angle)
            else { return }
            connection.videoRotationAngle = angle
        }
    }
}
