import AppKit
import Combine
import EarpodsCore

/// 菜单栏常驻图标与下拉菜单管理。
@MainActor
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private unowned let controller: AppController
    private let store: SettingsStore
    private var cancellables: Set<AnyCancellable> = []

    init(store: SettingsStore, controller: AppController) {
        self.store = store
        self.controller = controller
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        Publishers.CombineLatest3(
            store.$settings,
            controller.$activityState,
            controller.$isTapActive
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _ in
            self?.refreshIcon()
        }
        .store(in: &cancellables)

        refreshIcon()
    }

    private func refreshIcon() {
        guard let button = statusItem.button else { return }
        let symbolName: String
        let tint: NSColor?

        if !store.settings.isEnabled {
            symbolName = "earpods"
            tint = .disabledControlTextColor
        } else {
            switch controller.activityState {
            case .listening:
                symbolName = "mic.circle.fill"
                tint = .systemRed
            case .recognizing:
                symbolName = "waveform.circle.fill"
                tint = .systemOrange
            case .idle:
                if controller.isTapActive {
                    symbolName = "earpods"
                    tint = nil
                } else {
                    symbolName = "exclamationmark.triangle"
                    tint = .systemOrange
                }
            }
        }

        let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "EarpodsVoice")
            ?? NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "EarpodsVoice")
        if tint == nil {
            img?.isTemplate = true
            button.contentTintColor = nil
        } else {
            img?.isTemplate = false
            let config = NSImage.SymbolConfiguration(paletteColors: [tint!])
            button.image = img?.withSymbolConfiguration(config)
            button.toolTip = "EarpodsVoice — \(controller.captureStatusSummary)"
            return
        }
        button.image = img
        button.toolTip = "EarpodsVoice — \(controller.captureStatusSummary)"
    }

    private var activeEngineSummary: String {
        switch store.settings.engine {
        case .system:
            return "系统识别"
        case .cloudASR:
            let c = store.settings.cloudASR
            let modeTag = c.mode == .streaming ? "流式" : "一次"
            return "\(c.provider.shortName) · \(modeTag)"
        case .inputMethod:
            return "输入法绑定"
        }
    }

    // MARK: NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let header = NSMenuItem(title: "状态：\(controller.captureStatusSummary)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        if let err = DiagnosticsLog.shared.lastError {
            let trimmed = err.count > 44 ? String(err.prefix(44)) + "…" : err
            let errItem = NSMenuItem(title: "最近错误：\(trimmed)", action: #selector(openDiagnostics), keyEquivalent: "")
            errItem.target = self
            menu.addItem(errItem)
        }

        menu.addItem(.separator())

        let enableItem = NSMenuItem(
            title: store.settings.isEnabled ? "已启用 EarPods 中间键接管" : "启用 EarPods 中间键接管",
            action: #selector(toggleEnabled),
            keyEquivalent: ""
        )
        enableItem.target = self
        enableItem.state = store.settings.isEnabled ? .on : .off
        menu.addItem(enableItem)

        // 引擎与云端服务商快速切换子菜单
        let engineSubmenu = NSMenu()
        let sysItem = NSMenuItem(title: EngineKind.system.displayName, action: #selector(selectEngine(_:)), keyEquivalent: "")
        sysItem.target = self
        sysItem.representedObject = EngineKind.system.rawValue
        sysItem.state = (store.settings.engine == .system) ? .on : .off
        engineSubmenu.addItem(sysItem)

        engineSubmenu.addItem(.separator())
        let cloudHeader = NSMenuItem(title: "云端 ASR 服务", action: nil, keyEquivalent: "")
        cloudHeader.isEnabled = false
        engineSubmenu.addItem(cloudHeader)

        for provider in CloudASRProvider.allCases {
            let pItem = NSMenuItem(title: "  \(provider.displayName)", action: #selector(selectCloudProvider(_:)), keyEquivalent: "")
            pItem.target = self
            pItem.representedObject = provider.rawValue
            pItem.state = (store.settings.engine == .cloudASR && store.settings.cloudASR.provider == provider) ? .on : .off
            engineSubmenu.addItem(pItem)
        }

        let modeHeader = NSMenuItem(title: "云端识别方式", action: nil, keyEquivalent: "")
        modeHeader.isEnabled = false
        engineSubmenu.addItem(modeHeader)

        for mode in CloudASRMode.allCases {
            let mItem = NSMenuItem(title: "  \(mode.displayName)", action: #selector(selectCloudMode(_:)), keyEquivalent: "")
            mItem.target = self
            mItem.representedObject = mode.rawValue
            mItem.state = (store.settings.cloudASR.mode == mode) ? .on : .off
            engineSubmenu.addItem(mItem)
        }

        engineSubmenu.addItem(.separator())
        let imeItem = NSMenuItem(title: EngineKind.inputMethod.displayName, action: #selector(selectEngine(_:)), keyEquivalent: "")
        imeItem.target = self
        imeItem.representedObject = EngineKind.inputMethod.rawValue
        imeItem.state = (store.settings.engine == .inputMethod) ? .on : .off
        engineSubmenu.addItem(imeItem)

        let engineRoot = NSMenuItem(title: "语音引擎（\(activeEngineSummary)）", action: nil, keyEquivalent: "")
        engineRoot.submenu = engineSubmenu
        menu.addItem(engineRoot)

        // 手动测试录音
        let testTitle = controller.isManualTesting ? "停止测试录音" : "开始测试录音（无需耳机按键）"
        let testItem = NSMenuItem(title: testTitle, action: #selector(toggleTest), keyEquivalent: "")
        testItem.target = self
        menu.addItem(testItem)

        if !Permissions.isAccessibilityTrusted {
            menu.addItem(.separator())
            let permItem = NSMenuItem(title: "⚠️ 授予辅助功能权限…", action: #selector(openPermissions), keyEquivalent: "")
            permItem.target = self
            menu.addItem(permItem)
        }

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "偏好设置…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let diagItem = NSMenuItem(title: "诊断日志…", action: #selector(openDiagnostics), keyEquivalent: "")
        diagItem.target = self
        menu.addItem(diagItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 EarpodsVoice", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func toggleEnabled() {
        store.settings.isEnabled.toggle()
    }

    @objc private func selectEngine(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let kind = EngineKind(rawValue: raw) else { return }
        store.settings.engine = kind
    }

    @objc private func selectCloudProvider(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let provider = CloudASRProvider(rawValue: raw) else { return }
        store.settings.engine = .cloudASR
        store.settings.cloudASR.provider = provider
    }

    @objc private func selectCloudMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = CloudASRMode(rawValue: raw) else { return }
        store.settings.engine = .cloudASR
        store.settings.cloudASR.mode = mode
    }

    @objc private func toggleTest() {
        controller.toggleManualTestSession()
    }

    @objc private func openSettings() {
        controller.showSettings()
    }

    @objc private func openPermissions() {
        controller.showSettings(tab: .permissions)
    }

    @objc private func openDiagnostics() {
        controller.showSettings(tab: .diagnostics)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
