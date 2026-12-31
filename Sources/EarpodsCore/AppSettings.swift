import Foundation

// MARK: - 容错解码辅助：新增 / 缺失字段时回落到默认值，保证旧配置可用

extension KeyedDecodingContainer {
    func value<T: Decodable>(_ key: Key, default defaultValue: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? defaultValue
    }
}

// MARK: - 顶层配置

public struct AppSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool = true
    public var trigger = TriggerSettings()
    public var engine: EngineKind = .system
    public var system = SystemRecognitionSettings()
    public var cloudASR = CloudASRSettings()
    public var inputMethod = InputMethodBindingSettings()
    public var output = OutputSettings()
    public var feedback = FeedbackSettings()

    public init() {}

    enum CodingKeys: String, CodingKey {
        case isEnabled, trigger, engine, system, cloudASR, customAPI, inputMethod, output, feedback
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings.defaultValue
        isEnabled = c.value(.isEnabled, default: d.isEnabled)
        trigger = c.value(.trigger, default: d.trigger)
        engine = c.value(.engine, default: d.engine)
        system = c.value(.system, default: d.system)
        if let cloud = try? c.decodeIfPresent(CloudASRSettings.self, forKey: .cloudASR) {
            cloudASR = cloud
        } else if let legacy = try? c.decodeIfPresent(LegacyCustomAPISettings.self, forKey: .customAPI) {
            cloudASR = CloudASRSettings(migratingFrom: legacy)
        } else {
            cloudASR = d.cloudASR
        }
        inputMethod = c.value(.inputMethod, default: d.inputMethod)
        output = c.value(.output, default: d.output)
        feedback = c.value(.feedback, default: d.feedback)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(isEnabled, forKey: .isEnabled)
        try c.encode(trigger, forKey: .trigger)
        try c.encode(engine, forKey: .engine)
        try c.encode(system, forKey: .system)
        try c.encode(cloudASR, forKey: .cloudASR)
        try c.encode(inputMethod, forKey: .inputMethod)
        try c.encode(output, forKey: .output)
        try c.encode(feedback, forKey: .feedback)
    }

    static let defaultValue = AppSettings()
}

public enum EngineKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case system
    case cloudASR
    case inputMethod

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return L10n("engine.system")
        case .cloudASR: return L10n("engine.cloudASR")
        case .inputMethod: return L10n("engine.inputMethod")
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "system": self = .system
        case "cloudASR", "customAPI": self = .cloudASR
        case "inputMethod": self = .inputMethod
        default:
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown EngineKind: \(raw)"))
        }
    }
}

// MARK: - 触发

public enum TriggerSource: String, Codable, CaseIterable, Sendable, Identifiable {
    /// CGEventTap（辅助功能权限）
    case eventTap
    /// IOKit HID 独占耳机设备（输入监控权限）
    case hidSeize

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .eventTap: return L10n("trigger.sourceEventTap")
        case .hidSeize: return L10n("trigger.sourceHidSeize")
        }
    }
}

public struct TriggerSettings: Codable, Equatable, Sendable {
    public var source: TriggerSource = .eventTap
    /// HID 模式下按产品名称匹配耳机（不区分大小写，包含即可；多个用逗号分隔）
    public var hidProductFilter: String = "EarPods"
    public var longPressThresholdMs: Int = 350
    public var releaseDelayMs: Int = 300
    public var maxSessionSeconds: Int = 120
    public var shortPressBehavior: PressStateMachine.ShortPressBehavior = .passThrough
    public var prewarmMicrophone: Bool = true

    public init() {}

    enum CodingKeys: String, CodingKey {
        case source, hidProductFilter, longPressThresholdMs, releaseDelayMs, maxSessionSeconds, shortPressBehavior, prewarmMicrophone
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TriggerSettings()
        source = c.value(.source, default: d.source)
        hidProductFilter = c.value(.hidProductFilter, default: d.hidProductFilter)
        longPressThresholdMs = c.value(.longPressThresholdMs, default: d.longPressThresholdMs)
        releaseDelayMs = c.value(.releaseDelayMs, default: d.releaseDelayMs)
        maxSessionSeconds = c.value(.maxSessionSeconds, default: d.maxSessionSeconds)
        shortPressBehavior = c.value(.shortPressBehavior, default: d.shortPressBehavior)
        prewarmMicrophone = c.value(.prewarmMicrophone, default: d.prewarmMicrophone)
    }

    public static let longPressRange = 150...1500
    public static let releaseDelayRange = 0...3000
    public static let maxSessionRange = 5...600

    public var pressConfig: PressStateMachine.Config {
        PressStateMachine.Config(
            longPressThreshold: Double(longPressThresholdMs.clamped(to: Self.longPressRange)) / 1000,
            releaseDelay: Double(releaseDelayMs.clamped(to: Self.releaseDelayRange)) / 1000,
            maxSessionDuration: Double(maxSessionSeconds.clamped(to: Self.maxSessionRange)),
            shortPressBehavior: shortPressBehavior
        )
    }

    public var hidProductKeywords: [String] {
        hidProductFilter
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
    }

    public func hidProductMatches(_ productName: String?) -> Bool {
        let keywords = hidProductKeywords
        guard !keywords.isEmpty else { return false }
        let name = (productName ?? "").lowercased()
        return keywords.contains { name.contains($0) }
    }
}

// MARK: - 系统识别

public enum SystemRecognitionBackend: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto
    case speechAnalyzer
    case sfSpeech

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return L10n("systemBackend.auto")
        case .speechAnalyzer: return L10n("systemBackend.speechAnalyzer")
        case .sfSpeech: return L10n("systemBackend.sfSpeech")
        }
    }
}

public struct SystemRecognitionSettings: Codable, Equatable, Sendable {
    public var backend: SystemRecognitionBackend = .auto
    public var localeIdentifier: String = "zh-CN"
    public var onDeviceOnly: Bool = false
    public var addsPunctuation: Bool = true
    public var vocabulary: [String] = []

    public init() {}

    enum CodingKeys: String, CodingKey {
        case backend, localeIdentifier, onDeviceOnly, addsPunctuation, vocabulary
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SystemRecognitionSettings()
        backend = c.value(.backend, default: d.backend)
        localeIdentifier = c.value(.localeIdentifier, default: d.localeIdentifier)
        onDeviceOnly = c.value(.onDeviceOnly, default: d.onDeviceOnly)
        addsPunctuation = c.value(.addsPunctuation, default: d.addsPunctuation)
        vocabulary = c.value(.vocabulary, default: d.vocabulary)
    }
}

// MARK: - 云端 ASR（支持流式识别 & 一次识别，支持 Hy ASR 3.0 / Qwen ASR / Whisper / 自定义）

public enum CloudASRMode: String, Codable, CaseIterable, Sendable, Identifiable {
    /// 流式识别：边说边传音频分片、实时在 HUD 展示增量文字
    case streaming
    /// 一次识别：松开按键后整段音频一次性上传返回结果
    case oneShot

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .streaming: return L10n("cloudMode.streaming")
        case .oneShot: return L10n("cloudMode.oneShot")
        }
    }
}

public enum CloudASRProvider: String, Codable, CaseIterable, Sendable, Identifiable {
    /// 腾讯混元 Hy ASR 3.0
    case hyASR
    /// 阿里通义千问 Qwen ASR
    case qwenASR
    /// OpenAI Whisper 及兼容服务（OpenAI / Groq / SiliconFlow / 本地 whisper.cpp）
    case whisper
    /// 完全自定义 API
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hyASR: return L10n("cloudProvider.hyASR")
        case .qwenASR: return L10n("cloudProvider.qwenASR")
        case .whisper: return L10n("cloudProvider.whisper")
        case .custom: return L10n("cloudProvider.custom")
        }
    }

    public var shortName: String {
        switch self {
        case .hyASR: return L10n("cloudProvider.shortHyASR")
        case .qwenASR: return L10n("cloudProvider.shortQwenASR")
        case .whisper: return L10n("cloudProvider.shortWhisper")
        case .custom: return L10n("cloudProvider.shortCustom")
        }
    }
}

/// 单个云端服务商的端点与模型配置（所有字段均可由用户自由修改）
public struct ProviderEndpointConfig: Codable, Equatable, Sendable {
    public var streamingURL: String
    public var oneShotURL: String
    public var streamingModel: String
    public var oneShotModel: String

    public init(streamingURL: String, oneShotURL: String, streamingModel: String, oneShotModel: String) {
        self.streamingURL = streamingURL
        self.oneShotURL = oneShotURL
        self.streamingModel = streamingModel
        self.oneShotModel = oneShotModel
    }

    public static func defaults(for provider: CloudASRProvider) -> ProviderEndpointConfig {
        switch provider {
        case .hyASR:
            return ProviderEndpointConfig(
                streamingURL: "wss://asr.cloud.tencent.com/asr/v2/{appid}",
                oneShotURL: "https://asr.tencentcloudapi.com",
                streamingModel: "Hy-ASR",
                oneShotModel: "Hy-ASR"
            )
        case .qwenASR:
            return ProviderEndpointConfig(
                streamingURL: "wss://dashscope.aliyuncs.com/api-ws/v1/realtime",
                oneShotURL: "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions",
                streamingModel: "qwen3-asr-flash-realtime",
                oneShotModel: "qwen3-asr-flash"
            )
        case .whisper:
            return ProviderEndpointConfig(
                streamingURL: "wss://api.openai.com/v1/realtime?intent=transcription",
                oneShotURL: "https://api.openai.com/v1/audio/transcriptions",
                streamingModel: "gpt-4o-mini-transcribe",
                oneShotModel: "whisper-1"
            )
        case .custom:
            return ProviderEndpointConfig(
                streamingURL: "wss://api.openai.com/v1/realtime?intent=transcription",
                oneShotURL: "https://api.openai.com/v1/audio/transcriptions",
                streamingModel: "whisper-1",
                oneShotModel: "whisper-1"
            )
        }
    }
}

/// Hy ASR 3.0 鉴权模式
public enum HyASRAuthMode: String, Codable, CaseIterable, Sendable, Identifiable {
    /// 腾讯云原生签名（AppID + SecretId + SecretKey）
    case tencentSignature
    /// 自定义代理网关（使用单一 API Key Bearer 鉴权）
    case apiKeyGateway

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .tencentSignature: return L10n("hyAuthMode.tencentSignature")
        case .apiKeyGateway: return L10n("hyAuthMode.apiKeyGateway")
        }
    }
}

public struct CloudASRSettings: Codable, Equatable, Sendable {
    public var provider: CloudASRProvider = .hyASR
    public var mode: CloudASRMode = .streaming

    // 各服务商独立保留自定义 URL 和模型，切换服务商不丢配置
    public var hyConfig: ProviderEndpointConfig = .defaults(for: .hyASR)
    public var qwenConfig: ProviderEndpointConfig = .defaults(for: .qwenASR)
    public var whisperConfig: ProviderEndpointConfig = .defaults(for: .whisper)
    public var customConfig: ProviderEndpointConfig = .defaults(for: .custom)

    // Hy ASR 3.0 附加字段（SecretId / SecretKey 保存在钥匙串，AppID 非敏感可持久化）
    public var hyAuthMode: HyASRAuthMode = .tencentSignature
    public var hyAppID: String = ""

    // 通用识别参数
    public var language: String = "zh"
    public var prompt: String = ""
    public var enableITN: Bool = true
    public var timeoutSeconds: Int = 30

    // 自定义 / Whisper 高级 HTTP 字段
    public var responseTextPath: String = "text"
    public var authHeaderName: String = "Authorization"
    public var authValuePrefix: String = "Bearer "

    public init() {}

    init(migratingFrom legacy: LegacyCustomAPISettings) {
        self.provider = .whisper
        self.mode = .oneShot
        self.whisperConfig.oneShotURL = legacy.endpoint
        self.whisperConfig.oneShotModel = legacy.model
        self.language = legacy.language
        self.prompt = legacy.prompt
        self.responseTextPath = legacy.responseTextPath
        self.authHeaderName = legacy.authHeaderName
        self.authValuePrefix = legacy.authValuePrefix
        self.timeoutSeconds = legacy.timeoutSeconds
    }

    enum CodingKeys: String, CodingKey {
        case provider, mode, hyConfig, qwenConfig, whisperConfig, customConfig
        case hyAuthMode, hyAppID, language, prompt, enableITN, timeoutSeconds
        case responseTextPath, authHeaderName, authValuePrefix
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CloudASRSettings()
        provider = c.value(.provider, default: d.provider)
        mode = c.value(.mode, default: d.mode)
        hyConfig = c.value(.hyConfig, default: d.hyConfig)
        qwenConfig = c.value(.qwenConfig, default: d.qwenConfig)
        whisperConfig = c.value(.whisperConfig, default: d.whisperConfig)
        customConfig = c.value(.customConfig, default: d.customConfig)
        hyAuthMode = c.value(.hyAuthMode, default: d.hyAuthMode)
        hyAppID = c.value(.hyAppID, default: d.hyAppID)
        language = c.value(.language, default: d.language)
        prompt = c.value(.prompt, default: d.prompt)
        enableITN = c.value(.enableITN, default: d.enableITN)
        timeoutSeconds = c.value(.timeoutSeconds, default: d.timeoutSeconds)
        responseTextPath = c.value(.responseTextPath, default: d.responseTextPath)
        authHeaderName = c.value(.authHeaderName, default: d.authHeaderName)
        authValuePrefix = c.value(.authValuePrefix, default: d.authValuePrefix)
    }

    public func endpointConfig(for p: CloudASRProvider) -> ProviderEndpointConfig {
        switch p {
        case .hyASR: return hyConfig
        case .qwenASR: return qwenConfig
        case .whisper: return whisperConfig
        case .custom: return customConfig
        }
    }

    public mutating func setEndpointConfig(_ cfg: ProviderEndpointConfig, for p: CloudASRProvider) {
        switch p {
        case .hyASR: hyConfig = cfg
        case .qwenASR: qwenConfig = cfg
        case .whisper: whisperConfig = cfg
        case .custom: customConfig = cfg
        }
    }

    public var activeEndpointConfig: ProviderEndpointConfig {
        get { endpointConfig(for: provider) }
        set { setEndpointConfig(newValue, for: provider) }
    }

    public var activeURL: String {
        get { mode == .streaming ? activeEndpointConfig.streamingURL : activeEndpointConfig.oneShotURL }
        set {
            var cfg = activeEndpointConfig
            if mode == .streaming {
                cfg.streamingURL = newValue
            } else {
                cfg.oneShotURL = newValue
            }
            activeEndpointConfig = cfg
        }
    }

    public var activeModel: String {
        get { mode == .streaming ? activeEndpointConfig.streamingModel : activeEndpointConfig.oneShotModel }
        set {
            var cfg = activeEndpointConfig
            if mode == .streaming {
                cfg.streamingModel = newValue
            } else {
                cfg.oneShotModel = newValue
            }
            activeEndpointConfig = cfg
        }
    }

    public mutating func resetActiveProviderDefaults() {
        setEndpointConfig(.defaults(for: provider), for: provider)
    }
}

/// 兼容 v1.0 旧版配置文件读取
struct LegacyCustomAPISettings: Codable {
    var endpoint: String = "https://api.openai.com/v1/audio/transcriptions"
    var model: String = "whisper-1"
    var language: String = "zh"
    var prompt: String = ""
    var responseTextPath: String = "text"
    var authHeaderName: String = "Authorization"
    var authValuePrefix: String = "Bearer "
    var timeoutSeconds: Int = 30

    init() {}

    enum CodingKeys: String, CodingKey {
        case endpoint, model, language, prompt, responseTextPath, authHeaderName, authValuePrefix, timeoutSeconds
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LegacyCustomAPISettings()
        endpoint = c.value(.endpoint, default: d.endpoint)
        model = c.value(.model, default: d.model)
        language = c.value(.language, default: d.language)
        prompt = c.value(.prompt, default: d.prompt)
        responseTextPath = c.value(.responseTextPath, default: d.responseTextPath)
        authHeaderName = c.value(.authHeaderName, default: d.authHeaderName)
        authValuePrefix = c.value(.authValuePrefix, default: d.authValuePrefix)
        timeoutSeconds = c.value(.timeoutSeconds, default: d.timeoutSeconds)
    }
}

// MARK: - 输入法绑定

public enum InputMethodTriggerMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case hold
    case toggle

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hold: return L10n("inputMethodMode.hold")
        case .toggle: return L10n("inputMethodMode.toggle")
        }
    }
}

public struct InputMethodBindingSettings: Codable, Equatable, Sendable {
    public var switchInputSource: Bool = false
    public var inputSourceID: String = ""
    public var trigger: KeyCombo = KeyCombo(keyCode: KeyCombo.Key.function)
    public var mode: InputMethodTriggerMode = .hold
    public var tapCount: Int = 1
    public var tapIntervalMs: Int = 80
    public var startDelayMs: Int = 150
    public var restoreInputSource: Bool = false
    public var restoreDelayMs: Int = 1500

    public init() {}

    enum CodingKeys: String, CodingKey {
        case switchInputSource, inputSourceID, trigger, mode, tapCount, tapIntervalMs, startDelayMs, restoreInputSource, restoreDelayMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = InputMethodBindingSettings()
        switchInputSource = c.value(.switchInputSource, default: d.switchInputSource)
        inputSourceID = c.value(.inputSourceID, default: d.inputSourceID)
        trigger = c.value(.trigger, default: d.trigger)
        mode = c.value(.mode, default: d.mode)
        tapCount = c.value(.tapCount, default: d.tapCount)
        tapIntervalMs = c.value(.tapIntervalMs, default: d.tapIntervalMs)
        startDelayMs = c.value(.startDelayMs, default: d.startDelayMs)
        restoreInputSource = c.value(.restoreInputSource, default: d.restoreInputSource)
        restoreDelayMs = c.value(.restoreDelayMs, default: d.restoreDelayMs)
    }
}

public struct InputMethodPreset: Identifiable, Sendable {
    public var id: String
    public var name: String
    public var note: String
    public var inputSourceKeyword: String?
    public var trigger: KeyCombo
    public var mode: InputMethodTriggerMode
    public var tapCount: Int

    public static var all: [InputMethodPreset] {
        [
            InputMethodPreset(
                id: "wetype",
                name: L10n("preset.wetypeName"),
                note: L10n("preset.wetypeNote"),
                inputSourceKeyword: "wetype",
                trigger: KeyCombo(keyCode: KeyCombo.Key.function),
                mode: .hold,
                tapCount: 1
            ),
            InputMethodPreset(
                id: "dictation-ctrl2",
                name: L10n("preset.dictationName"),
                note: L10n("preset.dictationNote"),
                inputSourceKeyword: nil,
                trigger: KeyCombo(keyCode: KeyCombo.Key.control),
                mode: .toggle,
                tapCount: 2
            ),
            InputMethodPreset(
                id: "custom-hold-right-option",
                name: L10n("preset.rightOptionName"),
                note: L10n("preset.rightOptionNote"),
                inputSourceKeyword: nil,
                trigger: KeyCombo(keyCode: KeyCombo.Key.rightOption),
                mode: .hold,
                tapCount: 1
            ),
        ]
    }
}

// MARK: - 输出

public enum InsertionMethod: String, Codable, CaseIterable, Sendable, Identifiable {
    case paste
    case accessibility
    case typing

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .paste: return L10n("insertionMethod.paste")
        case .accessibility: return L10n("insertionMethod.accessibility")
        case .typing: return L10n("insertionMethod.typing")
        }
    }
}

public struct OutputSettings: Codable, Equatable, Sendable {
    public var method: InsertionMethod = .paste
    public var clipboardRestoreDelayMs: Int = 500
    public var trimTrailingPunctuation: Bool = false
    public var pressReturnAfterInsert: Bool = false

    public init() {}

    enum CodingKeys: String, CodingKey {
        case method, clipboardRestoreDelayMs, trimTrailingPunctuation, pressReturnAfterInsert
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = OutputSettings()
        method = c.value(.method, default: d.method)
        clipboardRestoreDelayMs = c.value(.clipboardRestoreDelayMs, default: d.clipboardRestoreDelayMs)
        trimTrailingPunctuation = c.value(.trimTrailingPunctuation, default: d.trimTrailingPunctuation)
        pressReturnAfterInsert = c.value(.pressReturnAfterInsert, default: d.pressReturnAfterInsert)
    }
}

// MARK: - 反馈

public struct FeedbackSettings: Codable, Equatable, Sendable {
    public var playSounds: Bool = true
    public var showHUD: Bool = true

    public init() {}

    enum CodingKeys: String, CodingKey {
        case playSounds, showHUD
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = FeedbackSettings()
        playSounds = c.value(.playSounds, default: d.playSounds)
        showHUD = c.value(.showHUD, default: d.showHUD)
    }
}

// MARK: - 工具

extension Comparable {
    public func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
