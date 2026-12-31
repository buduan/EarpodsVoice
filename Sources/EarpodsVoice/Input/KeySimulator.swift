import CoreGraphics
import EarpodsCore
import Foundation

/// 键盘事件模拟：组合键、单修饰键（flagsChanged）、Unicode 文本键入。
@MainActor
enum KeySimulator {

    private static var source: CGEventSource? { CGEventSource(stateID: .hidSystemState) }

    private static func mark(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: MediaKeyCodec.injectedEventMarker)
    }

    /// 按下快捷键
    static func keyDown(_ combo: KeyCombo) {
        post(combo, down: true)
    }

    /// 松开快捷键
    static func keyUp(_ combo: KeyCombo) {
        post(combo, down: false)
    }

    /// 点击快捷键 N 次
    static func tap(_ combo: KeyCombo, count: Int = 1, interval: TimeInterval = 0.08) async {
        let n = max(1, count)
        for i in 0..<n {
            keyDown(combo)
            try? await Task.sleep(nanoseconds: 20_000_000)
            keyUp(combo)
            if i < n - 1 {
                try? await Task.sleep(nanoseconds: UInt64(max(0.02, interval) * 1_000_000_000))
            }
        }
    }

    private static func post(_ combo: KeyCombo, down: Bool) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(combo.keyCode), keyDown: down) else {
            DiagnosticsLog.shared.error(L10n("error.constructKeyEventFailed", ["combo": combo.displayString]))
            return
        }
        if combo.isModifierOnly {
            event.type = .flagsChanged
            event.flags = CGEventFlags(rawValue: down ? combo.flagsWhenPressed : combo.flagsWhenReleased)
        } else {
            event.flags = CGEventFlags(rawValue: combo.modifiers)
        }
        mark(event)
        event.post(tap: .cghidEventTap)
    }

    /// ⌘V
    static func paste() {
        let combo = KeyCombo(keyCode: KeyCombo.Key.v, modifiers: ModifierMask.command)
        post(combo, down: true)
        post(combo, down: false)
    }

    /// 回车
    static func pressReturn() {
        let combo = KeyCombo(keyCode: KeyCombo.Key.returnKey)
        post(combo, down: true)
        post(combo, down: false)
    }

    /// 通过 Unicode 字符串直接「键入」文本（分块，避免单个事件过长被截断）
    static func type(_ text: String) async {
        let utf16 = Array(text.utf16)
        let chunkSize = 16
        var index = 0
        while index < utf16.count {
            let chunk = Array(utf16[index..<min(index + chunkSize, utf16.count)])
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                event.flags = []
                chunk.withUnsafeBufferPointer { buf in
                    event.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: buf.baseAddress)
                }
                mark(event)
                event.post(tap: .cghidEventTap)
            }
            index += chunkSize
            try? await Task.sleep(nanoseconds: 8_000_000)
        }
    }
}
