import Foundation

/// 把 16-bit 小端 PCM 数据封装为 WAV（RIFF）文件。
public enum WAVEncoder {
    public static func encode(pcm16 samples: Data, sampleRate: Int, channels: Int = 1) -> Data {
        let bitsPerSample = 16
        let byteRate = sampleRate * channels * bitsPerSample / 8
        let blockAlign = channels * bitsPerSample / 8
        let dataSize = samples.count

        var data = Data(capacity: 44 + dataSize)
        data.append(contentsOf: Array("RIFF".utf8))
        data.appendLE(UInt32(36 + dataSize))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        data.appendLE(UInt32(16))            // PCM fmt chunk size
        data.appendLE(UInt16(1))             // PCM
        data.appendLE(UInt16(channels))
        data.appendLE(UInt32(sampleRate))
        data.appendLE(UInt32(byteRate))
        data.appendLE(UInt16(blockAlign))
        data.appendLE(UInt16(bitsPerSample))
        data.append(contentsOf: Array("data".utf8))
        data.appendLE(UInt32(dataSize))
        data.append(samples)
        return data
    }

    /// PCM16 数据对应的时长（秒）
    public static func duration(ofPCM16Bytes count: Int, sampleRate: Int, channels: Int = 1) -> TimeInterval {
        guard sampleRate > 0, channels > 0 else { return 0 }
        return Double(count) / Double(sampleRate * channels * 2)
    }
}

extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}
