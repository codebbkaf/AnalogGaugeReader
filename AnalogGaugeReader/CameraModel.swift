import AVFoundation
import Observation

@Observable
final class CameraModel {
    enum State {
        case starting
        case running(AVCaptureDevice)
        /// The user said no, and can change that in Settings.
        case denied
        /// Screen Time or a device profile forbids it.
        case restricted
        case failed
    }

    private(set) var state = State.starting
    /// Kept up to date by the preview.
    @ObservationIgnored var captureRotationAngle: CGFloat?
    @ObservationIgnored private let service: CameraService

    /// - Parameter frames: For the live reading; see `CameraService.init(frames:)`.
    init(frames: LatestFrame? = nil) {
        service = CameraService(frames: frames)
    }

    var session: AVCaptureSession { service.session }

    func start() async {
        state = .starting
        var status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .notDetermined {
            status = await AVCaptureDevice.requestAccess(for: .video) ? .authorized : .denied
            // The screen may have been closed while the question was showing.
            guard !Task.isCancelled else { return }
        }
        guard status == .authorized else {
            state = status == .restricted ? .restricted : .denied
            return
        }
        do {
            state = .running(try await service.start())
        } catch {
            state = .failed
        }
    }

    func stop() {
        Task { await service.stop() }
    }

    func sessionFailed() {
        state = .failed
    }

    func capture() async throws -> GaugePhoto {
        try await GaugePhoto.load(
            from: service.capturePhoto(rotationAngle: captureRotationAngle))
    }
}
