import AppKit
import CoreGraphics
import EarpodsCore

/// 向系统注入媒体键事件（带魔数标记，避免被自己的拦截器再次捕获）。
@MainActor
enum MediaKeyInjector {

    static func post(_ key: MediaKeyCodec.KeyType, isDown: Bool) {
        let data1 = MediaKeyCodec.encode(keyCode: key.rawValue, isDown: isDown)
        guard let event = NSEvent.otherEvent(
            with: .systemDefined,
            location: .zero,
            modifierFlags: NSEvent.ModifierFlags(rawValue: MediaKeyCodec.modifierFlagsRaw(isDown: isDown)),
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            subtype: MediaKeyCodec.auxControlButtonsSubtype,
            data1: data1,
            data2: -1
        ), let cgEvent = event.cgEvent else {
            DiagnosticsLog.shared.error(L10n("error.constructMediaKeyEventFailed"))
            return
        }
        cgEvent.setIntegerValueField(.eventSourceUserData, value: MediaKeyCodec.injectedEventMarker)
        cgEvent.post(tap: .cghidEventTap)
    }

    /// 一次完整的点击（按下 + 松开）
    static func click(_ key: MediaKeyCodec.KeyType) {
        post(key, isDown: true)
        post(key, isDown: false)
        DiagnosticsLog.shared.event(L10n("log.injectMediaKeyClick", ["key": key.displayName]))
    }
}
