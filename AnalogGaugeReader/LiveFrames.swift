import AVFoundation
import CoreImage
import Foundation
import GaugeCore
import ImageIO
import Synchronization

/// Holds only the newest frame for the live reading. A frame that arrives while the previous one
/// is still being read replaces the waiting one, so frames are dropped instead of queued.
nonisolated final class LatestFrame: Sendable {
    private struct State {
        var frame: CIImage?
        var waiter: CheckedContinuation<CIImage?, Never>?
        var isOpen = false
        /// How the camera's pixels must be turned to be upright.
        var orientation = CGImagePropertyOrientation.right
    }

    private let state = Mutex(State())

    /// Takes frames from now on.
    func open() {
        state.withLock { $0.isOpen = true }
    }

    /// Drops the waiting frame and ends `next()`.
    func close() {
        let waiter = state.withLock { state in
            state.isOpen = false
            state.frame = nil
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume(returning: nil)
    }

    /// The camera's horizon-level capture angle in degrees (0, 90, 180, 270).
    func setCaptureRotation(_ angle: CGFloat) {
        let orientation: CGImagePropertyOrientation = switch Int(angle.rounded()) % 360 {
        case 90: .right
        case 180: .down
        case 270: .left
        default: .up
        }
        state.withLock { $0.orientation = orientation }
    }

    /// For the camera: the pixels as they come from the sensor.
    func offer(_ buffer: CVPixelBuffer) {
        let orientation = state.withLock { $0.orientation }
        offer(CIImage(cvPixelBuffer: buffer).oriented(orientation))
    }

    /// An upright frame.
    func offer(_ image: CIImage) {
        let waiter = state.withLock { state -> CheckedContinuation<CIImage?, Never>? in
            guard state.isOpen else { return nil }
            if let waiter = state.waiter {
                state.waiter = nil
                return waiter
            }
            state.frame = image
            return nil
        }
        waiter?.resume(returning: image)
    }

    /// The newest frame not taken yet, waiting for one if there is none. Nil once closed or
    /// cancelled.
    func next() async -> CIImage? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let ready: CIImage?? = state.withLock { state in
                    if !state.isOpen || Task.isCancelled { return .some(nil) }
                    if let frame = state.frame {
                        state.frame = nil
                        return .some(frame)
                    }
                    state.waiter = continuation
                    return .none
                }
                if let ready { continuation.resume(returning: ready) }
            }
        } onCancel: {
            let waiter = state.withLock { state in
                defer { state.waiter = nil }
                return state.waiter
            }
            waiter?.resume(returning: nil)
        }
    }

    private static let context = CIContext()

    /// The frame as upright pixels for the readers.
    static func cgImage(_ frame: CIImage) -> CGImage? {
        context.createCGImage(frame, from: frame.extent)
    }
}

/// Hands every camera frame to a `LatestFrame`; runs on the output's own queue.
nonisolated final class FrameReceiver: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate,
    Sendable
{
    let frames: LatestFrame

    init(_ frames: LatestFrame) {
        self.frames = frames
    }

    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let buffer = sampleBuffer.imageBuffer else { return }
        frames.offer(buffer)
    }
}

/// The simulator has no camera: this sends bundled test images in turn instead.
enum TestFrameSource {
    static let interval = Duration.milliseconds(300)

    /// Upright images from `SimulationImages`; files that cannot be read are skipped.
    @concurrent nonisolated static func load(_ files: [String]) async -> [CGImage] {
        guard let folder = Bundle.main.url(forResource: "SimulationImages", withExtension: nil)
        else { return [] }
        return files.compactMap { file in
            guard let data = try? Data(contentsOf: folder.appending(path: file)) else { return nil }
            return try? UprightImage.decode(data, maxSide: 1600)
        }
    }

    /// Offers the images one after another until cancelled.
    /// - Parameter shown: Called with each image as it is sent, for the preview.
    static func run(
        _ images: [CGImage], into frames: LatestFrame, shown: (CGImage) -> Void
    ) async {
        guard !images.isEmpty else { return }
        var index = 0
        while !Task.isCancelled {
            let image = images[index % images.count]
            shown(image)
            frames.offer(CIImage(cgImage: image))
            index += 1
            try? await Task.sleep(for: interval)
        }
    }
}
