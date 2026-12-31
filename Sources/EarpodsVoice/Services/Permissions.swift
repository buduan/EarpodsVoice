import AppKit
import ApplicationServices
import AVFoundation
import IOKit.hid
import Speech

/// 权限检测与申请。
@MainActor
enum Permissions {

    enum Status: Equatable {
        case granted
        case denied
        case notDetermined

        var displayName: String {
            switch self {
            case .granted: return "已授权"
            case .denied: return "未授权"
            case .notDetermined: return "未请求"
            }
        }
    }

    enum Kind: String, CaseIterable, Identifiable {
        case accessibility
        case microphone
        case speechRecognition
        case inputMonitoring

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .accessibility: return "辅助功能"
            case .microphone: return "麦克风"
            case .speechRecognition: return "语音识别"
            case .inputMonitoring: return "输入监控"
            }
        }

        var purpose: String {
            switch self {
            case .accessibility: return "拦截 EarPods 中间键、模拟按键、插入文字（必需）"
            case .microphone: return "系统识别 / 自定义 API 录音"
            case .speechRecognition: return "使用系统语音识别"
            case .inputMonitoring: return "仅「HID 独占耳机」模式需要"
            }
        }

        var settingsURL: URL {
            let anchor: String
            switch self {
            case .accessibility: anchor = "Privacy_Accessibility"
            case .microphone: anchor = "Privacy_Microphone"
            case .speechRecognition: anchor = "Privacy_SpeechRecognition"
            case .inputMonitoring: anchor = "Privacy_ListenEvent"
            }
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
        }
    }

    static func status(_ kind: Kind) -> Status {
        switch kind {
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .denied
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: return .granted
            case .notDetermined: return .notDetermined
            default: return .denied
            }
        case .speechRecognition:
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized: return .granted
            case .notDetermined: return .notDetermined
            default: return .denied
            }
        case .inputMonitoring:
            switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
            case kIOHIDAccessTypeGranted: return .granted
            case kIOHIDAccessTypeUnknown: return .notDetermined
            default: return .denied
            }
        }
    }

    static var isAccessibilityTrusted: Bool { AXIsProcessTrusted() }

    /// 申请权限。对于只能在系统设置中开启的权限，会弹出系统提示 / 打开设置页。
    static func request(_ kind: Kind) async -> Status {
        switch kind {
        case .accessibility:
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            if !AXIsProcessTrustedWithOptions([key: true] as CFDictionary) {
                _ = CGRequestPostEventAccess()
            }
        case .microphone:
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .speechRecognition:
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                SFSpeechRecognizer.requestAuthorization { _ in cont.resume() }
            }
        case .inputMonitoring:
            if !IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) {
                openSettings(kind)
            }
        }
        return status(kind)
    }

    static func openSettings(_ kind: Kind) {
        NSWorkspace.shared.open(kind.settingsURL)
    }

    /// 确保麦克风可用（必要时弹出授权）
    static func ensureMicrophone() async -> Bool {
        switch status(.microphone) {
        case .granted: return true
        case .notDetermined: return await request(.microphone) == .granted
        case .denied: return false
        }
    }

    static func ensureSpeechRecognition() async -> Bool {
        switch status(.speechRecognition) {
        case .granted: return true
        case .notDetermined: return await request(.speechRecognition) == .granted
        case .denied: return false
        }
    }
}
