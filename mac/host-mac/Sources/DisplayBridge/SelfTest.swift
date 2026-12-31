import CoreMedia
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers
import VideoToolbox

/// `displaybridge selftest [--synthetic]`: one image → encoder → Annex B (exactly what the phone gets)
/// → back to length-prefixed NALs → VideoToolbox decoder → PNG. Proves the whole video path.
enum SelfTest {
    static func run(synthetic: Bool) -> Int32 {
        guard let image = synthetic ? pattern(width: 1920, height: 1080) : captureMainDisplay() else { return 1 }
        let w = CVPixelBufferGetWidth(image) & ~1, h = CVPixelBufferGetHeight(image) & ~1
        Log.info("selftest: source \(synthetic ? "synthetic pattern" : "main display") \(w)x\(h)")
        var failures = 0
        for codec in [Codec.hevc, .h264] {
            let path = codec == .hevc ? "/tmp/displaybridge-selftest.png" : "/tmp/displaybridge-selftest-h264.png"
            if roundTrip(image, codec: codec, width: w, height: h, png: path) { Log.info("selftest \(codec.rawValue): OK → \(path)") } else { failures += 1 }
        }
        return failures == 0 ? 0 : 1
    }

    private static func roundTrip(_ pb: CVPixelBuffer, codec: Codec, width: Int, height: Int, png: String) -> Bool {
        guard let enc = Encoder(codec: codec, width: width, height: height, fps: 60, bitrateMbps: 20) else { return false }
        let hevc = codec == .hevc
        var params: Data?, frame: Data?
        enc.onOutput = { sb in
            guard let fmt = sb.formatDescription else { return }
            params = AnnexB.parameterSets(fmt, hevc: hevc)
            frame = AnnexB.accessUnit(sb, nalLengthSize: AnnexB.nalLengthSize(fmt, hevc: hevc))
        }
        enc.encode(pb, pts: CMTime(value: 0, timescale: 1_000_000))
        enc.flush()
        guard let params, let frame else { Log.error("selftest \(codec.rawValue): encoder produced nothing"); return false }
        Log.info("selftest \(codec.rawValue): keyframe \(frame.count) bytes, parameter sets \(params.count) bytes")

        // Rebuild what a decoder needs from the Annex B bytes alone.
        let sets = AnnexB.splitNALs(params)
        var fmt: CMFormatDescription?
        let status: OSStatus = sets.map { [UInt8]($0) }.withPointers { ptrs, sizes in
            hevc ? CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: sets.count, parameterSetPointers: ptrs,
                                                                      parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &fmt)
                 : CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: sets.count, parameterSetPointers: ptrs,
                                                                      parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &fmt)
        }
        guard status == noErr, let fmt else { Log.error("selftest: format description failed \(status)"); return false }
        var avcc = Data()
        for nal in AnnexB.splitNALs(frame) { avcc.appendBE(UInt32(nal.count)); avcc.append(nal) }
        guard let sample = makeSample(avcc, fmt), let decoded = decode(sample, fmt) else { return false }
        return writePNG(decoded, to: png)
    }

    private static func makeSample(_ data: Data, _ fmt: CMFormatDescription) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: data.count, flags: 0,
                                                 blockBufferOut: &block) == noErr, let block else { return nil }
        _ = data.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count) }
        var sb: CMSampleBuffer?
        var size = data.count
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: fmt, sampleCount: 1, sampleTimingEntryCount: 0,
                                  sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sb)
        return sb
    }

    private static func decode(_ sample: CMSampleBuffer, _ fmt: CMFormatDescription) -> CGImage? {
        var session: VTDecompressionSession?
        let attrs = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: fmt, decoderSpecification: nil,
                                           imageBufferAttributes: attrs, outputCallback: nil, decompressionSessionOut: &session) == noErr,
              let session else { Log.error("selftest: decoder create failed"); return nil }
        defer { VTDecompressionSessionInvalidate(session) }
        var image: CGImage?
        let st = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, pb, _, _ in
            if status == noErr, let pb { VTCreateCGImageFromCVPixelBuffer(pb, options: nil, imageOut: &image) }
            else { Log.error("selftest: decode status \(status)") }
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        if st != noErr { Log.error("selftest: decode failed \(st)") }
        return image
    }

    private static func writePNG(_ image: CGImage, to path: String) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest)
    }

    private static func captureMainDisplay() -> CVPixelBuffer? {
        var result: CVPixelBuffer?
        let ok = blocking {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let d = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else { return }
            let cfg = SCStreamConfiguration()
            cfg.width = d.width * 2
            cfg.height = d.height * 2
            cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            let sb = try await SCScreenshotManager.captureSampleBuffer(contentFilter: SCContentFilter(display: d, excludingWindows: []), configuration: cfg)
            result = sb.imageBuffer
        }
        if !ok || result == nil { Log.error("capture failed: grant Screen Recording to DisplayBridge.app, or use `selftest --synthetic`") }
        return result
    }

    /// Colour bars plus fine 1-px stripes (text-like detail) in NV12.
    private static func pattern(width: Int, height: Int) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attrs, &pb) == kCVReturnSuccess,
              let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let y = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
        let uv = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!.assumingMemoryBound(to: UInt8.self)
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0), uvStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        for row in 0..<height {
            for col in 0..<width {
                y[row * yStride + col] = row > height / 2 ? ((col / 2 + row / 2) % 2 == 0 ? 235 : 16) : UInt8(16 + col * 219 / width)
            }
        }
        for row in 0..<height / 2 {
            for col in 0..<width / 2 {
                uv[row * uvStride + col * 2] = UInt8(col * 255 / (width / 2))
                uv[row * uvStride + col * 2 + 1] = UInt8(row * 255 / (height / 2))
            }
        }
        return pb
    }
}

private extension Array where Element == [UInt8] {
    /// Calls `body` with stable pointers to each element plus their sizes.
    func withPointers<R>(_ body: ([UnsafePointer<UInt8>], [Int]) -> R) -> R {
        let buffers = map { bytes -> UnsafeMutablePointer<UInt8> in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: bytes.count)
            p.initialize(from: bytes, count: bytes.count)
            return p
        }
        defer { buffers.forEach { $0.deallocate() } }
        return body(buffers.map { UnsafePointer($0) }, map(\.count))
    }
}
