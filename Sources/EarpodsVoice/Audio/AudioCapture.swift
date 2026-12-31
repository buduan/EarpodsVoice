import AVFoundation
import EarpodsCore
import Foundation

/// 一次音频采集会话的数据流：
/// - 尚未订阅时自动把采集到的 PCM buffer 缓存在内存中（支持按下瞬间的麦克风预热 & 引擎异步准备）；
/// - 订阅时先按序回放全部已缓存 buffer，再持续推送实时 buffer；
/// - `stop()` 后自动结束订阅流，已缓存的数据仍可在 `stop()` 之后被回放读取。
final class AudioRun: @unchecked Sendable {
    private let lock = NSLock()
    private var buffered: [AVAudioPCMBuffer] = []
    private var subscriber: ((AVAudioPCMBuffer?) -> Void)?
    private var isStopped = false
    private let maxBufferedFrames: AVAudioFrameCount = 48_000 * 15 // 最多缓存约 15 秒预热音频
    private var bufferedFrames: AVAudioFrameCount = 0

    let inputFormat: AVAudioFormat
    private let onStop: @Sendable () -> Void
    var onLevelUpdate: (@Sendable (Float) -> Void)?

    init(inputFormat: AVAudioFormat, onStop: @escaping @Sendable () -> Void) {
        self.inputFormat = inputFormat
        self.onStop = onStop
    }

    fileprivate func push(_ buffer: AVAudioPCMBuffer) {
        guard let copy = PCMConverter.copyBuffer(buffer) else { return }
        let level = Self.computeRMSLevel(copy)
        if let onLevelUpdate {
            onLevelUpdate(level)
        }

        var handler: ((AVAudioPCMBuffer?) -> Void)?
        lock.lock()
        if isStopped {
            lock.unlock()
            return
        }
        if let sub = subscriber {
            handler = sub
        } else {
            buffered.append(copy)
            bufferedFrames += copy.frameLength
            while bufferedFrames > maxBufferedFrames, !buffered.isEmpty {
                let dropped = buffered.removeFirst()
                bufferedFrames -= min(bufferedFrames, dropped.frameLength)
            }
        }
        lock.unlock()

        handler?(copy)
    }

    /// 订阅音频流（`nil` 表示采集已结束）。只能有一个活跃消费者。
    func subscribe(_ handler: @escaping @Sendable (AVAudioPCMBuffer?) -> Void) {
        var replay: [AVAudioPCMBuffer] = []
        var ended = false

        lock.lock()
        replay = buffered
        buffered.removeAll()
        bufferedFrames = 0
        ended = isStopped
        if !ended {
            subscriber = handler
        }
        lock.unlock()

        for buf in replay {
            handler(buf)
        }
        if ended {
            handler(nil)
        }
    }

    /// 生成 AsyncStream 方便配合 SpeechAnalyzer 等异步序列接口消费
    func makeStream() -> AsyncStream<AVAudioPCMBuffer> {
        AsyncStream { continuation in
            self.subscribe { buffer in
                if let buffer {
                    continuation.yield(buffer)
                } else {
                    continuation.finish()
                }
            }
        }
    }

    func stop() {
        var sub: ((AVAudioPCMBuffer?) -> Void)?
        var shouldStopEngine = false
        lock.lock()
        if !isStopped {
            isStopped = true
            sub = subscriber
            subscriber = nil
            shouldStopEngine = true
        }
        lock.unlock()

        if shouldStopEngine {
            onStop()
        }
        sub?(nil)
    }

    /// 计算归一化音量电平（0.0 ~ 1.0）供 HUD 波形动画展示
    static func computeRMSLevel(_ buffer: AVAudioPCMBuffer) -> Float {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }

        var sumSquares: Float = 0
        if let floatData = buffer.floatChannelData {
            let ptr = floatData[0]
            for i in 0..<frames {
                let s = ptr[i]
                sumSquares += s * s
            }
        } else if let int16Data = buffer.int16ChannelData {
            let ptr = int16Data[0]
            for i in 0..<frames {
                let s = Float(ptr[i]) / 32768.0
                sumSquares += s * s
            }
        } else {
            return 0
        }
        let rms = sqrt(sumSquares / Float(frames))
        // 映射到 -50 dB ~ -6 dB 区间
        let db = 20 * log10(max(rms, 1e-5))
        let normalized = (db + 50) / 44
        return min(max(normalized, 0), 1)
    }
}

/// 麦克风音频采集器：每次 `start()` 新建独立 `AVAudioEngine`，自动跟随当前系统默认输入设备（如插入的 EarPods 麦克风）。
@MainActor
final class AudioCapture {
    enum CaptureError: LocalizedError {
        case invalidInputFormat
        case engineStartFailed(String)

        var errorDescription: String? {
            switch self {
            case .invalidInputFormat:
                return L10n("error.noMicrophoneDevice")
            case .engineStartFailed(let msg):
                return L10n("error.startMicrophoneFailed", ["message": msg])
            }
        }
    }

    private var activeEngine: AVAudioEngine?
    private weak var activeRun: AudioRun?

    func start(onLevel: (@Sendable (Float) -> Void)? = nil) throws -> AudioRun {
        stopCurrent()

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw CaptureError.invalidInputFormat
        }

        let engineBox = EngineBox(engine: engine)
        let run = AudioRun(inputFormat: format) {
            engineBox.stop()
        }
        run.onLevelUpdate = onLevel

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak run] buffer, _ in
            run?.push(buffer)
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            throw CaptureError.engineStartFailed(error.localizedDescription)
        }

        activeEngine = engine
        activeRun = run
        return run
    }

    func stopCurrent() {
        activeRun?.stop()
        activeRun = nil
        activeEngine = nil
    }
}

private final class EngineBox: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: AVAudioEngine?

    init(engine: AVAudioEngine) {
        self.engine = engine
    }

    func stop() {
        lock.lock()
        let eng = engine
        engine = nil
        lock.unlock()

        if let eng {
            eng.inputNode.removeTap(onBus: 0)
            eng.stop()
        }
    }
}
