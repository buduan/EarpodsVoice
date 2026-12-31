import EarpodsCore
import Foundation

/// 输入法语音绑定会话（如微信输入法、系统听写等）：
/// - 长按开始：（可选）切换到指定输入法 → 等待 → 按住或点击触发快捷键；
/// - 松开结束：松开或再次点击触发快捷键 →（可选）延迟恢复原输入法；
/// - 文字上屏由输入法自身负责。
@MainActor
final class InputMethodSession: RecognitionSession {
    let needsAudio = false
    let producesText = false

    private let settings: InputMethodBindingSettings
    private var previousInputSourceID: String?
    private var isHoldingKey = false
    private var isStarted = false

    init(settings: InputMethodBindingSettings) {
        self.settings = settings
    }

    func start(audio: AudioRun?, events: SessionEvents) async throws {
        if settings.switchInputSource, !settings.inputSourceID.isEmpty {
            let current = InputSourceManager.currentSourceID()
            if current != settings.inputSourceID {
                previousInputSourceID = current
                if InputSourceManager.select(id: settings.inputSourceID) {
                    DiagnosticsLog.shared.info(L10n("status.switchedInputSource", ["source": settings.inputSourceID]))
                    let waitMs = max(0, settings.startDelayMs)
                    if waitMs > 0 {
                        try? await Task.sleep(nanoseconds: UInt64(waitMs) * 1_000_000)
                    }
                }
            }
        }

        guard !Task.isCancelled else { return }

        switch settings.mode {
        case .hold:
            KeySimulator.keyDown(settings.trigger)
            isHoldingKey = true
            isStarted = true
            events.onStatusNote(L10n("status.imeHoldingKey", ["combo": settings.trigger.displayString]))
            DiagnosticsLog.shared.event(L10n("status.imePressKey", ["combo": settings.trigger.displayString]))
        case .toggle:
            let interval = Double(max(20, settings.tapIntervalMs)) / 1000.0
            await KeySimulator.tap(settings.trigger, count: settings.tapCount, interval: interval)
            isStarted = true
            events.onStatusNote(L10n("status.imeTappedKey", ["combo": settings.trigger.displayString, "count": "\(max(1, settings.tapCount))"]))
            DiagnosticsLog.shared.event(L10n("status.imeTapCount", ["combo": settings.trigger.displayString, "count": "\(max(1, settings.tapCount))"]))
        }
    }

    func finish() async throws -> String? {
        await stopTriggerIfNeeded()
        scheduleRestoreInputSourceIfNeeded()
        return nil
    }

    func cancel() {
        if isHoldingKey {
            KeySimulator.keyUp(settings.trigger)
            isHoldingKey = false
            DiagnosticsLog.shared.event(L10n("status.imeCancelRelease", ["combo": settings.trigger.displayString]))
        } else if isStarted, settings.mode == .toggle {
            let trigger = settings.trigger
            let count = settings.tapCount
            let interval = Double(max(20, settings.tapIntervalMs)) / 1000.0
            Task { @MainActor in
                await KeySimulator.tap(trigger, count: count, interval: interval)
            }
        }
        isStarted = false
        scheduleRestoreInputSourceIfNeeded()
    }

    private func stopTriggerIfNeeded() async {
        guard isStarted else { return }
        isStarted = false
        switch settings.mode {
        case .hold:
            if isHoldingKey {
                KeySimulator.keyUp(settings.trigger)
                isHoldingKey = false
                DiagnosticsLog.shared.event(L10n("status.imeRelease", ["combo": settings.trigger.displayString]))
            }
        case .toggle:
            let interval = Double(max(20, settings.tapIntervalMs)) / 1000.0
            await KeySimulator.tap(settings.trigger, count: settings.tapCount, interval: interval)
            DiagnosticsLog.shared.event(L10n("status.imeEndTap", ["combo": settings.trigger.displayString, "count": "\(max(1, settings.tapCount))"]))
        }
    }

    private func scheduleRestoreInputSourceIfNeeded() {
        guard settings.switchInputSource,
              settings.restoreInputSource,
              let prev = previousInputSourceID else { return }
        previousInputSourceID = nil
        let delayMs = max(100, settings.restoreDelayMs)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delayMs) * 1_000_000)
            if InputSourceManager.select(id: prev) {
                DiagnosticsLog.shared.info(L10n("status.restoredInputSource", ["source": prev]))
            }
        }
    }
}
