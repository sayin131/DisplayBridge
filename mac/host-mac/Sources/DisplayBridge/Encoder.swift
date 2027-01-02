import CoreMedia
import Foundation
import VideoToolbox

/// Hardware HEVC/H.264 encoder tuned for low latency: no B-frames, real-time, capped bitrate.
final class Encoder {
    let codec: Codec
    let width: Int, height: Int
    private var session: VTCompressionSession?
    private let lock = NSLock()
    private var forceKey = true // first frame is always a keyframe
    /// Called on a VideoToolbox thread with each encoded frame.
    var onOutput: ((CMSampleBuffer) -> Void)?

    init?(codec: Codec, width: Int, height: Int, fps: Int, bitrateMbps: Double) {
        self.codec = codec
        self.width = width
        self.height = height
        let type = codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        var spec: [CFString: Any] = [
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true,
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true,
        ]
        var s: VTCompressionSession?
        var status = VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height), codecType: type,
                                                encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil,
                                                compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        var lowLatency = true
        if status != noErr { // low-latency rate control isn't offered for every codec: retry without it
            spec.removeValue(forKey: kVTVideoEncoderSpecification_EnableLowLatencyRateControl)
            lowLatency = false
            status = VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height), codecType: type,
                                                encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil,
                                                compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        }
        guard status == noErr, let s else {
            Log.error("VTCompressionSessionCreate(\(codec.rawValue), \(width)x\(height)) failed: \(status)")
            return nil
        }
        session = s
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, fps as CFNumber)
        setBitrate(bitrateMbps)
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, fps * 10 as CFNumber)
        set(kVTCompressionPropertyKey_ProfileLevel,
            codec == .hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel)
        VTCompressionSessionPrepareToEncodeFrames(s)
        Log.info("encoder: \(codec.rawValue) \(width)x\(height) @ \(fps) fps, \(bitrateMbps) Mbit/s, hardware, low-latency RC \(lowLatency ? "on" : "off")")
    }

    private func set(_ key: CFString, _ value: CFTypeRef?) {
        guard let session else { return }
        let st = VTSessionSetProperty(session, key: key, value: value)
        if st != noErr { Log.info("encoder: property \(key) not accepted (\(st)), continuing") }
    }

    func setBitrate(_ mbps: Double) {
        let bitrate = Int(mbps * 1_000_000)
        set(kVTCompressionPropertyKey_AverageBitRate, bitrate as CFNumber)
        set(kVTCompressionPropertyKey_DataRateLimits, [Double(bitrate) * 1.5 / 8, 1.0] as CFArray)
    }

    func requestKeyframe() { lock.lock(); forceKey = true; lock.unlock() }

    func encode(_ pb: CVPixelBuffer, pts: CMTime) {
        guard let session else { return }
        lock.lock(); let key = forceKey; forceKey = false; lock.unlock()
        let props = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: pb, presentationTimeStamp: pts, duration: .invalid,
                                                     frameProperties: props, infoFlagsOut: nil) { [weak self] status, _, sb in
            guard status == noErr, let sb else {
                if status != noErr { Log.error("encode callback status \(status)") }
                return
            }
            self?.onOutput?(sb)
        }
        if status != noErr {
            Log.error("VTCompressionSessionEncodeFrame failed: \(status)")
            requestKeyframe()
        }
    }

    /// Blocks until queued frames are out (selftest).
    func flush() { if let session { VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid) } }

    func invalidate() {
        guard let s = session else { return }
        session = nil
        VTCompressionSessionInvalidate(s)
    }

    deinit { invalidate() }

    static func hardwareAvailable(_ codec: Codec) -> Bool {
        let type = codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        let spec = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
        var encoderID: CFString?
        var props: CFDictionary?
        return VTCopySupportedPropertyDictionaryForEncoder(width: 1920, height: 1080, codecType: type, encoderSpecification: spec,
                                                           encoderIDOut: &encoderID, supportedPropertiesOut: &props) == noErr
    }
}
