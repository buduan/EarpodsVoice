import EarpodsCore
import Foundation

/// 识别会话向 UI / 控制器回传的实时事件
struct SessionEvents: Sendable {
    var onPartialText: @MainActor @Sendable (String) -> Void
    var onStatusNote: @MainActor @Sendable (String) -> Void

    init(
        onPartialText: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        onStatusNote: @escaping @MainActor @Sendable (String) -> Void = { _ in }
    ) {
        self.onPartialText = onPartialText
        self.onStatusNote = onStatusNote
    }
}

/// 统一的语音识别会话协议（系统识别、云端流式/一次识别、输入法绑定均实现此接口）。
@MainActor
protocol RecognitionSession: AnyObject {
    var needsAudio: Bool { get }
    var producesText: Bool { get }

    func start(audio: AudioRun?, events: SessionEvents) async throws
    func finish() async throws -> String?
    func cancel()
}

enum RecognitionSessionFactory {
    @MainActor
    static func make(settings: AppSettings, store: SettingsStore) -> RecognitionSession {
        switch settings.engine {
        case .system:
            switch settings.system.backend {
            case .sfSpeech:
                return SFSpeechSession(settings: settings.system)
            case .speechAnalyzer:
                if #available(macOS 26.0, *) {
                    return SpeechAnalyzerSession(settings: settings.system, allowFallback: false)
                }
                return SFSpeechSession(settings: settings.system)
            case .auto:
                if #available(macOS 26.0, *) {
                    return SpeechAnalyzerSession(settings: settings.system, allowFallback: true)
                }
                return SFSpeechSession(settings: settings.system)
            }

        case .cloudASR:
            let cloud = settings.cloudASR
            let creds = store.credentials(for: cloud.provider)
            switch cloud.provider {
            case .hyASR:
                return HyASRSessionBuilder.make(settings: cloud, credentials: creds)
            case .qwenASR:
                return QwenASRSessionBuilder.make(settings: cloud, credentials: creds)
            case .whisper:
                return WhisperASRSessionBuilder.make(
                    settings: cloud,
                    endpointConfig: cloud.whisperConfig,
                    credentials: creds,
                    providerLabel: "Whisper"
                )
            case .custom:
                return WhisperASRSessionBuilder.make(
                    settings: cloud,
                    endpointConfig: cloud.customConfig,
                    credentials: creds,
                    providerLabel: L10n("engine.customAPI")
                )
            }

        case .inputMethod:
            return InputMethodSession(settings: settings.inputMethod)
        }
    }
}
