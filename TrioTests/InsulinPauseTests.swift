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

/// Fork feature (branch `libre-1min-display`): automatic insulin pause rules.
@Suite("AutoInsulinPause: when an automatic pause starts") struct AutoInsulinPauseTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func reading(_ id: Int, mgdl: Int, secondsAgo: TimeInterval) -> AutoInsulinPause.Reading {
        AutoInsulinPause.Reading(id: "r\(id)", date: now.addingTimeInterval(-secondsAgo), mgdl: mgdl)
    }

    private func context(
        enabled: Bool = true,
        latest: Int = 76,
        previous: Int? = 78,
        latestAge: TimeInterval = 10,
        gap: TimeInterval = 60,
        iob: Decimal? = 1.4,
        iobAge: TimeInterval = 120,
        pauseRunning: Bool = false,
        pumpSuspended: Bool? = false,
        lastPauseEnd: Date? = nil
    ) -> AutoInsulinPause.Context {
        var settings = AutoInsulinPause.Settings()
        settings.enabled = enabled
        return AutoInsulinPause.Context(
            settings: settings,
            latest: reading(2, mgdl: latest, secondsAgo: latestAge),
            previous: previous.map { reading(1, mgdl: $0, secondsAgo: latestAge + gap) },
            iob: iob,
            iobDate: iob == nil ? nil : now.addingTimeInterval(-iobAge),
            now: now,
            pauseRunning: pauseRunning,
            pumpSuspended: pumpSuspended,
            lastPauseEnd: lastPauseEnd
        )
    }

    @Test("Defaults: off, 80 mg/dL, IOB 1 U, 30 min") func defaults() {
        let settings = AutoInsulinPause.Settings()
        #expect(settings.enabled == false)
        #expect(settings.thresholdMgdl == 80)
        #expect(settings.minimumIOB == 1)
        #expect(settings.minutes == 30)
    }

    @Test("Two low minute readings and IOB ≥ 1 U: start") func starts() {
        #expect(AutoInsulinPause.decide(context()) == .start(reason: "76 mg/dL, IOB 1.4 U"))
        #expect(AutoInsulinPause.decide(context(iob: 1)) == .start(reason: "76 mg/dL, IOB 1.0 U"))
    }

    @Test("Switched off: never starts") func disabled() {
        #expect(AutoInsulinPause.decide(context(enabled: false)) == .skip(.disabled))
    }

    @Test("80 mg/dL is not below 80") func threshold() {
        #expect(AutoInsulinPause.decide(context(latest: 80)) == .skip(.notLow))
        #expect(AutoInsulinPause.decide(context(latest: 79, previous: 79)) == .start(reason: "79 mg/dL, IOB 1.4 U"))
    }

    @Test("A single low reading is not enough") func needsConfirmation() {
        #expect(AutoInsulinPause.decide(context(previous: nil)) == .skip(.notConfirmed))
        #expect(AutoInsulinPause.decide(context(previous: 85)) == .skip(.notConfirmed))
        #expect(AutoInsulinPause.decide(context(gap: 400)) == .skip(.notConfirmed))
    }

    @Test("Old reading: no start") func oldReading() {
        #expect(AutoInsulinPause.decide(context(latestAge: 300)) == .skip(.readingTooOld))
    }

    @Test("IOB below 1 U, unknown or older than 15 min: no start") func iob() {
        #expect(AutoInsulinPause.decide(context(iob: 0.9)) == .skip(.iobTooLow))
        #expect(AutoInsulinPause.decide(context(iob: -0.3)) == .skip(.iobTooLow))
        #expect(AutoInsulinPause.decide(context(iob: nil)) == .skip(.iobUnknownOrStale))
        #expect(AutoInsulinPause.decide(context(iobAge: 16 * 60)) == .skip(.iobUnknownOrStale))
    }

    @Test("Already paused or pump suspended: no new pause") func alreadyPaused() {
        #expect(AutoInsulinPause.decide(context(pauseRunning: true)) == .skip(.alreadyPaused))
        #expect(AutoInsulinPause.decide(context(pumpSuspended: true)) == .skip(.pumpSuspended))
        #expect(AutoInsulinPause.decide(context(pumpSuspended: nil)) == .start(reason: "76 mg/dL, IOB 1.4 U"))
    }

    @Test("No new automatic pause within 30 min after a pause ended") func cooldown() {
        #expect(AutoInsulinPause.decide(context(lastPauseEnd: now.addingTimeInterval(-10 * 60))) == .skip(.coolingDown))
        #expect(AutoInsulinPause.decide(context(lastPauseEnd: now.addingTimeInterval(-30 * 60))) == .start(reason: "76 mg/dL, IOB 1.4 U"))
    }

    @Test("Settings are kept within safe limits") func clamping() {
        var settings = AutoInsulinPause.Settings()
        settings.thresholdMgdl = 150
        settings.minimumIOB = 0
        settings.minutes = 500
        let clamped = AutoInsulinPause.clamped(settings)
        #expect(clamped.thresholdMgdl == 100)
        #expect(clamped.minimumIOB == 0.5)
        #expect(clamped.minutes == 120)
    }

    @Test("Settings are stored and loaded") func persistence() throws {
        let defaults = try #require(UserDefaults(suiteName: "AutoInsulinPauseTests"))
        defaults.removePersistentDomain(forName: "AutoInsulinPauseTests")
        #expect(AutoInsulinPause.loadSettings(from: defaults) == AutoInsulinPause.Settings())
        var settings = AutoInsulinPause.Settings()
        settings.enabled = true
        settings.thresholdMgdl = 75
        AutoInsulinPause.saveSettings(settings, to: defaults)
        #expect(AutoInsulinPause.loadSettings(from: defaults) == settings)
    }
}

