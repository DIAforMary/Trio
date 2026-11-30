import Foundation
import Testing

@testable import Trio

/// Fork feature (branch `libre-1min-display`): insulin pause rules.
@Suite("InsulinPause: durations, end time and resume decisions") struct InsulinPauseTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func state(minutes: Int = 30) -> InsulinPause.State {
        InsulinPause.State(
            startDate: start,
            endDate: start.addingTimeInterval(TimeInterval(minutes * 60)),
            source: .trio
        )
    }

    @Test("Durations: 5 … 120 min accepted, everything else rejected") func validation() {
        #expect(InsulinPause.validatedMinutes(nil) == nil)
        #expect(InsulinPause.validatedMinutes(0) == nil)
        #expect(InsulinPause.validatedMinutes(4) == nil)
        #expect(InsulinPause.validatedMinutes(5) == 5)
        #expect(InsulinPause.validatedMinutes(120) == 120)
        #expect(InsulinPause.validatedMinutes(121) == nil)
        #expect(InsulinPause.validatedMinutes(-30) == nil)
        for minutes in InsulinPause.offeredMinutes {
            #expect(InsulinPause.validatedMinutes(minutes) == minutes)
        }
    }

    @Test("End time is never more than 2 h away") func endDateClamped() {
        #expect(InsulinPause.endDate(startingAt: start, minutes: 30) == start.addingTimeInterval(1800))
        #expect(InsulinPause.endDate(startingAt: start, minutes: 999) == start.addingTimeInterval(7200))
        #expect(InsulinPause.endDate(startingAt: start, minutes: 1) == start.addingTimeInterval(300))
    }

    @Test("No pause: nothing to do") func noPause() {
        #expect(InsulinPause.nextAction(state: nil, now: start, pumpSuspended: true) == .none)
        #expect(InsulinPause.nextAction(state: nil, now: start, pumpSuspended: false) == .none)
    }

    @Test("Running pause, pump suspended: wait until the end") func waitWhileRunning() {
        let running = state()
        #expect(InsulinPause.nextAction(state: running, now: start.addingTimeInterval(60), pumpSuspended: true) == .none)
        #expect(InsulinPause.nextAction(state: running, now: start.addingTimeInterval(1799), pumpSuspended: true) == .none)
    }

    @Test("Time is up: resume (also when the pump state is unknown)") func resumeAtEnd() {
        let running = state()
        #expect(InsulinPause.nextAction(state: running, now: start.addingTimeInterval(1800), pumpSuspended: true) == .resume)
        #expect(InsulinPause.nextAction(state: running, now: start.addingTimeInterval(4000), pumpSuspended: nil) == .resume)
    }

    @Test("Pump delivers again before the end: forget the pause") func resumedElsewhere() {
        let running = state()
        #expect(InsulinPause.nextAction(state: running, now: start.addingTimeInterval(120), pumpSuspended: false) == .forget)
        #expect(InsulinPause.nextAction(state: running, now: start.addingTimeInterval(1800), pumpSuspended: false) == .forget)
    }

    @Test("Stale pump status right after the suspend is ignored for 2 min") func gracePeriod() {
        let running = state()
        #expect(InsulinPause.nextAction(state: running, now: start.addingTimeInterval(5), pumpSuspended: false) == .none)
        #expect(InsulinPause.nextAction(state: running, now: start.addingTimeInterval(119), pumpSuspended: false) == .none)
    }

    @Test("Pump in transition (suspending/resuming): wait") func transition() {
        let running = state()
        #expect(InsulinPause.nextAction(state: running, now: start.addingTimeInterval(60), pumpSuspended: nil) == .none)
    }

    @Test("Failed resume is reported at once, then every 5 min") func failureNotices() {
        #expect(InsulinPause.shouldNotifyFailure(lastNotice: nil, now: start))
        #expect(!InsulinPause.shouldNotifyFailure(lastNotice: start, now: start.addingTimeInterval(299)))
        #expect(InsulinPause.shouldNotifyFailure(lastNotice: start, now: start.addingTimeInterval(300)))
    }

    @Test("Remaining time text") func remainingText() {
        #expect(InsulinPause.remainingText(0) == "0:00")
        #expect(InsulinPause.remainingText(59.2) == "1:00")
        #expect(InsulinPause.remainingText(1385) == "23:05")
    }

    @Test("State survives a restart (stored and loaded)") func persistence() throws {
        let defaults = try #require(UserDefaults(suiteName: "InsulinPauseTests"))
        defaults.removePersistentDomain(forName: "InsulinPauseTests")
        var running = state(minutes: 45)
        running.source = .remote
        running.failedResumeAttempts = 2
        InsulinPause.saveState(running, to: defaults)
        #expect(InsulinPause.loadState(from: defaults) == running)
        InsulinPause.saveState(nil, to: defaults)
        #expect(InsulinPause.loadState(from: defaults) == nil)
    }
}
