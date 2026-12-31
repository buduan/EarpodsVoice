import Testing
@testable import EarpodsCore

@Suite("PressStateMachine")
struct PressStateMachineTests {

    func makeMachine(
        threshold: Double = 0.35,
        releaseDelay: Double = 0.3,
        max: Double = 120,
        shortPress: PressStateMachine.ShortPressBehavior = .passThrough
    ) -> PressStateMachine {
        PressStateMachine(config: .init(
            longPressThreshold: threshold,
            releaseDelay: releaseDelay,
            maxSessionDuration: max,
            shortPressBehavior: shortPress
        ))
    }

    @Test func shortPressPassesThrough() {
        var m = makeMachine()
        let down = m.handle(.keyDown)
        #expect(down.consumed)
        #expect(down.effects == [.prepare, .schedule(.longPress, 0.35)])
        #expect(m.state == .pending)

        let up = m.handle(.keyUp)
        #expect(up.consumed)
        #expect(up.effects == [.cancel(.longPress), .cancelPrepare, .emitShortPress])
        #expect(m.state == .idle)
    }

    @Test func shortPressIgnoredWhenConfigured() {
        var m = makeMachine(shortPress: .ignore)
        _ = m.handle(.keyDown)
        let up = m.handle(.keyUp)
        #expect(up.effects == [.cancel(.longPress), .cancelPrepare])
    }

    @Test func longPressStartsSessionAndReleaseDelayStops() {
        var m = makeMachine()
        _ = m.handle(.keyDown)
        let fire = m.handle(.timerFired(.longPress))
        #expect(fire.effects == [.startSession, .schedule(.maxDuration, 120)])
        #expect(m.state == .active)
        #expect(m.isSessionRunning)

        let up = m.handle(.keyUp)
        #expect(up.effects == [.schedule(.releaseDelay, 0.3)])
        #expect(m.state == .releasing)
        #expect(m.isSessionRunning)

        let release = m.handle(.timerFired(.releaseDelay))
        #expect(release.effects == [.cancel(.maxDuration), .stopSession(.released)])
        #expect(m.state == .idle)
    }

    @Test func zeroReleaseDelayStopsImmediately() {
        var m = makeMachine(releaseDelay: 0)
        _ = m.handle(.keyDown)
        _ = m.handle(.timerFired(.longPress))
        let up = m.handle(.keyUp)
        #expect(up.effects == [.cancel(.maxDuration), .stopSession(.released)])
        #expect(m.state == .idle)
    }

    @Test func repressDuringReleaseDelayContinuesSession() {
        var m = makeMachine()
        _ = m.handle(.keyDown)
        _ = m.handle(.timerFired(.longPress))
        _ = m.handle(.keyUp)
        let again = m.handle(.keyDown)
        #expect(again.consumed)
        #expect(again.effects == [.cancel(.releaseDelay)])
        #expect(m.state == .active)
        // 再次松开重新计时
        let up = m.handle(.keyUp)
        #expect(up.effects == [.schedule(.releaseDelay, 0.3)])
    }

    @Test func maxDurationWhileHolding() {
        var m = makeMachine()
        _ = m.handle(.keyDown)
        _ = m.handle(.timerFired(.longPress))
        let max = m.handle(.timerFired(.maxDuration))
        #expect(max.effects == [.stopSession(.maxDuration)])
        #expect(m.state == .exhausted)
        // 后续松开被吞掉，回到空闲，不会再次结束
        let up = m.handle(.keyUp)
        #expect(up.consumed)
        #expect(up.effects.isEmpty)
        #expect(m.state == .idle)
    }

    @Test func maxDurationDuringReleaseDelay() {
        var m = makeMachine()
        _ = m.handle(.keyDown)
        _ = m.handle(.timerFired(.longPress))
        _ = m.handle(.keyUp)
        let max = m.handle(.timerFired(.maxDuration))
        #expect(max.effects == [.cancel(.releaseDelay), .stopSession(.maxDuration)])
        #expect(m.state == .idle)
    }

    @Test func strayKeyUpInIdleIsNotConsumed() {
        var m = makeMachine()
        let up = m.handle(.keyUp)
        #expect(!up.consumed)
        #expect(up.effects.isEmpty)
    }

    @Test func staleTimersAreIgnored() {
        var m = makeMachine()
        let r1 = m.handle(.timerFired(.longPress))
        #expect(r1.effects.isEmpty)
        _ = m.handle(.keyDown)
        let r2 = m.handle(.timerFired(.releaseDelay))
        #expect(r2.effects.isEmpty)
        #expect(m.state == .pending)
    }

    @Test func keyDownInExhaustedStartsNewPress() {
        var m = makeMachine()
        _ = m.handle(.keyDown)
        _ = m.handle(.timerFired(.longPress))
        _ = m.handle(.timerFired(.maxDuration))
        let down = m.handle(.keyDown)
        #expect(down.effects == [.prepare, .schedule(.longPress, 0.35)])
        #expect(m.state == .pending)
    }

    @Test func duplicateKeyDownsAreSwallowed() {
        var m = makeMachine()
        _ = m.handle(.keyDown)
        let dup = m.handle(.keyDown)
        #expect(dup.consumed && dup.effects.isEmpty)
        _ = m.handle(.timerFired(.longPress))
        let dup2 = m.handle(.keyDown)
        #expect(dup2.consumed && dup2.effects.isEmpty)
    }

    @Test func resetStopsRunningSession() {
        var m = makeMachine()
        _ = m.handle(.keyDown)
        _ = m.handle(.timerFired(.longPress))
        let effects = m.reset()
        #expect(effects.contains(.stopSession(.cancelled)))
        #expect(effects.contains(.cancel(.maxDuration)))
        #expect(m.state == .idle)
    }

    @Test func resetDuringPendingCancelsPrepare() {
        var m = makeMachine()
        _ = m.handle(.keyDown)
        let effects = m.reset()
        #expect(effects.contains(.cancelPrepare))
        #expect(!effects.contains(.stopSession(.cancelled)))
    }
}
