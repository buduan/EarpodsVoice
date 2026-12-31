import AppKit
import EarpodsCore
import SwiftUI

/// 支持录制普通组合键与「单独一个修饰键」（如 fn、左 Control、右 Option）的快捷键录制器。
struct KeyComboRecorder: View {
    @Binding var combo: KeyCombo
    @ObservedObject private var i18n = I18n.shared
    @State private var isRecording = false
    @State private var monitor: Any?
    @State private var pendingSoloModifierKeyCode: UInt16?
    @State private var maxModifiersDuringPress: Int = 0

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if isRecording {
                    stopRecording()
                } else {
                    startRecording()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isRecording ? "record.circle.fill" : "keyboard")
                        .foregroundStyle(isRecording ? Color.red : Color.secondary)
                        .symbolEffect(.pulse, isActive: isRecording)
                    Text(isRecording ? i18n.localize("keyRecorder.pressKeyPrompt") : combo.displayString)
                        .font(.system(.body, design: .rounded).weight(.medium))
                }
            }
            .buttonStyle(.bordered)
            .tint(isRecording ? .red : nil)

            Menu(i18n.localize("keyRecorder.commonKeys")) {
                Button(i18n.localize("keyRecorder.fnKey")) {
                    combo = KeyCombo(keyCode: KeyCombo.Key.function)
                }
                Button(i18n.localize("keyRecorder.leftControl")) {
                    combo = KeyCombo(keyCode: KeyCombo.Key.control)
                }
                Button(i18n.localize("keyRecorder.rightControl")) {
                    combo = KeyCombo(keyCode: KeyCombo.Key.rightControl)
                }
                Button(i18n.localize("keyRecorder.leftOption")) {
                    combo = KeyCombo(keyCode: KeyCombo.Key.option)
                }
                Button(i18n.localize("keyRecorder.rightOption")) {
                    combo = KeyCombo(keyCode: KeyCombo.Key.rightOption)
                }
                Divider()
                Button("⌥ Space") {
                    combo = KeyCombo(keyCode: KeyCombo.Key.space, modifiers: ModifierMask.option)
                }
                Button("⌃ Space") {
                    combo = KeyCombo(keyCode: KeyCombo.Key.space, modifiers: ModifierMask.control)
                }
                Button("F5") {
                    combo = KeyCombo(keyCode: 96)
                }
            }
            .fixedSize()
        }
        .onDisappear {
            stopRecording()
        }
    }

    private func startRecording() {
        stopRecording()
        isRecording = true
        pendingSoloModifierKeyCode = nil
        maxModifiersDuringPress = 0

        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            handleEvent(event)
            return nil
        }
    }

    private func stopRecording() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        isRecording = false
        pendingSoloModifierKeyCode = nil
        maxModifiersDuringPress = 0
    }

    private func handleEvent(_ event: NSEvent) {
        let code = event.keyCode
        let mods = Self.extractModifiers(from: event.modifierFlags)

        if event.type == .keyDown {
            if code == KeyCombo.Key.escape && mods == 0 {
                stopRecording()
                return
            }
            combo = KeyCombo(keyCode: code, modifiers: mods)
            stopRecording()
            return
        }

        if event.type == .flagsChanged {
            guard KeyCombo.modifierKeyCodes.contains(code) else { return }
            let maskForKey = KeyCombo.genericMask(forModifierKey: code)
            let isDown = (mods & maskForKey) != 0
            let activeCount = Self.countActiveModifiers(mods)

            if isDown {
                maxModifiersDuringPress = max(maxModifiersDuringPress, activeCount)
                if activeCount == 1 {
                    pendingSoloModifierKeyCode = code
                } else {
                    pendingSoloModifierKeyCode = nil
                }
            } else {
                if maxModifiersDuringPress == 1, pendingSoloModifierKeyCode == code, mods == 0 {
                    combo = KeyCombo(keyCode: code, modifiers: 0)
                    stopRecording()
                } else if mods == 0 {
                    pendingSoloModifierKeyCode = nil
                    maxModifiersDuringPress = 0
                }
            }
        }
    }

    private static func extractModifiers(from flags: NSEvent.ModifierFlags) -> UInt64 {
        var m: UInt64 = 0
        if flags.contains(.shift) { m |= ModifierMask.shift }
        if flags.contains(.control) { m |= ModifierMask.control }
        if flags.contains(.option) { m |= ModifierMask.option }
        if flags.contains(.command) { m |= ModifierMask.command }
        if flags.contains(.function) { m |= ModifierMask.function }
        return m
    }

    private static func countActiveModifiers(_ m: UInt64) -> Int {
        var c = 0
        for bit in [ModifierMask.shift, ModifierMask.control, ModifierMask.option, ModifierMask.command, ModifierMask.function] {
            if (m & bit) != 0 { c += 1 }
        }
        return c
    }
}
