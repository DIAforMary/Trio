import Foundation
import LoopKit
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
        manualBolusPending: Bool = false,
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
            manualBolusPending: manualBolusPending,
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
        #expect(clamped.thresholdMgdl == 140)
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
    }

    // MARK: Manual bolus

    @Test("A manual bolus on its way or being delivered: no start (it would cancel the bolus)")
    func bolusBlocksStartOnlyWhileDelivered() {
        #expect(AutoInsulinPause.decide(context(manualBolusPending: true)) == .skip(.bolusRunning))
        #expect(AutoInsulinPause.decide(context(bolusInProgress: true)) == .skip(.bolusRunning))
        #expect(AutoInsulinPause.decide(context(minimumIOB: 0, bolusInProgress: true)) == .skip(.bolusRunning))
        // Delivered: the very next two low readings start it again (no pause after a bolus).
        #expect(AutoInsulinPause.decide(context()) == .start(reason: "76 mg/dL, IOB 1.4 U"))
        #expect(AutoInsulinPause.decide(context(minimumIOB: 0)) == .start(reason: "76 mg/dL, IOB 1.4 U"))
    }

    // MARK: Validation of the start logic (4 Dec 2026)

    @Test("Two low readings with one or two missed minutes in between still start it")
    func missedReadingsStillConfirm() {
        #expect(AutoInsulinPause.decide(context(gap: 120, minimumIOB: 0)) == .start(reason: "76 mg/dL, IOB 1.4 U"))
        #expect(AutoInsulinPause.decide(context(gap: 180, minimumIOB: 0)) == .start(reason: "76 mg/dL, IOB 1.4 U"))
        #expect(AutoInsulinPause.decide(context(gap: 300, minimumIOB: 0)) == .start(reason: "76 mg/dL, IOB 1.4 U"))
        #expect(AutoInsulinPause.decide(context(gap: 330, minimumIOB: 0)) == .start(reason: "76 mg/dL, IOB 1.4 U"))
        // More than 5.5 min apart: not "in a row".
        #expect(AutoInsulinPause.decide(context(gap: 340, minimumIOB: 0)) == .skip(.notConfirmed))
    }

    @Test("Exactly at the limit counts as low (≤)") func exactlyAtLimit() {
        #expect(AutoInsulinPause.decide(context(latest: 80, previous: 80, minimumIOB: 0)) == .start(reason: "80 mg/dL, IOB 1.4 U"))
        #expect(AutoInsulinPause.decide(context(latest: 81, previous: 80, minimumIOB: 0)) == .skip(.notLow))
    }

    @Test("Without an IOB minimum, missing or old IOB never blocks the start") func noIOBNeeded() {
        #expect(AutoInsulinPause.decide(context(iob: nil, minimumIOB: 0)) == .start(reason: "76 mg/dL"))
        #expect(AutoInsulinPause.decide(context(iobAge: 3600, minimumIOB: 0)) == .start(reason: "76 mg/dL"))
        #expect(AutoInsulinPause.decide(context(iob: 0, minimumIOB: 0)) == .start(reason: "76 mg/dL, IOB 0.0 U"))
    }

    @Test("Only \"Resume insulin\" makes it wait for glucose ≥ limit; every other end keeps it ready")
    func armingAfterEnd() {
        #expect(AutoInsulinPause.staysArmed(after: .glucoseRecovered))
        #expect(AutoInsulinPause.staysArmed(after: .noReadings))
        #expect(AutoInsulinPause.staysArmed(after: .manualBolus))
        #expect(AutoInsulinPause.staysArmed(after: .replacedByTimedSuspend))
        #expect(!AutoInsulinPause.staysArmed(after: .userResumed))
        // 6 Dec 2026: basal rate change / temp basal / pump settings keep it ready.
        #expect(AutoInsulinPause.staysArmed(after: .pumpResumedOutside))
        // Not armed: two low readings do not start it; one reading ≥ limit arms it again.
        #expect(AutoInsulinPause.decide(context(armed: false, minimumIOB: 0)) == .skip(.notRearmed))
        let settings = AutoInsulinPause.Settings()
        #expect(!AutoInsulinPause.armed(current: false, readingMgdl: 79, settings: settings))
        #expect(AutoInsulinPause.armed(current: false, readingMgdl: 80, settings: settings))
    }

    @Test("Falling glucose minute by minute: starts at the second reading ≤ 80") func fallingSequence() {
        // 84, 82, 80, 79 … one per minute; previous = the reading before.
        let values = [84, 82, 80, 79, 77]
        var started: Int?
        for index in 1 ..< values.count {
            let decision = AutoInsulinPause.decide(context(latest: values[index], previous: values[index - 1], minimumIOB: 0))
            if case .start = decision { started = values[index]; break }
        }
        #expect(started == 79)
    }

    @Test("The last reading is kept across a restart") func lastReadingPersistence() throws {
        let defaults = try #require(UserDefaults(suiteName: "AutoInsulinPauseReadingTests"))
        defaults.removePersistentDomain(forName: "AutoInsulinPauseReadingTests")
        #expect(AutoInsulinPause.loadLastReading(from: defaults) == nil)
        let reading = AutoInsulinPause.Reading(id: "abc", date: now, mgdl: 77)
        AutoInsulinPause.saveLastReading(reading, to: defaults)
        #expect(AutoInsulinPause.loadLastReading(from: defaults) == reading)
    }

    @Test("Settings saved by build 75 (with the removed bolus pause) still load")
    func build75SettingsLoad() throws {
        let defaults = try #require(UserDefaults(suiteName: "AutoInsulinPauseBuild75Tests"))
        defaults.removePersistentDomain(forName: "AutoInsulinPauseBuild75Tests")
        let json = #"{"enabled":true,"thresholdMgdl":80,"minimumIOB":0,"revision":2,"bolusHold":60}"#
        defaults.set(Data(json.utf8), forKey: AutoInsulinPause.Keys.settings)
        let loaded = AutoInsulinPause.loadSettings(from: defaults)
        #expect(loaded.enabled)
        #expect(loaded.thresholdMgdl == 80)
    }

    @Test("Every reason for not starting has a text") func skipTexts() {
        let settings = AutoInsulinPause.Settings()
        let all: [AutoInsulinPause.Skip] = [
            .disabled, .notLow, .notConfirmed, .readingTooOld, .iobUnknownOrStale,
            .iobTooLow, .alreadyPaused, .pumpSuspended, .notRearmed, .bolusRunning
        ]
        for skip in all {
            #expect(!AutoInsulinPause.text(skip, settings: settings).isEmpty)
        }
    }
}


/// Fork feature (6 Dec 2026): when a basal rate change, a temp basal or a
/// manual bolus ends an automatic suspend while glucose is still at or below
/// the limit, the normal logic must suspend insulin again at once, until
/// glucose reaches the limit. These tests walk through the same steps as
/// `InsulinPauseManager` (check → end → arming → decide), using only the rules.
@Suite("AutoInsulinPause: suspend again after basal change, temp basal or bolus")
struct AutoInsulinPauseRestartTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let limit = 80

    private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

    private func settings(minimumIOB: Decimal = 0) -> AutoInsulinPause.Settings {
        var s = AutoInsulinPause.Settings()
        s.enabled = true
        s.minimumIOB = minimumIOB
        return s
    }

    private func automaticState(startedAt start: Date, lastReading: Int = 76) -> InsulinPause.State {
        var s = InsulinPause.State(startDate: start, endDate: nil, source: .automatic, reason: "76 mg/dL")
        s.resumeAtMgdl = limit
        s.lastReadingDate = start
        s.lastReadingMgdl = lastReading
        return s
    }

    private func reading(_ id: String, _ mgdl: Int, at date: Date) -> AutoInsulinPause.Reading {
        AutoInsulinPause.Reading(id: id, date: date, mgdl: mgdl)
    }

    private func decide(
        latest: AutoInsulinPause.Reading,
        previous: AutoInsulinPause.Reading?,
        now: Date,
        armed: Bool,
        pauseRunning: Bool = false,
        pumpSuspended: Bool? = false,
        manualBolusPending: Bool = false,
        bolusInProgress: Bool = false,
        iob: Decimal? = nil,
        minimumIOB: Decimal = 0
    ) -> AutoInsulinPause.Decision {
        AutoInsulinPause.decide(AutoInsulinPause.Context(
            settings: settings(minimumIOB: minimumIOB),
            latest: latest,
            previous: previous,
            iob: iob,
            iobDate: iob == nil ? nil : now.addingTimeInterval(-60),
            now: now,
            pauseRunning: pauseRunning,
            pumpSuspended: pumpSuspended,
            armed: armed,
            manualBolusPending: manualBolusPending,
            bolusInProgress: bolusInProgress
        ))
    }

    private func isStart(_ decision: AutoInsulinPause.Decision) -> Bool {
        if case .start = decision { return true }
        return false
    }

    // MARK: Basal rate change / temp basal

    @Test("Basal rate change while suspended and still low: suspend cleared, insulin suspended again at once")
    func basalChangeStillLow() {
        let running = automaticState(startedAt: at(0))
        // 10 min later the user changes the basal rate: the pump delivers again.
        let now = at(10)
        #expect(InsulinPause.nextAction(state: running, now: now, pumpSuspended: false) == .forget)
        // That end keeps it ready …
        let armed = AutoInsulinPause.staysArmed(after: .pumpResumedOutside)
        #expect(armed)
        #expect(AutoInsulinPause.decidesAtOnce(after: .pumpResumedOutside))
        // … and the readings Trio already has (no new reading needed) start it again.
        let previous = reading("a", 74, at: now.addingTimeInterval(-70))
        let latest = reading("b", 73, at: now.addingTimeInterval(-10))
        #expect(isStart(decide(latest: latest, previous: previous, now: now, armed: armed)))
    }

    @Test("Manual temp basal while suspended and still low: suspended again at once")
    func tempBasalStillLow() {
        let running = automaticState(startedAt: at(0))
        let now = at(25)
        #expect(InsulinPause.nextAction(state: running, now: now, pumpSuspended: false) == .forget)
        let armed = AutoInsulinPause.staysArmed(after: .pumpResumedOutside)
        let previous = reading("a", 79, at: now.addingTimeInterval(-60))
        let latest = reading("b", 80, at: now.addingTimeInterval(-5))
        // Exactly at the limit still counts as low.
        #expect(isStart(decide(latest: latest, previous: previous, now: now, armed: armed)))
    }

    @Test("Pump delivering again, but glucose already back at the limit: no new suspend")
    func basalChangeRecovered() {
        let now = at(10)
        let armed = AutoInsulinPause.staysArmed(after: .pumpResumedOutside)
        let previous = reading("a", 79, at: now.addingTimeInterval(-60))
        let latest = reading("b", 81, at: now.addingTimeInterval(-5))
        #expect(decide(latest: latest, previous: previous, now: now, armed: armed) == .skip(.notLow))
    }

    @Test("No false end in the first 2 min (pump status not updated yet)")
    func noPrematureForget() {
        let running = automaticState(startedAt: at(0))
        #expect(InsulinPause.nextAction(state: running, now: at(1), pumpSuspended: false) == .none)
        #expect(InsulinPause.nextAction(state: running, now: at(2), pumpSuspended: false) == .forget)
        // Pump status unknown or still suspended: nothing happens.
        #expect(InsulinPause.nextAction(state: running, now: at(10), pumpSuspended: nil) == .none)
        #expect(InsulinPause.nextAction(state: running, now: at(10), pumpSuspended: true) == .none)
    }

    @Test("Old readings are not used for the immediate decision (max. 2.5 min old)")
    func immediateDecisionNeedsFreshReading() {
        let now = at(10)
        let previous = reading("a", 74, at: now.addingTimeInterval(-240))
        let latest = reading("b", 73, at: now.addingTimeInterval(-180))
        #expect(decide(latest: latest, previous: previous, now: now, armed: true) == .skip(.readingTooOld))
        // The next live reading then decides.
        let next = reading("c", 72, at: now.addingTimeInterval(-5))
        #expect(isStart(decide(latest: next, previous: latest, now: now, armed: true)))
    }

    // MARK: Manual bolus

    @Test("Bolus while suspended and still low: bolus delivered first, then suspended again")
    func bolusStillLow() {
        let now = at(15)
        let armed = AutoInsulinPause.staysArmed(after: .manualBolus)
        #expect(armed)
        let previous = reading("a", 75, at: now.addingTimeInterval(-60))
        let latest = reading("b", 74, at: now.addingTimeInterval(-5))
        // Bolus on its way to the pump, then being delivered: never interrupted.
        #expect(decide(latest: latest, previous: previous, now: now, armed: armed, manualBolusPending: true) == .skip(.bolusRunning))
        #expect(decide(latest: latest, previous: previous, now: now, armed: armed, bolusInProgress: true) == .skip(.bolusRunning))
        // Delivered: the readings Trio already has start it again at once.
        #expect(isStart(decide(latest: latest, previous: previous, now: now, armed: armed)))
    }

    @Test("Bolus with an IOB minimum set: the new IOB counts, no extra block")
    func bolusWithIOBMinimum() {
        let now = at(15)
        let previous = reading("a", 75, at: now.addingTimeInterval(-60))
        let latest = reading("b", 74, at: now.addingTimeInterval(-5))
        #expect(isStart(decide(latest: latest, previous: previous, now: now, armed: true, iob: 3.2, minimumIOB: 1)))
    }

    // MARK: Until glucose reaches the limit

    @Test("Suspended again after the basal change: ends at the first reading ≥ the limit, not before")
    func restartedSuspendEndsAtLimit() {
        let restarted = automaticState(startedAt: at(10), lastReading: 73)
        #expect(InsulinPause.glucoseAction(state: restarted, readingDate: at(11), mgdl: 78) == .none)
        #expect(InsulinPause.glucoseAction(state: restarted, readingDate: at(12), mgdl: 79) == .none)
        #expect(InsulinPause.glucoseAction(state: restarted, readingDate: at(13), mgdl: 80) == .resume(.glucoseRecovered(80)))
        // A glucose-recovered end keeps it ready for the next low.
        #expect(AutoInsulinPause.staysArmed(after: .glucoseRecovered))
    }

    @Test("Full day: suspend → basal change → again at once → bolus → again at once → recovered → low again")
    func fullSequence() {
        var armed = true
        var running: InsulinPause.State?
        var history: [AutoInsulinPause.Reading] = []
        var starts = 0

        func newReading(_ id: String, _ mgdl: Int, minute: Double) {
            let r = reading(id, mgdl, at: at(minute))
            armed = AutoInsulinPause.armed(current: armed, readingMgdl: mgdl, settings: settings())
            if let state = running {
                if case .resume = InsulinPause.glucoseAction(state: state, readingDate: r.date, mgdl: mgdl) {
                    running = nil
                    if !AutoInsulinPause.staysArmed(after: .glucoseRecovered) { armed = false }
                }
            } else if isStart(decide(latest: r, previous: history.last, now: r.date.addingTimeInterval(5), armed: armed)) {
                running = automaticState(startedAt: r.date.addingTimeInterval(5), lastReading: mgdl)
                starts += 1
            }
            history.append(r)
        }

        /// The pump delivers again (basal change, temp basal) or a bolus was
        /// delivered: Trio decides at once with the two newest readings.
        func suspendEnded(minute: Double, end: AutoInsulinPause.EndKind) {
            guard running != nil else { return }
            running = nil
            if !AutoInsulinPause.staysArmed(after: end) { armed = false }
            if AutoInsulinPause.decidesAtOnce(after: end), let latest = history.last,
               isStart(decide(latest: latest, previous: history.dropLast().last, now: at(minute), armed: armed))
            {
                running = automaticState(startedAt: at(minute))
                starts += 1
            }
        }

        newReading("1", 84, minute: 0)
        newReading("2", 80, minute: 1)
        #expect(starts == 0) // only one low reading so far
        newReading("3", 78, minute: 2) // second low reading → start
        #expect(starts == 1)
        newReading("4", 76, minute: 3)
        suspendEnded(minute: 3.5, end: .pumpResumedOutside) // basal rate change
        #expect(running != nil) // suspended again at once, no new reading needed
        #expect(starts == 2)
        newReading("5", 75, minute: 4)
        suspendEnded(minute: 4.5, end: .manualBolus) // bolus delivered
        #expect(running != nil)
        #expect(starts == 3)
        newReading("6", 79, minute: 5)
        #expect(running != nil) // still below the limit
        newReading("7", 80, minute: 6) // reached the limit → ends
        #expect(running == nil)
        newReading("8", 82, minute: 7)
        newReading("9", 79, minute: 8)
        #expect(running == nil) // one low reading only
        newReading("10", 78, minute: 9) // low again → starts again
        #expect(running != nil)
        #expect(starts == 4)
        // "Resume insulin" by hand: waits until glucose is back at the limit.
        suspendEnded(minute: 9.5, end: .userResumed)
        #expect(running == nil)
        newReading("11", 77, minute: 10)
        newReading("12", 76, minute: 11)
        #expect(running == nil)
        #expect(starts == 4)
    }

    @Test("Only \"Resume insulin\" waits for glucose ≥ limit before suspending again")
    func onlyUserResumeWaits() {
        let now = at(10)
        let armed = AutoInsulinPause.staysArmed(after: .userResumed)
        #expect(!armed)
        #expect(!AutoInsulinPause.decidesAtOnce(after: .userResumed))
        let previous = reading("a", 74, at: now.addingTimeInterval(-60))
        let latest = reading("b", 73, at: now.addingTimeInterval(-5))
        #expect(decide(latest: latest, previous: previous, now: now, armed: armed) == .skip(.notRearmed))
    }
}

/// Fork feature (8 Dec 2026): basal rates changed from LoopFollow with the
/// remote command `set_basal_schedule`.
@Suite("RemoteBasalSchedule: basal rates from LoopFollow")
struct RemoteBasalScheduleTests {
    private typealias Entry = RemoteBasalSchedule.Entry

    /// Omnipod-like rates as the pump reports them (from Double, so 0.85 is 0.8499…).
    private let pumpRates: [Decimal] = stride(from: 0.05, through: 30.0, by: 0.05).map { Decimal($0) }
    private let maxBasal: Decimal = 3

    private let day: [Entry] = [
        Entry(minutes: 0, milliunits: 850),
        Entry(minutes: 360, milliunits: 1100),
        Entry(minutes: 720, milliunits: 900),
        Entry(minutes: 1320, milliunits: 750)
    ]

    private func validate(_ entries: [Entry], maxBasal: Decimal? = nil, rates: [Decimal]? = nil)
        -> Result<[BasalProfileEntry], RemoteBasalSchedule.ValidationError>
    {
        RemoteBasalSchedule.validate(entries, supportedRates: rates ?? pumpRates, maxBasal: maxBasal ?? self.maxBasal)
    }

    // MARK: Valid schedules

    @Test("A normal day is accepted and stored like the basal editor does") func validDay() throws {
        let profile = try validate(day).get()
        #expect(profile.count == 4)
        #expect(profile.map(\.minutes) == [0, 360, 720, 1320])
        #expect(profile.map(\.start) == ["00:00:00", "06:00:00", "12:00:00", "22:00:00"])
        #expect(profile.map { RemoteBasalSchedule.milliunits($0.rate) } == [850, 1100, 900, 750])
    }

    @Test("Stored rates are the pump's own values (as in the editor)") func pumpValuesStored() throws {
        let profile = try validate([Entry(minutes: 0, milliunits: 850)]).get()
        #expect(pumpRates.contains(profile[0].rate))
    }

    @Test("One rate for the whole day, and the maximum of 48 half-hour rates") func edgeCounts() {
        #expect((try? validate([Entry(minutes: 0, milliunits: 1000)]).get())?.count == 1)
        let full = (0 ..< 48).map { Entry(minutes: $0 * 30, milliunits: 500 + $0 * 50) }
        #expect((try? validate(full).get())?.count == 48)
    }

    @Test("Rate exactly at Max Basal is allowed") func atMaxBasal() {
        #expect((try? validate([Entry(minutes: 0, milliunits: 3000)]).get()) != nil)
    }

    // MARK: Rejected schedules

    @Test("Rejected: empty, too many, not starting at 00:00") func structure() {
        #expect(validate([]) == .failure(.empty))
        let tooMany = (0 ..< 49).map { Entry(minutes: $0 * 30, milliunits: 500) }
        #expect(validate(tooMany) == .failure(.tooManyEntries(49)))
        #expect(validate([Entry(minutes: 30, milliunits: 500)]) == .failure(.firstNotMidnight))
    }

    @Test("Rejected: times out of order, duplicates, not on the half hour, outside the day") func times() {
        #expect(validate([Entry(minutes: 0, milliunits: 500), Entry(minutes: 600, milliunits: 600), Entry(minutes: 300, milliunits: 700)])
            == .failure(.notInOrder))
        #expect(validate([Entry(minutes: 0, milliunits: 500), Entry(minutes: 0, milliunits: 600)]) == .failure(.notInOrder))
        #expect(validate([Entry(minutes: 0, milliunits: 500), Entry(minutes: 45, milliunits: 600)]) == .failure(.notOnHalfHour(45)))
        #expect(validate([Entry(minutes: 0, milliunits: 500), Entry(minutes: 1440, milliunits: 600)]) == .failure(.outOfDay(1440)))
    }

    @Test("Rejected: 0 U/h (oref refuses it), negative, above Max Basal") func rates() {
        #expect(validate([Entry(minutes: 0, milliunits: 0)]) == .failure(.zeroOrNegativeRate(0)))
        #expect(validate([Entry(minutes: 0, milliunits: -100)]) == .failure(.zeroOrNegativeRate(0)))
        if case .failure(.aboveMaxBasal) = validate([Entry(minutes: 0, milliunits: 3050)]) {} else {
            Issue.record("3.05 U/h above Max Basal 3 must be rejected")
        }
    }

    @Test("Rejected: a rate the pump cannot deliver") func unsupportedRate() {
        #expect(validate([Entry(minutes: 0, milliunits: 830)]) == .failure(.notSupportedByPump(Decimal(830) / 1000)))
    }

    @Test("Rejected: no pump connected (no supported rates)") func noPump() {
        #expect(validate(day, rates: []) == .failure(.noPump))
    }

    @Test("Every rejection has a readable reason") func errorTexts() {
        let errors: [RemoteBasalSchedule.ValidationError] = [
            .empty, .tooManyEntries(49), .firstNotMidnight, .notInOrder, .notOnHalfHour(45), .outOfDay(1440),
            .zeroOrNegativeRate(0), .aboveMaxBasal(rate: 3.5, maxBasal: 3), .notSupportedByPump(0.83), .noPump
        ]
        for error in errors {
            #expect(!(error.errorDescription ?? "").isEmpty)
        }
    }

    // MARK: Fingerprint (must match LoopFollow)

    @Test("Fingerprint: same values as LoopFollow computes (shared test vectors)") func fingerprintVectors() {
        #expect(RemoteBasalSchedule.fingerprint(day) == "12ecc1efc8022b28")
        #expect(RemoteBasalSchedule.fingerprint([Entry(minutes: 0, milliunits: 1000)]) == "82224d19399f7eaa")
        var changed = day
        changed[1] = Entry(minutes: 360, milliunits: 1150)
        #expect(RemoteBasalSchedule.fingerprint(changed) == "d3800f95e72c4a69")
    }

    @Test("Fingerprint: order of sending does not matter, any change does") func fingerprintRules() {
        #expect(RemoteBasalSchedule.fingerprint(day.reversed()) == RemoteBasalSchedule.fingerprint(day))
        var changed = day
        changed[3] = Entry(minutes: 1350, milliunits: 750)
        #expect(RemoteBasalSchedule.fingerprint(changed) != RemoteBasalSchedule.fingerprint(day))
    }

    @Test("Fingerprint of Trio's stored profile (rates from Double) equals the one of the sent values")
    func fingerprintFromStoredProfile() throws {
        let stored = try validate(day).get() // pump values like 0.8499…
        #expect(RemoteBasalSchedule.fingerprint(RemoteBasalSchedule.entries(from: stored)) == "12ecc1efc8022b28")
        let fromDouble = [BasalProfileEntry(start: "00:00:00", minutes: 0, rate: Decimal(0.85))]
        #expect(RemoteBasalSchedule.entries(from: fromDouble) == [Entry(minutes: 0, milliunits: 850)])
    }

    // MARK: Totals, texts, switch

    @Test("Units per day and summary") func totals() {
        // 0.85×6 + 1.10×6 + 0.90×10 + 0.75×2 = 5.1 + 6.6 + 9 + 1.5 = 22.2
        #expect(RemoteBasalSchedule.totalPerDay(day) == Decimal(string: "22.2"))
        #expect(RemoteBasalSchedule.summary(day) == "4 rates, 22.20 U/day")
        #expect(RemoteBasalSchedule.summary([Entry(minutes: 0, milliunits: 1000)]) == "1 rate, 24.00 U/day")
    }

    @Test("Switch is off by default and can be turned on") func allowSwitch() throws {
        let defaults = try #require(UserDefaults(suiteName: "RemoteBasalScheduleTests"))
        defaults.removePersistentDomain(forName: "RemoteBasalScheduleTests")
        #expect(!RemoteBasalSchedule.isAllowed(defaults))
        RemoteBasalSchedule.setAllowed(true, defaults)
        #expect(RemoteBasalSchedule.isAllowed(defaults))
    }

    @Test("The command decodes from LoopFollow's JSON") func decodesCommand() throws {
        let json = #"""
        {"user":"LoopFollow","command_type":"set_basal_schedule","timestamp":1800000000,
         "basal_schedule":[{"minutes":0,"milliunits":850},{"minutes":360,"milliunits":1100}],
         "basal_fingerprint":"12ecc1efc8022b28"}
        """#
        let payload = try JSONDecoder().decode(CommandPayload.self, from: Data(json.utf8))
        #expect(payload.commandType == .setBasalSchedule)
        #expect(payload.basalSchedule == [Entry(minutes: 0, milliunits: 850), Entry(minutes: 360, milliunits: 1100)])
        #expect(payload.basalFingerprint == "12ecc1efc8022b28")
        #expect(payload.humanReadableDescription().contains("Basal Rates: 2 rates"))
    }
}

/// Fork feature (8 Dec 2026): Settings → Algorithm changed from LoopFollow with
/// the remote command `set_algorithm_settings`.
@Suite("RemoteAlgorithmSettings: algorithm settings from LoopFollow")
struct RemoteAlgorithmSettingsTests {
    private typealias R = RemoteAlgorithmSettings
    private let pickers = DecimalPickerSettings()

    private func validate(_ values: [String: String]) -> Result<[R.Change], R.ValidationError> {
        R.validate(values, pickers: pickers)
    }

    // MARK: Coverage

    @Test("All settings of Settings → Algorithm are covered, each once") func coverage() {
        let keys = R.all.map(\.key)
        #expect(keys.count == 39)
        #expect(Set(keys).count == keys.count)
        for key in [
            "autosensMax", "autosensMin", "rewindResetsAutosens",
            "enableSMBAlways", "enableSMBWithCOB", "enableSMBWithTemptarget", "enableSMBAfterCarbs",
            "allowSMBWithHighTemptarget", "enableSMB_high_bg", "enableSMB_high_bg_target", "maxSMBBasalMinutes",
            "maxUAMSMBBasalMinutes", "maxDeltaBGthreshold", "bolusIncrement", "enableUAM",
            "useNewFormula", "sigmoid", "adjustmentFactor", "adjustmentFactorSigmoid", "weightPercentage", "tddAdjBasal",
            "highTemptargetRaisesSensitivity", "lowTemptargetLowersSensitivity", "sensitivityRaisesTarget",
            "resistanceLowersTarget", "halfBasalExerciseTarget",
            "maxDailySafetyMultiplier", "currentBasalSafetyMultiplier", "useCustomPeakTime", "insulinPeakTime", "dia",
            "skipNeutralTemps", "unsuspendIfNoTemp", "smbDeliveryRatio", "smbInterval", "min5mCarbimpact",
            "remainingCarbsFraction", "remainingCarbsCap", "noisyCGMTargetMultiplier"
        ] {
            #expect(R.setting(key) != nil, "\(key) missing")
        }
    }

    @Test("Settings outside Settings → Algorithm cannot be changed (e.g. Max IOB, Max Bolus)") func notWhitelisted() {
        #expect(validate(["maxIOB": "10"]) == .failure(.unknownSetting("maxIOB")))
        #expect(validate(["maxBolus": "10"]) == .failure(.unknownSetting("maxBolus")))
        #expect(validate(["autosensMax": "1.2", "maxIOB": "10"]) == .failure(.unknownSetting("maxIOB")))
    }

    // MARK: Validation with Trio's own ranges

    @Test("Valid values within Trio's ranges and steps are accepted") func validValues() throws {
        let changes = try validate([
            "autosensMax": "1.3", "enableUAM": "true", "maxSMBBasalMinutes": "45", "dia": "7.5", "smbInterval": "2"
        ]).get()
        #expect(changes.count == 5)
        #expect(changes.contains(.decimal(key: "autosensMax", value: Decimal(string: "1.3")!)))
        #expect(changes.contains(.bool(key: "enableUAM", value: true)))
        #expect(changes.contains(.dia(Decimal(string: "7.5")!)))
    }

    @Test("Range limits: min and max allowed, outside rejected") func ranges() {
        #expect((try? validate(["autosensMax": "0.5"]).get()) != nil)
        #expect((try? validate(["autosensMax": "2"]).get()) != nil)
        if case .failure(.outOfRange) = validate(["autosensMax": "2.05"]) {} else { Issue.record("2.05 must be rejected") }
        if case .failure(.outOfRange) = validate(["maxSMBBasalMinutes": "10"]) {} else { Issue.record("10 min must be rejected") }
        if case .failure(.outOfRange) = validate(["dia": "4.5"]) {} else { Issue.record("DIA 4.5 h must be rejected") }
        if case .failure(.outOfRange) = validate(["halfBasalExerciseTarget": "100"]) {} else { Issue.record("100 must be rejected") }
    }

    @Test("Values not on Trio's step grid are rejected") func steps() {
        if case .failure(.notOnStep) = validate(["autosensMax": "1.23"]) {} else { Issue.record("1.23 not in 0.05 steps") }
        if case .failure(.notOnStep) = validate(["maxSMBBasalMinutes": "47"]) {} else { Issue.record("47 not in 5-min steps") }
        if case .failure(.notOnStep) = validate(["dia": "7.25"]) {} else { Issue.record("7.25 h not in 0.5 h steps") }
    }

    @Test("Wrong types are rejected") func types() {
        #expect(validate(["enableUAM": "yes"]) == .failure(.notABool("enableUAM")))
        #expect(validate(["autosensMax": "abc"]) == .failure(.notANumber("autosensMax")))
        #expect(validate([:]) == .failure(.empty))
    }

    @Test("Every rejection has a readable reason") func errorTexts() {
        let errors: [R.ValidationError] = [
            .empty, .unknownSetting("x"), .notABool("x"), .notANumber("x"),
            .outOfRange(key: "x", value: 3, min: 1, max: 2), .notOnStep(key: "x", value: 1.23, step: 0.05)
        ]
        for error in errors {
            #expect(!(error.errorDescription ?? "").isEmpty)
        }
    }

    // MARK: Applying

    @Test("Changes are applied to the preferences; nothing else changes") func applying() throws {
        let before = Preferences()
        let changes = try validate(["autosensMax": "1.5", "enableUAM": "false", "maxSMBBasalMinutes": "60"]).get()
        let after = R.applying(changes, to: before)
        #expect(after.autosensMax == Decimal(string: "1.5"))
        #expect(after.enableUAM == false)
        #expect(after.maxSMBBasalMinutes == 60)
        var expected = before
        expected.autosensMax = Decimal(string: "1.5")!
        expected.enableUAM = false
        expected.maxSMBBasalMinutes = 60
        #expect(after == expected)
    }

    @Test("DIA is not written into the preferences (it goes to the pump settings)") func diaSeparate() throws {
        let before = Preferences()
        let after = R.applying(try validate(["dia": "8"]).get(), to: before)
        #expect(after == before)
    }

    @Test("Only real changes count") func effectiveChanges() throws {
        let current = R.currentValues(preferences: Preferences(), dia: 10)
        let changes = try validate([
            "autosensMax": current["autosensMax"]!, // unchanged
            "enableUAM": current["enableUAM"] == "true" ? "false" : "true", // changed
            "dia": "10" // unchanged
        ]).get()
        let effective = R.effectiveChanges(changes, current: current)
        #expect(effective.map(\.key) == ["enableUAM"])
    }

    // MARK: Current values and fingerprint

    @Test("Current values cover every setting, as canonical text") func currentValues() {
        let values = R.currentValues(preferences: Preferences(), dia: Decimal(string: "7.5")!)
        #expect(values.count == R.all.count)
        #expect(values["dia"] == "7.5")
        #expect(["true", "false"].contains(values["enableUAM"]!))
    }

    @Test("Canonical numbers: no trailing zeros, max. 3 decimals") func canonicalText() {
        #expect(R.text(Decimal(string: "1.20")!) == "1.2")
        #expect(R.text(30) == "30")
        #expect(R.text(Decimal(0.35)) == "0.35") // from Double
        #expect(R.text(Decimal(string: "0.1234")!) == "0.123")
    }

    @Test("Fingerprint: stable, order-independent, changes with any value") func fingerprint() {
        let values = R.currentValues(preferences: Preferences(), dia: 10)
        let shuffled = Dictionary(uniqueKeysWithValues: values.map { ($0.key, $0.value) }.reversed())
        #expect(R.fingerprint(values) == R.fingerprint(shuffled))
        #expect(R.fingerprint(values).count == 16)
        var changed = values
        changed["dia"] = "9.5"
        #expect(R.fingerprint(changed) != R.fingerprint(values))
        #expect(R.fingerprint(["a": "1", "b": "true"]) == "4d49c0907a6609b3")
    }

    @Test("Summary for the confirmation") func summary() {
        let text = R.summary([.decimal(key: "autosensMax", value: 1.3), .bool(key: "enableUAM", value: true), .dia(8)])
        #expect(text == "autosensMax 1.3, enableUAM on, DIA 8 h")
    }

    @Test("Switch is off by default") func allowSwitch() throws {
        let defaults = try #require(UserDefaults(suiteName: "RemoteAlgorithmSettingsTests"))
        defaults.removePersistentDomain(forName: "RemoteAlgorithmSettingsTests")
        #expect(!R.isAllowed(defaults))
        R.setAllowed(true, defaults)
        #expect(R.isAllowed(defaults))
    }

    @Test("The command decodes from LoopFollow's JSON") func decodesCommand() throws {
        let json = #"""
        {"user":"LoopFollow","command_type":"set_algorithm_settings","timestamp":1800000000,
         "algorithm_settings":{"autosensMax":"1.3","enableUAM":"true"},
         "algorithm_fingerprint":"0123456789abcdef"}
        """#
        let payload = try JSONDecoder().decode(CommandPayload.self, from: Data(json.utf8))
        #expect(payload.commandType == .setAlgorithmSettings)
        #expect(payload.algorithmSettings == ["autosensMax": "1.3", "enableUAM": "true"])
        #expect(payload.algorithmFingerprint == "0123456789abcdef")
        #expect(payload.humanReadableDescription().contains("Algorithm Settings: autosensMax, enableUAM"))
    }

    @Test("The Nightscout profile carries values and fingerprint") func profileFields() throws {
        let values = ["autosensMax": "1.2"]
        let store = NightscoutProfileStore(
            defaultProfile: "default", startDate: Date(timeIntervalSince1970: 0), mills: 0, units: "mg/dl",
            enteredBy: "Trio", store: [:], bundleIdentifier: "", deviceToken: "", isAPNSProduction: false,
            overridePresets: nil, teamID: "", expirationDate: nil,
            trioAlgorithmSettings: values, trioAlgorithmFingerprint: R.fingerprint(values),
            remoteCommands: nil
        )
        let data = try JSONEncoder().encode(store)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["trioAlgorithmSettings"] as? [String: String] == values)
        #expect(json["trioAlgorithmFingerprint"] as? String == R.fingerprint(values))
    }
}

/// Fork feature (9 Dec 2026): Insulin Sensitivities, Carb Ratios and Glucose
/// Targets changed from LoopFollow with the remote command `set_therapy_schedule`.
@Suite("RemoteTherapySchedule: ISF, carb ratios and targets from LoopFollow")
struct RemoteTherapyScheduleTests {
    private typealias R = RemoteTherapySchedule
    private typealias E = RemoteTherapySchedule.Entry

    private func ok(_ entries: [E], _ kind: R.Kind) -> [(minutes: Int, value: Decimal)]? {
        try? R.validate(entries, kind: kind).get()
    }

    private func error(_ entries: [E], _ kind: R.Kind) -> R.ValidationError? {
        if case let .failure(error) = R.validate(entries, kind: kind) { return error }
        return nil
    }

    // MARK: Ranges of Trio's editors

    @Test("ISF: 9–540 mg/dL/U in steps of 1") func isfRange() {
        #expect(ok([E(minutes: 0, value: "50"), E(minutes: 360, value: "45")], .isf)?.count == 2)
        #expect(ok([E(minutes: 0, value: "9")], .isf) != nil)
        #expect(ok([E(minutes: 0, value: "540")], .isf) != nil)
        if case .outOfRange = error([E(minutes: 0, value: "8")], .isf) {} else { Issue.record("8 must be rejected") }
        if case .outOfRange = error([E(minutes: 0, value: "541")], .isf) {} else { Issue.record("541 must be rejected") }
        if case .notOnStep = error([E(minutes: 0, value: "50.5")], .isf) {} else { Issue.record("50.5 must be rejected") }
    }

    @Test("Carb ratio: 1.0–50.0 g/U in steps of 0.1") func carbRatioRange() {
        #expect(ok([E(minutes: 0, value: "10"), E(minutes: 720, value: "12.5")], .carbRatio)?.count == 2)
        #expect(ok([E(minutes: 0, value: "1")], .carbRatio) != nil)
        #expect(ok([E(minutes: 0, value: "50")], .carbRatio) != nil)
        if case .outOfRange = error([E(minutes: 0, value: "0.9")], .carbRatio) {} else { Issue.record("0.9 must be rejected") }
        if case .outOfRange = error([E(minutes: 0, value: "50.1")], .carbRatio) {} else { Issue.record("50.1 must be rejected") }
        if case .notOnStep = error([E(minutes: 0, value: "12.55")], .carbRatio) {} else { Issue.record("12.55 must be rejected") }
    }

    @Test("Target: 72–180 mg/dL in steps of 1") func targetRange() {
        #expect(ok([E(minutes: 0, value: "100"), E(minutes: 1320, value: "110")], .target)?.count == 2)
        if case .outOfRange = error([E(minutes: 0, value: "71")], .target) {} else { Issue.record("71 must be rejected") }
        if case .outOfRange = error([E(minutes: 0, value: "181")], .target) {} else { Issue.record("181 must be rejected") }
    }

    @Test("Schedule rules like the editors: 00:00 start, half hours, in order, max. 48") func structure() {
        #expect(error([], .isf) == .empty)
        #expect(error([E(minutes: 30, value: "50")], .isf) == .firstNotMidnight)
        #expect(error([E(minutes: 0, value: "50"), E(minutes: 45, value: "50")], .isf) == .notOnHalfHour(45))
        #expect(error([E(minutes: 0, value: "50"), E(minutes: 600, value: "50"), E(minutes: 300, value: "50")], .isf) == .notInOrder)
        #expect(error([E(minutes: 0, value: "50"), E(minutes: 1440, value: "50")], .isf) == .outOfDay(1440))
        #expect(error([E(minutes: 0, value: "abc")], .isf) == .notANumber(0))
        #expect(error((0 ..< 49).map { E(minutes: $0 * 30, value: "50") }, .isf) == .tooManyEntries(49))
        #expect(ok((0 ..< 48).map { E(minutes: $0 * 30, value: "50") }, .isf)?.count == 48)
    }

    @Test("Every rejection has a readable reason") func errorTexts() {
        let errors: [R.ValidationError] = [
            .empty, .tooManyEntries(49), .firstNotMidnight, .notInOrder, .notOnHalfHour(45), .outOfDay(1440),
            .notANumber(0), .outOfRange(minutes: 0, value: 8, min: 9, max: 540), .notOnStep(minutes: 0, value: 50.5, step: 1)
        ]
        for error in errors {
            #expect(!(error.errorDescription ?? "").isEmpty)
        }
    }

    // MARK: Storage format

    @Test("Stored like the editors: mg/dL, offset, start text; target low = high") func storageFormat() throws {
        let values = try #require(ok([E(minutes: 0, value: "100"), E(minutes: 390, value: "110")], .target))
        let targets = R.targets(values)
        #expect(targets.units == .mgdL)
        #expect(targets.targets.map(\.offset) == [0, 390])
        #expect(targets.targets.map(\.start) == ["00:00:00", "06:30:00"])
        #expect(targets.targets.map(\.low) == targets.targets.map(\.high))
        let isf = R.sensitivities(try #require(ok([E(minutes: 0, value: "50")], .isf)))
        #expect(isf.units == .mgdL)
        #expect(isf.sensitivities.first?.sensitivity == 50)
        let cr = R.carbRatios(try #require(ok([E(minutes: 0, value: "12.5")], .carbRatio)))
        #expect(cr.schedule.first?.ratio == Decimal(string: "12.5"))
        #expect(cr.units == .grams)
    }

    @Test("Round trip: stored schedule → entries gives back the sent values") func roundTrip() throws {
        let sent = [E(minutes: 0, value: "10"), E(minutes: 360, value: "8.5"), E(minutes: 1260, value: "12")]
        let stored = R.carbRatios(try #require(ok(sent, .carbRatio)))
        #expect(R.entries(from: stored) == sent)
        let isfSent = [E(minutes: 0, value: "50"), E(minutes: 600, value: "45")]
        #expect(R.entries(from: R.sensitivities(try #require(ok(isfSent, .isf)))) == isfSent)
    }

    @Test("An old schedule stored in mmol/L is read as mg/dL") func mmolStorage() {
        let old = InsulinSensitivities(
            units: .mmolL, userPreferredUnits: .mmolL,
            sensitivities: [InsulinSensitivityEntry(sensitivity: Decimal(string: "2.8")!, offset: 0, start: "00:00:00")]
        )
        #expect(R.entries(from: old) == [E(minutes: 0, value: "50")])
    }

    // MARK: Fingerprint, switch, command

    @Test("Fingerprint: per schedule kind, order-independent, changes with any value") func fingerprint() {
        let entries = [E(minutes: 0, value: "50"), E(minutes: 360, value: "45")]
        #expect(R.fingerprint(entries, kind: .isf) == R.fingerprint(entries.reversed(), kind: .isf))
        #expect(R.fingerprint(entries, kind: .isf) != R.fingerprint(entries, kind: .target))
        #expect(R.fingerprint(entries, kind: .isf) != R.fingerprint([E(minutes: 0, value: "51"), E(minutes: 360, value: "45")], kind: .isf))
        #expect(R.fingerprint(entries, kind: .isf) == "53eba12e5b93a883")
    }

    @Test("Same switch as the basal rates") func sharedSwitch() throws {
        let defaults = try #require(UserDefaults(suiteName: "RemoteTherapyScheduleTests"))
        defaults.removePersistentDomain(forName: "RemoteTherapyScheduleTests")
        #expect(!R.isAllowed(defaults))
        RemoteBasalSchedule.setAllowed(true, defaults)
        #expect(R.isAllowed(defaults))
    }

    @Test("The command decodes from LoopFollow's JSON") func decodesCommand() throws {
        let json = #"""
        {"user":"LoopFollow","command_type":"set_therapy_schedule","timestamp":1800000000,
         "therapy_schedule_kind":"carbRatio",
         "therapy_schedule":[{"minutes":0,"value":"10"},{"minutes":720,"value":"12.5"}],
         "therapy_fingerprint":"0123456789abcdef"}
        """#
        let payload = try JSONDecoder().decode(CommandPayload.self, from: Data(json.utf8))
        #expect(payload.commandType == .setTherapySchedule)
        #expect(payload.therapyScheduleKind == .carbRatio)
        #expect(payload.therapySchedule == [E(minutes: 0, value: "10"), E(minutes: 720, value: "12.5")])
        #expect(payload.therapyFingerprint == "0123456789abcdef")
        #expect(payload.humanReadableDescription().contains("Carb Ratios: 2 entries"))
    }

    @Test("The Nightscout profile carries schedules and fingerprints") func profileFields() throws {
        let schedules = ["isf": [E(minutes: 0, value: "50")]]
        let store = NightscoutProfileStore(
            defaultProfile: "default", startDate: Date(timeIntervalSince1970: 0), mills: 0, units: "mg/dl",
            enteredBy: "Trio", store: [:], bundleIdentifier: "", deviceToken: "", isAPNSProduction: false,
            overridePresets: nil, teamID: "", expirationDate: nil,
            trioTherapySchedules: schedules, trioTherapyFingerprints: ["isf": "x"],
            remoteCommands: nil
        )
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(store)) as? [String: Any])
        let therapy = try #require(json["trioTherapySchedules"] as? [String: [[String: Any]]])
        #expect(therapy["isf"]?.first?["value"] as? String == "50")
        #expect(therapy["isf"]?.first?["minutes"] as? Int == 0)
        #expect(json["trioTherapyFingerprints"] as? [String: String] == ["isf": "x"])
    }
}

@Suite("PumpSiteChange: Omnipod pod change instead of a manual insulin suspend")
struct PumpSiteChangeTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("Notes have the fixed texts LoopFollow looks for") func notes() {
        #expect(PumpSiteChange.startNote == "Pump site change started")
        #expect(PumpSiteChange.endNotePrefix == "Pump site change ended")
        #expect(PumpSiteChange.endNoteNewPod == "Pump site change ended: new pod active")
        #expect(PumpSiteChange.endNoteOtherPump == "Pump site change ended: other pump in use")
        #expect(PumpSiteChange.endNoteNewPod.hasPrefix(PumpSiteChange.endNotePrefix))
        #expect(PumpSiteChange.endNoteOtherPump.hasPrefix(PumpSiteChange.endNotePrefix))
        #expect(!PumpSiteChange.startNote.hasPrefix(PumpSiteChange.endNotePrefix))
        // Must not look like an insulin suspend note.
        #expect(!PumpSiteChange.startNote.hasPrefix("Insulin suspend"))
        #expect(!PumpSiteChange.startNote.hasPrefix(AutoInsulinPause.startNotePrefix))
    }

    @Test("Starts when the pod is gone, only once") func starts() {
        #expect(PumpSiteChange.transition(inProgress: false, pod: .noPod) == .start)
        #expect(PumpSiteChange.transition(inProgress: true, pod: .noPod) == .none)
    }

    @Test("Ends when a new pod is in use or another pump is used") func ends() {
        #expect(PumpSiteChange.transition(inProgress: true, pod: .inUse) == .end(note: PumpSiteChange.endNoteNewPod))
        #expect(PumpSiteChange.transition(inProgress: true, pod: .otherPump) == .end(note: PumpSiteChange.endNoteOtherPump))
    }

    @Test("Nothing happens while a pod is in use, for other pumps or without pump manager") func noChange() {
        #expect(PumpSiteChange.transition(inProgress: false, pod: .inUse) == .none)
        #expect(PumpSiteChange.transition(inProgress: false, pod: .otherPump) == .none)
        #expect(PumpSiteChange.transition(inProgress: false, pod: .unknown) == .none)
        // Pump manager removed during the change (switching pumps): keep it running.
        #expect(PumpSiteChange.transition(inProgress: true, pod: .unknown) == .none)
    }

    @Test("Every combination gives exactly one well-defined result") func exhaustive() {
        let all: [PumpSiteChange.PodStatus] = [.inUse, .noPod, .otherPump, .unknown]
        for pod in all {
            for inProgress in [false, true] {
                let t = PumpSiteChange.transition(inProgress: inProgress, pod: pod)
                switch t {
                case .start: #expect(!inProgress && pod == .noPod)
                case .end: #expect(inProgress && (pod == .inUse || pod == .otherPump))
                case .none: break
                }
            }
        }
    }

    @Test("A whole pod change: deactivate, discard, pair, prime, active") func sequence() {
        var inProgress = false
        var notes: [String] = []
        let states: [PumpSiteChange.PodStatus] = [.inUse, .inUse, .noPod, .noPod, .unknown, .noPod, .inUse, .inUse]
        for pod in states {
            switch PumpSiteChange.transition(inProgress: inProgress, pod: pod) {
            case .start: inProgress = true; notes.append(PumpSiteChange.startNote)
            case let .end(note): inProgress = false; notes.append(note)
            case .none: break
            }
        }
        #expect(notes == [PumpSiteChange.startNote, PumpSiteChange.endNoteNewPod])
        #expect(!inProgress)
    }

    @Test("Pod status: other pump manager") func otherPump() {
        #expect(PumpSiteChange.podStatus(isOmnipod: false, hasPodState: true, basalDeliveryState: .active(now)) == .otherPump)
        #expect(PumpSiteChange.podStatus(isOmnipod: false, hasPodState: false, basalDeliveryState: nil) == .otherPump)
        #expect(PumpSiteChange.podStatus(of: nil) == .unknown)
    }

    @Test("Pod status: no pod state means no pod") func noPodState() {
        #expect(PumpSiteChange.podStatus(isOmnipod: true, hasPodState: false, basalDeliveryState: .active(now)) == .noPod)
        #expect(PumpSiteChange.podStatus(isOmnipod: true, hasPodState: false, basalDeliveryState: nil) == .noPod)
    }

    @Test("Pod status: deactivated / faulted / not set up pod reports .active(.distantPast)") func inactivePod() {
        #expect(
            PumpSiteChange.podStatus(isOmnipod: true, hasPodState: true, basalDeliveryState: .active(.distantPast)) == .noPod
        )
    }

    @Test("Pod status: a pod that delivers, is suspended or changes state is in use") func podInUse() {
        let states: [PumpManagerStatus.BasalDeliveryState?] = [
            .active(now), .active(now.addingTimeInterval(-3 * 86400)), .suspended(now), .suspending, .resuming,
            .initiatingTempBasal, .cancelingTempBasal, nil
        ]
        for state in states {
            #expect(PumpSiteChange.podStatus(isOmnipod: true, hasPodState: true, basalDeliveryState: state) == .inUse)
        }
    }

    @Test("A pod suspended by the user is not a pod change") func suspendedPodIsNotSiteChange() {
        let pod = PumpSiteChange.podStatus(isOmnipod: true, hasPodState: true, basalDeliveryState: .suspended(now))
        #expect(PumpSiteChange.transition(inProgress: false, pod: pod) == .none)
    }

    @Test("Start time is stored and cleared") func persistence() throws {
        let defaults = try #require(UserDefaults(suiteName: "PumpSiteChangeTests-\(UUID().uuidString)"))
        #expect(PumpSiteChange.loadSince(defaults) == nil)
        PumpSiteChange.saveSince(now, defaults)
        #expect(PumpSiteChange.loadSince(defaults) == now)
        PumpSiteChange.saveSince(now.addingTimeInterval(60), defaults)
        #expect(PumpSiteChange.loadSince(defaults) == now.addingTimeInterval(60))
        PumpSiteChange.saveSince(nil, defaults)
        #expect(PumpSiteChange.loadSince(defaults) == nil)
    }

    @Test("Panel text shows the start time") func panelText() {
        #expect(PumpSiteChange.panelText(since: now) == "since \(InsulinPause.timeText(now))")
    }

    @Test("Automatic insulin suspend does not start during a pod change") func autoSkips() {
        var settings = AutoInsulinPause.Settings()
        settings.enabled = true
        func context(siteChange: Bool) -> AutoInsulinPause.Context {
            AutoInsulinPause.Context(
                settings: settings,
                latest: .init(id: "b", date: now.addingTimeInterval(-10), mgdl: 70),
                previous: .init(id: "a", date: now.addingTimeInterval(-70), mgdl: 72),
                iob: 1, iobDate: now, now: now,
                pauseRunning: false, pumpSuspended: false, pumpSiteChange: siteChange, armed: true
            )
        }
        #expect(AutoInsulinPause.decide(context(siteChange: true)) == .skip(.pumpSiteChange))
        if case .start = AutoInsulinPause.decide(context(siteChange: false)) {} else {
            Issue.record("expected start without pod change")
        }
        #expect(!AutoInsulinPause.text(.pumpSiteChange, settings: settings).isEmpty)
    }

    @Test("Pod change defaults to off in the decision context") func contextDefault() {
        let c = AutoInsulinPause.Context(
            settings: .init(), latest: .init(id: "a", date: now, mgdl: 70), previous: nil,
            iob: nil, iobDate: nil, now: now, pauseRunning: false, pumpSuspended: nil, armed: true
        )
        #expect(c.pumpSiteChange == false)
    }

    @Test("Above the limit stays 'above the limit' even during a pod change") func notLowFirst() {
        var settings = AutoInsulinPause.Settings()
        settings.enabled = true
        let c = AutoInsulinPause.Context(
            settings: settings, latest: .init(id: "a", date: now, mgdl: 120), previous: nil,
            iob: nil, iobDate: nil, now: now, pauseRunning: false, pumpSuspended: false, pumpSiteChange: true, armed: true
        )
        #expect(AutoInsulinPause.decide(c) == .skip(.notLow))
    }

    @Test("A suspend ended by a pod change stays armed and decides at once") func endKind() {
        #expect(AutoInsulinPause.staysArmed(after: .pumpSiteChange))
        #expect(AutoInsulinPause.decidesAtOnce(after: .pumpSiteChange))
    }

    @Test("Manual start is refused with a clear message during a pod change") func pauseError() {
        let text = InsulinPauseManager.PauseError.pumpSiteChange.errorDescription
        #expect(text == "No pod in use (pump site change).")
    }
}

@Suite("MealName: meal name with the carb entry")
struct MealNameTests {
    @Test("A typed note wins over presets") func typedWins() {
        #expect(MealName.note(typed: "Lasagne", presets: ["Pizza"]) == "Lasagne")
    }

    @Test("Typed note is trimmed and kept on one line") func cleanTyped() {
        #expect(MealName.note(typed: "  Pasta \n", presets: []) == "Pasta")
        #expect(MealName.note(typed: "Pasta\nSalad", presets: []) == "Pasta Salad")
        #expect(MealName.clean("\r\n Soup \t") == "Soup")
    }

    @Test("Empty or blank note falls back to presets") func blankFallsBack() {
        #expect(MealName.note(typed: "", presets: ["Pizza"]) == "Pizza")
        #expect(MealName.note(typed: "   ", presets: ["Pizza"]) == "Pizza")
        #expect(MealName.note(typed: nil, presets: ["Pizza"]) == "Pizza")
    }

    @Test("Presets keep the order they were picked, with counts") func presets() {
        #expect(MealName.note(typed: nil, presets: ["Pizza", "Apple", "Pizza"]) == "2× Pizza, Apple")
        #expect(MealName.note(typed: nil, presets: ["Apple", "Pizza", "Pizza", "Pizza"]) == "Apple, 3× Pizza")
        #expect(MealName.note(typed: nil, presets: ["Bread"]) == "Bread")
    }

    @Test("Blank preset names are skipped and names are trimmed") func blankPresets() {
        #expect(MealName.note(typed: nil, presets: ["", " ", "Pizza "]) == "Pizza")
        #expect(MealName.note(typed: nil, presets: [" Pizza", "Pizza"]) == "2× Pizza")
    }

    @Test("Nothing typed and no presets: no note") func nothing() {
        #expect(MealName.note(typed: nil, presets: []) == nil)
        #expect(MealName.note(typed: "", presets: ["", "  "]) == nil)
        #expect(MealName.clean(nil) == nil)
        #expect(MealName.clean("") == nil)
    }

    @Test("Long names are cut to the maximum length with …") func limit() {
        let long = String(repeating: "x", count: 80)
        let note = MealName.note(typed: long, presets: [])
        #expect(note?.count == MealName.maximumLength)
        #expect(note?.hasSuffix("…") == true)
        let exact = String(repeating: "y", count: MealName.maximumLength)
        #expect(MealName.limited(exact) == exact)
        let many = (1 ... 20).map { "Dish \($0)" }
        #expect((MealName.note(typed: nil, presets: many)?.count ?? 0) <= MealName.maximumLength)
    }

    @Test("Maximum length is above upstream's 25 characters") func maximum() {
        #expect(MealName.maximumLength == 50)
    }

    @Test("Remote meal: 📡 marker, plus the name from LoopFollow") func remote() {
        #expect(MealName.remoteNote(name: nil) == "📡")
        #expect(MealName.remoteNote(name: "") == "📡")
        #expect(MealName.remoteNote(name: "  ") == "📡")
        #expect(MealName.remoteNote(name: "Pizza") == "📡 Pizza")
        #expect(MealName.remoteNote(name: " Pizza\n") == "📡 Pizza")
        let long = MealName.remoteNote(name: String(repeating: "z", count: 80))
        #expect(long.count == MealName.maximumLength)
        #expect(long.hasPrefix("📡 "))
    }

    @Test("The meal command decodes the meal name") func decodesMealName() throws {
        let json = #"""
        {"user":"LoopFollow","command_type":"meal","timestamp":1800000000,"carbs":40,"fat":10,"protein":5,
         "meal_name":"Pizza"}
        """#
        let payload = try JSONDecoder().decode(CommandPayload.self, from: Data(json.utf8))
        #expect(payload.commandType == .meal)
        #expect(payload.mealName == "Pizza")
        #expect(payload.carbs == 40)
        #expect(payload.humanReadableDescription().contains("Name: Pizza."))
    }

    @Test("A meal command without a name still decodes (older LoopFollow)") func decodesWithoutName() throws {
        let json = #"""
        {"user":"LoopFollow","command_type":"meal","timestamp":1800000000,"carbs":40}
        """#
        let payload = try JSONDecoder().decode(CommandPayload.self, from: Data(json.utf8))
        #expect(payload.mealName == nil)
        #expect(!payload.humanReadableDescription().contains("Name:"))
        #expect(MealName.remoteNote(name: payload.mealName) == "📡")
    }
}

@Suite("PumpSiteChange + MealName: deeper edge cases")
struct PumpSiteChangeEdgeTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("Restart during a pod change: stored start + still no pod → nothing new is sent") func restartNoPod() {
        #expect(PumpSiteChange.transition(inProgress: true, pod: .noPod) == .none)
    }

    @Test("Restart during a pod change: stored start + new pod already active → end note") func restartNewPod() {
        #expect(PumpSiteChange.transition(inProgress: true, pod: .inUse) == .end(note: PumpSiteChange.endNoteNewPod))
    }

    @Test("Pod faults and is replaced twice in a row: two start/end pairs") func twoChanges() {
        var inProgress = false
        var notes: [String] = []
        for pod in [PumpSiteChange.PodStatus.inUse, .noPod, .inUse, .noPod, .noPod, .inUse] {
            switch PumpSiteChange.transition(inProgress: inProgress, pod: pod) {
            case .start: inProgress = true; notes.append(PumpSiteChange.startNote)
            case let .end(note): inProgress = false; notes.append(note)
            case .none: break
            }
        }
        #expect(notes == [
            PumpSiteChange.startNote, PumpSiteChange.endNoteNewPod,
            PumpSiteChange.startNote, PumpSiteChange.endNoteNewPod
        ])
    }

    @Test("Switch from Omnipod to another pump during the change ends it once") func switchPump() {
        var inProgress = true
        var notes: [String] = []
        for pod in [PumpSiteChange.PodStatus.unknown, .otherPump, .otherPump] {
            if case let .end(note) = PumpSiteChange.transition(inProgress: inProgress, pod: pod) {
                inProgress = false
                notes.append(note)
            }
        }
        #expect(notes == [PumpSiteChange.endNoteOtherPump])
    }

    @Test("Only .distantPast marks an inactive pod; any real date is a pod in use") func distantPastOnly() {
        #expect(PumpSiteChange.podStatus(isOmnipod: true, hasPodState: true, basalDeliveryState: .active(.distantFuture)) == .inUse)
        #expect(PumpSiteChange.podStatus(isOmnipod: true, hasPodState: true, basalDeliveryState: .active(Date(timeIntervalSince1970: 0))) == .inUse)
        #expect(PumpSiteChange.podStatus(isOmnipod: true, hasPodState: true, basalDeliveryState: .suspended(.distantPast)) == .inUse)
    }

    @Test("Stored start survives a different defaults suite (keys are per suite)") func persistenceIsolation() throws {
        let a = try #require(UserDefaults(suiteName: "PumpSiteChangeEdgeA-\(UUID().uuidString)"))
        let b = try #require(UserDefaults(suiteName: "PumpSiteChangeEdgeB-\(UUID().uuidString)"))
        PumpSiteChange.saveSince(now, a)
        #expect(PumpSiteChange.loadSince(b) == nil)
        #expect(PumpSiteChange.loadSince(a) == now)
        PumpSiteChange.saveSince(nil, a)
        PumpSiteChange.saveSince(nil, a) // clearing twice is harmless
        #expect(PumpSiteChange.loadSince(a) == nil)
    }

    @Test("Every skip reason with pod change still has a text") func skipTexts() {
        let settings = AutoInsulinPause.Settings()
        let all: [AutoInsulinPause.Skip] = [.pumpSiteChange, .pumpSuspended, .alreadyPaused, .notRearmed, .bolusRunning]
        for skip in all {
            #expect(!AutoInsulinPause.text(skip, settings: settings).isEmpty)
        }
    }

    @Test("Pod change is checked before 'pump suspended' (deactivated pod is suspended)") func orderOfChecks() {
        var settings = AutoInsulinPause.Settings()
        settings.enabled = true
        let c = AutoInsulinPause.Context(
            settings: settings,
            latest: .init(id: "b", date: now.addingTimeInterval(-10), mgdl: 70),
            previous: .init(id: "a", date: now.addingTimeInterval(-70), mgdl: 72),
            iob: 1, iobDate: now, now: now,
            pauseRunning: false, pumpSuspended: true, pumpSiteChange: true, armed: true
        )
        #expect(AutoInsulinPause.decide(c) == .skip(.pumpSiteChange))
    }

    @Test("A running suspend wins over the pod change in the skip order") func runningFirst() {
        var settings = AutoInsulinPause.Settings()
        settings.enabled = true
        let c = AutoInsulinPause.Context(
            settings: settings,
            latest: .init(id: "b", date: now.addingTimeInterval(-10), mgdl: 70),
            previous: .init(id: "a", date: now.addingTimeInterval(-70), mgdl: 72),
            iob: 1, iobDate: now, now: now,
            pauseRunning: true, pumpSuspended: false, pumpSiteChange: true, armed: true
        )
        #expect(AutoInsulinPause.decide(c) == .skip(.alreadyPaused))
    }

    @Test("Meal name: one character over the limit is cut with …") func mealBoundary() {
        let over = String(repeating: "a", count: MealName.maximumLength + 1)
        #expect(MealName.limited(over) == String(repeating: "a", count: MealName.maximumLength - 1) + "…")
        #expect(MealName.limited("") == "")
    }

    @Test("Meal name: emoji count as one character each") func mealEmoji() {
        let pizzas = String(repeating: "🍕", count: MealName.maximumLength)
        #expect(MealName.note(typed: pizzas, presets: []) == pizzas)
    }

    @Test("Meal name: tabs inside are kept, around are trimmed") func mealTabs() {
        #expect(MealName.clean("\tPizza\tMargherita\t") == "Pizza\tMargherita")
    }

    @Test("Meal name: preset names are case-sensitive (different presets)") func mealCase() {
        #expect(MealName.note(typed: nil, presets: ["pizza", "Pizza"]) == "pizza, Pizza")
    }

    @Test("Meal name: count of 10+ is shown in full") func mealCount() {
        #expect(MealName.note(typed: nil, presets: Array(repeating: "Cracker", count: 12)) == "12× Cracker")
    }

    @Test("Meal name: a long preset list is cut, never longer than the limit") func mealListLimit() {
        let presets = ["Spaghetti Bolognese", "Garden Salad", "Tiramisu", "Espresso"]
        let note = MealName.note(typed: nil, presets: presets)
        #expect(note == MealName.limited("Spaghetti Bolognese, Garden Salad, Tiramisu, Espresso"))
        #expect((note?.count ?? 0) <= MealName.maximumLength)
    }

    @Test("Meal command: blank meal_name is not added to the description") func blankNameDescription() throws {
        let json = #"""
        {"user":"LoopFollow","command_type":"meal","timestamp":1800000000,"carbs":40,"meal_name":"   "}
        """#
        let payload = try JSONDecoder().decode(CommandPayload.self, from: Data(json.utf8))
        #expect(payload.mealName == "   ")
        #expect(!payload.humanReadableDescription().contains("Name:"))
        #expect(MealName.remoteNote(name: payload.mealName) == "📡")
    }
}


@Suite("MealName: meal presets fill the meal name field")
struct MealPresetFieldTests {
    @Test("Empty field gets the picked presets") func emptyField() {
        #expect(MealName.fieldAfterAddingPresets(current: "", presets: ["Pizza", "Pizza", "Apple"]) == "2× Pizza, Apple")
        #expect(MealName.fieldAfterAddingPresets(current: "   ", presets: ["Pizza"]) == "Pizza")
    }

    @Test("No preset picked: field unchanged") func noPresets() {
        #expect(MealName.fieldAfterAddingPresets(current: "", presets: []) == "")
        #expect(MealName.fieldAfterAddingPresets(current: "Dinner", presets: []) == "Dinner")
        #expect(MealName.fieldAfterAddingPresets(current: "Dinner", presets: ["", "  "]) == "Dinner")
    }

    @Test("Typed name is kept, presets added after it") func typedName() {
        #expect(MealName.fieldAfterAddingPresets(current: "Dinner", presets: ["Pizza"]) == "Dinner, Pizza")
        #expect(MealName.fieldAfterAddingPresets(current: " Dinner ", presets: ["Pizza"]) == "Dinner, Pizza")
    }

    @Test("Same presets added again: not repeated") func noDuplicate() {
        let first = MealName.fieldAfterAddingPresets(current: "", presets: ["Pizza"])
        #expect(MealName.fieldAfterAddingPresets(current: first, presets: ["Pizza"]) == "Pizza")
    }

    @Test("Second preset round adds the new presets") func secondRound() {
        let first = MealName.fieldAfterAddingPresets(current: "", presets: ["Pizza"])
        #expect(MealName.fieldAfterAddingPresets(current: first, presets: ["Tiramisu"]) == "Pizza, Tiramisu")
    }

    @Test("Result never longer than 50 characters") func limit() {
        let long = String(repeating: "a", count: 45)
        let result = MealName.fieldAfterAddingPresets(current: long, presets: ["Spaghetti"])
        #expect(result.count == MealName.maximumLength)
        #expect(result.hasSuffix("…"))
        #expect(result.hasPrefix(long + ", "))
    }

    @Test("Field value is stored as typed note when saving") func savedNote() {
        let field = MealName.fieldAfterAddingPresets(current: "", presets: ["Pizza", "Apple"])
        // At save the preset list is already cleared (sheet closed): the field carries the name.
        #expect(MealName.note(typed: field, presets: []) == "Pizza, Apple")
    }

    @Test("Field the user cleared after adding presets: no name") func clearedByUser() {
        _ = MealName.fieldAfterAddingPresets(current: "", presets: ["Pizza"])
        #expect(MealName.note(typed: "", presets: []) == nil)
    }
}

@Suite("Automatic insulin suspend: glucose limit from LoopFollow")
struct AutoSuspendRemoteLimitTests {
    private func settings(enabled: Bool = true, threshold: Int = 80, iob: Decimal = 0) -> AutoInsulinPause.Settings {
        var s = AutoInsulinPause.Settings()
        s.enabled = enabled
        s.thresholdMgdl = threshold
        s.minimumIOB = iob
        return s
    }

    @Test("Limit only: changes the limit, keeps on/off and IOB minimum") func limitOnly() throws {
        let old = settings(enabled: false, threshold: 80, iob: 1)
        let new = try AutoInsulinPause.remoteChange(old, enabled: nil, thresholdMgdl: 72).get()
        #expect(new.thresholdMgdl == 72)
        #expect(new.enabled == false)
        #expect(new.minimumIOB == 1)
        #expect(new.revision == old.revision)
    }

    @Test("On/off only: as before (older LoopFollow)") func enabledOnly() throws {
        let new = try AutoInsulinPause.remoteChange(settings(enabled: false), enabled: true, thresholdMgdl: nil).get()
        #expect(new.enabled)
        #expect(new.thresholdMgdl == 80)
    }

    @Test("On and limit together") func both() throws {
        let new = try AutoInsulinPause.remoteChange(settings(enabled: false), enabled: true, thresholdMgdl: 90).get()
        #expect(new.enabled)
        #expect(new.thresholdMgdl == 90)
    }

    @Test("Nothing sent is refused") func nothing() {
        #expect(AutoInsulinPause.remoteChange(settings(), enabled: nil, thresholdMgdl: nil) == .failure(.nothingToChange))
    }

    @Test("Limits at the range edges are accepted", arguments: [60, 61, 80, 100, 101, 120, 139, 140])
    func edgesAccepted(value: Int) throws {
        #expect(try AutoInsulinPause.remoteChange(settings(), enabled: nil, thresholdMgdl: value).get().thresholdMgdl == value)
    }

    @Test("Limits outside 60–140 mg/dL are refused, not clamped", arguments: [0, 59, 141, 180, -5])
    func outsideRefused(value: Int) {
        #expect(AutoInsulinPause.remoteChange(settings(), enabled: true, thresholdMgdl: value) == .failure(.thresholdOutOfRange(value)))
    }

    @Test("A refused limit does not switch it on either") func refusedKeepsAll() {
        let result = AutoInsulinPause.remoteChange(settings(enabled: false), enabled: true, thresholdMgdl: 150)
        guard case .failure = result else {
            Issue.record("expected failure")
            return
        }
    }

    @Test("Error texts name the range and the value") func errorTexts() {
        #expect(AutoInsulinPause.RemoteChangeError.thresholdOutOfRange(150).message.contains("150 mg/dL"))
        #expect(AutoInsulinPause.RemoteChangeError.thresholdOutOfRange(150).message.contains("60–140"))
        #expect(!AutoInsulinPause.RemoteChangeError.nothingToChange.message.isEmpty)
    }

    @Test("Range is 60–140 mg/dL (same as LoopFollow)") func range() {
        #expect(AutoInsulinPause.Settings.thresholdRange == 60 ... 140)
    }

    @Test("The new limit is used to start and to end the suspend") func limitUsedForDecisions() throws {
        let new = try AutoInsulinPause.remoteChange(settings(threshold: 80), enabled: nil, thresholdMgdl: 70).get()
        #expect(AutoInsulinPause.resumeMgdl(new) == 70)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func context(_ mgdl: Int) -> AutoInsulinPause.Context {
            AutoInsulinPause.Context(
                settings: new,
                latest: .init(id: "b", date: now.addingTimeInterval(-10), mgdl: mgdl),
                previous: .init(id: "a", date: now.addingTimeInterval(-70), mgdl: mgdl),
                iob: 1, iobDate: now, now: now,
                pauseRunning: false, pumpSuspended: false, armed: true
            )
        }
        // 75 mg/dL was low with 80, is not low with 70.
        if case .start = AutoInsulinPause.decide(context(75)) { Issue.record("75 must not start with limit 70") }
        guard case .start = AutoInsulinPause.decide(context(70)) else {
            Issue.record("70 must start with limit 70")
            return
        }
    }

    @Test("Confirmation: on with rule, limit change shown") func confirmation() {
        #expect(AutoInsulinPause.remoteConfirmation(old: settings(threshold: 80), new: settings(threshold: 75))
            == "Automatic insulin suspend ON (≤ 75 mg/dL, until ≥ 75 mg/dL) · limit 80 → 75 mg/dL")
        #expect(AutoInsulinPause.remoteConfirmation(old: settings(enabled: false), new: settings(enabled: false, threshold: 90))
            == "Automatic insulin suspend OFF · limit 80 → 90 mg/dL")
        #expect(AutoInsulinPause.remoteConfirmation(old: settings(enabled: true), new: settings(enabled: false))
            == "Automatic insulin suspend OFF")
        #expect(AutoInsulinPause.remoteConfirmation(old: settings(), new: settings(iob: 1))
            == "Automatic insulin suspend ON (≤ 80 mg/dL with IOB ≥ 1.0 U, until ≥ 80 mg/dL)")
    }

    @Test("Nightscout note: switch, limit change, nothing") func notes() {
        #expect(AutoInsulinPause.settingsNote(old: settings(enabled: false), new: settings(), sourceLabel: "LoopFollow")
            == "Automatic insulin suspend turned ON (LoopFollow): ≤ 80 mg/dL, until ≥ 80 mg/dL")
        #expect(AutoInsulinPause.settingsNote(old: settings(), new: settings(enabled: false), sourceLabel: "Trio")
            == "Automatic insulin suspend turned OFF (Trio)")
        #expect(AutoInsulinPause.settingsNote(old: settings(), new: settings(threshold: 72), sourceLabel: "LoopFollow")
            == "Automatic insulin suspend limit 80 → 72 mg/dL (LoopFollow)")
        #expect(AutoInsulinPause.settingsNote(old: settings(), new: settings(iob: 2), sourceLabel: "Trio") == nil)
        #expect(AutoInsulinPause.settingsNote(old: settings(), new: settings(), sourceLabel: "Trio") == nil)
    }

    @Test("Switch and limit change together: one ON note with the new limit") func switchAndLimit() {
        #expect(AutoInsulinPause.settingsNote(old: settings(enabled: false), new: settings(threshold: 90), sourceLabel: "LoopFollow")
            == "Automatic insulin suspend turned ON (LoopFollow): ≤ 90 mg/dL, until ≥ 90 mg/dL")
    }

    @Test("Profile values for LoopFollow") func profileValues() {
        #expect(AutoInsulinPause.profileValues(settings(enabled: true, threshold: 75)) == ["enabled": 1, "thresholdMgdl": 75])
        #expect(AutoInsulinPause.profileValues(settings(enabled: false, threshold: 100)) == ["enabled": 0, "thresholdMgdl": 100])
    }

    @Test("Profile upload key changes with on/off and limit, not with IOB") func uploadKey() {
        let a = RemoteAlgorithmSettings.uploadKey(algorithmFingerprint: "abc", autoSuspend: settings())
        #expect(a == "abc|auto=1:80")
        #expect(RemoteAlgorithmSettings.uploadKey(algorithmFingerprint: "abc", autoSuspend: settings(threshold: 81)) != a)
        #expect(RemoteAlgorithmSettings.uploadKey(algorithmFingerprint: "abc", autoSuspend: settings(enabled: false)) != a)
        #expect(RemoteAlgorithmSettings.uploadKey(algorithmFingerprint: "abd", autoSuspend: settings()) != a)
        #expect(RemoteAlgorithmSettings.uploadKey(algorithmFingerprint: "abc", autoSuspend: settings(iob: 1)) == a)
    }

    @Test("Command: auto_threshold decoded, description lists it") func decode() throws {
        let json = #"{"user":"LoopFollow","command_type":"set_auto_insulin_pause","timestamp":1800000000,"auto_threshold":72}"#
        let payload = try JSONDecoder().decode(CommandPayload.self, from: Data(json.utf8))
        #expect(payload.commandType == .setAutoInsulinPause)
        #expect(payload.autoThreshold == 72)
        #expect(payload.enabled == nil)
        #expect(payload.humanReadableDescription().contains("Automatic Insulin Suspend: limit 72 mg/dL."))
    }

    @Test("Command: on + limit, and on only (old LoopFollow)") func decodeBoth() throws {
        let both = #"{"user":"u","command_type":"set_auto_insulin_pause","timestamp":1,"enabled":true,"auto_threshold":90}"#
        let p1 = try JSONDecoder().decode(CommandPayload.self, from: Data(both.utf8))
        #expect(p1.humanReadableDescription().contains("Automatic Insulin Suspend: on, limit 90 mg/dL."))
        let old = #"{"user":"u","command_type":"set_auto_insulin_pause","timestamp":1,"enabled":false}"#
        let p2 = try JSONDecoder().decode(CommandPayload.self, from: Data(old.utf8))
        #expect(p2.autoThreshold == nil)
        #expect(p2.humanReadableDescription().contains("Automatic Insulin Suspend: off."))
    }
}

@Suite("Automatic insulin suspend: limit by time of day")
struct AutoSuspendScheduleTests {
    typealias E = AutoInsulinPause.ThresholdEntry
    private let day = [E(minutes: 0, mgdl: 75), E(minutes: 360, mgdl: 85), E(minutes: 1320, mgdl: 70)]

    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    /// 1 Jan 2027, hh:mm UTC
    private func at(_ hour: Int, _ minute: Int = 0) -> Date {
        utc.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: hour, minute: minute))!
    }

    private func settings(_ schedule: [E]? = nil, threshold: Int = 80, enabled: Bool = true) -> AutoInsulinPause.Settings {
        var s = AutoInsulinPause.Settings()
        s.enabled = enabled
        s.thresholdMgdl = threshold
        s.thresholdSchedule = schedule
        return s
    }

    @Test("Scheduled limit: latest start at or before the time", arguments: [
        (0, 75), (1, 75), (359, 75), (360, 85), (361, 85), (1319, 85), (1320, 70), (1439, 70),
    ])
    func scheduled(minutes: Int, expected: Int) {
        #expect(AutoInsulinPause.scheduledThreshold(day, minutes: minutes) == expected)
    }

    @Test("Scheduled limit ignores row order; empty schedule gives nil") func unordered() {
        #expect(AutoInsulinPause.scheduledThreshold(day.reversed(), minutes: 400) == 85)
        #expect(AutoInsulinPause.scheduledThreshold([], minutes: 400) == nil)
    }

    @Test("Settings.at uses the schedule, keeps everything else") func settingsAt() {
        let s = settings(day, threshold: 80)
        #expect(s.at(at(3), calendar: utc).thresholdMgdl == 75)
        #expect(s.at(at(6), calendar: utc).thresholdMgdl == 85)
        #expect(s.at(at(23, 30), calendar: utc).thresholdMgdl == 70)
        #expect(s.at(at(6), calendar: utc).thresholdSchedule == day)
        #expect(s.at(at(6), calendar: utc).enabled)
    }

    @Test("Without a schedule the fixed limit applies all day") func noSchedule() {
        #expect(settings(nil, threshold: 80).at(at(6), calendar: utc).thresholdMgdl == 80)
        #expect(settings([], threshold: 80).at(at(6), calendar: utc).thresholdMgdl == 80)
        #expect(!settings([]).hasSchedule)
        #expect(settings(day).hasSchedule)
    }

    @Test("Start decision uses the limit of the reading's time") func decisionPerTime() {
        let s = settings(day)
        func decide(_ hour: Int, _ mgdl: Int) -> AutoInsulinPause.Decision {
            let now = at(hour)
            return AutoInsulinPause.decide(AutoInsulinPause.Context(
                settings: s.at(now, calendar: utc),
                latest: .init(id: "b", date: now.addingTimeInterval(-10), mgdl: mgdl),
                previous: .init(id: "a", date: now.addingTimeInterval(-70), mgdl: mgdl),
                iob: 1, iobDate: now, now: now,
                pauseRunning: false, pumpSuspended: false, armed: true
            ))
        }
        // 80 mg/dL: not low at night (limit 75), low in the day (limit 85).
        #expect(decide(3, 80) == .skip(.notLow))
        guard case .start = decide(12, 80) else {
            Issue.record("80 must start with limit 85")
            return
        }
    }

    @Test("Re-arm uses the limit of the reading's time") func rearmPerTime() {
        let s = settings(day)
        #expect(!AutoInsulinPause.armed(current: false, readingMgdl: 80, settings: s.at(at(12), calendar: utc)))
        #expect(AutoInsulinPause.armed(current: false, readingMgdl: 80, settings: s.at(at(3), calendar: utc)))
    }

    @Test("Valid schedules", arguments: [
        [E(minutes: 0, mgdl: 80)],
        [E(minutes: 0, mgdl: 60), E(minutes: 30, mgdl: 140)],
        [E(minutes: 0, mgdl: 101), E(minutes: 360, mgdl: 120)],
        [E(minutes: 0, mgdl: 75), E(minutes: 360, mgdl: 85), E(minutes: 1410, mgdl: 70)],
    ])
    func valid(schedule: [E]) {
        #expect(AutoInsulinPause.scheduleProblem(schedule) == nil)
    }

    @Test("48 half-hour rows are allowed, 49 are not") func maxRows() {
        let full = (0 ..< 48).map { E(minutes: $0 * 30, mgdl: 80) }
        #expect(AutoInsulinPause.scheduleProblem(full) == nil)
        #expect(AutoInsulinPause.scheduleProblem(full + [E(minutes: 1440, mgdl: 80)]) != nil)
    }

    @Test("Invalid schedules name the problem", arguments: [
        ([E](), "1 to 48"),
        ([E(minutes: 30, mgdl: 80)], "00:00"),
        ([E(minutes: 0, mgdl: 80), E(minutes: 45, mgdl: 80)], "full or half hours"),
        ([E(minutes: 0, mgdl: 80), E(minutes: 1440, mgdl: 80)], "full or half hours"),
        ([E(minutes: 0, mgdl: 80), E(minutes: 360, mgdl: 80), E(minutes: 360, mgdl: 85)], "in order"),
        ([E(minutes: 0, mgdl: 80), E(minutes: 360, mgdl: 80), E(minutes: 300, mgdl: 85)], "in order"),
        ([E(minutes: 0, mgdl: 59)], "outside 60–140"),
        ([E(minutes: 0, mgdl: 80), E(minutes: 60, mgdl: 141)], "at 01:00 is outside"),
    ])
    func invalid(schedule: [E], expected: String) {
        let problem = AutoInsulinPause.scheduleProblem(schedule)
        #expect(problem?.contains(expected) == true, "\(problem ?? "nil")")
    }

    @Test("Remote: schedule set, removed, refused") func remote() throws {
        let set = try AutoInsulinPause.remoteChange(settings(), enabled: nil, thresholdMgdl: nil, schedule: day).get()
        #expect(set.thresholdSchedule == day)
        let removed = try AutoInsulinPause.remoteChange(set, enabled: nil, thresholdMgdl: nil, schedule: []).get()
        #expect(removed.thresholdSchedule == nil)
        #expect(removed.thresholdMgdl == 80)
        let bad = AutoInsulinPause.remoteChange(set, enabled: true, thresholdMgdl: 70, schedule: [E(minutes: 0, mgdl: 150)])
        guard case let .failure(.invalidSchedule(problem)) = bad else {
            Issue.record("expected invalidSchedule")
            return
        }
        #expect(problem.contains("150"))
        #expect(AutoInsulinPause.RemoteChangeError.invalidSchedule(problem).message.hasPrefix("Command rejected:"))
    }

    @Test("Remote: schedule alone counts as a change; omitted schedule stays") func remoteKeeps() throws {
        #expect((try? AutoInsulinPause.remoteChange(settings(), enabled: nil, thresholdMgdl: nil, schedule: day).get()) != nil)
        let kept = try AutoInsulinPause.remoteChange(settings(day), enabled: false, thresholdMgdl: nil).get()
        #expect(kept.thresholdSchedule == day)
        #expect(!kept.enabled)
    }

    @Test("Change texts: schedule set, removed, fixed limit while a schedule is set") func changeTexts() {
        #expect(AutoInsulinPause.limitChangeText(old: settings(), new: settings(day))
            == "limit by time of day: 00:00 75 · 06:00 85 · 22:00 70 mg/dL")
        #expect(AutoInsulinPause.limitChangeText(old: settings(day), new: settings(nil, threshold: 80))
            == "limit by time of day removed, 80 mg/dL all day")
        // Fixed limit changed while a schedule applies: not in effect, no text.
        #expect(AutoInsulinPause.limitChangeText(old: settings(day, threshold: 80), new: settings(day, threshold: 90)) == nil)
        #expect(AutoInsulinPause.limitChangeText(old: settings(day), new: settings(day)) == nil)
    }

    @Test("Note and confirmation for a schedule change") func noteAndConfirmation() {
        #expect(AutoInsulinPause.settingsNote(old: settings(), new: settings(day), sourceLabel: "LoopFollow", now: at(12))
            == "Automatic insulin suspend limit by time of day: 00:00 75 · 06:00 85 · 22:00 70 mg/dL (LoopFollow)")
        let confirmation = AutoInsulinPause.remoteConfirmation(old: settings(), new: settings(day), now: at(12))
        #expect(confirmation.hasPrefix("Automatic insulin suspend ON (≤ "))
        #expect(confirmation.contains("(by time of day)"))
        #expect(confirmation.hasSuffix("limit by time of day: 00:00 75 · 06:00 85 · 22:00 70 mg/dL"))
    }

    @Test("Rule text without a schedule has no time-of-day hint") func ruleTextFixed() {
        #expect(AutoInsulinPause.ruleText(settings(nil, threshold: 75)) == "≤ 75 mg/dL, until ≥ 75 mg/dL")
    }

    @Test("Schedule text and time text") func texts() {
        #expect(AutoInsulinPause.timeText(0) == "00:00")
        #expect(AutoInsulinPause.timeText(1410) == "23:30")
        #expect(AutoInsulinPause.scheduleText([E(minutes: 0, mgdl: 80)]) == "00:00 80 mg/dL")
    }

    @Test("Add row: one hour later, then half an hour at the end of the day, then none") func nextRow() {
        #expect(AutoInsulinPause.nextScheduleEntry(after: [], fallbackMgdl: 80) == E(minutes: 0, mgdl: 80))
        #expect(AutoInsulinPause.nextScheduleEntry(after: [E(minutes: 0, mgdl: 75)], fallbackMgdl: 80) == E(minutes: 60, mgdl: 75))
        #expect(AutoInsulinPause.nextScheduleEntry(after: [E(minutes: 0, mgdl: 75), E(minutes: 1380, mgdl: 70)], fallbackMgdl: 80)
            == E(minutes: 1410, mgdl: 70))
        #expect(AutoInsulinPause.nextScheduleEntry(after: [E(minutes: 0, mgdl: 75), E(minutes: 1410, mgdl: 70)], fallbackMgdl: 80) == nil)
        let full = (0 ..< 48).map { E(minutes: $0 * 30, mgdl: 80) }
        #expect(AutoInsulinPause.nextScheduleEntry(after: full, fallbackMgdl: 80) == nil)
    }

    @Test("Editor saves rows in time order") func normalized() {
        let rows = [E(minutes: 0, mgdl: 75), E(minutes: 720, mgdl: 90), E(minutes: 360, mgdl: 85)]
        #expect(AutoInsulinPause.normalizedSchedule(rows).map(\.minutes) == [0, 360, 720])
    }

    @Test("Clamping keeps a valid schedule, fixes limits, drops a broken one") func clamped() {
        #expect(AutoInsulinPause.clamped(settings(day)).thresholdSchedule == day)
        let high = AutoInsulinPause.clamped(settings([E(minutes: 0, mgdl: 160)]))
        #expect(high.thresholdSchedule == [E(minutes: 0, mgdl: 140)])
        #expect(AutoInsulinPause.clamped(settings([E(minutes: 0, mgdl: 120)])).thresholdSchedule == [E(minutes: 0, mgdl: 120)])
        #expect(AutoInsulinPause.clamped(settings([E(minutes: 30, mgdl: 80)])).thresholdSchedule == nil)
        #expect(AutoInsulinPause.clamped(settings([])).thresholdSchedule == nil)
    }

    @Test("Stored settings: old ones without schedule still load; schedule round-trips") func coding() throws {
        let old = #"{"enabled":true,"thresholdMgdl":80,"minimumIOB":0,"revision":2}"#
        let decoded = try JSONDecoder().decode(AutoInsulinPause.Settings.self, from: Data(old.utf8))
        #expect(decoded.thresholdSchedule == nil)
        let s = settings(day)
        let back = try JSONDecoder().decode(AutoInsulinPause.Settings.self, from: JSONEncoder().encode(s))
        #expect(back == s)
    }

    @Test("Upload key includes the schedule") func uploadKey() {
        #expect(RemoteAlgorithmSettings.uploadKey(algorithmFingerprint: "f", autoSuspend: settings(day))
            == "f|auto=1:80:0=75,360=85,1320=70")
        #expect(RemoteAlgorithmSettings.uploadKey(algorithmFingerprint: "f", autoSuspend: settings([])) == "f|auto=1:80")
    }

    @Test("Command: auto_threshold_schedule decoded; empty list means remove") func command() throws {
        let json = #"{"user":"u","command_type":"set_auto_insulin_pause","timestamp":1,"auto_threshold_schedule":[{"minutes":0,"mgdl":75},{"minutes":360,"mgdl":85}]}"#
        let p = try JSONDecoder().decode(CommandPayload.self, from: Data(json.utf8))
        #expect(p.autoThresholdSchedule == [E(minutes: 0, mgdl: 75), E(minutes: 360, mgdl: 85)])
        #expect(p.humanReadableDescription().contains("limit by time of day 00:00 75 · 06:00 85 mg/dL"))
        let empty = #"{"user":"u","command_type":"set_auto_insulin_pause","timestamp":1,"auto_threshold_schedule":[]}"#
        let q = try JSONDecoder().decode(CommandPayload.self, from: Data(empty.utf8))
        #expect(q.autoThresholdSchedule == [])
        #expect(q.humanReadableDescription().contains("limit by time of day removed"))
    }
}

@Suite("Automatic insulin suspend: limit range 60–140 mg/dL")
struct AutoSuspendRange140Tests {
    @Test("Limits above 100 now start the suspend at that level") func highLimitStarts() {
        var settings = AutoInsulinPause.Settings()
        settings.enabled = true
        settings.thresholdMgdl = 130
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func decide(_ mgdl: Int) -> AutoInsulinPause.Decision {
            AutoInsulinPause.decide(AutoInsulinPause.Context(
                settings: settings,
                latest: .init(id: "b", date: now.addingTimeInterval(-10), mgdl: mgdl),
                previous: .init(id: "a", date: now.addingTimeInterval(-70), mgdl: mgdl),
                iob: 1, iobDate: now, now: now,
                pauseRunning: false, pumpSuspended: false, armed: true
            ))
        }
        guard case .start = decide(125) else {
            Issue.record("125 must start with limit 130")
            return
        }
        #expect(decide(131) == .skip(.notLow))
        #expect(AutoInsulinPause.resumeMgdl(settings) == 130)
    }

    @Test("Remote: 140 accepted, 141 refused; 120 by time of day accepted") func remote() throws {
        let base = AutoInsulinPause.Settings()
        #expect(try AutoInsulinPause.remoteChange(base, enabled: nil, thresholdMgdl: 140).get().thresholdMgdl == 140)
        #expect(AutoInsulinPause.remoteChange(base, enabled: nil, thresholdMgdl: 141) == .failure(.thresholdOutOfRange(141)))
        let schedule = [AutoInsulinPause.ThresholdEntry(minutes: 0, mgdl: 80), AutoInsulinPause.ThresholdEntry(minutes: 1320, mgdl: 120)]
        #expect(try AutoInsulinPause.remoteChange(base, enabled: nil, thresholdMgdl: nil, schedule: schedule).get().thresholdSchedule == schedule)
    }

    @Test("Stored limits up to 140 are kept when loading") func storedKept() {
        var settings = AutoInsulinPause.Settings()
        settings.thresholdMgdl = 135
        #expect(AutoInsulinPause.clamped(settings).thresholdMgdl == 135)
    }

    @Test("Trio's stepper (steps of 5 from 60) reaches 140 exactly") func stepperReaches() {
        #expect((AutoInsulinPause.Settings.thresholdRange.upperBound - AutoInsulinPause.Settings.thresholdRange.lowerBound) % 5 == 0)
    }
}


@Suite("Automatic insulin suspend: limit schedule editor (save path)")
struct AutoSuspendScheduleEditorTests {
    typealias E = AutoInsulinPause.ThresholdEntry
    typealias Editor = AutoInsulinPause.ScheduleEditor

    private func settings(_ schedule: [E]? = nil, threshold: Int = 80) -> AutoInsulinPause.Settings {
        var s = AutoInsulinPause.Settings()
        s.enabled = true
        s.thresholdMgdl = threshold
        s.thresholdSchedule = schedule
        return s
    }

    @Test("Starts with one 00:00 row at the fixed limit when no schedule is saved") func startFixed() {
        #expect(Editor(settings: settings(threshold: 95)).rows == [E(minutes: 0, mgdl: 95)])
        #expect(Editor(settings: settings([], threshold: 70)).rows == [E(minutes: 0, mgdl: 70)])
    }

    @Test("Starts with the saved schedule") func startSaved() {
        let day = [E(minutes: 0, mgdl: 75), E(minutes: 360, mgdl: 110)]
        #expect(Editor(settings: settings(day)).rows == day)
    }

    @Test("The full user flow saves: add rows, set times and limits, save") func fullFlowSaves() throws {
        var editor = Editor(settings: settings(threshold: 80))
        editor.add() // 01:00
        editor.setMinutes(360, at: 1) // 06:00
        editor.setLimit(110, at: 1)
        editor.add() // 07:00
        editor.setMinutes(1320, at: 2) // 22:00
        editor.setLimit(70, at: 2)
        editor.setLimit(75, at: 0)
        let saved = try editor.applied(to: settings(threshold: 80)).get()
        #expect(saved.thresholdSchedule == [E(minutes: 0, mgdl: 75), E(minutes: 360, mgdl: 110), E(minutes: 1320, mgdl: 70)])
        #expect(saved.thresholdMgdl == 80)
        #expect(saved.enabled)
    }

    @Test("Saved settings survive clamping, storing and loading unchanged") func savedSurvivesStore() throws {
        var editor = Editor(settings: settings())
        editor.add()
        editor.setMinutes(480, at: 1)
        editor.setLimit(120, at: 1)
        let saved = try editor.applied(to: settings()).get()
        #expect(AutoInsulinPause.clamped(saved) == saved)
        let defaults = try #require(UserDefaults(suiteName: "ScheduleEditor-\(UUID().uuidString)"))
        AutoInsulinPause.saveSettings(saved, to: defaults)
        #expect(AutoInsulinPause.loadSettings(from: defaults).thresholdSchedule == saved.thresholdSchedule)
    }

    @Test("Rows set out of order are saved sorted") func outOfOrder() throws {
        var editor = Editor(settings: settings())
        editor.add()
        editor.add()
        editor.setMinutes(1200, at: 1)
        editor.setMinutes(600, at: 2)
        #expect(try editor.validated().get().map(\.minutes) == [0, 600, 1200])
    }

    @Test("Two rows at the same time cannot be saved and say why") func duplicate() {
        var editor = Editor(settings: settings())
        editor.add()
        editor.add()
        editor.setMinutes(600, at: 1)
        editor.setMinutes(600, at: 2)
        guard case let .failure(error) = editor.validated() else {
            Issue.record("expected failure")
            return
        }
        #expect(error.message.contains("10:00"))
    }

    @Test("The first row stays at 00:00 and cannot be deleted") func firstRowFixed() {
        var editor = Editor(settings: settings())
        editor.setMinutes(120, at: 0)
        #expect(editor.minutes(at: 0) == 0)
        editor.delete(at: IndexSet(integer: 0))
        #expect(editor.rows.count == 1)
    }

    @Test("Deleting several rows keeps the others") func deleteSeveral() {
        var editor = Editor(rows: [E(minutes: 0, mgdl: 75), E(minutes: 60, mgdl: 80), E(minutes: 120, mgdl: 85), E(minutes: 180, mgdl: 90)])
        editor.delete(at: IndexSet([0, 1, 3]))
        #expect(editor.rows == [E(minutes: 0, mgdl: 75), E(minutes: 120, mgdl: 85)])
        editor.delete(at: IndexSet(integer: 9)) // out of range: ignored
        #expect(editor.rows.count == 2)
    }

    @Test("Times snap to half hours and stay within the day") func timeSnapping() {
        var editor = Editor(rows: [E(minutes: 0, mgdl: 75), E(minutes: 60, mgdl: 80)])
        editor.setMinutes(75, at: 1)
        #expect(editor.minutes(at: 1) == 60)
        editor.setMinutes(5000, at: 1)
        #expect(editor.minutes(at: 1) == 1410)
        editor.setMinutes(-30, at: 1)
        #expect(editor.minutes(at: 1) == 0)
    }

    @Test("Limits stay within 60–140 mg/dL", arguments: [(30, 60), (60, 60), (100, 100), (140, 140), (200, 140)])
    func limitClamp(input: Int, expected: Int) {
        var editor = Editor(settings: settings())
        editor.setLimit(input, at: 0)
        #expect(editor.limit(at: 0) == expected)
    }

    @Test("Out-of-range index reads safely and writes nothing") func safeIndex() {
        var editor = Editor(settings: settings())
        #expect(editor.minutes(at: 5) == 0)
        #expect(editor.limit(at: 5) == 80)
        editor.setLimit(100, at: 5)
        editor.setMinutes(600, at: 5)
        #expect(editor.rows == [E(minutes: 0, mgdl: 80)])
    }

    @Test("Add uses the last row's limit; Add stops when the day is full") func addRows() {
        var editor = Editor(rows: [E(minutes: 0, mgdl: 95)])
        editor.add()
        #expect(editor.rows.last == E(minutes: 60, mgdl: 95))
        var full = Editor(rows: (0 ..< 48).map { E(minutes: $0 * 30, mgdl: 80) })
        #expect(!full.canAdd)
        full.add()
        #expect(full.rows.count == 48)
    }

    @Test("Changes are detected against the stored schedule") func changes() {
        let day = [E(minutes: 0, mgdl: 75), E(minutes: 360, mgdl: 110)]
        var editor = Editor(settings: settings(day))
        #expect(!editor.hasChanges(from: settings(day)))
        editor.setLimit(115, at: 1)
        #expect(editor.hasChanges(from: settings(day)))
        #expect(Editor(settings: settings()).hasChanges(from: settings()))
    }

    @Test("Saving through the manager path: the saved settings differ, so they are stored") func managerGuard() throws {
        // updateAutoSettings stores only when clamped(new) != current.
        let current = settings()
        var editor = Editor(settings: current)
        editor.add()
        let new = try editor.applied(to: current).get()
        #expect(AutoInsulinPause.clamped(new) != current)
        #expect(AutoInsulinPause.clamped(new).thresholdSchedule == new.thresholdSchedule)
    }

    @Test("A one-row schedule (00:00 only) is a valid saved schedule") func oneRow() throws {
        let saved = try Editor(settings: settings(threshold: 90)).applied(to: settings(threshold: 90)).get()
        #expect(saved.thresholdSchedule == [E(minutes: 0, mgdl: 90)])
        #expect(saved.hasSchedule)
    }
}

@Suite("Basal rate change note for LoopFollow")
struct BasalChangeNoteTests {
    typealias Entry = RemoteBasalSchedule.Entry

    @Test("Note lists times, rates and the daily total, with its source") func note() {
        let entries = [Entry(minutes: 0, milliunits: 800), Entry(minutes: 360, milliunits: 1000)]
        #expect(RemoteBasalSchedule.changeNote(entries, source: "Trio")
            == "Basal rate change (Trio): 00:00 0.80 · 06:00 1.00 U/h · 22.80 U/day")
        #expect(RemoteBasalSchedule.changeNote(entries, source: "LoopFollow").hasPrefix("Basal rate change (LoopFollow): "))
    }

    @Test("Rows are listed in time order") func sorted() {
        let entries = [Entry(minutes: 720, milliunits: 500), Entry(minutes: 0, milliunits: 1000)]
        #expect(RemoteBasalSchedule.changeNote(entries, source: "Trio").contains("00:00 1.00 · 12:00 0.50 U/h"))
    }

    @Test("More than 6 rows are shortened with …, total still over all rows") func shortened() {
        let entries = (0 ..< 8).map { Entry(minutes: $0 * 180, milliunits: 1000) }
        let note = RemoteBasalSchedule.changeNote(entries, source: "Trio")
        #expect(note.contains("15:00 1.00 · … U/h"))
        #expect(!note.contains("18:00"))
        #expect(note.hasSuffix("24.00 U/day"))
    }

    @Test("Starts with the prefix LoopFollow looks for") func prefix() {
        #expect(RemoteBasalSchedule.changeNotePrefix == "Basal rate change")
        #expect(RemoteBasalSchedule.changeNote([Entry(minutes: 0, milliunits: 50)], source: "Trio").hasPrefix("Basal rate change"))
        #expect(RemoteBasalSchedule.changeNote([Entry(minutes: 0, milliunits: 50)], source: "Trio") == "Basal rate change (Trio): 00:00 0.05 U/h · 1.20 U/day")
    }

    @Test("Note from Trio's stored basal profile") func fromProfile() {
        let profile = [BasalProfileEntry(start: "00:00:00", minutes: 0, rate: 0.75)]
        #expect(RemoteBasalSchedule.changeNote(RemoteBasalSchedule.entries(from: profile), source: "Trio")
            == "Basal rate change (Trio): 00:00 0.75 U/h · 18.00 U/day")
    }
}
