import Foundation
import Testing

@testable import Trio

/// Fork feature (branch `libre-1min-display`): insulin suspend rules.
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
        #expect(InsulinPause.nextAction(state: running, now: start.addingTimeInterval(1800), pumpSuspended: true) == .resume(.timeUp))
        #expect(InsulinPause.nextAction(state: running, now: start.addingTimeInterval(4000), pumpSuspended: nil) == .resume(.timeUp))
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

    private func automaticState() -> InsulinPause.State {
        var s = InsulinPause.State(startDate: start, endDate: nil, source: .automatic, reason: "76 mg/dL, IOB 1.4 U")
        s.resumeAtMgdl = 80
        s.lastReadingDate = start
        s.lastReadingMgdl = 76
        return s
    }

    @Test("Automatic suspend has no end time: no resume while glucose is low") func automaticNoEnd() {
        var running = automaticState()
        #expect(running.isAutomatic)
        #expect(running.remaining(at: start) == nil)
        running.lastReadingDate = start.addingTimeInterval(3 * 3600)
        #expect(InsulinPause.nextAction(state: running, now: start.addingTimeInterval(3 * 3600 + 60), pumpSuspended: true) == .none)
        #expect(InsulinPause.glucoseAction(state: running, readingDate: start.addingTimeInterval(600), mgdl: 79) == .none)
    }

    @Test("Automatic suspend ends at the first reading ≥ 80 mg/dL") func automaticGlucoseResume() {
        let running = automaticState()
        #expect(InsulinPause.glucoseAction(state: running, readingDate: start.addingTimeInterval(600), mgdl: 79) == .none)
        #expect(InsulinPause.glucoseAction(state: running, readingDate: start.addingTimeInterval(600), mgdl: 80) == .resume(.glucoseRecovered(80)))
        #expect(InsulinPause.glucoseAction(state: running, readingDate: start.addingTimeInterval(600), mgdl: 95) == .resume(.glucoseRecovered(95)))
        // Readings from before the start do not count.
        #expect(InsulinPause.glucoseAction(state: running, readingDate: start.addingTimeInterval(-60), mgdl: 90) == .none)
        // A manual suspend is not ended by glucose.
        #expect(InsulinPause.glucoseAction(state: state(), readingDate: start.addingTimeInterval(600), mgdl: 120) == .none)
    }

    @Test("Automatic suspend: 30 min without readings resumes insulin") func automaticNoReadings() {
        var running = automaticState()
        #expect(InsulinPause.nextAction(state: running, now: start.addingTimeInterval(29 * 60), pumpSuspended: true) == .none)
        #expect(InsulinPause.nextAction(state: running, now: start.addingTimeInterval(30 * 60), pumpSuspended: true) == .resume(.noReadings))
        running.lastReadingDate = start.addingTimeInterval(20 * 60)
        #expect(InsulinPause.nextAction(state: running, now: start.addingTimeInterval(49 * 60), pumpSuspended: nil) == .none)
        #expect(InsulinPause.nextAction(state: running, now: start.addingTimeInterval(50 * 60), pumpSuspended: nil) == .resume(.noReadings))
        // Resumed in the pump settings: forget.
        #expect(InsulinPause.nextAction(state: running, now: start.addingTimeInterval(10 * 60), pumpSuspended: false) == .forget)
    }

    @Test("State survives a restart (stored and loaded)") func persistence() throws {
        let defaults = try #require(UserDefaults(suiteName: "InsulinPauseTests"))
        defaults.removePersistentDomain(forName: "InsulinPauseTests")
        var running = state(minutes: 45)
        running.source = .remote
        running.failedResumeAttempts = 2
        InsulinPause.saveState(running, to: defaults)
        #expect(InsulinPause.loadState(from: defaults) == running)
        let automatic = automaticState()
        InsulinPause.saveState(automatic, to: defaults)
        #expect(InsulinPause.loadState(from: defaults) == automatic)
        InsulinPause.saveState(nil, to: defaults)
        #expect(InsulinPause.loadState(from: defaults) == nil)
    }
}

/// Fork feature (branch `libre-1min-display`): automatic insulin suspend rules.
@Suite("AutoInsulinPause: when an automatic suspend starts") struct AutoInsulinPauseTests {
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
        armed: Bool = true,
        minimumIOB: Decimal = 1,
        bolusHoldUntil: Date? = nil,
        bolusInProgress: Bool = false
    ) -> AutoInsulinPause.Context {
        var settings = AutoInsulinPause.Settings()
        settings.enabled = enabled
        settings.minimumIOB = minimumIOB
        return AutoInsulinPause.Context(
            settings: settings,
            latest: reading(2, mgdl: latest, secondsAgo: latestAge),
            previous: previous.map { reading(1, mgdl: $0, secondsAgo: latestAge + gap) },
            iob: iob,
            iobDate: iob == nil ? nil : now.addingTimeInterval(-iobAge),
            now: now,
            pauseRunning: pauseRunning,
            pumpSuspended: pumpSuspended,
            armed: armed,
            bolusHoldUntil: bolusHoldUntil,
            bolusInProgress: bolusInProgress
        )
    }

    @Test("Defaults: off, 80 mg/dL, no IOB condition, ends at the same limit") func defaults() {
        let settings = AutoInsulinPause.Settings()
        #expect(settings.enabled == false)
        #expect(settings.thresholdMgdl == 80)
        #expect(settings.minimumIOB == 0)
        #expect(settings.usesIOB == false)
        #expect(AutoInsulinPause.resumeMgdl(settings) == 80)
        var custom = settings
        custom.thresholdMgdl = 70
        #expect(AutoInsulinPause.resumeMgdl(custom) == 70)
    }

    @Test("Two low minute readings and IOB ≥ 1 U: start") func starts() {
        #expect(AutoInsulinPause.decide(context()) == .start(reason: "76 mg/dL, IOB 1.4 U"))
        #expect(AutoInsulinPause.decide(context(iob: 1)) == .start(reason: "76 mg/dL, IOB 1.0 U"))
    }

    @Test("Switched off: never starts") func disabled() {
        #expect(AutoInsulinPause.decide(context(enabled: false)) == .skip(.disabled))
    }

    @Test("Two readings ≤ 80 mg/dL start it, 81 does not") func threshold() {
        #expect(AutoInsulinPause.decide(context(latest: 80, previous: 80)) == .start(reason: "80 mg/dL, IOB 1.4 U"))
        #expect(AutoInsulinPause.decide(context(latest: 81)) == .skip(.notLow))
        #expect(AutoInsulinPause.decide(context(latest: 80, previous: 81)) == .skip(.notConfirmed))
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

    @Test("IOB condition 0 U (default): two low readings are enough, any IOB") func noIOBCondition() {
        #expect(AutoInsulinPause.decide(context(iob: 0.2, minimumIOB: 0)) == .start(reason: "76 mg/dL, IOB 0.2 U"))
        #expect(AutoInsulinPause.decide(context(iob: -0.5, minimumIOB: 0)) == .start(reason: "76 mg/dL, IOB -0.5 U"))
        #expect(AutoInsulinPause.decide(context(iob: nil, minimumIOB: 0)) == .start(reason: "76 mg/dL"))
        #expect(AutoInsulinPause.decide(context(iobAge: 16 * 60, minimumIOB: 0)) == .start(reason: "76 mg/dL"))
        #expect(AutoInsulinPause.decide(context(previous: 81, minimumIOB: 0)) == .skip(.notConfirmed))
    }

    @Test("Already paused or pump suspended: no new pause") func alreadyPaused() {
        #expect(AutoInsulinPause.decide(context(pauseRunning: true)) == .skip(.alreadyPaused))
        #expect(AutoInsulinPause.decide(context(pumpSuspended: true)) == .skip(.pumpSuspended))
        #expect(AutoInsulinPause.decide(context(pumpSuspended: nil)) == .start(reason: "76 mg/dL, IOB 1.4 U"))
    }

    @Test("After an automatic suspend: no new one until glucose was at the threshold again") func rearm() {
        #expect(AutoInsulinPause.decide(context(armed: false)) == .skip(.notRearmed))
        var settings = AutoInsulinPause.Settings()
        settings.enabled = true
        #expect(AutoInsulinPause.armed(current: false, readingMgdl: 72, settings: settings) == false)
        #expect(AutoInsulinPause.armed(current: false, readingMgdl: 79, settings: settings) == false)
        #expect(AutoInsulinPause.armed(current: false, readingMgdl: 80, settings: settings) == true)
        #expect(AutoInsulinPause.armed(current: true, readingMgdl: 60, settings: settings) == true)
        #expect(AutoInsulinPause.decide(context(armed: true)) == .start(reason: "76 mg/dL, IOB 1.4 U"))
    }

    @Test("Armed state is stored, armed by default") func armedPersistence() throws {
        let defaults = try #require(UserDefaults(suiteName: "AutoInsulinPauseArmedTests"))
        defaults.removePersistentDomain(forName: "AutoInsulinPauseArmedTests")
        #expect(AutoInsulinPause.loadArmed(from: defaults) == true)
        AutoInsulinPause.saveArmed(false, to: defaults)
        #expect(AutoInsulinPause.loadArmed(from: defaults) == false)
    }

    @Test("Settings are kept within safe limits") func clamping() {
        var settings = AutoInsulinPause.Settings()
        settings.thresholdMgdl = 150
        settings.minimumIOB = -1
        var clamped = AutoInsulinPause.clamped(settings)
        #expect(clamped.thresholdMgdl == 100)
        #expect(clamped.minimumIOB == 0)
        settings.minimumIOB = 5
        clamped = AutoInsulinPause.clamped(settings)
        #expect(clamped.minimumIOB == 3)
    }

    @Test("Settings are stored and loaded") func persistence() throws {
        let defaults = try #require(UserDefaults(suiteName: "AutoInsulinPauseTests"))
        defaults.removePersistentDomain(forName: "AutoInsulinPauseTests")
        #expect(AutoInsulinPause.loadSettings(from: defaults) == AutoInsulinPause.Settings())
        var settings = AutoInsulinPause.Settings()
        settings.enabled = true
        settings.thresholdMgdl = 75
        settings.minimumIOB = 1.5
        AutoInsulinPause.saveSettings(settings, to: defaults)
        #expect(AutoInsulinPause.loadSettings(from: defaults) == settings)
    }

    @Test("Settings saved before the change (IOB ≥ 1 U default) move to no IOB condition once") func migration() throws {
        let defaults = try #require(UserDefaults(suiteName: "AutoInsulinPauseMigrationTests"))
        defaults.removePersistentDomain(forName: "AutoInsulinPauseMigrationTests")
        let old = #"{"enabled":true,"thresholdMgdl":75,"minimumIOB":1}"#
        defaults.set(Data(old.utf8), forKey: AutoInsulinPause.Keys.settings)
        let loaded = AutoInsulinPause.loadSettings(from: defaults)
        #expect(loaded.enabled == true)
        #expect(loaded.thresholdMgdl == 75)
        #expect(loaded.minimumIOB == 0)
        #expect(loaded.revision == AutoInsulinPause.Settings.currentRevision)
        #expect(loaded.bolusHoldMinutes == 60)
    }

    // MARK: Manual bolus

    @Test("Default: paused 60 min after a manual bolus") func bolusHoldDefault() {
        let settings = AutoInsulinPause.Settings()
        #expect(settings.bolusHoldMinutes == 60)
        #expect(AutoInsulinPause.bolusHoldEnd(now: now, settings: settings) == now.addingTimeInterval(3600))
        var off = settings
        off.bolusHold = 0
        #expect(AutoInsulinPause.bolusHoldEnd(now: now, settings: off) == nil)
    }

    @Test("After a manual bolus: no start until the pause is over, even with two low readings")
    func bolusHoldBlocksStart() {
        let hold = now.addingTimeInterval(30 * 60)
        #expect(AutoInsulinPause.decide(context(bolusHoldUntil: hold)) == .skip(.afterManualBolus))
        #expect(AutoInsulinPause.decide(context(latest: 60, previous: 62, bolusHoldUntil: hold)) == .skip(.afterManualBolus))
        // Pause over: starts again.
        #expect(AutoInsulinPause.decide(context(bolusHoldUntil: now)) == .start(reason: "76 mg/dL, IOB 1.4 U"))
        #expect(AutoInsulinPause.decide(context(bolusHoldUntil: now.addingTimeInterval(-60))) == .start(reason: "76 mg/dL, IOB 1.4 U"))
    }

    @Test("Never starts while the pump delivers a bolus (would cancel it)") func bolusInProgress() {
        #expect(AutoInsulinPause.decide(context(bolusInProgress: true)) == .skip(.bolusRunning))
        #expect(AutoInsulinPause.decide(context(minimumIOB: 0, bolusInProgress: true)) == .skip(.bolusRunning))
        #expect(AutoInsulinPause.decide(context(bolusInProgress: false)) == .start(reason: "76 mg/dL, IOB 1.4 U"))
    }

    @Test("Pause after bolus: kept within 0 … 180 min") func bolusHoldClamping() {
        var settings = AutoInsulinPause.Settings()
        settings.bolusHold = 500
        #expect(AutoInsulinPause.clamped(settings).bolusHoldMinutes == 180)
        settings.bolusHold = -5
        #expect(AutoInsulinPause.clamped(settings).bolusHoldMinutes == 0)
    }

    @Test("Pause end is stored and cleared") func bolusHoldPersistence() throws {
        let defaults = try #require(UserDefaults(suiteName: "AutoInsulinPauseBolusTests"))
        defaults.removePersistentDomain(forName: "AutoInsulinPauseBolusTests")
        #expect(AutoInsulinPause.loadBolusHold(from: defaults) == nil)
        let hold = now.addingTimeInterval(3600)
        AutoInsulinPause.saveBolusHold(hold, to: defaults)
        #expect(AutoInsulinPause.loadBolusHold(from: defaults) == hold)
        AutoInsulinPause.saveBolusHold(nil, to: defaults)
        #expect(AutoInsulinPause.loadBolusHold(from: defaults) == nil)
        #expect(AutoInsulinPause.bolusHoldActive(until: hold, now: now))
        #expect(!AutoInsulinPause.bolusHoldActive(until: now, now: now))
        #expect(!AutoInsulinPause.bolusHoldActive(until: nil, now: now))
    }
}

