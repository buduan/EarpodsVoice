import Foundation

/// 修饰键位（与 CGEventFlags / NX_* 掩码保持一致）。
public enum ModifierMask {
    public static let shift: UInt64 = 0x0002_0000
    public static let control: UInt64 = 0x0004_0000
    public static let option: UInt64 = 0x0008_0000
    public static let command: UInt64 = 0x0010_0000
    public static let function: UInt64 = 0x0080_0000

    public static let all: UInt64 = shift | control | option | command | function

    // 设备相关（区分左右）的低位掩码，IOLLEvent.h 中的 NX_DEVICE*KEYMASK
    public static let deviceLeftControl: UInt64 = 0x0000_0001
    public static let deviceLeftShift: UInt64 = 0x0000_0002
    public static let deviceRightShift: UInt64 = 0x0000_0004
    public static let deviceLeftCommand: UInt64 = 0x0000_0008
    public static let deviceRightCommand: UInt64 = 0x0000_0010
    public static let deviceLeftOption: UInt64 = 0x0000_0020
    public static let deviceRightOption: UInt64 = 0x0000_0040
    public static let deviceRightControl: UInt64 = 0x0000_2000
}

/// 一个可录制、可模拟的快捷键。可以是「修饰键 + 普通键」，也可以是单独的修饰键（如 Fn、右 Option）。
public struct KeyCombo: Codable, Equatable, Hashable, Sendable {
    public var keyCode: UInt16
    /// 仅包含 `ModifierMask.all` 中的通用修饰位
    public var modifiers: UInt64

    public init(keyCode: UInt16, modifiers: UInt64 = 0) {
        self.keyCode = keyCode
        self.modifiers = modifiers & ModifierMask.all
    }

    // MARK: 常用键码（kVK_*）
    public enum Key {
        public static let returnKey: UInt16 = 36
        public static let tab: UInt16 = 48
        public static let space: UInt16 = 49
        public static let delete: UInt16 = 51
        public static let escape: UInt16 = 53
        public static let rightCommand: UInt16 = 54
        public static let command: UInt16 = 55
        public static let shift: UInt16 = 56
        public static let capsLock: UInt16 = 57
        public static let option: UInt16 = 58
        public static let control: UInt16 = 59
        public static let rightShift: UInt16 = 60
        public static let rightOption: UInt16 = 61
        public static let rightControl: UInt16 = 62
        public static let function: UInt16 = 63
        public static let v: UInt16 = 9
    }

    public static let modifierKeyCodes: Set<UInt16> = [
        Key.rightCommand, Key.command, Key.shift, Key.option, Key.control,
        Key.rightShift, Key.rightOption, Key.rightControl, Key.function,
    ]

    /// 是否是「单独一个修饰键」型快捷键
    public var isModifierOnly: Bool {
        KeyCombo.modifierKeyCodes.contains(keyCode)
    }

    /// 单修饰键对应的通用修饰位
    public static func genericMask(forModifierKey keyCode: UInt16) -> UInt64 {
        switch keyCode {
        case Key.command, Key.rightCommand: return ModifierMask.command
        case Key.shift, Key.rightShift: return ModifierMask.shift
        case Key.option, Key.rightOption: return ModifierMask.option
        case Key.control, Key.rightControl: return ModifierMask.control
        case Key.function: return ModifierMask.function
        default: return 0
        }
    }

    /// 单修饰键对应的设备相关（左右）位
    public static func deviceMask(forModifierKey keyCode: UInt16) -> UInt64 {
        switch keyCode {
        case Key.command: return ModifierMask.deviceLeftCommand
        case Key.rightCommand: return ModifierMask.deviceRightCommand
        case Key.shift: return ModifierMask.deviceLeftShift
        case Key.rightShift: return ModifierMask.deviceRightShift
        case Key.option: return ModifierMask.deviceLeftOption
        case Key.rightOption: return ModifierMask.deviceRightOption
        case Key.control: return ModifierMask.deviceLeftControl
        case Key.rightControl: return ModifierMask.deviceRightControl
        default: return 0
        }
    }

    /// 模拟「按下」时事件应携带的 flags
    public var flagsWhenPressed: UInt64 {
        if isModifierOnly {
            return modifiers | KeyCombo.genericMask(forModifierKey: keyCode) | KeyCombo.deviceMask(forModifierKey: keyCode)
        }
        return modifiers
    }

    /// 模拟「松开」时事件应携带的 flags
    public var flagsWhenReleased: UInt64 {
        if isModifierOnly {
            return modifiers & ~KeyCombo.genericMask(forModifierKey: keyCode)
        }
        return modifiers
    }

    // MARK: 显示

    public var displayString: String {
        if isModifierOnly {
            return KeyCombo.modifierSymbols(modifiers & ~KeyCombo.genericMask(forModifierKey: keyCode))
                + KeyCombo.keyName(for: keyCode)
        }
        return KeyCombo.modifierSymbols(modifiers) + KeyCombo.keyName(for: keyCode)
    }

    public static func modifierSymbols(_ modifiers: UInt64) -> String {
        var s = ""
        if modifiers & ModifierMask.function != 0 { s += "fn " }
        if modifiers & ModifierMask.control != 0 { s += "⌃" }
        if modifiers & ModifierMask.option != 0 { s += "⌥" }
        if modifiers & ModifierMask.shift != 0 { s += "⇧" }
        if modifiers & ModifierMask.command != 0 { s += "⌘" }
        return s
    }

    public static func keyName(for keyCode: UInt16) -> String {
        switch keyCode {
        case Key.command: return L10n("keyCombo.leftCommand")
        case Key.rightCommand: return L10n("keyCombo.rightCommand")
        case Key.shift: return L10n("keyCombo.leftShift")
        case Key.rightShift: return L10n("keyCombo.rightShift")
        case Key.option: return L10n("keyCombo.leftOption")
        case Key.rightOption: return L10n("keyCombo.rightOption")
        case Key.control: return L10n("keyCombo.leftControl")
        case Key.rightControl: return L10n("keyCombo.rightControl")
        default: break
        }
        if let name = specialKeyNames[keyCode] { return name }
        if let name = ansiKeyNames[keyCode] { return name }
        return "Key#\(keyCode)"
    }

    static let specialKeyNames: [UInt16: String] = [
        Key.returnKey: "↩",
        Key.tab: "⇥",
        Key.space: "Space",
        Key.delete: "⌫",
        Key.escape: "Esc",
        Key.function: "fn",
        Key.capsLock: "⇪",
        117: "⌦", 115: "Home", 119: "End", 116: "PgUp", 121: "PgDn",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
    ]

    static let ansiKeyNames: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7",
        27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P",
        37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N",
        46: "M", 47: ".", 50: "`",
    ]
}
