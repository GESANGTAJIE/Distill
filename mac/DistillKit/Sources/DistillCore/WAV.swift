import Foundation

public enum WAVError: Error, CustomStringConvertible {
    case malformed(String)
    case unsupported(String)

    public var description: String {
        switch self {
        case .malformed(let m): "WAV 文件格式不对：\(m)"
        case .unsupported(let m): "暂不支持这种 WAV：\(m)"
        }
    }
}

/// Reads a 16-bit PCM WAV into mono Float samples in [-1, 1] (channels averaged, like `audio.utils.read_wav`).
public func parseWAV(_ data: Data) throws -> (samples: [Float], sampleRate: Int) {
    let b = [UInt8](data)
    func u16(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
    func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
    guard b.count >= 12, String(bytes: b[0..<4], encoding: .ascii) == "RIFF",
        String(bytes: b[8..<12], encoding: .ascii) == "WAVE"
    else { throw WAVError.malformed("缺少 RIFF/WAVE 头") }
    var pos = 12
    var channels = 0, rate = 0, bits = 0, format = 0
    var pcm: ArraySlice<UInt8>?
    while pos + 8 <= b.count {
        let id = String(bytes: b[pos..<pos + 4], encoding: .ascii) ?? ""
        let size = u32(pos + 4)
        let body = pos + 8
        let end = min(body + size, b.count)
        if id == "fmt " && end - body >= 16 {
            format = u16(body)
            channels = u16(body + 2)
            rate = u32(body + 4)
            bits = u16(body + 14)
        } else if id == "data" {
            pcm = b[body..<end]
        }
        pos = body + size + (size & 1)
    }
    guard let pcm, channels > 0, rate > 0 else { throw WAVError.malformed("缺少 fmt 或 data 块") }
    guard format == 1, bits == 16 else { throw WAVError.unsupported("格式 \(format)、\(bits) 位") }
    let frames = pcm.count / (2 * channels)
    var out = [Float](repeating: 0, count: frames)
    let base = pcm.startIndex
    for i in 0..<frames {
        var acc: Float = 0
        for c in 0..<channels {
            let o = base + (i * channels + c) * 2
            acc += Float(Int16(bitPattern: UInt16(b[o]) | UInt16(b[o + 1]) << 8)) / 32768.0
        }
        out[i] = acc / Float(channels)
    }
    return (out, rate)
}

/// One sample as 16-bit PCM.
func pcm16(_ s: Float) -> Int16 { Int16(max(-1, min(1, s)) * 32767) }

/// Little-endian 16-bit PCM bytes of mono samples.
func pcm16Data(_ samples: [Float]) -> Data {
    var d = Data(capacity: samples.count * 2)
    for s in samples { withUnsafeBytes(of: pcm16(s).littleEndian) { d.append(contentsOf: $0) } }
    return d
}

/// The 44-byte header of a 16-bit mono WAV. Both sizes can be given as `UInt32.max` for a file that is still growing.
func wavHeader(sampleRate: Int, riffSize: UInt32, dataSize: UInt32) -> Data {
    var d = Data()
    func le32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    func le16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    d.append(contentsOf: Array("RIFF".utf8)); le32(riffSize)
    d.append(contentsOf: Array("WAVEfmt ".utf8)); le32(16); le16(1); le16(1)
    le32(UInt32(sampleRate)); le32(UInt32(sampleRate * 2)); le16(2); le16(16)
    d.append(contentsOf: Array("data".utf8)); le32(dataSize)
    return d
}

/// Encodes mono Float samples as a 16-bit PCM WAV in memory.
public func encodeWAV(_ samples: [Float], sampleRate: Int) -> Data {
    wavHeader(sampleRate: sampleRate, riffSize: UInt32(36 + samples.count * 2), dataSize: UInt32(samples.count * 2))
        + pcm16Data(samples)
}
