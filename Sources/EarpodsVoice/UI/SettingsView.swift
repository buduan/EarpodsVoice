import AppKit
import EarpodsCore
import Speech
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case recognition
    case output
    case permissions
    case diagnostics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "通用与触发"
        case .recognition: return "语音识别"
        case .output: return "文本输出"
        case .permissions: return "权限管理"
        case .diagnostics: return "诊断日志"
        }
    }

    var icon: String {
        switch self {
        case .general: return "earpods"
        case .recognition: return "waveform.badge.mic"
        case .output: return "text.cursor"
        case .permissions: return "lock.shield"
        case .diagnostics: return "stethoscope"
        }
    }

    var badgeColor: Color {
        switch self {
        case .general: return .blue
        case .recognition: return .indigo
        case .output: return .purple
        case .permissions: return .orange
        case .diagnostics: return .green
        }
    }

    static var coreTabs: [SettingsTab] { [.general, .recognition, .output] }
    static var systemTabs: [SettingsTab] { [.permissions, .diagnostics] }
}

struct SettingsView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var controller: AppController
    @ObservedObject var navigation: SettingsNavigationModel
    @ObservedObject private var log = DiagnosticsLog.shared

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(
                get: { Optional(navigation.selectedTab) },
                set: { if let v = $0 { navigation.selectedTab = v } }
            )) {
                Section("核心设置") {
                    ForEach(SettingsTab.coreTabs) { tab in
                        sidebarRow(for: tab)
                            .tag(tab)
                    }
                }

                Section("系统与运维") {
                    ForEach(SettingsTab.systemTabs) { tab in
                        sidebarRow(for: tab)
                            .tag(tab)
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 200, ideal: 215, max: 245)
        } detail: {
            detailContent
                .navigationTitle(navigation.selectedTab.title)
                .toolbar {
                    ToolbarItem(placement: .automatic) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(statusDotColor)
                                .frame(width: 7, height: 7)
                            Text(controller.captureStatusSummary)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 6)
                    }

                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            controller.toggleManualTestSession()
                        } label: {
                            Label(
                                controller.isManualTesting ? "停止测试" : "测试录音",
                                systemImage: controller.isManualTesting ? "stop.fill" : "mic.fill"
                            )
                        }
                        .tint(controller.isManualTesting ? .red : nil)
                        .help(controller.isManualTesting ? "松开模拟中间键并结束测试录音" : "无需耳机按键，直接模拟按住中间键测试语音识别")
                    }
                }
        }
        .navigationSplitViewStyle(.balanced)
    }

    private func sidebarRow(for tab: SettingsTab) -> some View {
        HStack(spacing: 9) {
            SidebarIconBadge(systemImage: tab.icon, color: tab.badgeColor)
            Text(tab.title)
                .lineLimit(1)
            Spacer(minLength: 4)
            if tab == .permissions && !Permissions.isAccessibilityTrusted {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 7, height: 7)
                    .help("需要辅助功能权限")
            } else if tab == .diagnostics && log.lastError != nil {
                Circle()
                    .fill(Color.red)
                    .frame(width: 7, height: 7)
                    .help("有最近错误日志")
            }
        }
    }

    private var statusDotColor: Color {
        if !store.settings.isEnabled { return .secondary }
        switch controller.activityState {
        case .listening: return .red
        case .recognizing: return .orange
        case .idle: return controller.isTapActive ? .green : .orange
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch navigation.selectedTab {
        case .general:
            GeneralSettingsTab(store: store, controller: controller)
        case .recognition:
            RecognitionSettingsTab(store: store)
        case .output:
            OutputSettingsTab(store: store)
        case .permissions:
            PermissionsSettingsTab(controller: controller)
        case .diagnostics:
            DiagnosticsSettingsTab(controller: controller)
        }
    }
}

// MARK: - 1. 通用与触发

private struct GeneralSettingsTab: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var controller: AppController
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var connectedHIDDevices: [String] = []

    var body: some View {
        Form {
            Section("运行状态") {
                Toggle(isOn: $store.settings.isEnabled) {
                    Text("启用 EarPods 中间键接管")
                    Text("长按耳机线控中间键触发语音识别，短按仍保留原有控制行为。")
                }

                Picker("当前语音引擎", selection: $store.settings.engine) {
                    ForEach(EngineKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }

                Toggle(isOn: $launchAtLogin) {
                    Text("开机自动启动")
                    Text("登录 macOS 时自动在菜单栏运行 EarpodsVoice。")
                }
                .onChange(of: launchAtLogin) { _, newValue in
                    LaunchAtLogin.set(newValue)
                    launchAtLogin = LaunchAtLogin.isEnabled
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("长按判定阈值") {
                        Text("\(store.settings.trigger.longPressThresholdMs) ms")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(store.settings.trigger.longPressThresholdMs) },
                            set: { store.settings.trigger.longPressThresholdMs = Int($0.rounded() / 25) * 25 }
                        ),
                        in: 150...1500
                    )
                    Text("按住超过该时间开始语音识别；短于该时间按「短按中间键行为」处理。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("松开结束延迟") {
                        Text("\(store.settings.trigger.releaseDelayMs) ms")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(store.settings.trigger.releaseDelayMs) },
                            set: { store.settings.trigger.releaseDelayMs = Int($0.rounded() / 50) * 50 }
                        ),
                        in: 0...3000
                    )
                    Text("松开按钮后继续收录句尾的等待时长；延迟期内再次按下将无缝继续同一段录音。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Picker("短按中间键行为", selection: $store.settings.trigger.shortPressBehavior) {
                    Text("保留系统默认（播放 / 暂停）").tag(PressStateMachine.ShortPressBehavior.passThrough)
                    Text("忽略短按").tag(PressStateMachine.ShortPressBehavior.ignore)
                }

                Stepper(
                    value: $store.settings.trigger.maxSessionSeconds,
                    in: 10...600,
                    step: 10
                ) {
                    LabeledContent("单次最长录音时长") {
                        Text("\(store.settings.trigger.maxSessionSeconds) 秒")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: $store.settings.trigger.prewarmMicrophone) {
                    Text("按下瞬间预热麦克风")
                    Text("在长按判定完成前提前缓存音频，避免丢失开头第一个字。")
                }
            } header: {
                Text("长按与松开延迟阈值")
            }

            Section {
                Picker("接管方式", selection: $store.settings.trigger.source) {
                    ForEach(TriggerSource.allCases) { src in
                        Text(src.displayName).tag(src)
                    }
                }

                if store.settings.trigger.source == .hidSeize {
                    TextField(
                        "耳机设备名称匹配",
                        text: $store.settings.trigger.hidProductFilter,
                        prompt: Text("多个关键词用逗号分隔，如 EarPods, USB-C")
                    )

                    LabeledContent("已检测到的媒体控制设备") {
                        HStack(spacing: 8) {
                            Text(connectedHIDDevices.isEmpty ? "无" : connectedHIDDevices.joined(separator: "、"))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Button("刷新") {
                                connectedHIDDevices = HIDHeadsetSource.connectedConsumerDeviceNames()
                            }
                            .controlSize(.small)
                        }
                    }
                }
            } header: {
                Text("按键接管方式")
            } footer: {
                Text(store.settings.trigger.source == .eventTap
                     ? "事件拦截模式通过 macOS 辅助功能 API 全局接管播放/暂停键（键盘 F8 也会同样触发）。"
                     : "HID 独占模式仅拦截匹配的耳机硬件媒体键，不影响键盘 F8。")
            }

            Section("提示与反馈") {
                Toggle(isOn: $store.settings.feedback.showHUD) {
                    Text("显示屏幕底部状态浮窗 (HUD)")
                    Text("录音及识别过程中在屏幕底部显示悬浮状态胶囊与实时文本预览。")
                }
                Toggle("播放开始 / 结束提示音", isOn: $store.settings.feedback.playSounds)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            launchAtLogin = LaunchAtLogin.isEnabled
            connectedHIDDevices = HIDHeadsetSource.connectedConsumerDeviceNames()
        }
    }
}

// MARK: - 2. 语音识别（云端 ASR 流式/一次识别 + 系统识别）

private struct RecognitionSettingsTab: View {
    @ObservedObject var store: SettingsStore
    @State private var apiKeyDraft: String = ""
    @State private var secretIDDraft: String = ""
    @State private var secretKeyDraft: String = ""
    @State private var vocabText: String = ""
    @State private var supportedLocales: [String] = ["zh-CN", "zh-TW", "zh-HK", "en-US", "ja-JP", "ko-KR"]

    private var provider: CloudASRProvider { store.settings.cloudASR.provider }
    private var mode: CloudASRMode { store.settings.cloudASR.mode }

    var body: some View {
        Form {
            Section("当前识别引擎") {
                HStack(spacing: 10) {
                    SelectableTile(
                        title: "系统语音识别",
                        subtitle: "Apple 原生引擎，低延迟且支持离线",
                        systemImage: "apple.logo",
                        isSelected: store.settings.engine == .system
                    ) {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            store.settings.engine = .system
                        }
                    }

                    SelectableTile(
                        title: "云端 ASR 服务",
                        subtitle: "Hy ASR 3.0 / Qwen / Whisper",
                        systemImage: "cloud.fill",
                        isSelected: store.settings.engine == .cloudASR,
                        badge: mode == .streaming ? "流式" : "一次"
                    ) {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            store.settings.engine = .cloudASR
                        }
                    }

                    SelectableTile(
                        title: "输入法绑定",
                        subtitle: "联动微信输入法等快捷键上屏",
                        systemImage: "keyboard",
                        isSelected: store.settings.engine == .inputMethod
                    ) {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            store.settings.engine = .inputMethod
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }

            switch store.settings.engine {
            case .cloudASR:
                cloudASRSections
            case .system:
                systemRecognitionSection
            case .inputMethod:
                InputMethodConfigSections(store: store)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            apiKeyDraft = store.apiKey(for: provider)
            secretIDDraft = store.tencentSecretID
            secretKeyDraft = store.tencentSecretKey
            vocabText = store.settings.system.vocabulary.joined(separator: ", ")
            loadLocales()
        }
    }

    @ViewBuilder
    private var cloudASRSections: some View {
        Section {
            Picker("ASR 服务商", selection: $store.settings.cloudASR.provider) {
                ForEach(CloudASRProvider.allCases) { p in
                    Text(p.displayName).tag(p)
                }
            }
            .onChange(of: store.settings.cloudASR.provider) { _, newProvider in
                apiKeyDraft = store.apiKey(for: newProvider)
            }

            Picker("识别模式", selection: $store.settings.cloudASR.mode) {
                ForEach(CloudASRMode.allCases) { m in
                    Text(m.displayName).tag(m)
                }
            }
            .pickerStyle(.radioGroup)
            .horizontalRadioGroupLayout()

            providerQuickTemplates

            TextField(
                mode == .streaming ? "流式 API URL" : "一次识别 API URL",
                text: Binding(
                    get: { store.settings.cloudASR.activeURL },
                    set: { store.settings.cloudASR.activeURL = $0 }
                ),
                prompt: Text(mode == .streaming ? "wss:// 或 https://" : "https://")
            )

            TextField(
                mode == .streaming ? "流式模型 / 引擎名" : "一次识别模型 / 引擎名",
                text: Binding(
                    get: { store.settings.cloudASR.activeModel },
                    set: { store.settings.cloudASR.activeModel = $0 }
                ),
                prompt: Text("输入模型或引擎标识")
            )

            LabeledContent("恢复默认端点") {
                Button("恢复默认 URL 与模型") {
                    store.settings.cloudASR.resetActiveProviderDefaults()
                }
                .controlSize(.small)
            }
        } header: {
            Text("云端 ASR 服务")
        } footer: {
            Text(providerFooterText)
        }

        Section {
            credentialsFields
        } header: {
            Text("云端凭据与鉴权")
        } footer: {
            Text("所有 API Key 与 Secret 均加密存储在当前用户的 macOS 钥匙串中，不会写入明文配置文件。")
        }

        Section("云端识别参数") {
            TextField(
                "识别语言",
                text: $store.settings.cloudASR.language,
                prompt: Text("如 zh / en，留空自动识别")
            )

            TextField(
                "上下文提示词 / 热词",
                text: $store.settings.cloudASR.prompt,
                prompt: Text("可选，输入专有名词或上下文提示")
            )

            Stepper(
                value: $store.settings.cloudASR.timeoutSeconds,
                in: 5...180,
                step: 5
            ) {
                LabeledContent("请求超时时间") {
                    Text("\(store.settings.cloudASR.timeoutSeconds) 秒")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            if provider == .qwenASR {
                Toggle(isOn: $store.settings.cloudASR.enableITN) {
                    Text("开启逆文本标准化 (ITN)")
                    Text("自动将口语数字、日期格式化为标准数字。")
                }
            }

            if provider == .custom || provider == .whisper || (provider == .hyASR && store.settings.cloudASR.hyAuthMode == .apiKeyGateway) {
                DisclosureGroup("自定义鉴权头与返回 JSON 路径") {
                    TextField(
                        "返回 JSON 文本路径",
                        text: $store.settings.cloudASR.responseTextPath,
                        prompt: Text("如 text / result.text")
                    )
                    TextField(
                        "鉴权 Header 名",
                        text: $store.settings.cloudASR.authHeaderName,
                        prompt: Text("Authorization")
                    )
                    TextField(
                        "鉴权值前缀",
                        text: $store.settings.cloudASR.authValuePrefix,
                        prompt: Text("Bearer ")
                    )
                }
            }
        }
    }

    private var systemRecognitionSection: some View {
        Section("系统原生语音识别 (Apple Speech)") {
            Picker("识别后端", selection: $store.settings.system.backend) {
                ForEach(SystemRecognitionBackend.allCases) { b in
                    Text(b.displayName).tag(b)
                }
            }

            Picker("识别语言", selection: $store.settings.system.localeIdentifier) {
                ForEach(supportedLocales, id: \.self) { id in
                    Text("\(Locale.current.localizedString(forIdentifier: id) ?? id) (\(id))")
                        .tag(id)
                }
            }

            Toggle("自动添加标点符号", isOn: $store.settings.system.addsPunctuation)

            Toggle(isOn: $store.settings.system.onDeviceOnly) {
                Text("仅设备端离线识别")
                Text("不联网，依赖系统已下载的离线语音模型。")
            }

            TextField(
                "系统识别热词",
                text: $vocabText,
                prompt: Text("逗号分隔，如 EarPods, SwiftUI")
            )
            .onChange(of: vocabText) { _, newValue in
                store.settings.system.vocabulary = newValue
                    .split(whereSeparator: { $0 == "," || $0 == "，" })
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
            }
        }
    }

    private var providerFooterText: String {
        switch provider {
        case .hyASR:
            return mode == .streaming
                ? "Hy ASR 3.0 流式采用实时 WebSocket 传输 16kHz PCM 分片，引擎参数默认 Hy-ASR。"
                : "Hy ASR 3.0 一次识别通过 SentenceRecognition 接口上传整段 WAV 并返回转写结果。"
        case .qwenASR:
            return mode == .streaming
                ? "Qwen ASR 流式通过百炼 Realtime WebSocket 实时推送音频并增量出字。"
                : "Qwen ASR 一次识别通过兼容 Chat Completions 接口上传音频返回结果。"
        case .whisper:
            return mode == .streaming
                ? "Whisper 流式支持 OpenAI Realtime WebSocket (wss://) 或 Multipart SSE (https://)。"
                : "Whisper 一次识别通过标准 /v1/audio/transcriptions Multipart 接口上传 WAV。"
        case .custom:
            return "流式 URL 若为 wss:// 按 Realtime WebSocket 推流；若为 https:// 按 Multipart stream=true 解析 SSE 事件流。"
        }
    }

    @ViewBuilder
    private var providerQuickTemplates: some View {
        switch provider {
        case .qwenASR:
            LabeledContent("地域节点") {
                HStack(spacing: 6) {
                    Button("中国大陆（北京）") {
                        store.settings.cloudASR.qwenConfig.streamingURL = "wss://dashscope.aliyuncs.com/api-ws/v1/realtime"
                        store.settings.cloudASR.qwenConfig.oneShotURL = "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions"
                    }
                    Button("国际（新加坡）") {
                        store.settings.cloudASR.qwenConfig.streamingURL = "wss://dashscope-intl.aliyuncs.com/api-ws/v1/realtime"
                        store.settings.cloudASR.qwenConfig.oneShotURL = "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/chat/completions"
                    }
                }
                .controlSize(.small)
            }

        case .whisper:
            LabeledContent("服务模板") {
                HStack(spacing: 6) {
                    Button("OpenAI") {
                        store.settings.cloudASR.whisperConfig = .defaults(for: .whisper)
                    }
                    Button("Groq") {
                        store.settings.cloudASR.whisperConfig.oneShotURL = "https://api.groq.com/openai/v1/audio/transcriptions"
                        store.settings.cloudASR.whisperConfig.streamingURL = "https://api.groq.com/openai/v1/audio/transcriptions"
                        store.settings.cloudASR.whisperConfig.oneShotModel = "whisper-large-v3-turbo"
                        store.settings.cloudASR.whisperConfig.streamingModel = "whisper-large-v3-turbo"
                    }
                    Button("SiliconFlow") {
                        store.settings.cloudASR.whisperConfig.oneShotURL = "https://api.siliconflow.cn/v1/audio/transcriptions"
                        store.settings.cloudASR.whisperConfig.streamingURL = "https://api.siliconflow.cn/v1/audio/transcriptions"
                        store.settings.cloudASR.whisperConfig.oneShotModel = "FunAudioLLM/SenseVoiceSmall"
                        store.settings.cloudASR.whisperConfig.streamingModel = "FunAudioLLM/SenseVoiceSmall"
                    }
                    Button("本地 whisper.cpp") {
                        store.settings.cloudASR.whisperConfig.oneShotURL = "http://127.0.0.1:8080/inference"
                        store.settings.cloudASR.whisperConfig.streamingURL = "http://127.0.0.1:8080/inference"
                        store.settings.cloudASR.whisperConfig.oneShotModel = ""
                        store.settings.cloudASR.whisperConfig.streamingModel = ""
                    }
                }
                .controlSize(.small)
            }

        case .hyASR, .custom:
            EmptyView()
        }
    }

    @ViewBuilder
    private var credentialsFields: some View {
        if provider == .hyASR {
            Picker("鉴权方式", selection: $store.settings.cloudASR.hyAuthMode) {
                ForEach(HyASRAuthMode.allCases) { auth in
                    Text(auth.displayName).tag(auth)
                }
            }

            if store.settings.cloudASR.hyAuthMode == .tencentSignature {
                TextField("腾讯云 AppID", text: $store.settings.cloudASR.hyAppID, prompt: Text("流式 URL 含 {appid} 时必填"))
                TextField("SecretId", text: $secretIDDraft, prompt: Text("输入腾讯云 SecretId"))
                    .onChange(of: secretIDDraft) { _, val in
                        store.tencentSecretID = val
                    }
                SecureField("SecretKey", text: $secretKeyDraft, prompt: Text("输入腾讯云 SecretKey"))
                    .onChange(of: secretKeyDraft) { _, val in
                        store.tencentSecretKey = val
                    }
            } else {
                TextField("AppID（可选）", text: $store.settings.cloudASR.hyAppID, prompt: Text("用于替换 URL 中的 {appid}"))
                SecureField("网关 API Key", text: $apiKeyDraft, prompt: Text("输入 API Key"))
                    .onChange(of: apiKeyDraft) { _, val in
                        store.setAPIKey(val, for: .hyASR)
                    }
            }
        } else {
            SecureField("\(provider.shortName) API Key", text: $apiKeyDraft, prompt: Text("sk-…"))
                .onChange(of: apiKeyDraft) { _, val in
                    store.setAPIKey(val, for: provider)
                }
        }
    }

    private func loadLocales() {
        let ids = SFSpeechRecognizer.supportedLocales().map(\.identifier).sorted()
        if !ids.isEmpty {
            var merged = ids
            if !merged.contains(store.settings.system.localeIdentifier) {
                merged.insert(store.settings.system.localeIdentifier, at: 0)
            }
            supportedLocales = merged
        }
    }
}

// MARK: - 3. 输入法绑定配置（在语音识别页按引擎动态展示）

private struct InputMethodConfigSections: View {
    @ObservedObject var store: SettingsStore
    @State private var sources: [InputSourceManager.Source] = []

    var body: some View {
        Group {
            Section("快捷键触发规则") {
                LabeledContent("语音触发快捷键") {
                    KeyComboRecorder(combo: $store.settings.inputMethod.trigger)
                }

                Picker("触发模式", selection: $store.settings.inputMethod.mode) {
                    ForEach(InputMethodTriggerMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                if store.settings.inputMethod.mode == .toggle {
                    Stepper(value: $store.settings.inputMethod.tapCount, in: 1...3) {
                        LabeledContent("每次触发连按次数") {
                            Text("\(store.settings.inputMethod.tapCount) 次")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }

                    Stepper(value: $store.settings.inputMethod.tapIntervalMs, in: 30...300, step: 10) {
                        LabeledContent("连按间隔") {
                            Text("\(store.settings.inputMethod.tapIntervalMs) ms")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section("自动切换输入法（可选）") {
                Toggle("开始语音前自动切换到指定输入法", isOn: $store.settings.inputMethod.switchInputSource)

                if store.settings.inputMethod.switchInputSource {
                    HStack {
                        Picker("目标输入法", selection: $store.settings.inputMethod.inputSourceID) {
                            Text("请选择输入法…").tag("")
                            ForEach(sources) { src in
                                Text("\(src.name) (\(src.id))").tag(src.id)
                            }
                        }
                        Button("刷新") {
                            sources = InputSourceManager.availableSources()
                        }
                        .controlSize(.small)
                    }

                    Stepper(value: $store.settings.inputMethod.startDelayMs, in: 0...1000, step: 25) {
                        LabeledContent("切换输入法后等待") {
                            Text("\(store.settings.inputMethod.startDelayMs) ms")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle("识别结束后自动恢复原输入法", isOn: $store.settings.inputMethod.restoreInputSource)

                    if store.settings.inputMethod.restoreInputSource {
                        Stepper(value: $store.settings.inputMethod.restoreDelayMs, in: 200...5000, step: 100) {
                            LabeledContent("结束后延迟恢复") {
                                Text("\(store.settings.inputMethod.restoreDelayMs) ms")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .onAppear {
            sources = InputSourceManager.availableSources()
        }
    }
}

// MARK: - 4. 文本输出

private struct OutputSettingsTab: View {
    @ObservedObject var store: SettingsStore

    var body: some View {
        Form {
            Section {
                Picker("插入方式", selection: $store.settings.output.method) {
                    ForEach(InsertionMethod.allCases) { m in
                        Text(m.displayName).tag(m)
                    }
                }

                if store.settings.output.method != .typing {
                    Stepper(
                        value: $store.settings.output.clipboardRestoreDelayMs,
                        in: 150...2000,
                        step: 50
                    ) {
                        LabeledContent("恢复原剪贴板延迟") {
                            Text("\(store.settings.output.clipboardRestoreDelayMs) ms")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("文本插入方式")
            } footer: {
                Text("适用于系统原生语音识别与云端 ASR 服务。通过剪贴板粘贴时会自动备份原有剪贴板内容，并在粘贴完成后恢复。")
            }

            Section("文本后处理") {
                Toggle(isOn: $store.settings.output.trimTrailingPunctuation) {
                    Text("去除句末标点符号")
                    Text("自动移除识别结果末尾的句号、逗号等标点。")
                }
                Toggle(isOn: $store.settings.output.pressReturnAfterInsert) {
                    Text("插入文字后自动按下回车键 (↩)")
                    Text("适合在聊天窗口或命令行中说完即发送。")
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 5. 权限管理

private struct PermissionsSettingsTab: View {
    @ObservedObject var controller: AppController
    @State private var statuses: [Permissions.Kind: Permissions.Status] = [:]
    private let refreshTimer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section("macOS 系统权限状态") {
                ForEach(Permissions.Kind.allCases) { kind in
                    let st = statuses[kind] ?? .notDetermined
                    HStack(alignment: .center, spacing: 12) {
                        statusIcon(for: st)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(kind.displayName)
                            Text(kind.purpose)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(st.displayName)
                            .font(.callout)
                            .foregroundStyle(st == .granted ? Color.secondary : Color.orange)

                        if st != .granted {
                            Button("授权 / 打开设置") {
                                Task {
                                    _ = await Permissions.request(kind)
                                    refresh()
                                    controller.reinstallCaptureSource()
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        } else {
                            Button("打开设置") {
                                Permissions.openSettings(kind)
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Section {
                LabeledContent("按键接管服务") {
                    Button("重新尝试挂载接管") {
                        controller.reinstallCaptureSource()
                        refresh()
                    }
                    .controlSize(.small)
                }
            } header: {
                Text("维护")
            } footer: {
                Text("若重新编译了应用且使用的是临时 (ad-hoc) 签名，macOS 会将其视为新程序，需在「系统设置 › 隐私与安全性 › 辅助功能」中删除旧条目并重新勾选。")
            }
        }
        .formStyle(.grouped)
        .onAppear { refresh() }
        .onReceive(refreshTimer) { _ in refresh() }
    }

    private func refresh() {
        for kind in Permissions.Kind.allCases {
            statuses[kind] = Permissions.status(kind)
        }
    }

    @ViewBuilder
    private func statusIcon(for status: Permissions.Status) -> some View {
        switch status {
        case .granted:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .denied:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        case .notDetermined:
            Image(systemName: "questionmark.circle.fill")
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - 6. 诊断日志

private struct DiagnosticsSettingsTab: View {
    @ObservedObject var controller: AppController
    @ObservedObject private var log = DiagnosticsLog.shared
    @State private var filter: LogFilter = .all

    private enum LogFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case events = "按键事件"
        case issues = "警告与错误"
        var id: String { rawValue }
    }

    private var filteredEntries: [DiagnosticsLog.Entry] {
        switch filter {
        case .all:
            return log.entries
        case .events:
            return log.entries.filter { $0.level == .event }
        case .issues:
            return log.entries.filter { $0.level == .warning || $0.level == .error }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Picker("筛选", selection: $filter) {
                    ForEach(LogFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()

                Text("按键状态：\(String(describing: controller.pressState))")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)

                Spacer()

                Button("复制日志") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(log.exportText, forType: .string)
                }
                .controlSize(.small)

                Button("清空") {
                    log.clear()
                }
                .controlSize(.small)
            }

            Text("按下 EarPods 中间键时，若下方能分别看到 down 与松开时的 up 事件，说明硬件和权限均已正常工作。")
                .font(.caption)
                .foregroundStyle(.secondary)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if filteredEntries.isEmpty {
                            Text("暂无匹配日志。按下耳机中间键或点击右上角「测试录音」即可观察实时事件。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(10)
                        } else {
                            ForEach(filteredEntries) { entry in
                                Text(log.format(entry))
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(color(for: entry.level))
                                    .textSelection(.enabled)
                                    .id(entry.id)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                }
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                )
                .onChange(of: filteredEntries.count) { _, _ in
                    if let last = filteredEntries.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
        .padding(20)
    }

    private func color(for level: DiagnosticsLog.Level) -> Color {
        switch level {
        case .event: return .accentColor
        case .info: return .primary
        case .warning: return .orange
        case .error: return .red
        }
    }
}
