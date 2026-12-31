import EarpodsCore
import Foundation
import IOKit.hid

/// 基于 IOKit HID 独占耳机设备（需要输入监控权限）。
/// 仅匹配名称符合过滤条件的 Consumer Control 设备，键盘 F8 等不受影响。
@MainActor
final class HIDHeadsetSource {
    weak var delegate: TriggerSourceDelegate?

    private var manager: IOHIDManager?
    private var seizedDevices: [IOHIDDevice] = []
    private var trigger = TriggerSettings()

    private(set) var seizedDeviceNames: [String] = []
    var isRunning: Bool { manager != nil }

    private static var consumerMatching: CFDictionary {
        [
            kIOHIDDeviceUsagePageKey as String: Int(MediaKeyCodec.consumerUsagePage),
            kIOHIDDeviceUsageKey as String: Int(MediaKeyCodec.consumerControlUsage),
        ] as CFDictionary
    }

    func start(trigger: TriggerSettings) {
        stop()
        self.trigger = trigger
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, Self.consumerMatching)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, hidDeviceMatched, refcon)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, hidDeviceRemoved, refcon)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        self.manager = manager
        DiagnosticsLog.shared.info("HID 耳机监听已启动，匹配：\(trigger.hidProductFilter)")
    }

    func stop() {
        for device in seizedDevices {
            IOHIDDeviceRegisterInputValueCallback(device, nil, nil)
            IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
        }
        seizedDevices.removeAll()
        seizedDeviceNames.removeAll()
        if let manager {
            IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
            IOHIDManagerRegisterDeviceRemovalCallback(manager, nil, nil)
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            DiagnosticsLog.shared.info("HID 耳机监听已停止")
        }
        manager = nil
    }

    static func productName(of device: IOHIDDevice) -> String? {
        IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String
    }

    /// 当前连接的所有 Consumer Control 设备名称（设置页展示用）
    static func connectedConsumerDeviceNames() -> [String] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, consumerMatching)
        guard let set = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else { return [] }
        return Array(Set(set.compactMap { productName(of: $0) })).sorted()
    }

    fileprivate func deviceMatched(_ device: IOHIDDevice) {
        let name = Self.productName(of: device)
        guard trigger.hidProductMatches(name) else {
            DiagnosticsLog.shared.event("HID 设备不匹配，忽略：\(name ?? "未知")")
            return
        }
        guard !seizedDevices.contains(where: { $0 === device }) else { return }
        let result = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
        guard result == kIOReturnSuccess else {
            DiagnosticsLog.shared.error("独占 HID 设备失败（\(String(format: "0x%08X", result))）：\(name ?? "未知")。请检查「输入监控」权限。")
            return
        }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputValueCallback(device, hidValueReceived, refcon)
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        seizedDevices.append(device)
        seizedDeviceNames.append(name ?? "未知设备")
        DiagnosticsLog.shared.info("已独占 HID 设备：\(name ?? "未知")")
    }

    fileprivate func deviceRemoved(_ device: IOHIDDevice) {
        guard let index = seizedDevices.firstIndex(where: { $0 === device }) else { return }
        seizedDevices.remove(at: index)
        if seizedDeviceNames.indices.contains(index) {
            let name = seizedDeviceNames.remove(at: index)
            DiagnosticsLog.shared.info("HID 设备已断开：\(name)")
        }
        // 拔出时若正在按住，补一个松开，避免状态机卡住
        _ = delegate?.triggerSource(didReceive: false)
    }

    fileprivate func valueReceived(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        let page = IOHIDElementGetUsagePage(element)
        let usage = IOHIDElementGetUsage(element)
        let integer = IOHIDValueGetIntegerValue(value)
        let isDown = integer != 0

        if MediaKeyCodec.isPlayPauseUsage(page: page, usage: usage) {
            DiagnosticsLog.shared.event("PLAY \(isDown ? "down" : "up")  [HID]")
            _ = delegate?.triggerSource(didReceive: isDown)
        } else if let key = MediaKeyCodec.forwardedKeyType(page: page, usage: usage) {
            DiagnosticsLog.shared.event("\(key.displayName) \(isDown ? "down" : "up")  [HID → 转发]")
            MediaKeyInjector.post(key, isDown: isDown)
        } else if page == MediaKeyCodec.consumerUsagePage, usage != 0, usage != 0xFFFF_FFFF {
            DiagnosticsLog.shared.event(String(format: "HID 未处理按键 page=0x%02X usage=0x%02X value=%ld", page, usage, integer))
        }
    }
}

private func hidDeviceMatched(context: UnsafeMutableRawPointer?, result: IOReturn, sender: UnsafeMutableRawPointer?, device: IOHIDDevice) {
    guard let context else { return }
    let source = Unmanaged<HIDHeadsetSource>.fromOpaque(context).takeUnretainedValue()
    MainActor.assumeIsolated { source.deviceMatched(device) }
}

private func hidDeviceRemoved(context: UnsafeMutableRawPointer?, result: IOReturn, sender: UnsafeMutableRawPointer?, device: IOHIDDevice) {
    guard let context else { return }
    let source = Unmanaged<HIDHeadsetSource>.fromOpaque(context).takeUnretainedValue()
    MainActor.assumeIsolated { source.deviceRemoved(device) }
}

private func hidValueReceived(context: UnsafeMutableRawPointer?, result: IOReturn, sender: UnsafeMutableRawPointer?, value: IOHIDValue) {
    guard let context else { return }
    let source = Unmanaged<HIDHeadsetSource>.fromOpaque(context).takeUnretainedValue()
    MainActor.assumeIsolated { source.valueReceived(value) }
}
