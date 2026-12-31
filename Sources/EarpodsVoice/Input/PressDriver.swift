import EarpodsCore
import Foundation

@MainActor
protocol PressDriverDelegate: AnyObject {
    func pressDriverPrepare()
    func pressDriverCancelPrepare()
    func pressDriverEmitShortPress()
    func pressDriverStartSession()
    func pressDriverStopSession(_ reason: PressStateMachine.StopReason)
}

/// 把纯逻辑状态机接到真实世界：计时器 → DispatchWorkItem，效果 → 委托回调。
@MainActor
final class PressDriver: TriggerSourceDelegate {
    weak var delegate: PressDriverDelegate?

    private var machine: PressStateMachine
    private var timers: [PressStateMachine.Timer: DispatchWorkItem] = [:]

    var state: PressStateMachine.State { machine.state }

    init(config: PressStateMachine.Config) {
        machine = PressStateMachine(config: config)
    }

    func updateConfig(_ config: PressStateMachine.Config) {
        machine.config = config
    }

    // MARK: TriggerSourceDelegate

    func triggerSource(didReceive isDown: Bool) -> Bool {
        process(isDown ? .keyDown : .keyUp)
    }

    /// 手动输入（菜单「测试录音」等）
    func simulate(_ input: PressStateMachine.Input) {
        _ = process(input)
    }

    func reset() {
        apply(machine.reset())
    }

    // MARK: 内部

    @discardableResult
    private func process(_ input: PressStateMachine.Input) -> Bool {
        let before = machine.state
        let output = machine.handle(input)
        if before != machine.state {
            DiagnosticsLog.shared.event(L10n("log.pressStateTransition", ["before": "\(before)", "after": "\(machine.state)", "input": Self.describe(input)]))
        }
        apply(output.effects)
        return output.consumed
    }

    private func apply(_ effects: [PressStateMachine.Effect]) {
        for effect in effects {
            switch effect {
            case .schedule(let timer, let delay):
                timers[timer]?.cancel()
                let item = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.timers[timer] = nil
                    self.process(.timerFired(timer))
                }
                timers[timer] = item
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
            case .cancel(let timer):
                timers[timer]?.cancel()
                timers[timer] = nil
            case .prepare, .cancelPrepare, .emitShortPress, .startSession, .stopSession:
                // 异步执行，保证事件拦截回调尽快返回
                DispatchQueue.main.async { [weak self] in
                    self?.dispatch(effect)
                }
            }
        }
    }

    private func dispatch(_ effect: PressStateMachine.Effect) {
        guard let delegate else { return }
        switch effect {
        case .prepare: delegate.pressDriverPrepare()
        case .cancelPrepare: delegate.pressDriverCancelPrepare()
        case .emitShortPress: delegate.pressDriverEmitShortPress()
        case .startSession: delegate.pressDriverStartSession()
        case .stopSession(let reason): delegate.pressDriverStopSession(reason)
        case .schedule, .cancel: break
        }
    }

    private static func describe(_ input: PressStateMachine.Input) -> String {
        switch input {
        case .keyDown: return L10n("log.inputKeyDown")
        case .keyUp: return L10n("log.inputKeyUp")
        case .timerFired(let t): return L10n("log.inputTimer", ["name": t.rawValue])
        }
    }
}
