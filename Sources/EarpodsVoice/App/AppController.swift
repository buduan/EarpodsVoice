import AppKit
import Combine
import EarpodsCore
import Foundation

/// 核心业务编排器：连接按键接管、长按状态机、音频预热/采集、识别会话、文本上屏、HUD 与菜单栏。
@MainActor
final class AppController: ObservableObject, PressDriverDelegate {

    enum ActivityState: Equatable {
        case idle
        case listening
        case recognizing
    }

    let store = SettingsStore()

    @Published private(set) var activityState: ActivityState = .idle
    @Published private(set) var isTapActive: Bool = false
    @Published private(set) var captureStatusSummary: String = "初始化中…"
    @Published private(set) var pressState: PressStateMachine.State = .idle
    @Published private(set) var isManualTesting: Bool = false

    private let eventTap = MediaKeyEventTap()
    private let hidSource = HIDHeadsetSource()
    private var pressDriver: PressDriver!
    private let audioCapture = AudioCapture()
    private let hud = HUDController()

    private var statusMenu: StatusMenuController?
    private var settingsWindow: SettingsWindowController?
    private var permissionPollTimer: Timer?
    private var cancellables: Set<AnyCancellable> = []

    // 当前活跃会话
    private var prewarmedRun: AudioRun?
    private var activeRun: AudioRun?
    private var activeSession: RecognitionSession?
    private var sessionStartTask: Task<Void, Never>?
    private var sessionToken = UUID()

    init() {
        pressDriver = PressDriver(config: store.settings.trigger.pressConfig)
        pressDriver.delegate = self
        eventTap.delegate = pressDriver
        hidSource.delegate = pressDriver
    }

    func start() {
        settingsWindow = SettingsWindowController(store: store, controller: self)
        statusMenu = StatusMenuController(store: store, controller: self)

        // 订阅配置变化
        store.$settings
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] newSettings in
                self?.applySettingsChange(newSettings)
            }
            .store(in: &cancellables)

        reinstallCaptureSource()
        startPermissionWatcher()

        if !Permissions.isAccessibilityTrusted {
            DiagnosticsLog.shared.warning("尚未授予辅助功能权限，打开设置窗口引导授权")
            showSettings(tab: .permissions)
        }
    }

    func shutdown() {
        permissionPollTimer?.invalidate()
        permissionPollTimer = nil
        cancelActiveSession()
        eventTap.uninstall()
        hidSource.stop()
        hud.hide()
    }

    func showSettings(tab: SettingsTab? = nil) {
        settingsWindow?.show(tab: tab)
    }

    // MARK: - 配置与接管源管理

    private func applySettingsChange(_ newSettings: AppSettings) {
        pressDriver.updateConfig(newSettings.trigger.pressConfig)
        reinstallCaptureSource()
    }

    func reinstallCaptureSource() {
        let s = store.settings
        guard s.isEnabled else {
            pressDriver.reset()
            eventTap.uninstall()
            hidSource.stop()
            isTapActive = false
            captureStatusSummary = "已暂停接管"
            return
        }

        switch s.trigger.source {
        case .eventTap:
            hidSource.stop()
            if eventTap.install() {
                isTapActive = true
                captureStatusSummary = "运行中（事件拦截）"
            } else {
                isTapActive = false
                captureStatusSummary = "等待辅助功能权限"
            }
        case .hidSeize:
            eventTap.uninstall()
            hidSource.start(trigger: s.trigger)
            let count = hidSource.seizedDeviceNames.count
            isTapActive = hidSource.isRunning
            if count > 0 {
                captureStatusSummary = "HID 已独占：\(hidSource.seizedDeviceNames.joined(separator: ", "))"
            } else {
                captureStatusSummary = "HID 监听中（等待匹配 \(s.trigger.hidProductFilter)）"
            }
        }
    }

    /// 后台轮询辅助功能权限：用户在系统设置勾选后无需重启应用即可自动挂载拦截器
    private func startPermissionWatcher() {
        permissionPollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pressState = self.pressDriver.state
                if self.store.settings.isEnabled {
                    if self.store.settings.trigger.source == .eventTap, !self.eventTap.isInstalled, Permissions.isAccessibilityTrusted {
                        self.reinstallCaptureSource()
                    } else if self.store.settings.trigger.source == .hidSeize {
                        let count = self.hidSource.seizedDeviceNames.count
                        self.captureStatusSummary = count > 0
                            ? "HID 已独占：\(self.hidSource.seizedDeviceNames.joined(separator: ", "))"
                            : "HID 监听中（等待匹配 \(self.store.settings.trigger.hidProductFilter)）"
                    }
                }
            }
        }
    }

    // MARK: - 手动模拟测试（无需插入耳机即可完整验证整条识别与上屏链路）

    func toggleManualTestSession() {
        if isManualTesting {
            isManualTesting = false
            pressDriver.simulate(.keyUp)
            pressState = pressDriver.state
        } else {
            isManualTesting = true
            // 直接模拟按下并立即触发长按阈值到达
            pressDriver.simulate(.keyDown)
            pressDriver.simulate(.timerFired(.longPress))
            pressState = pressDriver.state
        }
    }

    // MARK: - PressDriverDelegate

    func pressDriverPrepare() {
        pressState = pressDriver.state
        let s = store.settings
        guard s.trigger.prewarmMicrophone,
              s.engine != .inputMethod,
              Permissions.status(.microphone) == .granted,
              activeSession == nil else {
            return
        }
        do {
            prewarmedRun = try audioCapture.start(onLevel: makeLevelCallback())
            DiagnosticsLog.shared.event("麦克风已预热缓存")
        } catch {
            DiagnosticsLog.shared.warning("麦克风预热失败：\(error.localizedDescription)")
        }
    }

    func pressDriverCancelPrepare() {
        pressState = pressDriver.state
        if let run = prewarmedRun {
            run.stop()
            prewarmedRun = nil
            DiagnosticsLog.shared.event("短按释放预热缓存")
        }
    }

    func pressDriverEmitShortPress() {
        pressState = pressDriver.state
        MediaKeyInjector.click(.play)
    }

    func pressDriverStartSession() {
        pressState = pressDriver.state
        // 若上一段还在收尾，先取消旧的开始新一段
        if activeSession != nil {
            cancelActiveSession()
        }

        let s = store.settings
        let token = UUID()
        self.sessionToken = token

        if s.feedback.playSounds {
            SoundPlayer.playStart()
        }
        DiagnosticsLog.shared.clearLastError()

        let session = RecognitionSessionFactory.make(settings: s, store: store)
        self.activeSession = session
        self.activityState = .listening

        if s.feedback.showHUD {
            if s.engine == .inputMethod {
                hud.showInputMethod(note: "正在调用输入法语音…")
            } else {
                hud.showListening(note: "正在聆听…")
            }
        }

        let prewarmed = prewarmedRun
        prewarmedRun = nil

        sessionStartTask = Task { @MainActor [weak self] in
            guard let self, self.sessionToken == token else { return }
            do {
                var run: AudioRun? = prewarmed
                if session.needsAudio {
                    guard await Permissions.ensureMicrophone() else {
                        throw SessionSetupError.microphonePermissionDenied
                    }
                    if s.engine == .system {
                        guard await Permissions.ensureSpeechRecognition() else {
                            throw SessionSetupError.speechPermissionDenied
                        }
                    }
                    if run == nil {
                        run = try self.audioCapture.start(onLevel: self.makeLevelCallback())
                    }
                    self.activeRun = run
                } else {
                    run?.stop()
                }

                let events = SessionEvents(
                    onPartialText: { [weak self] partial in
                        guard let self, self.sessionToken == token else { return }
                        if self.store.settings.feedback.showHUD {
                            self.hud.updatePartialText(partial)
                        }
                    },
                    onStatusNote: { [weak self] note in
                        guard let self, self.sessionToken == token else { return }
                        if self.store.settings.feedback.showHUD {
                            self.hud.updateStatusNote(note)
                        }
                    }
                )

                try await session.start(audio: run, events: events)
            } catch {
                guard self.sessionToken == token else { return }
                self.handleSessionFailure(error)
            }
        }
    }

    func pressDriverStopSession(_ reason: PressStateMachine.StopReason) {
        pressState = pressDriver.state
        isManualTesting = false

        guard let session = activeSession else {
            prewarmedRun?.stop()
            prewarmedRun = nil
            return
        }

        if reason == .cancelled {
            cancelActiveSession()
            return
        }

        let token = sessionToken
        let s = store.settings
        if s.feedback.playSounds {
            SoundPlayer.playStop()
        }

        // 先停止麦克风采集，保留缓存供 finish 消费
        activeRun?.stop()
        activeRun = nil

        let startTask = sessionStartTask
        sessionStartTask = nil
        activeSession = nil

        if session.producesText {
            activityState = .recognizing
            if s.feedback.showHUD {
                hud.showRecognizing(note: "正在完成识别…")
            }
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            // 确保 start 已经跑完
            await startTask?.value
            do {
                let text = try await session.finish()
                if self.sessionToken == token {
                    self.activityState = .idle
                    self.hud.hide()
                }
                if session.producesText, let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    await TextInserter.insert(text, settings: s.output)
                }
            } catch {
                if self.sessionToken == token {
                    self.handleSessionFailure(error)
                } else {
                    DiagnosticsLog.shared.error("后台会话结束出错：\(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - 辅助

    private func cancelActiveSession() {
        sessionToken = UUID()
        sessionStartTask?.cancel()
        sessionStartTask = nil
        prewarmedRun?.stop()
        prewarmedRun = nil
        activeRun?.stop()
        activeRun = nil
        activeSession?.cancel()
        activeSession = nil
        activityState = .idle
        isManualTesting = false
        hud.hide()
    }

    private func handleSessionFailure(_ error: Error) {
        let message = error.localizedDescription
        DiagnosticsLog.shared.error(message)
        prewarmedRun?.stop()
        prewarmedRun = nil
        activeRun?.stop()
        activeRun = nil
        activeSession?.cancel()
        activeSession = nil
        activityState = .idle
        isManualTesting = false

        if store.settings.feedback.playSounds {
            SoundPlayer.playError()
        }
        if store.settings.feedback.showHUD {
            hud.showError(message)
        }
    }

    private func makeLevelCallback() -> @Sendable (Float) -> Void {
        let hud = self.hud
        return { level in
            Task { @MainActor in
                hud.updateLevel(level)
            }
        }
    }
}

private enum SessionSetupError: LocalizedError {
    case microphonePermissionDenied
    case speechPermissionDenied

    var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "未获得麦克风权限，请在「设置 › 权限管理」中授权"
        case .speechPermissionDenied:
            return "未获得系统语音识别权限，请在「设置 › 权限管理」中授权"
        }
    }
}
