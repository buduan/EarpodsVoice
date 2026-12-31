import Foundation

/// 长按判定状态机（纯逻辑，不依赖时钟 / UI，方便单元测试）。
///
/// 输入：按键按下 / 松开 / 计时器到期；输出：是否吞掉原事件 + 一组副作用（effects）。
/// 计时器由宿主（PressDriver）根据 `.schedule` / `.cancel` 效果实际执行。
public struct PressStateMachine: Sendable {

    public enum State: Equatable, Sendable {
        /// 空闲
        case idle
        /// 已按下，尚未达到长按阈值
        case pending
        /// 长按成立，正在录音（按键仍按住）
        case active
        /// 已松开，处于「松开延迟」等待期
        case releasing
        /// 已达最长时长并结束，等待按键松开
        case exhausted
    }

    public enum Input: Equatable, Sendable {
        case keyDown
        case keyUp
        case timerFired(Timer)
    }

    public enum Timer: String, Equatable, Hashable, Sendable, CaseIterable {
        case longPress
        case releaseDelay
        case maxDuration
    }

    public enum StopReason: String, Equatable, Sendable {
        case released
        case maxDuration
        case cancelled
    }

    public enum Effect: Equatable, Sendable {
        /// 按下瞬间：可用于麦克风预热
        case prepare
        /// 判定为短按：丢弃预热
        case cancelPrepare
        /// 判定为短按：把一次完整的「播放/暂停」交还给系统
        case emitShortPress
        case startSession
        case stopSession(StopReason)
        case schedule(Timer, TimeInterval)
        case cancel(Timer)
    }

    public enum ShortPressBehavior: String, Codable, Equatable, Sendable, CaseIterable {
        case passThrough
        case ignore
    }

    public struct Config: Equatable, Sendable {
        public var longPressThreshold: TimeInterval
        public var releaseDelay: TimeInterval
        public var maxSessionDuration: TimeInterval
        public var shortPressBehavior: ShortPressBehavior

        public init(
            longPressThreshold: TimeInterval = 0.35,
            releaseDelay: TimeInterval = 0.3,
            maxSessionDuration: TimeInterval = 120,
            shortPressBehavior: ShortPressBehavior = .passThrough
        ) {
            self.longPressThreshold = longPressThreshold
            self.releaseDelay = releaseDelay
            self.maxSessionDuration = maxSessionDuration
            self.shortPressBehavior = shortPressBehavior
        }
    }

    public struct Output: Equatable, Sendable {
        /// 是否吞掉触发此输入的原始按键事件（计时器输入无意义，恒为 true）
        public var consumed: Bool
        public var effects: [Effect]

        public init(consumed: Bool, effects: [Effect]) {
            self.consumed = consumed
            self.effects = effects
        }
    }

    public private(set) var state: State = .idle
    public var config: Config

    public init(config: Config = Config()) {
        self.config = config
    }

    public var isSessionRunning: Bool {
        state == .active || state == .releasing
    }

    public mutating func handle(_ input: Input) -> Output {
        switch (state, input) {

        // MARK: idle
        case (.idle, .keyDown):
            state = .pending
            return Output(consumed: true, effects: [
                .prepare,
                .schedule(.longPress, max(0, config.longPressThreshold)),
            ])
        case (.idle, .keyUp):
            // 孤立的松开事件（例如按住期间才启动拦截）→ 放行，避免系统按键状态卡住
            return Output(consumed: false, effects: [])

        // MARK: pending
        case (.pending, .keyUp):
            state = .idle
            var effects: [Effect] = [.cancel(.longPress), .cancelPrepare]
            if config.shortPressBehavior == .passThrough {
                effects.append(.emitShortPress)
            }
            return Output(consumed: true, effects: effects)
        case (.pending, .keyDown):
            return Output(consumed: true, effects: [])
        case (.pending, .timerFired(.longPress)):
            state = .active
            return Output(consumed: true, effects: [
                .startSession,
                .schedule(.maxDuration, max(1, config.maxSessionDuration)),
            ])

        // MARK: active
        case (.active, .keyUp):
            if config.releaseDelay <= 0 {
                state = .idle
                return Output(consumed: true, effects: [
                    .cancel(.maxDuration),
                    .stopSession(.released),
                ])
            }
            state = .releasing
            return Output(consumed: true, effects: [
                .schedule(.releaseDelay, config.releaseDelay),
            ])
        case (.active, .keyDown):
            return Output(consumed: true, effects: [])
        case (.active, .timerFired(.maxDuration)):
            state = .exhausted
            return Output(consumed: true, effects: [.stopSession(.maxDuration)])

        // MARK: releasing
        case (.releasing, .keyDown):
            // 延迟期内再次按下 → 继续同一段录音
            state = .active
            return Output(consumed: true, effects: [.cancel(.releaseDelay)])
        case (.releasing, .keyUp):
            return Output(consumed: true, effects: [])
        case (.releasing, .timerFired(.releaseDelay)):
            state = .idle
            return Output(consumed: true, effects: [
                .cancel(.maxDuration),
                .stopSession(.released),
            ])
        case (.releasing, .timerFired(.maxDuration)):
            state = .idle
            return Output(consumed: true, effects: [
                .cancel(.releaseDelay),
                .stopSession(.maxDuration),
            ])

        // MARK: exhausted
        case (.exhausted, .keyUp):
            state = .idle
            return Output(consumed: true, effects: [])
        case (.exhausted, .keyDown):
            // 松开事件丢失，视为一次新的按下
            state = .pending
            return Output(consumed: true, effects: [
                .prepare,
                .schedule(.longPress, max(0, config.longPressThreshold)),
            ])

        // MARK: 过期 / 无关计时器
        case (_, .timerFired):
            return Output(consumed: true, effects: [])
        }
    }

    /// 立即复位（例如停用接管时），返回需要执行的清理效果。
    public mutating func reset() -> [Effect] {
        defer { state = .idle }
        switch state {
        case .idle, .exhausted:
            return Timer.allCases.map { .cancel($0) }
        case .pending:
            return Timer.allCases.map { .cancel($0) } + [.cancelPrepare]
        case .active, .releasing:
            return Timer.allCases.map { .cancel($0) } + [.stopSession(.cancelled)]
        }
    }
}
