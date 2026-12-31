import CoreMedia
import Foundation
import ScreenCaptureKit

/// Captures one display with ScreenCaptureKit as NV12 (what the hardware encoder wants).
/// Idle screens produce no frames; `lastBuffer` lets us re-send a keyframe when asked.
final class Capturer: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "displaybridge.capture")
    var onFrame: ((CVPixelBuffer, CMTime) -> Void)?
    private(set) var lastBuffer: CVPixelBuffer? // only touched on `queue`
    private var stream: SCStream?

    func start(displayID: CGDirectDisplayID, width: Int, height: Int, fps: Int) async throws {
        let display = try await findDisplay(displayID)
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.width = width
        cfg.height = height
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        cfg.queueDepth = 4
        cfg.showsCursor = true
        cfg.capturesAudio = false
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        stream = s
        Log.info("capture started: display \(displayID) → \(width)x\(height) NV12 @ \(fps) fps")
    }

    func stop() async {
        guard let s = stream else { return }
        stream = nil
        try? await s.stopCapture()
        queue.sync { lastBuffer = nil }
        Log.info("capture stopped")
    }

    /// Re-delivers the last captured image (for KEYFRAME_REQUEST while the screen is idle).
    func redeliverLast() {
        queue.async { [self] in
            guard let pb = lastBuffer else { return }
            onFrame?(pb, CMClockGetTime(CMClockGetHostTimeClock()))
        }
    }

    private func findDisplay(_ id: CGDirectDisplayID) async throws -> SCDisplay {
        for _ in 0..<20 { // the new display can take a moment to show up in SCShareableContent
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            if let d = content.displays.first(where: { $0.displayID == id }) { return d }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw ProtocolError(description: "display \(id) not visible to ScreenCaptureKit")
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid, let pb = sb.imageBuffer else { return }
        // Only .complete frames carry a new image; .idle etc. mean "nothing changed".
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: raw) == .complete else { return }
        lastBuffer = pb
        onFrame?(pb, sb.presentationTimeStamp)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Log.error("capture stopped by system: \(error.localizedDescription)")
    }
}
