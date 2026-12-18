import AVFoundation

/// Owns the capture session. All session work runs on its own queue, because starting and
/// stopping a session blocks the calling thread.
actor CameraService {
    enum Failure: Error {
        case cannotStart
        case cannotCapture
    }

    static var isCameraAvailable: Bool { defaultCamera != nil }

    private static var defaultCamera: AVCaptureDevice? {
        .default(.builtInWideAngleCamera, for: .video, position: .back) ?? .default(for: .video)
    }

    /// For the preview layer and notifications only; configure it inside the actor.
    nonisolated let session = AVCaptureSession()

    private let queue = DispatchSerialQueue(label: "CameraService")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let output = AVCapturePhotoOutput()
    private var camera: AVCaptureDevice?
    /// Kept until the capture ends.
    private var receiver: PhotoReceiver?

    /// Returns the camera in use, so the preview can follow its rotation.
    func start() throws -> AVCaptureDevice {
        let camera = try self.camera ?? configure()
        self.camera = camera
        if !session.isRunning { session.startRunning() }
        guard session.isRunning else { throw Failure.cannotStart }
        return camera
    }

    func stop() {
        if session.isRunning { session.stopRunning() }
    }

    /// Returns the photo as a file, with its orientation in the metadata.
    /// - Parameter rotationAngle: Degrees that make the photo level with the horizon.
    func capturePhoto(rotationAngle: CGFloat?) async throws -> Data {
        // Without an active connection, AVFoundation raises an exception that cannot be caught,
        // for example while a phone call interrupts the session.
        guard receiver == nil, session.isRunning,
              let connection = output.connection(with: .video),
              connection.isActive, connection.isEnabled
        else { throw Failure.cannotCapture }
        if let rotationAngle, connection.isVideoRotationAngleSupported(rotationAngle) {
            connection.videoRotationAngle = rotationAngle
        }
        defer { receiver = nil }
        return try await withCheckedThrowingContinuation { continuation in
            let receiver = PhotoReceiver(continuation)
            self.receiver = receiver
            output.capturePhoto(with: AVCapturePhotoSettings(), delegate: receiver)
        }
    }

    private func configure() throws -> AVCaptureDevice {
        guard let camera = Self.defaultCamera else { throw Failure.cannotStart }
        let input = try AVCaptureDeviceInput(device: camera)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        guard session.canAddInput(input) else { throw Failure.cannotStart }
        session.addInput(input)
        guard session.canAddOutput(output) else {
            session.removeInput(input)
            throw Failure.cannotStart
        }
        session.addOutput(output)
        return camera
    }
}

private nonisolated final class PhotoReceiver: NSObject, AVCapturePhotoCaptureDelegate {
    private let continuation: CheckedContinuation<Data, Error>
    private var data: Data?

    init(_ continuation: CheckedContinuation<Data, Error>) {
        self.continuation = continuation
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        if error == nil { data = photo.fileDataRepresentation() }
    }

    /// Always the last call of a capture, whether or not it succeeded.
    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?
    ) {
        if let data, error == nil {
            continuation.resume(returning: data)
        } else {
            continuation.resume(throwing: error ?? CameraService.Failure.cannotCapture)
        }
    }
}
