import AppKit
import EarpodsCore
import ServiceManagement

/// 开机自启动（SMAppService.mainApp）。
@MainActor
enum LaunchAtLogin {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static var statusDescription: String {
        switch SMAppService.mainApp.status {
        case .enabled: return L10n("launchAtLogin.enabled")
        case .notRegistered: return L10n("launchAtLogin.disabled")
        case .requiresApproval: return L10n("launchAtLogin.hint")
        case .notFound: return L10n("launchAtLogin.appNotFound")
        @unknown default: return L10n("launchAtLogin.unknown")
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
            DiagnosticsLog.shared.error(L10n("error.setLoginItemFailed", ["message": error.localizedDescription]))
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
