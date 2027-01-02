import Foundation

/// Wire protocol v1 (SPEC section 5): [u8 type][u32 length][payload], big-endian.
enum MsgType: UInt8 {
    case hello = 0x01, resize = 0x02, touch = 0x03, keyframeRequest = 0x04, ping = 0x05, sound = 0x07, scroll = 0x08, settings = 0x09
    case config = 0x81, frame = 0x82, pong = 0x85, bye = 0x86
}

struct Hello { let version, width, height, dpi: Int; let maxFps: Int; let codecMask: UInt8 }
struct Touch { let action, pointerId, pointerCount: Int; let x, y: Int } // x/y: 0...65535

enum Incoming {
    case hello(Hello)
    case resize(width: Int, height: Int, dpi: Int)
    case touch(Touch)
    case keyframeRequest
    case ping(UInt64)
    case scroll(x: Int, y: Int, steps: Int)
    case sound(UInt8) // 0 computer, 1 Quest, 2 both
    case settings(mbit: Int, fps: Int)
}

struct ProtocolError: Error, CustomStringConvertible { let description: String }

/// Reads big-endian integers from a payload; throws if it runs short.
struct PayloadReader {
    private let data: [UInt8]
    private var pos = 0
    init(_ data: Data) { self.data = [UInt8](data) }

    mutating func u8() throws -> UInt8 {
        guard pos < data.count else { throw ProtocolError(description: "payload too short") }
        defer { pos += 1 }
        return data[pos]
    }
    mutating func u16() throws -> Int { Int(try u8()) << 8 | Int(try u8()) }
    mutating func u64() throws -> UInt64 {
        var v: UInt64 = 0
        for _ in 0..<8 { v = v << 8 | UInt64(try u8()) }
        return v
    }
}

func parseIncoming(type: UInt8, payload: Data) throws -> Incoming {
    var r = PayloadReader(payload)
    switch MsgType(rawValue: type) {
    case .hello:
        return .hello(Hello(version: try r.u16(), width: try r.u16(), height: try r.u16(), dpi: try r.u16(),
                            maxFps: Int(try r.u8()), codecMask: try r.u8()))
    case .resize: return .resize(width: try r.u16(), height: try r.u16(), dpi: try r.u16())
    case .touch:
        return .touch(Touch(action: Int(try r.u8()), pointerId: Int(try r.u8()), pointerCount: Int(try r.u8()),
                            x: try r.u16(), y: try r.u16()))
    case .keyframeRequest: return .keyframeRequest
    case .ping: return .ping(try r.u64())
    case .scroll: return .scroll(x: try r.u16(), y: try r.u16(), steps: Int(Int8(bitPattern: try r.u8())))
    case .sound: return .sound(try r.u8())
    case .settings: return .settings(mbit: Int(try r.u8()), fps: Int(try r.u8()))
    default: throw ProtocolError(description: "unknown message type 0x\(String(type, radix: 16))")
    }
}

extension Data {
    mutating func appendBE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}

/// Frames a message: header + payload.
func encodeMessage(_ type: MsgType, _ payload: Data = Data()) -> Data {
    var d = Data(capacity: 5 + payload.count)
    d.append(type.rawValue)
    d.appendBE(UInt32(payload.count))
    d.append(payload)
    return d
}

func configMessage(codec: Codec, width: Int, height: Int, parameterSets: Data) -> Data {
    var p = Data()
    p.append(codec == .hevc ? 2 : 1)
    p.appendBE(UInt16(width))
    p.appendBE(UInt16(height))
    p.append(parameterSets)
    return encodeMessage(.config, p)
}

func frameMessage(keyframe: Bool, ptsMicros: UInt64, accessUnit: Data) -> Data {
    var p = Data(capacity: 9 + accessUnit.count)
    p.append(keyframe ? 1 : 0)
    p.appendBE(ptsMicros)
    p.append(accessUnit)
    return encodeMessage(.frame, p)
}

func pongMessage(_ echoed: UInt64) -> Data {
    var p = Data()
    p.appendBE(echoed)
    return encodeMessage(.pong, p)
}
