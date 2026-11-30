import Foundation

/// Fork feature (branch `libre-1min-display`): "Insulin pause".
///
/// Suspends the pump for a chosen time (max. 2 h) and resumes it
/// automatically. This file holds the rules only (no pump access), so they
/// can be unit-tested. The pump commands live in `InsulinPauseManager`.
///
/// Nothing here changes the algorithm: a suspended pump delivers nothing
/// (no basal, no SMB, no bolus), Trio already skips enacting doses while the
/// pump is suspended, and the suspend/resume events go into pump history,
/// so IOB stays correct.
enum InsulinPause {
    /// Durations offered in Trio and LoopFollow.
    static let offeredMinutes = [15, 30, 45, 60, 90, 120]
    static let minimumMinutes = 5
    static let maximumMinutes = 120

    /// Right after the suspend, the pump status may still show "delivering"
    /// for a moment. During this time that is not taken as "resumed elsewhere".
    static let statusGracePeriod: TimeInterval = 2 * 60

    /// How often a failed automatic resume is reported again.
    static let failureNoticeInterval: TimeInterval = 5 * 60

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

    /// A running insulin pause. Stored in UserDefaults so it survives an app restart.
    struct State: Codable, Equatable {
        var startDate: Date
        var endDate: Date
        var source: Source
        var failedResumeAttempts: Int = 0
        var lastFailureNotice: Date?
        /// Why an automatic pause started, e.g. "76 mg/dL, IOB 1.4 U".
        var reason: String?

        func remaining(at now: Date) -> TimeInterval {
            max(0, endDate.timeIntervalSince(now))
        }
    }

    enum Action: Equatable {
        /// Nothing to do.
        case none
        /// The pause time is up (or a previous resume failed): resume the pump.
        case resume
        /// The pump is delivering again although the pause has not ended,
        /// e.g. resumed in the pump settings: forget the pause.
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
        if now >= state.endDate {
            return pumpSuspended == false ? .forget : .resume
        }
        if pumpSuspended == false, now.timeIntervalSince(state.startDate) >= statusGracePeriod {
            return .forget
        }
        return .none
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

/// Fork feature (branch `libre-1min-display`): automatic insulin pause.
///
/// Starts the insulin pause (30 min) when two Libre 3 minute readings in a
/// row are below the threshold and Trio's IOB is at least the minimum.
/// Off by default; can be switched on and off in Trio and from LoopFollow.
/// Pure rules only, so they can be unit-tested.
enum AutoInsulinPause {
    enum Keys {
        static let settings = "AutoInsulinPause.settings"
        static let lastPauseEnd = "AutoInsulinPause.lastPauseEnd"
    }

    struct Settings: Codable, Equatable {
        var enabled = false
        var thresholdMgdl = 80
        var minimumIOB: Decimal = 1
        var minutes = 30

        static let thresholdRange = 60 ... 100
        static let minimumIOBRange: ClosedRange<Decimal> = 0.5 ... 3
    }

    /// No new automatic pause within this time after any pause ended
    /// (automatic, manual, remote or resumed in the pump settings).
    static let cooldown: TimeInterval = 30 * 60
    /// IOB older than this is not trusted (no loop for 15 min).
    static let maximumIOBAge: TimeInterval = 15 * 60
    /// Two readings count as "in a row" if at most this far apart, and the
    /// newest must not be older than this.
    static let maximumReadingGap: TimeInterval = 150

    struct Reading: Equatable {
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
        var lastPauseEnd: Date?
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
        case coolingDown
    }

    static func decide(_ c: Context) -> Decision {
        guard c.settings.enabled else { return .skip(.disabled) }
        guard c.latest.mgdl < c.settings.thresholdMgdl else { return .skip(.notLow) }
        guard c.now.timeIntervalSince(c.latest.date) <= maximumReadingGap else { return .skip(.readingTooOld) }
        guard let previous = c.previous,
              previous.id != c.latest.id,
              previous.mgdl < c.settings.thresholdMgdl,
              c.latest.date > previous.date,
              c.latest.date.timeIntervalSince(previous.date) <= maximumReadingGap
        else { return .skip(.notConfirmed) }
        guard !c.pauseRunning else { return .skip(.alreadyPaused) }
        guard c.pumpSuspended != true else { return .skip(.pumpSuspended) }
        if let end = c.lastPauseEnd, c.now.timeIntervalSince(end) < cooldown { return .skip(.coolingDown) }
        guard let iob = c.iob, let iobDate = c.iobDate,
              abs(c.now.timeIntervalSince(iobDate)) <= maximumIOBAge
        else { return .skip(.iobUnknownOrStale) }
        guard iob >= c.settings.minimumIOB else { return .skip(.iobTooLow) }
        return .start(reason: "\(c.latest.mgdl) mg/dL, IOB \(iobText(iob)) U")
    }

    static func iobText(_ iob: Decimal) -> String {
        let value = NSDecimalNumber(decimal: iob).doubleValue
        return String(format: "%.1f", value)
    }

    static func clamped(_ settings: Settings) -> Settings {
        var s = settings
        s.thresholdMgdl = min(max(s.thresholdMgdl, Settings.thresholdRange.lowerBound), Settings.thresholdRange.upperBound)
        s.minimumIOB = min(max(s.minimumIOB, Settings.minimumIOBRange.lowerBound), Settings.minimumIOBRange.upperBound)
        s.minutes = min(max(s.minutes, InsulinPause.minimumMinutes), InsulinPause.maximumMinutes)
        return s
    }

    static func loadSettings(from defaults: UserDefaults = .standard) -> Settings {
        guard let data = defaults.data(forKey: Keys.settings),
              let settings = try? JSONDecoder().decode(Settings.self, from: data)
        else { return Settings() }
        return clamped(settings)
    }

    static func saveSettings(_ settings: Settings, to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(clamped(settings)) {
            defaults.set(data, forKey: Keys.settings)
        }
    }
}

