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
        case .general: return L10n("settings.tabGeneral")
        case .recognition: return L10n("settings.tabRecognition")
        case .output: return L10n("settings.tabOutput")
        case .permissions: return L10n("settings.tabPermissions")
        case .diagnostics: return L10n("settings.tabDiagnostics")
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
    @ObservedObject private var i18n = I18n.shared

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(
                get: { Optional(navigation.selectedTab) },
                set: { if let v = $0 { navigation.selectedTab = v } }
            )) {
                Section(i18n.localize("settings.sidebarCore")) {
                    ForEach(SettingsTab.coreTabs) { tab in
                        sidebarRow(for: tab)
                            .tag(tab)
                    }
                }

                Section(i18n.localize("settings.sidebarSystem")) {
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
                                controller.isManualTesting ? i18n.localize("settings.testStop") : i18n.localize("settings.testStart"),
                                systemImage: controller.isManualTesting ? "stop.fill" : "mic.fill"
                            )
                        }
                        .tint(controller.isManualTesting ? .red : nil)
                        .help(controller.isManualTesting ? i18n.localize("settings.testHelpStop") : i18n.localize("settings.testHelpStart"))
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
                    .help(i18n.localize("settings.sidebarAccessibilityHelp"))
            } else if tab == .diagnostics && log.lastError != nil {
                Circle()
                    .fill(Color.red)
                    .frame(width: 7, height: 7)
                    .help(i18n.localize("settings.sidebarErrorHelp"))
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
    @ObservedObject private var i18n = I18n.shared
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var connectedHIDDevices: [String] = []

    var body: some View {
        Form {
            Section(i18n.localize("settings.general.sectionLanguage")) {
                Picker(
                    i18n.localize("settings.general.language"),
                    selection: Binding(
                        get: { i18n.preferredLanguage },
                        set: { i18n.setPreferredLanguage($0) }
                    )
                ) {
                    Text(i18n.localize("settings.general.languageSystem"))
                        .tag(I18n.systemPreference)
                    Divider()
                    ForEach(I18nLocale.allCases) { loc in
                        Text(loc.displayName).tag(loc.rawValue)
                    }
                }

                Text(i18n.localize("settings.general.languageDetail"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(i18n.localize("settings.general.sectionRunningStatus")) {
                Toggle(isOn: $store.settings.isEnabled) {
                    Text(i18n.localize("settings.general.enableTakeover"))
                    Text(i18n.localize("settings.general.enableTakeoverDetail"))
                }

                Picker(i18n.localize("settings.general.currentEngine"), selection: $store.settings.engine) {
                    ForEach(EngineKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }

                Toggle(isOn: $launchAtLogin) {
                    Text(i18n.localize("settings.general.launchAtLogin"))
                    Text(i18n.localize("settings.general.launchAtLoginDetail"))
                }
                .onChange(of: launchAtLogin) { _, newValue in
                    LaunchAtLogin.set(newValue)
                    launchAtLogin = LaunchAtLogin.isEnabled
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent(i18n.localize("settings.general.longPressThreshold")) {
                        Text(i18n.localize("common.milliseconds", ["count": "\(store.settings.trigger.longPressThresholdMs)"]))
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
                    Text(i18n.localize("settings.general.longPressThresholdDetail"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent(i18n.localize("settings.general.releaseDelay")) {
                        Text(i18n.localize("common.milliseconds", ["count": "\(store.settings.trigger.releaseDelayMs)"]))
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
                    Text(i18n.localize("settings.general.releaseDelayDetail"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Picker(i18n.localize("settings.general.shortPressBehavior"), selection: $store.settings.trigger.shortPressBehavior) {
                    Text(i18n.localize("trigger.shortPressPassThrough")).tag(PressStateMachine.ShortPressBehavior.passThrough)
                    Text(i18n.localize("trigger.shortPressIgnore")).tag(PressStateMachine.ShortPressBehavior.ignore)
                }

                Stepper(
                    value: $store.settings.trigger.maxSessionSeconds,
                    in: 10...600,
                    step: 10
                ) {
                    LabeledContent(i18n.localize("settings.general.maxSessionSeconds")) {
                        Text(i18n.localize("common.seconds", ["count": "\(store.settings.trigger.maxSessionSeconds)"]))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: $store.settings.trigger.prewarmMicrophone) {
                    Text(i18n.localize("settings.general.prewarmMicrophone"))
                    Text(i18n.localize("settings.general.prewarmMicrophoneDetail"))
                }
            } header: {
                Text(i18n.localize("settings.general.sectionThresholds"))
            }

            Section {
                Picker(i18n.localize("settings.general.takeoverSource"), selection: $store.settings.trigger.source) {
                    ForEach(TriggerSource.allCases) { src in
                        Text(src.displayName).tag(src)
                    }
                }

                if store.settings.trigger.source == .hidSeize {
                    TextField(
                        i18n.localize("settings.general.hidProductFilter"),
                        text: $store.settings.trigger.hidProductFilter,
                        prompt: Text(i18n.localize("settings.general.hidProductFilterPrompt"))
                    )

                    LabeledContent(i18n.localize("settings.general.connectedDevices")) {
                        HStack(spacing: 8) {
                            Text(connectedHIDDevices.isEmpty ? i18n.localize("common.none") : connectedHIDDevices.joined(separator: "、"))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Button(i18n.localize("common.refresh")) {
                                connectedHIDDevices = HIDHeadsetSource.connectedConsumerDeviceNames()
                            }
                            .controlSize(.small)
                        }
                    }
                }
            } header: {
                Text(i18n.localize("settings.general.sectionTakeover"))
            } footer: {
                Text(store.settings.trigger.source == .eventTap
                     ? i18n.localize("settings.general.eventTapFooter")
                     : i18n.localize("settings.general.hidSeizeFooter"))
            }

            Section(i18n.localize("settings.general.sectionFeedback")) {
                Toggle(isOn: $store.settings.feedback.showHUD) {
                    Text(i18n.localize("settings.general.showHUD"))
                    Text(i18n.localize("settings.general.showHUDDetail"))
                }
                Toggle(i18n.localize("settings.general.playSounds"), isOn: $store.settings.feedback.playSounds)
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
    @ObservedObject private var i18n = I18n.shared
    @State private var apiKeyDraft: String = ""
    @State private var secretIDDraft: String = ""
    @State private var secretKeyDraft: String = ""
    @State private var vocabText: String = ""
    @State private var supportedLocales: [String] = ["zh-CN", "zh-TW", "zh-HK", "en-US", "ja-JP", "ko-KR"]

    private var provider: CloudASRProvider { store.settings.cloudASR.provider }
    private var mode: CloudASRMode { store.settings.cloudASR.mode }

    var body: some View {
        Form {
            Section(i18n.localize("settings.recognition.sectionCurrentEngine")) {
                HStack(spacing: 10) {
                    SelectableTile(
                        title: i18n.localize("engine.system"),
                        subtitle: i18n.localize("settings.recognition.engineSystemSubtitle"),
                        systemImage: "apple.logo",
                        isSelected: store.settings.engine == .system
                    ) {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            store.settings.engine = .system
                        }
                    }

                    SelectableTile(
                        title: i18n.localize("engine.cloudASR"),
                        subtitle: i18n.localize("settings.recognition.engineCloudSubtitle"),
                        systemImage: "cloud.fill",
                        isSelected: store.settings.engine == .cloudASR,
                        badge: mode == .streaming ? i18n.localize("cloudMode.streamingShort") : i18n.localize("cloudMode.oneShotShort")
                    ) {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            store.settings.engine = .cloudASR
                        }
                    }

                    SelectableTile(
                        title: i18n.localize("engine.inputMethod"),
                        subtitle: i18n.localize("settings.recognition.engineInputMethodSubtitle"),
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
            Picker(i18n.localize("settings.recognition.asrProvider"), selection: $store.settings.cloudASR.provider) {
                ForEach(CloudASRProvider.allCases) { p in
                    Text(p.displayName).tag(p)
                }
            }
            .onChange(of: store.settings.cloudASR.provider) { _, newProvider in
                apiKeyDraft = store.apiKey(for: newProvider)
            }

            Picker(i18n.localize("settings.recognition.recognitionMode"), selection: $store.settings.cloudASR.mode) {
                ForEach(CloudASRMode.allCases) { m in
                    Text(m.displayName).tag(m)
                }
            }
            .pickerStyle(.radioGroup)
            .horizontalRadioGroupLayout()

            providerQuickTemplates

            TextField(
                mode == .streaming ? i18n.localize("settings.recognition.streamingURL") : i18n.localize("settings.recognition.oneShotURL"),
                text: Binding(
                    get: { store.settings.cloudASR.activeURL },
                    set: { store.settings.cloudASR.activeURL = $0 }
                ),
                prompt: Text(mode == .streaming ? i18n.localize("settings.recognition.streamingURLPrompt") : i18n.localize("settings.recognition.oneShotURLPrompt"))
            )

            TextField(
                mode == .streaming ? i18n.localize("settings.recognition.streamingModel") : i18n.localize("settings.recognition.oneShotModel"),
                text: Binding(
                    get: { store.settings.cloudASR.activeModel },
                    set: { store.settings.cloudASR.activeModel = $0 }
                ),
                prompt: Text(i18n.localize("settings.recognition.modelPrompt"))
            )

            LabeledContent(i18n.localize("settings.recognition.restoreDefaultsLabel")) {
                Button(i18n.localize("settings.recognition.restoreDefaultsButton")) {
                    store.settings.cloudASR.resetActiveProviderDefaults()
                }
                .controlSize(.small)
            }
        } header: {
            Text(i18n.localize("settings.recognition.sectionCloudASR"))
        } footer: {
            Text(providerFooterText)
        }

        Section {
            credentialsFields
        } header: {
            Text(i18n.localize("settings.recognition.sectionCredentials"))
        } footer: {
            Text(i18n.localize("settings.recognition.credentialsFooter"))
        }

        Section(i18n.localize("settings.recognition.sectionCloudParams")) {
            TextField(
                i18n.localize("settings.recognition.language"),
                text: $store.settings.cloudASR.language,
                prompt: Text(i18n.localize("settings.recognition.languagePrompt"))
            )

            TextField(
                i18n.localize("settings.recognition.prompt"),
                text: $store.settings.cloudASR.prompt,
                prompt: Text(i18n.localize("settings.recognition.promptPlaceholder"))
            )

            Stepper(
                value: $store.settings.cloudASR.timeoutSeconds,
                in: 5...180,
                step: 5
            ) {
                LabeledContent(i18n.localize("settings.recognition.timeout")) {
                    Text(i18n.localize("common.seconds", ["count": "\(store.settings.cloudASR.timeoutSeconds)"]))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            if provider == .qwenASR {
                Toggle(isOn: $store.settings.cloudASR.enableITN) {
                    Text(i18n.localize("settings.recognition.enableITN"))
                    Text(i18n.localize("settings.recognition.enableITNDetail"))
                }
            }

            if provider == .custom || provider == .whisper || (provider == .hyASR && store.settings.cloudASR.hyAuthMode == .apiKeyGateway) {
                DisclosureGroup(i18n.localize("settings.recognition.advancedAuth")) {
                    TextField(
                        i18n.localize("settings.recognition.responseTextPath"),
                        text: $store.settings.cloudASR.responseTextPath,
                        prompt: Text(i18n.localize("settings.recognition.responseTextPathPrompt"))
                    )
                    TextField(
                        i18n.localize("settings.recognition.authHeaderName"),
                        text: $store.settings.cloudASR.authHeaderName,
                        prompt: Text("Authorization")
                    )
                    TextField(
                        i18n.localize("settings.recognition.authValuePrefix"),
                        text: $store.settings.cloudASR.authValuePrefix,
                        prompt: Text("Bearer ")
                    )
                }
            }
        }
    }

    private var systemRecognitionSection: some View {
        Section(i18n.localize("settings.recognition.sectionSystem")) {
            Picker(i18n.localize("settings.recognition.recognitionBackend"), selection: $store.settings.system.backend) {
                ForEach(SystemRecognitionBackend.allCases) { b in
                    Text(b.displayName).tag(b)
                }
            }

            Picker(i18n.localize("settings.recognition.recognitionLocale"), selection: $store.settings.system.localeIdentifier) {
                ForEach(supportedLocales, id: \.self) { id in
                    Text("\(Locale.current.localizedString(forIdentifier: id) ?? id) (\(id))")
                        .tag(id)
                }
            }

            Toggle(i18n.localize("settings.recognition.addsPunctuation"), isOn: $store.settings.system.addsPunctuation)

            Toggle(isOn: $store.settings.system.onDeviceOnly) {
                Text(i18n.localize("settings.recognition.onDeviceOnly"))
                Text(i18n.localize("settings.recognition.onDeviceOnlyDetail"))
            }

            TextField(
                i18n.localize("settings.recognition.systemVocabulary"),
                text: $vocabText,
                prompt: Text(i18n.localize("settings.recognition.systemVocabularyPrompt"))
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
                ? i18n.localize("settings.recognition.footerHyStreaming")
                : i18n.localize("settings.recognition.footerHyOneShot")
        case .qwenASR:
            return mode == .streaming
                ? i18n.localize("settings.recognition.footerQwenStreaming")
                : i18n.localize("settings.recognition.footerQwenOneShot")
        case .whisper:
            return mode == .streaming
                ? i18n.localize("settings.recognition.footerWhisperStreaming")
                : i18n.localize("settings.recognition.footerWhisperOneShot")
        case .custom:
            return i18n.localize("settings.recognition.footerCustom")
        }
    }

    @ViewBuilder
    private var providerQuickTemplates: some View {
        switch provider {
        case .qwenASR:
            LabeledContent(i18n.localize("settings.recognition.region")) {
                HStack(spacing: 6) {
                    Button(i18n.localize("settings.recognition.regionBeijing")) {
                        store.settings.cloudASR.qwenConfig.streamingURL = "wss://dashscope.aliyuncs.com/api-ws/v1/realtime"
                        store.settings.cloudASR.qwenConfig.oneShotURL = "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions"
                    }
                    Button(i18n.localize("settings.recognition.regionSingapore")) {
                        store.settings.cloudASR.qwenConfig.streamingURL = "wss://dashscope-intl.aliyuncs.com/api-ws/v1/realtime"
                        store.settings.cloudASR.qwenConfig.oneShotURL = "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/chat/completions"
                    }
                }
                .controlSize(.small)
            }

        case .whisper:
            LabeledContent(i18n.localize("settings.recognition.serviceTemplate")) {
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
                    Button(i18n.localize("settings.recognition.templateLocalWhisper")) {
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
            Picker(i18n.localize("settings.recognition.authMode"), selection: $store.settings.cloudASR.hyAuthMode) {
                ForEach(HyASRAuthMode.allCases) { auth in
                    Text(auth.displayName).tag(auth)
                }
            }

            if store.settings.cloudASR.hyAuthMode == .tencentSignature {
                TextField(i18n.localize("settings.recognition.tencentAppID"), text: $store.settings.cloudASR.hyAppID, prompt: Text(i18n.localize("settings.recognition.tencentAppIDPrompt")))
                TextField("SecretId", text: $secretIDDraft, prompt: Text(i18n.localize("settings.recognition.secretIDPrompt")))
                    .onChange(of: secretIDDraft) { _, val in
                        store.tencentSecretID = val
                    }
                SecureField("SecretKey", text: $secretKeyDraft, prompt: Text(i18n.localize("settings.recognition.secretKeyPrompt")))
                    .onChange(of: secretKeyDraft) { _, val in
                        store.tencentSecretKey = val
                    }
            } else {
                TextField(i18n.localize("settings.recognition.appIDOptional"), text: $store.settings.cloudASR.hyAppID, prompt: Text(i18n.localize("settings.recognition.appIDOptionalPrompt")))
                SecureField(i18n.localize("settings.recognition.gatewayAPIKey"), text: $apiKeyDraft, prompt: Text(i18n.localize("settings.recognition.apiKeyPrompt")))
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
    @ObservedObject private var i18n = I18n.shared
    @State private var sources: [InputSourceManager.Source] = []

    var body: some View {
        Group {
            Section(i18n.localize("settings.recognition.imeTriggerRules")) {
                LabeledContent(i18n.localize("settings.recognition.imeTriggerKey")) {
                    KeyComboRecorder(combo: $store.settings.inputMethod.trigger)
                }

                Picker(i18n.localize("settings.recognition.imeTriggerMode"), selection: $store.settings.inputMethod.mode) {
                    ForEach(InputMethodTriggerMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                if store.settings.inputMethod.mode == .toggle {
                    Stepper(value: $store.settings.inputMethod.tapCount, in: 1...3) {
                        LabeledContent(i18n.localize("settings.recognition.imeTapCount")) {
                            Text(i18n.localize("common.times", ["count": "\(store.settings.inputMethod.tapCount)"]))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }

                    Stepper(value: $store.settings.inputMethod.tapIntervalMs, in: 30...300, step: 10) {
                        LabeledContent(i18n.localize("settings.recognition.imeTapInterval")) {
                            Text(i18n.localize("common.milliseconds", ["count": "\(store.settings.inputMethod.tapIntervalMs)"]))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section(i18n.localize("settings.recognition.imeSwitchSection")) {
                Toggle(i18n.localize("settings.recognition.imeSwitchBeforeStart"), isOn: $store.settings.inputMethod.switchInputSource)

                if store.settings.inputMethod.switchInputSource {
                    HStack {
                        Picker(i18n.localize("settings.recognition.imeTargetSource"), selection: $store.settings.inputMethod.inputSourceID) {
                            Text(i18n.localize("settings.recognition.imeSelectSource")).tag("")
                            ForEach(sources) { src in
                                Text("\(src.name) (\(src.id))").tag(src.id)
                            }
                        }
                        Button(i18n.localize("common.refresh")) {
                            sources = InputSourceManager.availableSources()
                        }
                        .controlSize(.small)
                    }

                    Stepper(value: $store.settings.inputMethod.startDelayMs, in: 0...1000, step: 25) {
                        LabeledContent(i18n.localize("settings.recognition.imeStartDelay")) {
                            Text(i18n.localize("common.milliseconds", ["count": "\(store.settings.inputMethod.startDelayMs)"]))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(i18n.localize("settings.recognition.imeRestoreSource"), isOn: $store.settings.inputMethod.restoreInputSource)

                    if store.settings.inputMethod.restoreInputSource {
                        Stepper(value: $store.settings.inputMethod.restoreDelayMs, in: 200...5000, step: 100) {
                            LabeledContent(i18n.localize("settings.recognition.imeRestoreDelay")) {
                                Text(i18n.localize("common.milliseconds", ["count": "\(store.settings.inputMethod.restoreDelayMs)"]))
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
    @ObservedObject private var i18n = I18n.shared

    var body: some View {
        Form {
            Section {
                Picker(i18n.localize("settings.output.insertionMethod"), selection: $store.settings.output.method) {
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
                        LabeledContent(i18n.localize("settings.output.clipboardRestoreDelay")) {
                            Text(i18n.localize("common.milliseconds", ["count": "\(store.settings.output.clipboardRestoreDelayMs)"]))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text(i18n.localize("settings.output.sectionInsertion"))
            } footer: {
                Text(i18n.localize("settings.output.insertionFooter"))
            }

            Section(i18n.localize("settings.output.sectionPostProcess")) {
                Toggle(isOn: $store.settings.output.trimTrailingPunctuation) {
                    Text(i18n.localize("settings.output.trimTrailingPunctuation"))
                    Text(i18n.localize("settings.output.trimTrailingPunctuationDetail"))
                }
                Toggle(isOn: $store.settings.output.pressReturnAfterInsert) {
                    Text(i18n.localize("settings.output.pressReturnAfterInsert"))
                    Text(i18n.localize("settings.output.pressReturnAfterInsertDetail"))
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 5. 权限管理

private struct PermissionsSettingsTab: View {
    @ObservedObject var controller: AppController
    @ObservedObject private var i18n = I18n.shared
    @State private var statuses: [Permissions.Kind: Permissions.Status] = [:]
    private let refreshTimer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section(i18n.localize("settings.permissions.sectionStatus")) {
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
                            Button(i18n.localize("common.grantOrOpenSettings")) {
                                Task {
                                    _ = await Permissions.request(kind)
                                    refresh()
                                    controller.reinstallCaptureSource()
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        } else {
                            Button(i18n.localize("common.openSettings")) {
                                Permissions.openSettings(kind)
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Section {
                LabeledContent(i18n.localize("settings.permissions.takeoverService")) {
                    Button(i18n.localize("settings.permissions.remountTakeover")) {
                        controller.reinstallCaptureSource()
                        refresh()
                    }
                    .controlSize(.small)
                }
            } header: {
                Text(i18n.localize("settings.permissions.sectionMaintenance"))
            } footer: {
                Text(i18n.localize("settings.permissions.adHocFooter"))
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
    @ObservedObject private var i18n = I18n.shared
    @State private var filter: LogFilter = .all

    private enum LogFilter: String, CaseIterable, Identifiable {
        case all
        case events
        case issues
        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: return L10n("settings.diagnostics.filterAll")
            case .events: return L10n("settings.diagnostics.filterEvents")
            case .issues: return L10n("settings.diagnostics.filterIssues")
            }
        }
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
                Picker(i18n.localize("settings.diagnostics.filter"), selection: $filter) {
                    ForEach(LogFilter.allCases) { f in
                        Text(f.title).tag(f)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()

                Text(i18n.localize("settings.diagnostics.pressStatePrefix", ["state": String(describing: controller.pressState)]))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)

                Spacer()

                Button(i18n.localize("settings.diagnostics.copyLog")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(log.exportText, forType: .string)
                }
                .controlSize(.small)

                Button(i18n.localize("settings.diagnostics.clear")) {
                    log.clear()
                }
                .controlSize(.small)
            }

            Text(i18n.localize("settings.diagnostics.hint"))
                .font(.caption)
                .foregroundStyle(.secondary)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if filteredEntries.isEmpty {
                            Text(i18n.localize("settings.diagnostics.empty"))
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
