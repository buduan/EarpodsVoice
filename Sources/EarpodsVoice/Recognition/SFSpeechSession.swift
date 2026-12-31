import AVFoundation
import EarpodsCore
import Foundation
import Speech

/// 基于 SFSpeechRecognizer 的系统语音识别（兼容 macOS 14+）。
@MainActor
final class SFSpeechSession: RecognitionSession {
    enum SessionError: LocalizedError {
        case missingAudio
        case localeUnsupported(String)
        case recognizerUnavailable
        case onDeviceUnsupported

        var errorDescription: String? {
            switch self {
            case .missingAudio: return L10n("error.noMicrophoneAudio")
            case .localeUnsupported(let id): return L10n("error.unsupportedRecognitionLocale", ["id": id])
            case .recognizerUnavailable: return L10n("error.speechServiceUnavailable")
            case .onDeviceUnsupported: return L10n("error.onDeviceOnlyUnsupported")
            }
        }
    }

    let needsAudio = true
    let producesText = true

    private let settings: SystemRecognitionSettings
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var latestText: String = ""
    private var isFinalReceived = false
    private var recognitionError: Error?
    private var finishContinuation: CheckedContinuation<Void, Never>?

    init(settings: SystemRecognitionSettings) {
        self.settings = settings
    }

    func start(audio: AudioRun?, events: SessionEvents) async throws {
        guard let audio else { throw SessionError.missingAudio }

        let locale = Locale(identifier: settings.localeIdentifier)
        guard let rec = SFSpeechRecognizer(locale: locale) else {
            throw SessionError.localeUnsupported(settings.localeIdentifier)
        }
        guard rec.isAvailable else {
            throw SessionError.recognizerUnavailable
        }
        if settings.onDeviceOnly, !rec.supportsOnDeviceRecognition {
            throw SessionError.onDeviceUnsupported
        }

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = settings.onDeviceOnly
        req.addsPunctuation = settings.addsPunctuation
        if !settings.vocabulary.isEmpty {
            req.contextualStrings = settings.vocabulary
        }

        self.recognizer = rec
        self.request = req

        task = rec.recognitionTask(with: req) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    self.latestText = text
                    events.onPartialText(text)
                    if result.isFinal {
                        self.isFinalReceived = true
                        self.resumeFinishWaiter()
                    }
                }
                if let error {
                    self.recognitionError = error
                    self.resumeFinishWaiter()
                }
            }
        }

        audio.subscribe { [weak req] buffer in
            if let buffer {
                req?.append(buffer)
            } else {
                req?.endAudio()
            }
        }
    }

    func finish() async throws -> String? {
        request?.endAudio()

        if !isFinalReceived && recognitionError == nil {
            // 等待最终结果，最长 2.5 秒兜底
            await withTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor [weak self] in
                    guard let self, !self.isFinalReceived, self.recognitionError == nil else { return }
                    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                        self.finishContinuation = cont
                    }
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                }
                await group.next()
                group.cancelAll()
                self.resumeFinishWaiter()
            }
        }

        task?.finish()
        cleanup()

        if latestText.isEmpty, let err = recognitionError {
            // 若完全没有文本且报错（非主动取消），抛出错误提示用户
            let nsErr = err as NSError
            // 1110 = No speech detected，视为空文本而非错误弹窗
            if nsErr.code != 1110 && nsErr.code != 216 {
                throw err
            }
        }
        return latestText
    }

    func cancel() {
        task?.cancel()
        resumeFinishWaiter()
        cleanup()
    }

    private func resumeFinishWaiter() {
        if let cont = finishContinuation {
            finishContinuation = nil
            cont.resume()
        }
    }

    private func cleanup() {
        request = nil
        task = nil
        recognizer = nil
    }
}
