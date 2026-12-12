import Combine
import Foundation
import LoopKit
import UIKit
import UserNotifications

/// Fork feature (branch `libre-1min-display`): runs an insulin suspend.
///
/// - Start: suspends the pump with the pump manager's own suspend command
///   (the same one as "Suspend delivery" in the pump settings).
/// - End: resumes the pump automatically when the time is up (manual
///   suspend) or at the first reading ≥ the threshold (automatic suspend; also
///   after 30 min without readings). The check runs on every CGM heartbeat
///   and minute reading (also in the background), on a timer while the app is
///   open and when the app becomes active.
/// - Automatic suspend: start and end are written to Nightscout as notes with
///   fixed prefixes, so LoopFollow can show a red bar; failed uploads of these
///   notes are retried.
/// - If the automatic resume fails (e.g. pump out of Bluetooth range), it is
///   retried on every check and a time-sensitive notification is shown right
///   away and then every 5 minutes until the pump delivers again.
/// - A notification is also scheduled for the end time, so the user is told
///   even if iOS did not wake Trio in time.
/// - Manual bolus: `prepareForManualBolus` runs right before a manual bolus goes
///   to the pump. It ends a running automatic suspend (so the bolus is not
///   blocked) and pauses the automatic suspend for the set time (so it cannot
///   cancel the bolus or stop insulin right after it).
@MainActor final class InsulinPauseManager: ObservableObject {
    static let shared = InsulinPauseManager()

    @Published private(set) var state: InsulinPause.State?
    @Published private(set) var isBusy = false
    @Published private(set) var lastError: String?
    /// Automatic insulin suspend (off by default).
    @Published private(set) var autoSettings = AutoInsulinPause.loadSettings()
    /// `false` after an automatic suspend ended, until glucose was at or above
    /// the threshold again.
    @Published private(set) var autoArmed = AutoInsulinPause.loadArmed()
    /// The last decision about a low reading, e.g. "12:01 · 78 mg/dL · started",
    /// shown in the settings so a missed start can be explained.
    @Published private(set) var lastDecision: String?
    /// Omnipod pod change running since (no pod in use); see `PumpSiteChange`.
    @Published private(set) var pumpSiteChangeSince: Date? = PumpSiteChange.loadSince()
    /// No automatic start until this time: a manual bolus is on its way to the pump.
    private var manualBolusUntil: Date?
    /// Watches a manual bolus until the pump has delivered it, then decides.
    private var bolusWatch: Task<Void, Never>?

    enum PauseError: LocalizedError {
        case noPump
        case alreadySuspended
        case invalidDuration
        case notActive
        case pumpSiteChange

        var errorDescription: String? {
            switch self {
            case .noPump: return String(localized: "No pump connected.")
            case .alreadySuspended: return String(localized: "The pump is already suspended.")
            case .invalidDuration: return String(localized: "Duration must be 5 to 120 minutes.")
            case .notActive: return String(localized: "No insulin suspend is running.")
            case .pumpSiteChange: return String(localized: "No pod in use (pump site change).")
            }
        }
    }

    private enum NotificationID {
        static let end = "InsulinPause.end"
        static let failure = "InsulinPause.resumeFailed"
        static let resumed = "InsulinPause.resumed"
        static let autoStarted = "InsulinPause.autoStarted"
        static let noReadings = "InsulinPause.noReadings"
        static let noReadingsResume = "InsulinPause.noReadingsResume"
    }

    /// Nightscout notes for the LoopFollow bar that could not be uploaded yet.
    private struct PendingNote: Codable {
        let note: String
        let date: Date
    }

    private static let pendingNotesKey = "InsulinPause.pendingNotes"
    private var retryingNotes = false

    private var pumpManager: PumpManager?
    private var timer: Timer?
    private var activeObserver: NSObjectProtocol?
    private var previousReading: AutoInsulinPause.Reading?
    private var latestReading: AutoInsulinPause.Reading?

    private init() {
        state = InsulinPause.loadState()
        latestReading = AutoInsulinPause.loadLastReading()
        UserDefaults.standard.removeObject(forKey: AutoInsulinPause.Keys.legacyBolusHoldUntil)
        activeObserver = Foundation.NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in await InsulinPauseManager.shared.check(now: Date()) }
        }
        updateTimer()
    }

    // MARK: - Entry points

    /// Called from `DeviceDataManager.heartbeat` (every CGM reading).
    nonisolated static func heartbeat(now: Date, pumpManager: PumpManager?) {
        Task { @MainActor in
            let manager = InsulinPauseManager.shared
            if let pumpManager { manager.pumpManager = pumpManager }
            await manager.updatePumpSiteChange(now: now)
            await manager.check(now: now)
            await manager.retryPendingNotes()
            await RemoteAlgorithmSettings.uploadIfChanged()
        }
    }

    /// Called by the minute-reading observer (`MinuteGlucoseExporter`) for every
    /// live Libre 3 reading. Ends an automatic suspend at the first reading ≥ the threshold and
    /// decides about starting one.
    nonisolated static func minuteReading(id: String, date: Date, mgdl: Int) {
        Task { @MainActor in
            await InsulinPauseManager.shared.handleMinuteReading(.init(id: id, date: date, mgdl: mgdl))
        }
    }

    /// Switches the automatic insulin suspend on or off (Trio settings or LoopFollow).
    func setAutoEnabled(_ enabled: Bool, source: InsulinPause.Source) async {
        var settings = autoSettings
        settings.enabled = enabled
        await updateAutoSettings(settings, source: source)
    }

    func updateAutoSettings(_ settings: AutoInsulinPause.Settings, source: InsulinPause.Source) async {
        let clamped = AutoInsulinPause.clamped(settings)
        guard clamped != autoSettings else { return }
        let old = autoSettings
        autoSettings = clamped
        AutoInsulinPause.saveSettings(clamped)
        debug(.apsManager, "Automatic insulin suspend settings changed (\(source.rawValue)): \(clamped)")
        if let note = AutoInsulinPause.settingsNote(old: old, new: clamped, sourceLabel: source.label) {
            await uploadNote(note)
        }
        // LoopFollow shows on/off and the limit from Trio's Nightscout profile.
        await RemoteAlgorithmSettings.uploadIfChanged()
    }

    private func handleMinuteReading(_ reading: AutoInsulinPause.Reading) async {
        // LibreLoop reports the same reading several times (state changes).
        guard reading.id != latestReading?.id else { return }
        previousReading = latestReading
        latestReading = reading
        AutoInsulinPause.saveLastReading(reading)

        // Re-arm once glucose is at or above the threshold.
        let armed = AutoInsulinPause.armed(current: autoArmed, readingMgdl: reading.mgdl, settings: autoSettings.at(reading.date))
        if armed != autoArmed { setArmed(armed) }

        // Every minute (not only with Trio's 5-minute heartbeat): has the pump
        // started delivering again (basal rate change, temp basal)? Then the
        // suspend is cleared and this reading decides about a new one.
        if state != nil { await check(now: Date(), decide: false) }

        // A running automatic suspend: note the reading, end it at the first reading ≥ the threshold.
        if var running = state, running.isAutomatic, reading.date > running.startDate {
            running.lastReadingDate = reading.date
            running.lastReadingMgdl = reading.mgdl
            setState(running)
            scheduleNoReadingsNotifications(for: running)
            if !isBusy, case let .resume(why) = InsulinPause.glucoseAction(
                state: running,
                readingDate: reading.date,
                mgdl: reading.mgdl
            ) {
                try? await resume(why, automatic: true)
            }
            return
        }

        await decideAutomatic(latest: reading)
    }

    /// Decides about an automatic suspend with the newest reading (and the one
    /// before it). Called for every new reading, and also without a new
    /// reading right after a suspend ended because the pump delivers again or
    /// after a manual bolus was delivered, so a still-low glucose suspends
    /// insulin again at once.
    private func decideAutomatic(latest reading: AutoInsulinPause.Reading) async {
        guard autoSettings.enabled else { return }
        // Limit that applies at the reading's time (fixed, or by time of day).
        let effective = autoSettings.at(reading.date)
        guard !isBusy else {
            if reading.mgdl <= effective.thresholdMgdl {
                lastDecision = "\(InsulinPause.timeText(reading.date)) · \(reading.mgdl) mg/dL · " + String(localized: "pump busy, next reading decides")
            }
            return
        }
        let now = Date()
        let (iob, iobDate) = currentIOB()
        let context = AutoInsulinPause.Context(
            settings: effective,
            latest: reading,
            previous: previousReading,
            iob: iob,
            iobDate: iobDate,
            now: now,
            pauseRunning: state != nil,
            pumpSuspended: currentPumpManager().flatMap { pumpSuspended($0) },
            pumpSiteChange: pumpSiteChangeSince != nil,
            armed: autoArmed,
            manualBolusPending: (manualBolusUntil ?? .distantPast) > now,
            bolusInProgress: currentPumpManager().map { bolusInProgress($0) } ?? false
        )
        switch AutoInsulinPause.decide(context) {
        case let .start(reason):
            do {
                try await startAutomatic(reason: reason, readingDate: reading.date, mgdl: reading.mgdl)
                lastDecision = "\(InsulinPause.timeText(reading.date)) · \(reading.mgdl) mg/dL · " + String(localized: "started")
                notify(
                    id: NotificationID.autoStarted,
                    title: String(localized: "Automatic insulin suspend"),
                    body: String(
                        localized: "\(reason). No insulin until glucose is back at ≥ \(AutoInsulinPause.resumeMgdl(effective)) mg/dL. Treat the low as usual."
                    ),
                    at: nil
                )
            } catch {
                debug(.apsManager, "Automatic insulin suspend could not start: \(error)")
                lastDecision = "\(InsulinPause.timeText(reading.date)) · \(reading.mgdl) mg/dL · "
                    + String(localized: "could not start: \(error.localizedDescription)")
            }
        case let .skip(why):
            if reading.mgdl <= effective.thresholdMgdl {
                debug(.apsManager, "Automatic insulin suspend not started: \(why)")
                lastDecision = "\(InsulinPause.timeText(reading.date)) · \(reading.mgdl) mg/dL · "
                    + String(localized: "not started: \(AutoInsulinPause.text(why, settings: effective))")
            }
        }
    }

    // MARK: - Manual bolus

    /// Called by `APSManager.enactBolus` before a manual bolus (not an SMB),
    /// from Trio, the Watch, Shortcuts or LoopFollow, and before Trio's own
    /// "pump suspended" check.
    /// - A running automatic suspend is ended, so the bolus is delivered.
    /// - No automatic suspend starts until the bolus is delivered
    ///   (`manualBolusFinished`, then the pump's own "bolus in progress").
    ///   Afterwards the normal rules apply: if glucose is still at or below
    ///   the limit, the next two readings start a new suspend.
    /// - A manual (timed) suspend is left alone: the user chose it.
    func prepareForManualBolus(units: Double) async {
        manualBolusUntil = .distantFuture
        let amount = String(format: "%.2f", units)

        // A suspend or resume command may be on its way: wait for it (max. 30 s).
        var waited = 0
        while isBusy, waited < 60 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            waited += 1
        }

        if let running = state, running.isAutomatic, let pump = currentPumpManager() {
            isBusy = true
            do {
                try await resumeDelivery(pump)
                isBusy = false
                debug(.apsManager, "Automatic insulin suspend ended for a manual bolus of \(amount) U")
                finish(end: .manualBolus)
                lastDecision = String(localized: "\(InsulinPause.timeText(Date())) · ended for a manual bolus of \(amount) U")
                Task { @MainActor in
                    await self.uploadMarker(
                        "\(AutoInsulinPause.endNotePrefix): manual bolus \(amount) U – insulin delivery resumed"
                    )
                }
            } catch {
                isBusy = false
                reportResumeFailure(error)
            }
        }
    }

    /// The manual bolus was handed to the pump (or failed). The pump reports
    /// the delivery itself as "bolus in progress"; a short grace covers the
    /// moment until it does.
    func manualBolusFinished() {
        manualBolusUntil = Date().addingTimeInterval(20)
        // As soon as the pump has delivered the bolus: decide with the readings
        // Trio already has, so a still-low glucose suspends insulin again at once.
        bolusWatch?.cancel()
        bolusWatch = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 21_000_000_000)
            var polls = 0
            while !Task.isCancelled, polls < 120, let pump = self.currentPumpManager(), self.bolusInProgress(pump) {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                polls += 1
            }
            guard !Task.isCancelled else { return }
            await self.decideWithLatestReadings()
        }
    }

    /// Decides without waiting for a new reading (the newest one must still be
    /// fresh, max. 2.5 min old).
    private func decideWithLatestReadings() async {
        guard state == nil, let latest = latestReading else { return }
        await decideAutomatic(latest: latest)
    }

    /// IOB from the newest loop result (monitor/iob.json) with its time.
    private func currentIOB() -> (Decimal?, Date?) {
        guard let storage = TrioApp.resolver.resolve(FileStorage.self),
              let first = storage.retrieve(OpenAPS.Monitor.iob, as: [IOBEntry].self)?.first
        else { return (nil, nil) }
        return (first.iob, first.time)
    }

    /// Starts a manual (timed) suspend, or changes the end of a running one
    /// to `minutes` from now. A running automatic suspend becomes a timed one.
    @discardableResult func start(
        minutes: Int,
        source: InsulinPause.Source
    ) async throws -> InsulinPause.State {
        guard let minutes = InsulinPause.validatedMinutes(minutes) else { throw PauseError.invalidDuration }
        guard let pump = currentPumpManager() else { throw PauseError.noPump }
        let now = Date()
        let endDate = InsulinPause.endDate(startingAt: now, minutes: minutes)

        if let running = state {
            // Already suspended by us: only change the end, no new pump command.
            let wasAutomatic = running.isAutomatic
            var timed = running
            timed.endDate = endDate
            timed.source = source
            timed.resumeAtMgdl = nil
            setState(timed)
            removeNoReadingsNotifications()
            scheduleEndNotification(for: timed)
            if wasAutomatic {
                // Stays armed (`staysArmed(after: .replacedByTimedSuspend)`): when
                // the timed suspend is over, the next two low readings start one again.
                await uploadMarker(
                    "\(AutoInsulinPause.endNotePrefix): replaced by an insulin suspend until \(InsulinPause.timeText(endDate)) (\(source.label))"
                )
            }
            // "N min" lets LoopFollow show the manual suspend bar with its end.
            await uploadMarker(
                "Insulin suspend changed (\(source.label)): \(minutes) min, until \(InsulinPause.timeText(endDate))"
            )
            return timed
        }

        if pumpSiteChangeSince != nil { throw PauseError.pumpSiteChange }
        if pumpSuspended(pump) == true { throw PauseError.alreadySuspended }
        try await suspendPump(pump)

        let newState = InsulinPause.State(startDate: now, endDate: endDate, source: source)
        setState(newState)
        scheduleEndNotification(for: newState)
        debug(.apsManager, "Insulin suspend started for \(minutes) min (\(source.rawValue))")
        await uploadMarker(
            "Insulin suspend started (\(source.label)): \(minutes) min, until \(InsulinPause.timeText(endDate))"
        )
        return newState
    }

    /// Starts an automatic suspend without fixed end (ends at the first reading ≥ the threshold).
    private func startAutomatic(reason: String, readingDate: Date, mgdl: Int) async throws {
        guard let pump = currentPumpManager() else { throw PauseError.noPump }
        if pumpSiteChangeSince != nil { throw PauseError.pumpSiteChange }
        if pumpSuspended(pump) == true { throw PauseError.alreadySuspended }
        let now = Date()
        try await suspendPump(pump)

        var newState = InsulinPause.State(startDate: now, endDate: nil, source: .automatic, reason: reason)
        // The limit at the start applies until the end, also across a schedule change.
        let effective = autoSettings.at(readingDate)
        newState.resumeAtMgdl = AutoInsulinPause.resumeMgdl(effective)
        newState.lastReadingDate = max(readingDate, now)
        newState.lastReadingMgdl = mgdl
        setState(newState)
        scheduleNoReadingsNotifications(for: newState)
        debug(.apsManager, "Automatic insulin suspend started: \(reason)")
        await uploadMarker(
            "\(AutoInsulinPause.startNotePrefix): \(reason) – until glucose ≥ \(AutoInsulinPause.resumeMgdl(effective)) mg/dL"
        )
    }

    private func suspendPump(_ pump: PumpManager) async throws {
        isBusy = true
        defer { isBusy = false }
        do {
            try await suspend(pump)
            lastError = nil
        } catch {
            lastError = String(localized: "Pump could not be suspended: \(error.localizedDescription)")
            debug(.apsManager, "Insulin suspend: suspend failed: \(error)")
            throw error
        }
    }

    /// Ends the suspend now and resumes the pump.
    func resumeNow(source: InsulinPause.Source) async throws {
        guard state != nil else { throw PauseError.notActive }
        try await resume(reasonText: "ended early (\(source.label))", automatic: false, end: .userResumed)
    }

    // MARK: - Checking

    /// - Parameter decide: after the pump started delivering again (basal rate
    ///   change, temp basal), decide at once with the readings Trio already
    ///   has. `false` when a new reading is about to decide anyway.
    func check(now: Date, decide: Bool = true) async {
        guard !isBusy else { return }
        // No pod: nothing to resume, and the pump looks "delivering" (see PumpSiteChange).
        guard pumpSiteChangeSince == nil else { return }
        let pump = currentPumpManager()
        switch InsulinPause.nextAction(state: state, now: now, pumpSuspended: pump.flatMap { pumpSuspended($0) }) {
        case .none:
            break
        case .forget:
            debug(.apsManager, "Insulin suspend: pump delivers again, suspend cleared")
            let wasAutomatic = state?.isAutomatic == true
            finish(end: .pumpResumedOutside)
            if wasAutomatic {
                await uploadMarker("\(AutoInsulinPause.endNotePrefix): pump was resumed outside Trio's insulin suspend")
            } else {
                await uploadMarker("Insulin suspend ended: pump was resumed outside Trio's insulin suspend")
            }
            if decide, AutoInsulinPause.decidesAtOnce(after: .pumpResumedOutside) {
                await decideWithLatestReadings()
            }
        case let .resume(why):
            try? await resume(why, automatic: true)
        }
    }

    private func resume(_ why: InsulinPause.ResumeReason, automatic: Bool) async throws {
        switch why {
        case .timeUp:
            try await resume(reasonText: "time is up", automatic: automatic, end: nil)
        case let .glucoseRecovered(mgdl):
            try await resume(reasonText: "glucose \(mgdl) mg/dL", automatic: automatic, end: .glucoseRecovered)
        case .noReadings:
            try await resume(reasonText: "no glucose readings for 30 min", automatic: automatic, end: .noReadings)
        }
    }

    /// - Parameter end: why an automatic suspend ends (decides whether it can
    ///   start again with the next low readings); `nil` for a timed suspend.
    private func resume(reasonText: String, automatic: Bool, end: AutoInsulinPause.EndKind?) async throws {
        guard let pump = currentPumpManager() else {
            reportResumeFailure(PauseError.noPump)
            throw PauseError.noPump
        }
        let wasAutomatic = state?.isAutomatic == true
        isBusy = true
        defer { isBusy = false }
        do {
            try await resumeDelivery(pump)
        } catch {
            reportResumeFailure(error)
            throw error
        }
        debug(.apsManager, "Insulin suspend: pump resumed (\(reasonText))")
        finish(end: end)
        if automatic { notifyResumed(reasonText) }
        if wasAutomatic {
            await uploadMarker("\(AutoInsulinPause.endNotePrefix): \(reasonText) – insulin delivery resumed")
        } else {
            await uploadMarker("Insulin suspend ended (\(reasonText)): insulin delivery resumed")
        }
    }

    /// - Parameter end: why an automatic suspend ended. Only after a person
    ///   ended it on purpose (Resume in Trio/LoopFollow, or in the pump
    ///   settings) does it wait for glucose at or above the limit before it can
    ///   start again; after every other end the next two low readings start it.
    func finish(end: AutoInsulinPause.EndKind?) {
        if state?.isAutomatic == true, let end, !AutoInsulinPause.staysArmed(after: end) { setArmed(false) }
        removeNoReadingsNotifications()
        lastError = nil
        setState(nil)
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: [NotificationID.end, NotificationID.failure]
        )
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [NotificationID.failure])
    }

    private func reportResumeFailure(_ error: Error) {
        lastError = String(localized: "Resume failed: \(error.localizedDescription)")
        debug(.apsManager, "Insulin suspend: resume failed: \(error)")
        guard var current = state else { return }
        let now = Date()
        current.failedResumeAttempts += 1
        if InsulinPause.shouldNotifyFailure(lastNotice: current.lastFailureNotice, now: now) {
            current.lastFailureNotice = now
            notify(
                id: NotificationID.failure,
                title: String(localized: "Insulin is still suspended!"),
                body: String(localized: "Trio could not resume the pump (\(error.localizedDescription)). Open Trio and resume insulin delivery."),
                at: nil
            )
        }
        setState(current)
    }

    // MARK: - Pump

    private func currentPumpManager() -> PumpManager? {
        if let pumpManager { return pumpManager }
        let aps = TrioApp.resolver.resolve(APSManager.self)
        pumpManager = aps?.pumpManager
        return pumpManager
    }

    /// `nil` while suspending/resuming or unknown.
    private nonisolated func pumpSuspended(_ pump: PumpManager) -> Bool? {
        guard let state = pump.status.basalDeliveryState else { return nil }
        switch state {
        case .suspended: return true
        case .suspending,
             .resuming: return nil
        case .active,
             .initiatingTempBasal,
             .tempBasal,
             .cancelingTempBasal: return false
        }
    }

    private nonisolated func bolusInProgress(_ pump: PumpManager) -> Bool {
        switch pump.status.bolusState {
        case .noBolus: return false
        case .canceling,
             .inProgress,
             .initiating: return true
        }
    }

    private func suspend(_ pump: PumpManager) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            pump.suspendDelivery { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    private func resumeDelivery(_ pump: PumpManager) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            pump.resumeDelivery { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    // MARK: - State, timer, notifications

    private func setArmed(_ armed: Bool) {
        autoArmed = armed
        AutoInsulinPause.saveArmed(armed)
    }

    private func setState(_ newState: InsulinPause.State?) {
        state = newState
        InsulinPause.saveState(newState)
        updateTimer()
    }

    private func updateTimer() {
        if state == nil {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
                Task { @MainActor in await InsulinPauseManager.shared.check(now: Date()) }
            }
        }
    }

    /// Local notifications fire even if iOS does not wake Trio: after 10 min
    /// without readings (warning) and after 30 min (Trio resumes). Moved on
    /// every reading.
    private func scheduleNoReadingsNotifications(for state: InsulinPause.State) {
        let base = state.lastReadingDate ?? state.startDate
        notify(
            id: NotificationID.noReadings,
            title: String(localized: "No glucose readings – insulin suspended"),
            body: String(
                localized: "Automatic insulin suspend is on, but no glucose reading for 10 min. Trio resumes insulin after 30 min without readings."
            ),
            at: base.addingTimeInterval(InsulinPause.noReadingsWarning)
        )
        notify(
            id: NotificationID.noReadingsResume,
            title: String(localized: "Insulin suspend ending"),
            body: String(
                localized: "No glucose readings for 30 min: Trio is resuming insulin delivery. If the pump still shows \"suspended\", open Trio."
            ),
            at: base.addingTimeInterval(InsulinPause.noReadingsResume)
        )
    }

    private func removeNoReadingsNotifications() {
        let ids = [NotificationID.noReadings, NotificationID.noReadingsResume]
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [NotificationID.noReadings])
    }

    private func scheduleEndNotification(for state: InsulinPause.State) {
        guard let endDate = state.endDate else { return }
        notify(
            id: NotificationID.end,
            title: String(localized: "Insulin suspend ended"),
            body: String(localized: "Trio is resuming insulin delivery. If the pump still shows \"suspended\", open Trio."),
            at: endDate
        )
    }

    private func notifyResumed(_ reasonText: String) {
        notify(
            id: NotificationID.resumed,
            title: String(localized: "Insulin delivery resumed"),
            body: String(localized: "The insulin suspend has ended (\(reasonText))."),
            at: nil
        )
    }

    private func notify(id: String, title: String, body: String, at date: Date?) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        let trigger: UNNotificationTrigger? = date.map {
            UNTimeIntervalNotificationTrigger(timeInterval: max(1, $0.timeIntervalSinceNow), repeats: false)
        }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    @discardableResult private func uploadNote(_ note: String) async -> Bool {
        guard let nightscout = TrioApp.resolver.resolve(NightscoutManager.self) else { return false }
        return await nightscout.uploadNoteTreatment(note: note)
    }

    /// Start/change/end notes of an automatic or manual suspend (LoopFollow's
    /// red bar). Kept and retried on the next heartbeats if the upload fails
    /// (max. 6 h), in order, so an end note never arrives before its start note.
    func uploadMarker(_ note: String) async {
        var pending = loadPendingNotes()
        pending.append(PendingNote(note: note, date: Date()))
        savePendingNotes(pending)
        await retryPendingNotes()
    }

    func retryPendingNotes() async {
        guard !retryingNotes else { return }
        retryingNotes = true
        defer { retryingNotes = false }
        var pending = loadPendingNotes().filter { Date().timeIntervalSince($0.date) < 6 * 3600 }
        while let first = pending.first {
            guard await uploadNote(first.note) else { break }
            pending.removeFirst()
            savePendingNotes(pending)
        }
        savePendingNotes(pending)
    }

    private func loadPendingNotes() -> [PendingNote] {
        guard let data = UserDefaults.standard.data(forKey: Self.pendingNotesKey) else { return [] }
        return (try? JSONDecoder().decode([PendingNote].self, from: data)) ?? []
    }

    private func savePendingNotes(_ notes: [PendingNote]) {
        if notes.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.pendingNotesKey)
        } else if let data = try? JSONEncoder().encode(notes) {
            UserDefaults.standard.set(data, forKey: Self.pendingNotesKey)
        }
    }
}

// MARK: - Pump site change (fork, see PumpSiteChange)

extension InsulinPauseManager {
    /// Called by `DeviceDataManager` when the pump status changes or a new pod
    /// was paired.
    nonisolated static func pumpStatusChanged(_ pumpManager: PumpManager?) {
        Task { @MainActor in
            let manager = InsulinPauseManager.shared
            if let pumpManager { manager.pumpManager = pumpManager }
            await manager.updatePumpSiteChange(now: Date())
        }
    }

    /// Starts or ends the pod change from the pump manager's pod status.
    func updatePumpSiteChange(now: Date) async {
        await applyPumpSiteChange(PumpSiteChange.podStatus(of: currentPumpManager()), now: now)
    }

    func applyPumpSiteChange(_ pod: PumpSiteChange.PodStatus, now: Date) async {
        switch PumpSiteChange.transition(inProgress: pumpSiteChangeSince != nil, pod: pod) {
        case .none:
            break
        case .start:
            debug(.apsManager, "Pump site change started (no pod in use)")
            pumpSiteChangeSince = now
            PumpSiteChange.saveSince(now)
            if let running = state {
                // There is no pod to resume; the new pod starts delivering on its own.
                finish(end: .pumpSiteChange)
                await uploadMarker(
                    running.isAutomatic
                        ? "\(AutoInsulinPause.endNotePrefix): pump site change"
                        : "Insulin suspend ended: pump site change"
                )
            }
            await uploadMarker(PumpSiteChange.startNote)
        case let .end(note):
            debug(.apsManager, "Pump site change ended (\(note))")
            pumpSiteChangeSince = nil
            PumpSiteChange.saveSince(nil)
            await uploadMarker(note)
        }
    }
}
