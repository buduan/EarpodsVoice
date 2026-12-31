import AVFoundation
import Foundation

/// AVAudioPCMBuffer 格式转换器封装（例如把硬件原始采样率转为 16kHz 单声道 PCM16 或 SpeechAnalyzer 所需格式）。
final class PCMConverter: @unchecked Sendable {
    let outputFormat: AVAudioFormat
    private var converter: AVAudioConverter?
    private var inputSignature: String = ""

    init(outputFormat: AVAudioFormat) {
        self.outputFormat = outputFormat
    }

    /// 便捷：16kHz 单声道 Int16 交错格式（适用于 Whisper / 自定义 API）
    static func makePCM16Mono16k() -> PCMConverter? {
        guard let fmt = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        ) else { return nil }
        return PCMConverter(outputFormat: fmt)
    }

    func convert(_ input: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard input.frameLength > 0 else { return nil }
        let inFormat = input.format
        if inFormat == outputFormat {
            return Self.copyBuffer(input)
        }

        let sig = "\(inFormat.sampleRate)-\(inFormat.channelCount)-\(inFormat.commonFormat.rawValue)-\(inFormat.isInterleaved)"
        if converter == nil || sig != inputSignature {
            converter = AVAudioConverter(from: inFormat, to: outputFormat)
            inputSignature = sig
        }
        guard let converter else { return nil }

        let ratio = outputFormat.sampleRate / max(1, inFormat.sampleRate)
        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * ratio)) + 32
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: max(64, capacity)) else {
            return nil
        }

        var consumed = false
        var error: NSError?
        let status = converter.convert(to: outBuffer, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return input
        }
        if status == .error || outBuffer.frameLength == 0 {
            return nil
        }
        return outBuffer
    }

    /// 从 Int16 单声道 buffer 提取小端字节流
    static func extractInt16Data(from buffer: AVAudioPCMBuffer) -> Data? {
        guard buffer.format.commonFormat == .pcmFormatInt16,
              let ch = buffer.int16ChannelData else { return nil }
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        let byteCount = frames * channels * MemoryLayout<Int16>.size
        return Data(bytes: ch[0], count: byteCount)
    }

    static func copyBuffer(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else {
            return nil
        }
        copy.frameLength = buffer.frameLength
        let srcList = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let dstList = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for i in 0..<min(srcList.count, dstList.count) {
            if let src = srcList[i].mData, let dst = dstList[i].mData {
                let bytes = min(Int(srcList[i].mDataByteSize), Int(dstList[i].mDataByteSize))
                memcpy(dst, src, bytes)
                dstList[i].mDataByteSize = UInt32(bytes)
            }
        }
        return copy
    }
}
