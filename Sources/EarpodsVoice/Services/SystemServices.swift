import AppKit
import ServiceManagement

/// 开机自启动（SMAppService.mainApp）。
@MainActor
enum LaunchAtLogin {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static var statusDescription: String {
        switch SMAppService.mainApp.status {
        case .enabled: return "已开启"
        case .notRegistered: return "未开启"
        case .requiresApproval: return "需要在「系统设置 › 通用 › 登录项」中允许"
        case .notFound: return "未找到 App（请从 .app 包运行）"
        @unknown default: return "未知"
        }
    }

    static func set(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            DiagnosticsLog.shared.error("设置开机启动失败：\(error.localizedDescription)")
        }
    }
}

/// 开始 / 结束提示音
@MainActor
enum SoundPlayer {
    static func playStart() { play("Tink") }
    static func playStop() { play("Pop") }
    static func playError() { play("Basso") }

    private static func play(_ name: String) {
        guard let sound = NSSound(named: NSSound.Name(name)) else { return }
        sound.stop()
        sound.play()
    }
}
