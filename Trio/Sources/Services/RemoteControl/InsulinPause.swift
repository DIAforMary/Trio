import Foundation

/// Fork feature (branch `libre-1min-display`): "Insulin suspend".
///
/// Suspends the pump and resumes it automatically:
/// - manual (Trio or LoopFollow): after a chosen time (max. 2 h),
/// - automatic: at the first reading ≥ the threshold, default 80 mg/dL (no fixed time), or
///   after 30 min without any glucose reading (safety fallback).
/// This file holds the rules only (no pump access), so they can be
/// unit-tested. The pump commands live in `InsulinPauseManager`.
/// (Internal type names still say "pause"; everything the user sees says
/// "insulin suspend".)
///
/// Nothing here changes the algorithm: a suspended pump delivers nothing
/// (no basal, no SMB, no bolus), Trio already skips enacting doses while the
/// pump is suspended, and the suspend/resume events go into pump history,
/// so IOB stays correct.
enum InsulinPause {
    /// Durations offered in Trio and LoopFollow for a manual suspend.
    static let offeredMinutes = [15, 30, 45, 60, 90, 120]
    static let minimumMinutes = 5
    static let maximumMinutes = 120

    /// Right after the suspend, the pump status may still show "delivering"
    /// for a moment. During this time that is not taken as "resumed elsewhere".
    static let statusGracePeriod: TimeInterval = 2 * 60

    /// How often a failed automatic resume is reported again.
    static let failureNoticeInterval: TimeInterval = 5 * 60

    /// Automatic suspend without glucose readings: notification after 10 min,
    /// resume insulin after 30 min.
    static let noReadingsWarning: TimeInterval = 10 * 60
    static let noReadingsResume: TimeInterval = 30 * 60

    enum Keys {
        static let state = "InsulinPause.state"
    }

    enum Source: String, Codable, Equatable {
        case trio
        case remote
        case automatic

        var label: String {
            switch self {
            case .trio: return String(localized: "in Trio")
            case .remote: return String(localized: "remote")
            case .automatic: return String(localized: "automatically")
            }
        }
    }

    /// A running insulin suspend. Stored in UserDefaults so it survives an app restart.
    struct State: Codable, Equatable {
        var startDate: Date
        /// Manual suspend: fixed end. Automatic suspend: `nil` (ends by glucose).
        var endDate: Date?
        var source: Source
        var failedResumeAttempts: Int = 0
        var lastFailureNotice: Date?
        /// Why an automatic suspend started, e.g. "76 mg/dL, IOB 1.4 U".
        var reason: String?
        /// Automatic suspend: resume when a reading at or above this arrives.
        var resumeAtMgdl: Int?
        /// Automatic suspend: newest glucose reading since the start.
        var lastReadingDate: Date?
        var lastReadingMgdl: Int?

        var isAutomatic: Bool { resumeAtMgdl != nil }

        /// Remaining time of a manual suspend; `nil` for an automatic one.
        func remaining(at now: Date) -> TimeInterval? {
            endDate.map { max(0, $0.timeIntervalSince(now)) }
        }

        /// Time since the newest reading (or since the start, if none yet).
        func timeWithoutReadings(at now: Date) -> TimeInterval {
            now.timeIntervalSince(lastReadingDate ?? startDate)
        }
    }

    enum ResumeReason: Equatable {
        /// Manual suspend: the chosen time is up.
        case timeUp
        /// Automatic suspend: glucose is back at or above the resume value.
        case glucoseRecovered(Int)
        /// Automatic suspend: no glucose reading for 30 min.
        case noReadings
    }

    enum Action: Equatable {
        /// Nothing to do.
        case none
        /// Resume the pump (also retried after a failed resume).
        case resume(ResumeReason)
        /// The pump is delivering again although the suspend has not ended,
        /// e.g. resumed in the pump settings: forget the suspend.
        case forget
    }

    /// Accepts 5 … 120 minutes, anything else is rejected.
    static func validatedMinutes(_ minutes: Int?) -> Int? {
        guard let minutes, minutes >= minimumMinutes, minutes <= maximumMinutes else { return nil }
        return minutes
    }

    /// End date for a pause started (or extended) at `now`. Never more than
    /// `maximumMinutes` from now.
    static func endDate(startingAt now: Date, minutes: Int) -> Date {
        let clamped = min(max(minutes, minimumMinutes), maximumMinutes)
        return now.addingTimeInterval(TimeInterval(clamped * 60))
    }

    /// What to do on a heartbeat / timer tick.
    /// - Parameter pumpSuspended: `true` suspended, `false` delivering,
    ///   `nil` unknown or in transition (suspending/resuming): then wait.
    static func nextAction(state: State?, now: Date, pumpSuspended: Bool?) -> Action {
        guard let state else { return .none }
        if let end = state.endDate, now >= end {
            return pumpSuspended == false ? .forget : .resume(.timeUp)
        }
        if pumpSuspended == false, now.timeIntervalSince(state.startDate) >= statusGracePeriod {
            return .forget
        }
        if state.isAutomatic, state.timeWithoutReadings(at: now) >= noReadingsResume {
            return .resume(.noReadings)
        }
        return .none
    }

    /// Automatic suspend: a new reading at or above the resume value ends it.
    static func glucoseAction(state: State?, readingDate: Date, mgdl: Int) -> Action {
        guard let state, let resumeAt = state.resumeAtMgdl,
              readingDate > state.startDate, mgdl >= resumeAt
        else { return .none }
        return .resume(.glucoseRecovered(mgdl))
    }

    /// A failed automatic resume is reported right away, then every 5 minutes.
    static func shouldNotifyFailure(lastNotice: Date?, now: Date) -> Bool {
        guard let lastNotice else { return true }
        return now.timeIntervalSince(lastNotice) >= failureNoticeInterval
    }

    static func remainingText(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.up))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    static func timeText(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    // MARK: - Persistence

    static func loadState(from defaults: UserDefaults = .standard) -> State? {
        guard let data = defaults.data(forKey: Keys.state) else { return nil }
        return try? JSONDecoder().decode(State.self, from: data)
    }

    static func saveState(_ state: State?, to defaults: UserDefaults = .standard) {
        if let state, let data = try? JSONEncoder().encode(state) {
            defaults.set(data, forKey: Keys.state)
        } else {
            defaults.removeObject(forKey: Keys.state)
        }
    }
}

/// Fork feature (branch `libre-1min-display`): automatic insulin suspend.
///
/// Starts an insulin suspend when two Libre 3 minute readings in a row are
/// at or below the threshold (default 80 mg/dL). Optionally also requires
/// Trio's IOB to be at least a minimum (default 0 U = no IOB condition). It has no fixed duration: it ends at the first reading at or above
/// the threshold (or after 30 min
/// without readings). After it ended (or was cancelled), a new automatic
/// suspend is only possible once glucose has been at or above the threshold
/// again ("re-arm"). Off by default; can be switched on and off in Trio and
/// from LoopFollow. A manual bolus always goes through: a running automatic
/// suspend is ended for it, and no new one starts while a bolus is being
/// delivered; right after the bolus the normal rules apply again. Pure rules
/// only, so they can be unit-tested.
enum AutoInsulinPause {
    enum Keys {
        static let settings = "AutoInsulinPause.settings"
        static let armed = "AutoInsulinPause.armed"
        /// Build 75 only (pause after a manual bolus, removed): cleared at start.
        static let legacyBolusHoldUntil = "AutoInsulinPause.bolusHoldUntil"
        static let lastReading = "AutoInsulinPause.lastReading"
    }

    struct Settings: Codable, Equatable {
        var enabled = false
        var thresholdMgdl = 80
        /// 0 = no IOB condition (default): two low readings are enough.
        var minimumIOB: Decimal = 0
        /// Settings saved before 2 Dec 2026 have none; they had IOB ≥ 1 U as
        /// default and are moved once to the new default 0 U.
        var revision: Int? = Settings.currentRevision
        /// Fork: limit by time of day (like basal rates). nil or empty =
        /// `thresholdMgdl` all day.
        var thresholdSchedule: [ThresholdEntry]? = nil

        static let currentRevision = 2
        static let thresholdRange = 60 ... 140
        static let minimumIOBRange: ClosedRange<Decimal> = 0 ... 3
        static let scheduleStepMinutes = 30
        static let maximumScheduleEntries = 48

        var usesIOB: Bool { minimumIOB > 0 }
        var hasSchedule: Bool { !(thresholdSchedule ?? []).isEmpty }

        /// The settings with `thresholdMgdl` set to the limit that applies at
        /// `date` (the schedule entry with the latest start at or before it).
        func at(_ date: Date, calendar: Calendar = .current) -> Settings {
            guard let schedule = thresholdSchedule, !schedule.isEmpty else { return self }
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            let minutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            var s = self
            s.thresholdMgdl = AutoInsulinPause.scheduledThreshold(schedule, minutes: minutes) ?? thresholdMgdl
            return s
        }
    }

    /// One row of the limit schedule: from `minutes` after midnight, `mgdl`.
    struct ThresholdEntry: Codable, Equatable, Sendable {
        var minutes: Int
        var mgdl: Int
    }

    /// Limit of the entry with the latest start at or before `minutes`
    /// (0 … 1439); nil for an empty schedule.
    static func scheduledThreshold(_ schedule: [ThresholdEntry], minutes: Int) -> Int? {
        let sorted = schedule.sorted { $0.minutes < $1.minutes }
        return sorted.last(where: { $0.minutes <= minutes })?.mgdl ?? sorted.last?.mgdl
    }

    /// Why a limit schedule is not valid, or nil: 1–48 rows, the first at
    /// 00:00, half-hour steps, in time order, each limit 60–140 mg/dL.
    static func scheduleProblem(_ schedule: [ThresholdEntry]) -> String? {
        let range = Settings.thresholdRange
        guard !schedule.isEmpty, schedule.count <= Settings.maximumScheduleEntries else {
            return "The schedule needs 1 to \(Settings.maximumScheduleEntries) rows."
        }
        guard schedule[0].minutes == 0 else { return "The first row must start at 00:00." }
        for (index, entry) in schedule.enumerated() {
            guard entry.minutes >= 0, entry.minutes < 24 * 60, entry.minutes % Settings.scheduleStepMinutes == 0 else {
                return "Start times must be full or half hours (\(timeText(entry.minutes)))."
            }
            if index > 0, entry.minutes <= schedule[index - 1].minutes {
                return "Start times must be in order without duplicates (\(timeText(entry.minutes)))."
            }
            guard range.contains(entry.mgdl) else {
                return "Limit \(entry.mgdl) mg/dL at \(timeText(entry.minutes)) is outside \(range.lowerBound)–\(range.upperBound) mg/dL."
            }
        }
        return nil
    }

    /// Row added by "Add" in a schedule editor: one hour after the last row
    /// (half an hour if that is past 23:30), keeping its limit; nil when the
    /// day is full.
    static func nextScheduleEntry(after schedule: [ThresholdEntry], fallbackMgdl: Int) -> ThresholdEntry? {
        guard schedule.count < Settings.maximumScheduleEntries else { return nil }
        guard let last = schedule.max(by: { $0.minutes < $1.minutes }) else {
            return ThresholdEntry(minutes: 0, mgdl: fallbackMgdl)
        }
        for step in [60, Settings.scheduleStepMinutes] where last.minutes + step < 24 * 60 {
            return ThresholdEntry(minutes: last.minutes + step, mgdl: last.mgdl)
        }
        return nil
    }

    /// Editing state of the limit schedule screen (pure, so it can be tested;
    /// the screen only binds to it).
    struct ScheduleEditor: Equatable {
        private(set) var rows: [ThresholdEntry]

        /// Starts from the saved schedule, or one row with the fixed limit.
        init(settings: Settings) {
            rows = (settings.thresholdSchedule?.isEmpty == false ? settings.thresholdSchedule : nil)
                ?? [ThresholdEntry(minutes: 0, mgdl: settings.thresholdMgdl)]
        }

        init(rows: [ThresholdEntry]) {
            self.rows = rows.isEmpty ? [ThresholdEntry(minutes: 0, mgdl: 80)] : rows
        }

        var canAdd: Bool { AutoInsulinPause.nextScheduleEntry(after: rows, fallbackMgdl: 80) != nil }

        mutating func add() {
            if let next = AutoInsulinPause.nextScheduleEntry(after: rows, fallbackMgdl: rows.last?.mgdl ?? 80) {
                rows.append(next)
            }
        }

        /// Deletes rows; the first row (00:00) always stays.
        mutating func delete(at offsets: IndexSet) {
            for index in offsets.filter({ $0 > 0 && $0 < rows.count }).sorted(by: >) {
                rows.remove(at: index)
            }
        }

        func minutes(at index: Int) -> Int { rows.indices.contains(index) ? rows[index].minutes : 0 }
        func limit(at index: Int) -> Int { rows.indices.contains(index) ? rows[index].mgdl : 80 }

        /// Start time of a row (half-hour steps); the first row stays 00:00.
        mutating func setMinutes(_ minutes: Int, at index: Int) {
            guard index > 0, rows.indices.contains(index) else { return }
            let step = Settings.scheduleStepMinutes
            rows[index].minutes = min(max(minutes / step * step, 0), 24 * 60 - step)
        }

        /// Limit of a row, kept within 60–140 mg/dL.
        mutating func setLimit(_ mgdl: Int, at index: Int) {
            guard rows.indices.contains(index) else { return }
            rows[index].mgdl = min(max(mgdl, Settings.thresholdRange.lowerBound), Settings.thresholdRange.upperBound)
        }

        /// The schedule to save (sorted by time) or why it cannot be saved.
        func validated() -> Result<[ThresholdEntry], ScheduleError> {
            let sorted = AutoInsulinPause.normalizedSchedule(rows)
            if let problem = AutoInsulinPause.scheduleProblem(sorted) { return .failure(ScheduleError(message: problem)) }
            return .success(sorted)
        }

        /// `settings` with this schedule, or why it cannot be saved.
        func applied(to settings: Settings) -> Result<Settings, ScheduleError> {
            validated().map { schedule in
                var s = settings
                s.thresholdSchedule = schedule
                return s
            }
        }

        /// Whether saving would change the stored schedule.
        func hasChanges(from settings: Settings) -> Bool {
            guard case let .success(schedule) = validated() else { return true }
            return schedule != (settings.thresholdSchedule ?? [])
        }
    }

    struct ScheduleError: Error, Equatable {
        let message: String
    }

    /// Rows sorted by start time (as an editor saves them).
    static func normalizedSchedule(_ schedule: [ThresholdEntry]) -> [ThresholdEntry] {
        schedule.sorted { $0.minutes < $1.minutes }
    }

    /// "06:30"
    static func timeText(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    /// "00:00 75 · 06:00 85 mg/dL"
    static func scheduleText(_ schedule: [ThresholdEntry]) -> String {
        schedule.map { "\(timeText($0.minutes)) \($0.mgdl)" }.joined(separator: " · ") + " mg/dL"
    }

    /// " with IOB ≥ 1.0 U", or "" when there is no IOB condition.
    static func iobRuleText(_ settings: Settings) -> String {
        settings.usesIOB ? " with IOB ≥ \(iobText(settings.minimumIOB)) U" : ""
    }

    /// An automatic suspend ends at the first reading at or above this,
    /// which is the same limit that starts it (default 80 mg/dL).
    static func resumeMgdl(_ settings: Settings) -> Int {
        settings.thresholdMgdl
    }
    /// IOB older than this is not trusted (no loop for 15 min).
    static let maximumIOBAge: TimeInterval = 15 * 60
    /// The newest reading must not be older than this.
    static let maximumReadingGap: TimeInterval = 150
    /// Two live readings count as "in a row" if at most this far apart. Libre 3
    /// sends one per minute, but Bluetooth often drops one or two; a stricter
    /// gap could keep the suspend from ever starting with a weak connection.
    static let maximumConfirmGap: TimeInterval = 330

    /// Nightscout notes that LoopFollow uses to draw the red
    /// "Automatic insulin suspend" bar. Keep in sync with LoopFollow.
    static let startNotePrefix = "Automatic insulin suspend started"
    static let endNotePrefix = "Automatic insulin suspend ended"

    struct Reading: Codable, Equatable {
        let id: String
        let date: Date
        let mgdl: Int
    }

    struct Context: Equatable {
        var settings: Settings
        var latest: Reading
        var previous: Reading?
        var iob: Decimal?
        var iobDate: Date?
        var now: Date
        var pauseRunning: Bool
        var pumpSuspended: Bool?
        /// Fork: an Omnipod pod change is running (no pod in use).
        var pumpSiteChange = false
        /// `false` after an automatic suspend ended, until glucose was at or
        /// above the threshold again.
        var armed: Bool
        /// A manual bolus is being sent to the pump right now.
        var manualBolusPending = false
        /// The pump reports a bolus being delivered (any bolus): suspending now
        /// would cancel it.
        var bolusInProgress = false
    }

    enum Decision: Equatable {
        case start(reason: String)
        case skip(Skip)
    }

    enum Skip: Equatable {
        case disabled
        case notLow
        case notConfirmed
        case readingTooOld
        case iobUnknownOrStale
        case iobTooLow
        case alreadyPaused
        case pumpSuspended
        case pumpSiteChange
        case notRearmed
        case bolusRunning
    }

    /// Why an automatic suspend ended.
    enum EndKind: Equatable {
        case glucoseRecovered
        case noReadings
        case manualBolus
        case replacedByTimedSuspend
        /// "Resume insulin" in Trio's insulin suspend menu, the red panel, or LoopFollow.
        case userResumed
        /// The pump delivers again without the suspend having ended: a basal
        /// rate change, a (manual) temp basal, or resumed in the pump settings.
        case pumpResumedOutside
        /// The pod was deactivated for a pod change (see `PumpSiteChange`).
        case pumpSiteChange
    }

    /// After which endings the automatic suspend may start again right away
    /// if glucose is still at or below the limit (6 Dec 2026: also after a
    /// basal rate change or temp basal). Only "Resume insulin" in the insulin
    /// suspend menu, the red panel or LoopFollow makes it wait until glucose
    /// has been at or above the limit, because a person ended exactly this
    /// suspend on purpose.
    static func staysArmed(after end: EndKind) -> Bool {
        switch end {
        case .glucoseRecovered,
             .manualBolus,
             .noReadings,
             .pumpResumedOutside,
             .pumpSiteChange,
             .replacedByTimedSuspend: return true
        case .userResumed: return false
        }
    }

    /// Endings after which Trio decides at once with the readings it already
    /// has, instead of waiting for the next reading.
    static func decidesAtOnce(after end: EndKind) -> Bool {
        staysArmed(after: end)
    }

    /// Short text for the last decision, shown in the settings.
    static func text(_ skip: Skip, settings: Settings) -> String {
        switch skip {
        case .disabled: return String(localized: "switched off")
        case .notLow: return String(localized: "above the limit")
        case .notConfirmed: return String(localized: "waiting for a second low reading")
        case .readingTooOld: return String(localized: "reading too old")
        case .iobUnknownOrStale: return String(localized: "IOB unknown (no loop for 15 min)")
        case .iobTooLow: return String(localized: "IOB below the minimum")
        case .alreadyPaused: return String(localized: "an insulin suspend is already running")
        case .pumpSuspended: return String(localized: "pump already suspended")
        case .pumpSiteChange: return String(localized: "pump site change (no pod in use)")
        case .notRearmed: return String(localized: "waiting for glucose ≥ \(settings.thresholdMgdl) mg/dL after a cancelled suspend")
        case .bolusRunning: return String(localized: "bolus being delivered")
        }
    }

    static func decide(_ c: Context) -> Decision {
        guard c.settings.enabled else { return .skip(.disabled) }
        guard c.latest.mgdl <= c.settings.thresholdMgdl else { return .skip(.notLow) }
        guard c.now.timeIntervalSince(c.latest.date) <= maximumReadingGap else { return .skip(.readingTooOld) }
        guard let previous = c.previous,
              previous.id != c.latest.id,
              previous.mgdl <= c.settings.thresholdMgdl,
              c.latest.date > previous.date,
              c.latest.date.timeIntervalSince(previous.date) <= maximumConfirmGap
        else { return .skip(.notConfirmed) }
        guard !c.pauseRunning else { return .skip(.alreadyPaused) }
        guard !c.pumpSiteChange else { return .skip(.pumpSiteChange) }
        guard c.pumpSuspended != true else { return .skip(.pumpSuspended) }
        guard c.armed else { return .skip(.notRearmed) }
        guard !c.manualBolusPending, !c.bolusInProgress else { return .skip(.bolusRunning) }
        var freshIOB: Decimal?
        if let iob = c.iob, let iobDate = c.iobDate, abs(c.now.timeIntervalSince(iobDate)) <= maximumIOBAge {
            freshIOB = iob
        }
        if c.settings.usesIOB {
            guard let iob = freshIOB else { return .skip(.iobUnknownOrStale) }
            guard iob >= c.settings.minimumIOB else { return .skip(.iobTooLow) }
        }
        if let iob = freshIOB {
            return .start(reason: "\(c.latest.mgdl) mg/dL, IOB \(iobText(iob)) U")
        }
        return .start(reason: "\(c.latest.mgdl) mg/dL")
    }

    /// Re-arms once a reading is at or above the threshold.
    static func armed(current: Bool, readingMgdl: Int, settings: Settings) -> Bool {
        current || readingMgdl >= settings.thresholdMgdl
    }

    static func iobText(_ iob: Decimal) -> String {
        let value = NSDecimalNumber(decimal: iob).doubleValue
        return String(format: "%.1f", value)
    }

    // MARK: Remote limit (fork, `set_auto_insulin_pause` with `auto_threshold`)

    enum RemoteChangeError: Error, Equatable {
        case nothingToChange
        case thresholdOutOfRange(Int)
        case invalidSchedule(String)

        var message: String {
            switch self {
            case .nothingToChange:
                return "Command rejected: neither on/off nor a glucose limit was sent."
            case let .thresholdOutOfRange(value):
                return "Command rejected: limit \(value) mg/dL is outside \(Settings.thresholdRange.lowerBound)–\(Settings.thresholdRange.upperBound) mg/dL."
            case let .invalidSchedule(problem):
                return "Command rejected: \(problem)"
            }
        }
    }

    /// Settings after a command from LoopFollow: `enabled`, the fixed glucose
    /// limit (mg/dL) and/or the limit by time of day (empty = remove it, the
    /// fixed limit applies all day). Anything outside Trio's rules is refused,
    /// never clamped; then nothing changes.
    static func remoteChange(
        _ current: Settings,
        enabled: Bool?,
        thresholdMgdl: Int?,
        schedule: [ThresholdEntry]? = nil
    ) -> Result<Settings, RemoteChangeError> {
        guard enabled != nil || thresholdMgdl != nil || schedule != nil else { return .failure(.nothingToChange) }
        var settings = current
        if let thresholdMgdl {
            guard Settings.thresholdRange.contains(thresholdMgdl) else {
                return .failure(.thresholdOutOfRange(thresholdMgdl))
            }
            settings.thresholdMgdl = thresholdMgdl
        }
        if let schedule {
            if schedule.isEmpty {
                settings.thresholdSchedule = nil
            } else if let problem = scheduleProblem(schedule) {
                return .failure(.invalidSchedule(problem))
            } else {
                settings.thresholdSchedule = schedule
            }
        }
        if let enabled { settings.enabled = enabled }
        return .success(settings)
    }

    /// "≤ 75 mg/dL with IOB ≥ 1.0 U, until ≥ 75 mg/dL"; with a schedule the
    /// limit is the one at `now`, followed by " (by time of day)".
    static func ruleText(_ settings: Settings, now: Date = Date()) -> String {
        let current = settings.at(now)
        return "≤ \(current.thresholdMgdl) mg/dL\(iobRuleText(current)), until ≥ \(resumeMgdl(current)) mg/dL"
            + (settings.hasSchedule ? " (by time of day)" : "")
    }

    /// What changed in the limits, or nil: "limit 80 → 75 mg/dL",
    /// "limit by time of day: 00:00 75 · 06:00 85 mg/dL", "limit by time of
    /// day removed, 80 mg/dL all day".
    static func limitChangeText(old: Settings, new: Settings) -> String? {
        let oldSchedule = old.thresholdSchedule ?? []
        let newSchedule = new.thresholdSchedule ?? []
        if oldSchedule != newSchedule {
            return newSchedule.isEmpty
                ? "limit by time of day removed, \(new.thresholdMgdl) mg/dL all day"
                : "limit by time of day: \(scheduleText(newSchedule))"
        }
        if old.thresholdMgdl != new.thresholdMgdl, newSchedule.isEmpty {
            return "limit \(old.thresholdMgdl) → \(new.thresholdMgdl) mg/dL"
        }
        return nil
    }

    /// Confirmation sent back to LoopFollow after a remote change.
    static func remoteConfirmation(old: Settings, new: Settings, now: Date = Date()) -> String {
        var text = new.enabled
            ? "Automatic insulin suspend ON (\(ruleText(new, now: now)))"
            : "Automatic insulin suspend OFF"
        if let change = limitChangeText(old: old, new: new) { text += " · \(change)" }
        return text
    }

    /// Nightscout note for a settings change, or nil when nothing worth a
    /// note changed (switch on/off, or the limits).
    static func settingsNote(old: Settings, new: Settings, sourceLabel: String, now: Date = Date()) -> String? {
        if old.enabled != new.enabled {
            return "Automatic insulin suspend turned \(new.enabled ? "ON" : "OFF") (\(sourceLabel))"
                + (new.enabled ? ": \(ruleText(new, now: now))" : "")
        }
        if let change = limitChangeText(old: old, new: new) {
            return "Automatic insulin suspend \(change) (\(sourceLabel))"
        }
        return nil
    }

    /// On/off and limit uploaded with Trio's Nightscout profile for LoopFollow.
    static func profileValues(_ settings: Settings) -> [String: Int] {
        ["enabled": settings.enabled ? 1 : 0, "thresholdMgdl": settings.thresholdMgdl]
    }

    static func clamped(_ settings: Settings) -> Settings {
        var s = settings
        s.thresholdMgdl = min(max(s.thresholdMgdl, Settings.thresholdRange.lowerBound), Settings.thresholdRange.upperBound)
        s.minimumIOB = min(max(s.minimumIOB, Settings.minimumIOBRange.lowerBound), Settings.minimumIOBRange.upperBound)
        if let schedule = s.thresholdSchedule {
            let range = Settings.thresholdRange
            let fixed = schedule.map { ThresholdEntry(minutes: $0.minutes, mgdl: min(max($0.mgdl, range.lowerBound), range.upperBound)) }
            s.thresholdSchedule = fixed.isEmpty || scheduleProblem(fixed) != nil ? nil : fixed
        }
        return s
    }

    static func loadSettings(from defaults: UserDefaults = .standard) -> Settings {
        guard let data = defaults.data(forKey: Keys.settings),
              var settings = try? JSONDecoder().decode(Settings.self, from: data)
        else { return Settings() }
        if settings.revision == nil {
            // Saved with the old default "IOB ≥ 1 U": move to the new default (no IOB condition).
            settings.minimumIOB = 0
            settings.revision = Settings.currentRevision
        }
        return clamped(settings)
    }

    static func saveSettings(_ settings: Settings, to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(clamped(settings)) {
            defaults.set(data, forKey: Keys.settings)
        }
    }

    /// Armed unless an automatic suspend ended and glucose has not been at
    /// or above the threshold since.
    static func loadArmed(from defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: Keys.armed) as? Bool ?? true
    }

    static func saveArmed(_ armed: Bool, to defaults: UserDefaults = .standard) {
        defaults.set(armed, forKey: Keys.armed)
    }

    /// The newest live reading is kept, so the first reading after Trio
    /// restarts can already be the second one in a row.
    static func loadLastReading(from defaults: UserDefaults = .standard) -> Reading? {
        guard let data = defaults.data(forKey: Keys.lastReading) else { return nil }
        return try? JSONDecoder().decode(Reading.self, from: data)
    }

    static func saveLastReading(_ reading: Reading, to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(reading) { defaults.set(data, forKey: Keys.lastReading) }
    }
}

