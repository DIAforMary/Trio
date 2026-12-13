import CryptoKit
import Foundation
import LoopKit
import SwiftUI
import UserNotifications

/// Fork feature (branch `libre-1min-display`): the basal rates (Settings →
/// Therapy → Basal Rates) can be changed from the LoopFollow test branch with
/// the remote command `set_basal_schedule`, protected like every remote
/// command (shared secret, AES-GCM, 10-minute window) and in addition:
///
/// - switched off by default ("Allow basal rate changes from LoopFollow" in
///   Settings → Services → Remote Control);
/// - checked with the same rules as Trio's basal editor (first entry at 00:00,
///   30-minute steps, rates the pump supports, no 0 U/h) and never above
///   Max Basal;
/// - only applied if Trio's current basal rates are the ones LoopFollow edited
///   (fingerprint), so an old or out-of-date command never overwrites newer
///   rates;
/// - sent to the pump first, exactly like the editor: saved only if the pump
///   accepted it;
/// - shown on the Trio phone as a notification.
///
/// Original Trio does not know this command and rejects it.
enum RemoteBasalSchedule {
    /// One entry as LoopFollow sends it: start in minutes after midnight and
    /// the rate in milliunits per hour (0.85 U/h = 850), so no decimal rounding
    /// happens on the way.
    struct Entry: Codable, Equatable, Sendable {
        let minutes: Int
        let milliunits: Int
    }

    enum ValidationError: Error, Equatable, LocalizedError {
        case empty
        case tooManyEntries(Int)
        case firstNotMidnight
        case notInOrder
        case notOnHalfHour(Int)
        case outOfDay(Int)
        case zeroOrNegativeRate(Int)
        case aboveMaxBasal(rate: Decimal, maxBasal: Decimal)
        case notSupportedByPump(Decimal)
        case noPump

        var errorDescription: String? {
            switch self {
            case .empty: return "no basal rates sent"
            case let .tooManyEntries(count): return "too many entries (\(count), max. \(RemoteBasalSchedule.maximumEntries))"
            case .firstNotMidnight: return "the first rate must start at 00:00"
            case .notInOrder: return "start times must be in order without duplicates"
            case let .notOnHalfHour(minutes): return "start time \(RemoteBasalSchedule.timeText(minutes)) is not on a full or half hour"
            case let .outOfDay(minutes): return "start time \(minutes) min is outside the day"
            case let .zeroOrNegativeRate(minutes): return "rate at \(RemoteBasalSchedule.timeText(minutes)) must be above 0 U/h"
            case let .aboveMaxBasal(rate, maxBasal):
                return "\(RemoteBasalSchedule.rateText(rate)) U/h is above Max Basal (\(RemoteBasalSchedule.rateText(maxBasal)) U/h)"
            case let .notSupportedByPump(rate): return "the pump cannot deliver \(RemoteBasalSchedule.rateText(rate)) U/h"
            case .noPump: return "no pump connected"
            }
        }
    }

    static let maximumEntries = 48
    static let allowKey = "TrioRemoteControl.allowRemoteBasalSchedule"

    /// "Allow basal rate changes from LoopFollow" (default off).
    static func isAllowed(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: allowKey)
    }

    static func setAllowed(_ allowed: Bool, _ defaults: UserDefaults = .standard) {
        defaults.set(allowed, forKey: allowKey)
    }

    /// The rate of an entry in U/h.
    static func rate(_ entry: Entry) -> Decimal {
        Decimal(entry.milliunits) / 1000
    }

    /// Checks the sent rates with the rules of Trio's basal editor and returns
    /// them in Trio's storage format.
    static func validate(
        _ entries: [Entry],
        supportedRates: [Decimal],
        maxBasal: Decimal
    ) -> Result<[BasalProfileEntry], ValidationError> {
        guard !entries.isEmpty else { return .failure(.empty) }
        guard entries.count <= maximumEntries else { return .failure(.tooManyEntries(entries.count)) }
        guard !supportedRates.isEmpty else { return .failure(.noPump) }
        guard entries[0].minutes == 0 else { return .failure(.firstNotMidnight) }

        var previous = -1
        var result: [BasalProfileEntry] = []
        for entry in entries {
            guard entry.minutes >= 0, entry.minutes < 24 * 60 else { return .failure(.outOfDay(entry.minutes)) }
            guard entry.minutes > previous else { return .failure(.notInOrder) }
            guard entry.minutes % 30 == 0 else { return .failure(.notOnHalfHour(entry.minutes)) }
            guard entry.milliunits > 0 else { return .failure(.zeroOrNegativeRate(entry.minutes)) }
            let value = rate(entry)
            guard entry.milliunits <= milliunits(maxBasal) else { return .failure(.aboveMaxBasal(rate: value, maxBasal: maxBasal)) }
            // The pump's rates come from Double (0.85 → 0.8499…): compare in
            // milliunits and store the pump's own value, like the basal editor.
            guard let pumpRate = supportedRates.first(where: { milliunits($0) == entry.milliunits }) else {
                return .failure(.notSupportedByPump(value))
            }
            result.append(BasalProfileEntry(start: startText(entry.minutes), minutes: entry.minutes, rate: pumpRate))
            previous = entry.minutes
        }
        return .success(result)
    }

    /// Fingerprint of a basal schedule: "0:850;360:1100;…" hashed with SHA-256,
    /// first 16 hex characters. LoopFollow computes the same from the profile
    /// Trio uploaded to Nightscout.
    static func fingerprint(_ entries: [Entry]) -> String {
        let canonical = entries
            .sorted { $0.minutes < $1.minutes }
            .map { "\($0.minutes):\($0.milliunits)" }
            .joined(separator: ";")
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.map { String(format: "%02x", $0) }.joined().prefix(16).lowercased()
    }

    /// Trio's stored basal profile in the command's format.
    static func entries(from profile: [BasalProfileEntry]) -> [Entry] {
        profile.map { Entry(minutes: $0.minutes, milliunits: milliunits($0.rate)) }
    }

    static func milliunits(_ rate: Decimal) -> Int {
        var value = rate * 1000
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 0, .plain)
        return NSDecimalNumber(decimal: rounded).intValue
    }

    /// Units per day of a schedule.
    static func totalPerDay(_ entries: [Entry]) -> Decimal {
        let sorted = entries.sorted { $0.minutes < $1.minutes }
        var total: Decimal = 0
        for (index, entry) in sorted.enumerated() {
            let end = index + 1 < sorted.count ? sorted[index + 1].minutes : 24 * 60
            total += rate(entry) * Decimal(end - entry.minutes) / 60
        }
        return total
    }

    static func startText(_ minutes: Int) -> String {
        String(format: "%02d:%02d:00", minutes / 60, minutes % 60)
    }

    static func timeText(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    static func rateText(_ rate: Decimal) -> String {
        String(format: "%.2f", NSDecimalNumber(decimal: rate).doubleValue)
    }

    /// Start of the Nightscout note sent when basal rates are saved. LoopFollow
    /// (test branch) shows it as a "Basal rate change" dot and knows that the
    /// pump's brief suspend/resume around it is no insulin suspend.
    static let changeNotePrefix = "Basal rate change"
    /// Rows listed in the note; more are shortened to "…".
    static let changeNoteRows = 6

    /// "Basal rate change (Trio): 00:00 0.80 · 06:00 1.00 U/h · 21.60 U/day"
    static func changeNote(_ entries: [Entry], source: String) -> String {
        let sorted = entries.sorted { $0.minutes < $1.minutes }
        var rows = sorted.prefix(changeNoteRows).map { "\(timeText($0.minutes)) \(rateText(rate($0)))" }
        if sorted.count > changeNoteRows { rows.append("…") }
        return "\(changeNotePrefix) (\(source)): \(rows.joined(separator: " · ")) U/h · \(rateText(totalPerDay(sorted))) U/day"
    }

    /// Short summary for the confirmation, e.g. "4 rates, 14.85 U/day".
    static func summary(_ entries: [Entry]) -> String {
        "\(entries.count) rate\(entries.count == 1 ? "" : "s"), \(rateText(totalPerDay(entries))) U/day"
    }
}

extension TrioRemoteControl {
    enum RemoteBasalError: LocalizedError {
        case pump(Error)
        var errorDescription: String? {
            switch self {
            case let .pump(error): return "the pump did not accept the basal rates (\(error.localizedDescription))"
            }
        }
    }

    @MainActor func handleSetBasalScheduleCommand(_ payload: CommandPayload) async {
        guard RemoteBasalSchedule.isAllowed() else {
            await logError(
                "Command rejected: basal rate changes from LoopFollow are switched off in Trio (Settings → Services → Remote Control).",
                payload: payload
            )
            return
        }
        guard let sent = payload.basalSchedule else {
            await logError("Command rejected: no basal rates in the command.", payload: payload)
            return
        }
        guard let storage = TrioApp.resolver.resolve(FileStorage.self),
              let pump = TrioApp.resolver.resolve(APSManager.self)?.pumpManager
        else {
            await logError("Command rejected: no pump connected.", payload: payload)
            return
        }

        let current = storage.retrieve(OpenAPS.Settings.basalProfile, as: [BasalProfileEntry].self) ?? []
        let currentEntries = RemoteBasalSchedule.entries(from: current)
        guard let fingerprint = payload.basalFingerprint,
              fingerprint == RemoteBasalSchedule.fingerprint(currentEntries)
        else {
            await logError(
                "Command rejected: the basal rates in Trio have changed since LoopFollow loaded them. Reload them in LoopFollow and try again.",
                payload: payload
            )
            return
        }

        let supported = pump.supportedBasalRates.filter { $0 > 0 }.map { Decimal($0) }
        let maxBasal = settings.pumpSettings.maxBasal
        let profile: [BasalProfileEntry]
        switch RemoteBasalSchedule.validate(sent, supportedRates: supported, maxBasal: maxBasal) {
        case let .success(valid): profile = valid
        case let .failure(error):
            await logError("Command rejected: \(error.localizedDescription).", payload: payload)
            return
        }

        if RemoteBasalSchedule.entries(from: profile) == currentEntries {
            await logSuccess(
                "Remote basal schedule unchanged. \(payload.humanReadableDescription())",
                payload: payload,
                customNotificationMessage: "Basal rates unchanged (\(RemoteBasalSchedule.summary(sent)))"
            )
            return
        }

        // Through Trio's profile manager (Trio 1.1.0): the active profile keeps the
        // same values as the live settings, so a profile switch does not undo this.
        do {
            try await saveLiveTherapySettings(writesBasalSchedule: true) { [self] in
                try await syncBasalSchedule(profile, pump: pump)
                storage.save(profile, as: OpenAPS.Settings.basalProfile)
            }
        } catch let profileError as TherapyProfileError {
            await logError("Command rejected: \(profileError.localizedDescription)", payload: payload)
            return
        } catch {
            await logError("Command failed: \(RemoteBasalError.pump(error).localizedDescription).", payload: payload)
            return
        }

        if let broadcaster = TrioApp.resolver.resolve(Broadcaster.self) {
            broadcaster.notify(BasalProfileObserver.self, on: .main) {
                $0.basalProfileDidChange(profile)
            }
        }
        let summary = RemoteBasalSchedule.summary(sent)
        debug(.remote, "Basal rates changed from LoopFollow: \(summary)")
        notifyOnPhone(summary)
        let changeNote = RemoteBasalSchedule.changeNote(sent, source: "LoopFollow")
        Task.detached(priority: .low) { [nightscoutManager] in
            await nightscoutManager?.uploadNoteTreatment(note: changeNote)
            try? await nightscoutManager?.uploadProfiles()
        }
        if let tidepool = TrioApp.resolver.resolve(TidepoolManager.self) {
            Task.detached(priority: .low) { await tidepool.uploadSettings() }
        }

        await logSuccess(
            "Remote command processed successfully. \(payload.humanReadableDescription())",
            payload: payload,
            customNotificationMessage: "Basal rates saved: \(summary)"
        )
    }

    private func syncBasalSchedule(_ profile: [BasalProfileEntry], pump: PumpManager) async throws {
        let items = profile.map {
            RepeatingScheduleValue(startTime: TimeInterval($0.minutes * 60), value: NSDecimalNumber(decimal: $0.rate).doubleValue)
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            pump.syncBasalRateSchedule(items: items) { result in
                switch result {
                case .success: continuation.resume()
                case let .failure(error): continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Fork (libre-1min-display): writes the live therapy settings (basal rates,
    /// ISF, carb ratios, targets) through Trio's therapy profile manager, like
    /// Trio's own editors, so the active profile is updated with them.
    func saveLiveTherapySettings(
        writesBasalSchedule: Bool,
        write: @escaping @Sendable() async throws -> Void
    ) async throws {
        guard let manager = TrioApp.resolver.resolve(TherapyProfileManager.self) else {
            try await write()
            return
        }
        let active = manager.activeProfile()
        try await manager.saveLiveSettings(
            expectedActiveName: active.name,
            expectedFingerprint: active.fingerprint(units: .mgdL),
            writesBasalSchedule: writesBasalSchedule,
            write: write
        )
    }

    private func notifyOnPhone(_ summary: String) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Basal rates changed from LoopFollow")
        content.body = summary
        content.sound = .default
        let request = UNNotificationRequest(identifier: "remote-basal-\(Date().timeIntervalSince1970)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

/// Fork feature: the switches in Settings → Services → Remote Control.
struct RemoteBasalSettingsSection: View {
    @State private var allowed = RemoteBasalSchedule.isAllowed()
    @State private var algorithmAllowed = RemoteAlgorithmSettings.isAllowed()

    var body: some View {
        Section {
            Toggle("Allow basic therapy changes from LoopFollow", isOn: $allowed)
                .onChange(of: allowed) { _, value in RemoteBasalSchedule.setAllowed(value) }
            Toggle("Allow algorithm setting changes from LoopFollow", isOn: $algorithmAllowed)
                .onChange(of: algorithmAllowed) { _, value in RemoteAlgorithmSettings.setAllowed(value) }
        } header: {
            Text("Therapy Settings from LoopFollow (test branch)")
        } footer: {
            Text(
                "Both off by default. Basic therapy (Settings → Therapy: Basal Rates, Insulin Sensitivities, Carb Ratios, Glucose Targets; not Units and Limits): checked like Trio's own editors (00:00 start, half-hour steps, their ranges; basal rates the pump supports, never above Max Basal); basal rates are sent to the pump first. Algorithm settings (Settings → Algorithm): only within the ranges and steps of Trio's own screens; a changed DIA goes to the pump first. Trio only accepts changes made from its current values and shows a notification here for every change."
            )
        }
        .listRowBackground(Color.chart)
    }
}
