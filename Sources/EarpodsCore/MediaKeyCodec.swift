import Foundation

/// macOS 媒体键（NX_SYSDEFINED, subtype 8）的 data1 编解码。
///
/// data1 布局：`keyCode << 16 | keyFlags`，其中 keyFlags 的高字节是按键状态
/// （0x0A = 按下，0x0B = 松开），bit0 表示自动重复。
public enum MediaKeyCodec {

    /// CGEventType 的原始值：NX_SYSDEFINED
    public static let systemDefinedEventType: UInt32 = 14
    /// 媒体键所在的 NSEvent subtype（NX_SUBTYPE_AUX_CONTROL_BUTTONS）
    public static let auxControlButtonsSubtype: Int16 = 8

    /// 用于标记本 App 自己注入的事件，拦截回调遇到它直接放行。
    public static let injectedEventMarker: Int64 = 0x4550_5643 // "EPVC"

    public enum KeyType: Int32, Sendable, CaseIterable {
        case soundUp = 0        // NX_KEYTYPE_SOUND_UP
        case soundDown = 1      // NX_KEYTYPE_SOUND_DOWN
        case mute = 7           // NX_KEYTYPE_MUTE
        case play = 16          // NX_KEYTYPE_PLAY
        case next = 17          // NX_KEYTYPE_NEXT
        case previous = 18      // NX_KEYTYPE_PREVIOUS
        case fast = 19          // NX_KEYTYPE_FAST
        case rewind = 20        // NX_KEYTYPE_REWIND

        public var displayName: String {
            switch self {
            case .soundUp: return "VOL+"
            case .soundDown: return "VOL-"
            case .mute: return "MUTE"
            case .play: return "PLAY"
            case .next: return "NEXT"
            case .previous: return "PREV"
            case .fast: return "FAST"
            case .rewind: return "REWIND"
            }
        }
    }

    public struct Decoded: Equatable, Sendable {
        public var keyCode: Int32
        public var isDown: Bool
        public var isRepeat: Bool

        public init(keyCode: Int32, isDown: Bool, isRepeat: Bool) {
            self.keyCode = keyCode
            self.isDown = isDown
            self.isRepeat = isRepeat
        }

        public var keyType: KeyType? { KeyType(rawValue: keyCode) }
    }

    public static let keyDownState: Int = 0x0A
    public static let keyUpState: Int = 0x0B

    /// 解析 data1；状态字节既不是按下也不是松开时返回 nil。
    public static func decode(data1: Int) -> Decoded? {
        let keyCode = Int32((data1 & 0xFFFF_0000) >> 16)
        let keyFlags = data1 & 0x0000_FFFF
        let state = (keyFlags & 0xFF00) >> 8
        let isRepeat = (keyFlags & 0x1) == 0x1
        switch state {
        case keyDownState:
            return Decoded(keyCode: keyCode, isDown: true, isRepeat: isRepeat)
        case keyUpState:
            return Decoded(keyCode: keyCode, isDown: false, isRepeat: isRepeat)
        default:
            return nil
        }
    }

    public static func encode(keyCode: Int32, isDown: Bool, isRepeat: Bool = false) -> Int {
        let state = isDown ? keyDownState : keyUpState
        return (Int(keyCode) << 16) | (state << 8) | (isRepeat ? 1 : 0)
    }

    /// NSEvent 的 modifierFlags 原始值（系统惯例：按下 0xA00，松开 0xB00）
    public static func modifierFlagsRaw(isDown: Bool) -> UInt {
        isDown ? 0xA00 : 0xB00
    }

    // MARK: - HID Consumer Page（0x0C）

    public static let consumerUsagePage: UInt32 = 0x0C
    public static let consumerControlUsage: UInt32 = 0x01

    public enum ConsumerUsage {
        public static let play: UInt32 = 0xB0
        public static let pause: UInt32 = 0xB1
        public static let scanNext: UInt32 = 0xB5
        public static let scanPrevious: UInt32 = 0xB6
        public static let playPause: UInt32 = 0xCD
        public static let mute: UInt32 = 0xE2
        public static let volumeUp: UInt32 = 0xE9
        public static let volumeDown: UInt32 = 0xEA
    }

    /// 是否是「中间键」（播放/暂停类）
    public static func isPlayPauseUsage(page: UInt32, usage: UInt32) -> Bool {
        page == consumerUsagePage && (usage == ConsumerUsage.playPause || usage == ConsumerUsage.play)
    }

    /// HID 独占模式下需要转发给系统的其它按键
    public static func forwardedKeyType(page: UInt32, usage: UInt32) -> KeyType? {
        guard page == consumerUsagePage else { return nil }
        switch usage {
        case ConsumerUsage.volumeUp: return .soundUp
        case ConsumerUsage.volumeDown: return .soundDown
        case ConsumerUsage.mute: return .mute
        case ConsumerUsage.scanNext: return .next
        case ConsumerUsage.scanPrevious: return .previous
        case ConsumerUsage.pause: return .play
        default: return nil
        }
    }
}
