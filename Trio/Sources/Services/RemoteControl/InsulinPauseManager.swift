import Combine
import Foundation
import LoopKit
import UIKit
import UserNotifications

/// Fork feature (branch `libre-1min-display`): runs an insulin pause.
///
/// - Start: suspends the pump with the pump manager's own suspend command
///   (the same one as "Suspend delivery" in the pump settings).
/// - End: resumes the pump automatically when the time is up. The check runs
///   on every CGM heartbeat (also in the background), on a timer while the
///   app is open and when the app becomes active.
/// - If the automatic resume fails (e.g. pump out of Bluetooth range), it is
///   retried on every check and a time-sensitive notification is shown right
///   away and then every 5 minutes until the pump delivers again.
/// - A notification is also scheduled for the end time, so the user is told
///   even if iOS did not wake Trio in time.
@MainActor final class InsulinPauseManager: ObservableObject {
    static let shared = InsulinPauseManager()

    @Published private(set) var state: InsulinPause.State?
    @Published private(set) var isBusy = false
    @Published private(set) var lastError: String?

    enum PauseError: LocalizedError {
        case noPump
        case alreadySuspended
        case invalidDuration
        case notActive

        var errorDescription: String? {
            switch self {
            case .noPump: return String(localized: "No pump connected.")
            case .alreadySuspended: return String(localized: "The pump is already suspended.")
            case .invalidDuration: return String(localized: "Duration must be 5 to 120 minutes.")
            case .notActive: return String(localized: "No insulin pause is running.")
            }
        }
    }

    private enum NotificationID {
        static let end = "InsulinPause.end"
        static let failure = "InsulinPause.resumeFailed"
        static let resumed = "InsulinPause.resumed"
    }

    private var pumpManager: PumpManager?
    private var timer: Timer?
    private var activeObserver: NSObjectProtocol?

    private init() {
        state = InsulinPause.loadState()
        activeObserver = NotificationCenter.default.addObserver(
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
            await manager.check(now: now)
        }
    }

    /// Starts a pause, or changes the end of a running one to `minutes` from now.
    @discardableResult func start(minutes: Int, source: InsulinPause.Source) async throws -> InsulinPause.State {
        guard let minutes = InsulinPause.validatedMinutes(minutes) else { throw PauseError.invalidDuration }
        guard let pump = currentPumpManager() else { throw PauseError.noPump }
        let now = Date()

        if var running = state {
            // Already paused by us: only move the end time, no new pump command.
            running.endDate = InsulinPause.endDate(startingAt: now, minutes: minutes)
            setState(running)
            scheduleEndNotification(for: running)
            await uploadNote("Insulin pause changed (\(source.label)): until \(InsulinPause.timeText(running.endDate))")
            return running
        }

        if pumpSuspended(pump) == true { throw PauseError.alreadySuspended }

        isBusy = true
        defer { isBusy = false }
        do {
            try await suspend(pump)
        } catch {
            lastError = String(localized: "Pump could not be suspended: \(error.localizedDescription)")
            debug(.apsManager, "Insulin pause: suspend failed: \(error)")
            throw error
        }

        let newState = InsulinPause.State(
            startDate: now,
            endDate: InsulinPause.endDate(startingAt: now, minutes: minutes),
            source: source
        )
        lastError = nil
        setState(newState)
        scheduleEndNotification(for: newState)
        debug(.apsManager, "Insulin pause started for \(minutes) min (\(source.rawValue))")
        await uploadNote("Insulin pause started (\(source.label)): \(minutes) min, until \(InsulinPause.timeText(newState.endDate))")
        return newState
    }

    /// Ends the pause now and resumes the pump.
    func resumeNow(source: InsulinPause.Source) async throws {
        guard state != nil else { throw PauseError.notActive }
        try await resume(reason: "ended early (\(source.label))", automatic: false)
    }

    // MARK: - Checking

    func check(now: Date) async {
        guard !isBusy else { return }
        let pump = currentPumpManager()
        switch InsulinPause.nextAction(state: state, now: now, pumpSuspended: pump.flatMap { pumpSuspended($0) }) {
        case .none:
            break
        case .forget:
            debug(.apsManager, "Insulin pause: pump delivers again, pause cleared")
            finish()
            await uploadNote("Insulin pause ended: pump was resumed outside the insulin pause")
        case .resume:
            try? await resume(reason: "time is up", automatic: true)
        }
    }

    private func resume(reason: String, automatic: Bool) async throws {
        guard let pump = currentPumpManager() else {
            reportResumeFailure(PauseError.noPump)
            throw PauseError.noPump
        }
        isBusy = true
        defer { isBusy = false }
        do {
            try await resumeDelivery(pump)
        } catch {
            reportResumeFailure(error)
            throw error
        }
        debug(.apsManager, "Insulin pause: pump resumed (\(reason))")
        finish()
        if automatic { notifyResumed() }
        await uploadNote("Insulin pause \(reason): insulin delivery resumed")
    }

    private func finish() {
        lastError = nil
        setState(nil)
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: [NotificationID.end, NotificationID.failure]
        )
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [NotificationID.failure])
    }

    private func reportResumeFailure(_ error: Error) {
        lastError = String(localized: "Resume failed: \(error.localizedDescription)")
        debug(.apsManager, "Insulin pause: resume failed: \(error)")
        guard var current = state else { return }
        let now = Date()
        current.failedResumeAttempts += 1
        if InsulinPause.shouldNotifyFailure(lastNotice: current.lastFailureNotice, now: now) {
            current.lastFailureNotice = now
            notify(
                id: NotificationID.failure,
                title: String(localized: "Insulin is still paused!"),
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

    private func scheduleEndNotification(for state: InsulinPause.State) {
        notify(
            id: NotificationID.end,
            title: String(localized: "Insulin pause ended"),
            body: String(localized: "Trio is resuming insulin delivery. If the pump still shows \"suspended\", open Trio."),
            at: state.endDate
        )
    }

    private func notifyResumed() {
        notify(
            id: NotificationID.resumed,
            title: String(localized: "Insulin delivery resumed"),
            body: String(localized: "The insulin pause has ended."),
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

    private func uploadNote(_ note: String) async {
        guard let nightscout = TrioApp.resolver.resolve(NightscoutManager.self) else { return }
        await nightscout.uploadNoteTreatment(note: note)
    }
}
