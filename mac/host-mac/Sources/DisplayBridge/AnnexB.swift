import CoreMedia
import Foundation

/// VideoToolbox emits length-prefixed NAL units (AVCC/HVCC). Android's MediaCodec wants Annex B
/// (00 00 00 01 start codes). These helpers convert, and pull SPS/PPS(/VPS) out for CONFIG.
enum AnnexB {
    static let startCode: [UInt8] = [0, 0, 0, 1]

    static func isKeyframe(_ sb: CMSampleBuffer) -> Bool {
        guard let a = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]],
              let first = a.first else { return true }
        return (first[kCMSampleAttachmentKey_NotSync] as? Bool) != true
    }

    /// Parameter sets (H.264: SPS, PPS; HEVC: VPS, SPS, PPS), each prefixed with a start code.
    static func parameterSets(_ fmt: CMFormatDescription, hevc: Bool) -> Data? {
        var out = Data()
        var count = 0
        var index = 0
        repeat {
            var ptr: UnsafePointer<UInt8>?
            var size = 0
            let status = hevc
                ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fmt, parameterSetIndex: index, parameterSetPointerOut: &ptr,
                                                                     parameterSetSizeOut: &size, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
                : CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: index, parameterSetPointerOut: &ptr,
                                                                     parameterSetSizeOut: &size, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
            guard status == noErr, let ptr else { return nil }
            out.append(contentsOf: startCode)
            out.append(ptr, count: size)
            index += 1
        } while index < count
        return out
    }

    /// The NAL length-field size used in the sample data (normally 4).
    static func nalLengthSize(_ fmt: CMFormatDescription, hevc: Bool) -> Int {
        var len: Int32 = 4
        if hevc {
            _ = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fmt, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                                   parameterSetSizeOut: nil, parameterSetCountOut: nil, nalUnitHeaderLengthOut: &len)
        } else {
            _ = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                                   parameterSetSizeOut: nil, parameterSetCountOut: nil, nalUnitHeaderLengthOut: &len)
        }
        return Int(len)
    }

    /// One access unit, converted from length-prefixed NAL units to start-code form.
    static func accessUnit(_ sb: CMSampleBuffer, nalLengthSize: Int) -> Data? {
        guard let block = sb.dataBuffer, let bytes = try? block.dataBytes() else { return nil }
        var out = Data(capacity: bytes.count + 16)
        var pos = 0
        while pos + nalLengthSize <= bytes.count {
            var len = 0
            for i in 0..<nalLengthSize { len = len << 8 | Int(bytes[pos + i]) }
            pos += nalLengthSize
            guard len > 0, pos + len <= bytes.count else { return nil }
            out.append(contentsOf: startCode)
            out.append(bytes[pos..<pos + len])
            pos += len
        }
        return out
    }

    /// Inverse of the above (used by selftest): start codes → NAL units without prefixes.
    static func splitNALs(_ annexB: Data) -> [Data] {
        let b = [UInt8](annexB)
        var starts: [Int] = []
        var i = 0
        while i + 3 < b.count {
            if b[i] == 0, b[i + 1] == 0, b[i + 2] == 0, b[i + 3] == 1 { starts.append(i + 4); i += 4 } else { i += 1 }
        }
        return starts.enumerated().map { n, s in
            let end = n + 1 < starts.count ? starts[n + 1] - 4 : b.count
            return Data(b[s..<end])
        }
    }
}
