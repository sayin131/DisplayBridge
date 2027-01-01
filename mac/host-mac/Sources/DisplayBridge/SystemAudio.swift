import CoreMedia
import Foundation
import ScreenCaptureKit

/// Sends the Mac's sound to the Quest as 48 kHz stereo 16-bit PCM.
final class SystemAudio: NSObject, SCStreamOutput {
    private var stream: SCStream?
    private var server: Server?
    private var muted = false
    private let samples = DispatchQueue(label: "audio")

    func set(_ mode: UInt8, server: Server) {
        self.server = server
        mute(mode == 1)
        if mode == 0 {
            stream?.stopCapture { _ in }
            stream = nil
        } else if stream == nil {
            Task {
                do {
                    let content = try await SCShareableContent.current
                    guard let display = content.displays.first else { return }
                    let c = SCStreamConfiguration()
                    c.capturesAudio = true
                    c.sampleRate = 48000
                    c.channelCount = 2
                    c.width = 2 // video is unused
                    c.height = 2
                    c.minimumFrameInterval = CMTime(value: 1, timescale: 1)
                    let s = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: c, delegate: nil)
                    try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: self.samples)
                    self.stream = s
                    try await s.startCapture()
                } catch { Log.error("audio capture failed: \(error)") }
            }
        }
    }

    private func mute(_ on: Bool) {
        guard on != muted else { return }
        muted = on
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "set volume output muted \(on)"]
        try? p.run()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        try? buffer.withAudioBufferList { list, _ in
            // ScreenCaptureKit delivers one float buffer per channel
            guard list.count > 0, let l = list[0].mData?.assumingMemoryBound(to: Float.self) else { return }
            let r = list.count > 1 ? list[1].mData?.assumingMemoryBound(to: Float.self) ?? l : l
            let frames = Int(list[0].mDataByteSize) / 4
            var pcm = [Int16](repeating: 0, count: frames * 2)
            for i in 0..<frames {
                pcm[2 * i] = Int16(max(-1, min(1, l[i])) * 32767)
                pcm[2 * i + 1] = Int16(max(-1, min(1, r[i])) * 32767)
            }
            var message = Data([0x87])
            message.appendBE(UInt32(frames * 4))
            pcm.withUnsafeBytes { message.append(contentsOf: $0) }
            server?.send(message)
        }
    }
}
