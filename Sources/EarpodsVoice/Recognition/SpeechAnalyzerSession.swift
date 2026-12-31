import AVFoundation
import CoreMedia
import EarpodsCore
import Foundation
import Speech

/// 基于 macOS 26+ SpeechAnalyzer + DictationTranscriber 的新一代设备端语音识别。
/// 若所选语言模型尚未安装则自动请求下载；若不支持或异常且 `allowFallback == true`，自动平滑回退到 `SFSpeechSession`。
@available(macOS 26.0, *)
@MainActor
final class SpeechAnalyzerSession: RecognitionSession {
    enum AnalyzerError: LocalizedError {
        case missingAudio
        case localeUnsupported(String)

        var errorDescription: String? {
            switch self {
            case .missingAudio: return L10n("error.noMicrophoneAudio")
            case .localeUnsupported(let id): return L10n("error.speechAnalyzerUnsupportedLocale", ["id": id])
            }
        }
    }

    let needsAudio = true
    let producesText = true

    private let settings: SystemRecognitionSettings
    private let allowFallback: Bool

    private var fallback: SFSpeechSession?
    private var analyzer: SpeechAnalyzer?
    private var feedTask: Task<Void, Never>?
    private var resultTask: Task<Void, Never>?

    private var finalizedSegments: [(range: CMTimeRange, text: String)] = []
    private var volatileText: String = ""

    init(settings: SystemRecognitionSettings, allowFallback: Bool) {
        self.settings = settings
        self.allowFallback = allowFallback
    }

    func start(audio: AudioRun?, events: SessionEvents) async throws {
        guard let audio else { throw AnalyzerError.missingAudio }

        do {
            try await startNativeAnalyzer(audio: audio, events: events)
        } catch {
            guard allowFallback else { throw error }
            DiagnosticsLog.shared.warning(L10n("error.speechAnalyzerFallback", ["message": error.localizedDescription]))
            let sf = SFSpeechSession(settings: settings)
            self.fallback = sf
            try await sf.start(audio: audio, events: events)
        }
    }

    private func startNativeAnalyzer(audio: AudioRun, events: SessionEvents) async throws {
        let requestedLocale = Locale(identifier: settings.localeIdentifier)
        guard let supportedLocale = await DictationTranscriber.supportedLocale(equivalentTo: requestedLocale) else {
            throw AnalyzerError.localeUnsupported(settings.localeIdentifier)
        }

        var txOptions: Set<DictationTranscriber.TranscriptionOption> = []
        if settings.addsPunctuation {
            txOptions.insert(.punctuation)
        }
        let reportingOptions: Set<DictationTranscriber.ReportingOption> = [
            .volatileResults,
            .frequentFinalization,
        ]

        let transcriber = DictationTranscriber(
            locale: supportedLocale,
            contentHints: [],
            transcriptionOptions: txOptions,
            reportingOptions: reportingOptions,
            attributeOptions: []
        )

        // 检查并按需安装本地语音模型资源
        let assetStatus = await AssetInventory.status(forModules: [transcriber])
        if assetStatus != .installed {
            if let installReq = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                events.onStatusNote(L10n("status.downloadingModel"))
                DiagnosticsLog.shared.info(L10n("status.downloadingSpeechAnalyzerModel", ["locale": supportedLocale.identifier]))
                try await installReq.downloadAndInstall()
                events.onStatusNote(L10n("hud.listening"))
            }
        }

        let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [transcriber],
            considering: audio.inputFormat
        ) ?? audio.inputFormat

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        if !settings.vocabulary.isEmpty {
            let ctx = AnalysisContext()
            ctx.contextualStrings[.general] = settings.vocabulary
            try? await analyzer.setContext(ctx)
        }
        try await analyzer.prepareToAnalyze(in: targetFormat)

        let (inputStream, inputContinuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        try await analyzer.start(inputSequence: inputStream)
        self.analyzer = analyzer

        // 读取实时识别结果
        resultTask = Task { @MainActor [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self else { break }
                    let piece = String(result.text.characters)
                    if result.isFinal {
                        self.upsertFinalSegment(range: result.range, text: piece)
                        self.volatileText = ""
                    } else {
                        self.volatileText = piece
                    }
                    events.onPartialText(self.composedText)
                }
            } catch {
                if !Task.isCancelled {
                    DiagnosticsLog.shared.warning(L10n("error.speechAnalyzerStreamInterrupted", ["message": error.localizedDescription]))
                }
            }
        }

        // 把音频流转换格式后喂给 SpeechAnalyzer
        let rawStream = audio.makeStream()
        let converter = PCMConverter(outputFormat: targetFormat)
        feedTask = Task.detached {
            for await pcm in rawStream {
                if Task.isCancelled { break }
                if let converted = converter.convert(pcm) {
                    inputContinuation.yield(AnalyzerInput(buffer: converted))
                }
            }
            inputContinuation.finish()
        }
    }

    func finish() async throws -> String? {
        if let fallback {
            return try await fallback.finish()
        }
        await feedTask?.value
        if let analyzer {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }
        // 等待结果消费完毕（带 2s 超时保护）
        if let rTask = resultTask {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await rTask.value }
                group.addTask { try? await Task.sleep(nanoseconds: 2_000_000_000) }
                await group.next()
                group.cancelAll()
            }
        }
        let final = composedText
        cleanup()
        return final
    }

    func cancel() {
        if let fallback {
            fallback.cancel()
            self.fallback = nil
            return
        }
        feedTask?.cancel()
        resultTask?.cancel()
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
        cleanup()
    }

    private func cleanup() {
        feedTask = nil
        resultTask = nil
        analyzer = nil
    }

    private func upsertFinalSegment(range: CMTimeRange, text: String) {
        // 移除时间范围重叠的旧片段，按起始时间保持顺序
        finalizedSegments.removeAll { existing in
            let intersection = existing.range.intersection(range)
            return !intersection.isEmpty && intersection.duration.seconds > 0.01
        }
        finalizedSegments.append((range: range, text: text))
        finalizedSegments.sort { CMTimeCompare($0.range.start, $1.range.start) < 0 }
    }

    private var composedText: String {
        let base = finalizedSegments.map(\.text).joined()
        return base + volatileText
    }
}
