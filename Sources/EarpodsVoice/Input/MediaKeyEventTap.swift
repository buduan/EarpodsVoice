import AppKit
import CoreGraphics
import EarpodsCore

/// 接管来源的统一回调：返回 true 表示吞掉该事件。
@MainActor
protocol TriggerSourceDelegate: AnyObject {
    func triggerSource(didReceive isDown: Bool) -> Bool
}

/// 基于 CGEventTap 的媒体键拦截（需要辅助功能权限）。
@MainActor
final class MediaKeyEventTap {
    weak var delegate: TriggerSourceDelegate?

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    var isInstalled: Bool { tap != nil }

    /// 安装拦截；没有辅助功能权限时返回 false。
    @discardableResult
    func install() -> Bool {
        guard tap == nil else { return true }
        let mask = CGEventMask(1) << CGEventMask(MediaKeyCodec.systemDefinedEventType)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: mediaKeyTapCallback,
            userInfo: refcon
        ) else {
            return false
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.runLoopSource = source
        DiagnosticsLog.shared.info(L10n("log.eventTapInstalled"))
        return true
    }

    func uninstall() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        if tap != nil {
            DiagnosticsLog.shared.info(L10n("log.eventTapRemoved"))
        }
        tap = nil
        runLoopSource = nil
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // 系统因超时 / 用户输入禁用了拦截 → 立刻恢复
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            let reason = type == .tapDisabledByTimeout ? "timeout" : "userInput"
            DiagnosticsLog.shared.warning(L10n("log.eventTapDisabled", ["reason": reason]))
            return Unmanaged.passUnretained(event)
        }
        guard type.rawValue == MediaKeyCodec.systemDefinedEventType else {
            return Unmanaged.passUnretained(event)
        }
        // 自己注入的事件直接放行
        if event.getIntegerValueField(.eventSourceUserData) == MediaKeyCodec.injectedEventMarker {
            return Unmanaged.passUnretained(event)
        }
        guard let nsEvent = NSEvent(cgEvent: event),
              nsEvent.subtype.rawValue == MediaKeyCodec.auxControlButtonsSubtype,
              let decoded = MediaKeyCodec.decode(data1: nsEvent.data1),
              decoded.keyType == .play else {
            return Unmanaged.passUnretained(event)
        }

        DiagnosticsLog.shared.event("PLAY \(decoded.isDown ? "down" : "up")\(decoded.isRepeat ? " (repeat)" : "")  \(L10n("log.eventTapTag"))")

        if decoded.isRepeat {
            // 自动重复：只在会话相关状态下吞掉，避免状态机被干扰
            return nil
        }
        let consumed = delegate?.triggerSource(didReceive: decoded.isDown) ?? false
        return consumed ? nil : Unmanaged.passUnretained(event)
    }
}

private func mediaKeyTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<MediaKeyEventTap>.fromOpaque(refcon).takeUnretainedValue()
    // 拦截源挂在主 RunLoop 上，回调必然在主线程
    return MainActor.assumeIsolated {
        tap.handle(type: type, event: event)
    }
}
