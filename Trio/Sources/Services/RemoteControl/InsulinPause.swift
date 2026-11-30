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

        var label: String {
            switch self {
            case .trio: return String(localized: "in Trio")
            case .remote: return String(localized: "remote")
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
