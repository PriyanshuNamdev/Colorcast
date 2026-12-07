import CoreMedia
import os
import ScreenCaptureKit
import Synchronization

/// Streams a tiny, scaled-down copy of one display and keeps the latest LED colour.
final class ScreenSampler {
    enum SamplerError: Error { case noDisplay }

    private var stream: SCStream?
    private let output = FrameOutput()
    private let queue = DispatchQueue(label: "dev.colorcast.frames", qos: .userInitiated)

    /// The colour from the most recent frame that changed.
    var latest: RGB { output.latest.withLock { $0 } }
    /// Screen frames that changed, since launch.
    var frameCount: Int { output.frames.withLock { $0 } }

    func start(displayID: CGDirectDisplayID) async throws {
        await stop()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw SamplerError.noDisplay
        }

        let config = SCStreamConfiguration()
        // The GPU scales the frame down, so reading every pixel stays cheap.
        config.width = 96
        config.height = 54
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false
        config.queueDepth = 3

        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: config, delegate: output)
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() async {
        guard let stream else { return }
        self.stream = nil
        try? await stream.stopCapture()
    }
}

/// Receives frames on the capture queue and works out their colour there.
nonisolated private final class FrameOutput: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    let latest = Mutex(RGB.black)
    let frames = Mutex(0)
    private let picker = Mutex(FrameColor())

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        // Frames only arrive as `.complete` when the screen changed; idle ones carry no pixels.
        guard type == .screen, isComplete(sampleBuffer), let pixels = sampleBuffer.imageBuffer else { return }

        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixels) else { return }

        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixels)
        let height = CVPixelBufferGetHeight(pixels)
        let width = CVPixelBufferGetWidth(pixels)
        let color = picker.withLock { picker in
            picker.ledColor(
                bgra: UnsafeRawBufferPointer(start: base, count: bytesPerRow * height),
                width: width,
                height: height,
                bytesPerRow: bytesPerRow
            )
        }
        latest.withLock { $0 = color }
        frames.withLock { $0 += 1 }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Logger.capture.error("Screen capture stopped: \(error.localizedDescription, privacy: .public)")
    }

    private func isComplete(_ buffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int
        else { return false }
        return SCFrameStatus(rawValue: raw) == .complete
    }
}
