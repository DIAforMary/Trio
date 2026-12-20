import CryptoKit
import Foundation
import UserNotifications

/// Fork feature (branch `libre-1min-display`): Insulin Sensitivities, Carb
/// Ratios and Glucose Targets (Settings → Therapy) can be changed from the
/// LoopFollow test branch with the remote command `set_therapy_schedule`,
/// next to the basal rates (`set_basal_schedule`). Units and Limits stay
/// local only.
///
/// - Same switch as the basal rates: "Allow basic therapy changes from
///   LoopFollow" (Settings → Services → Remote Control), off by default.
/// - Same rules as Trio's editors: first entry at 00:00, half-hour steps,
///   values within the editor's range and steps (ISF 9–540 mg/dL, carb ratio
///   1.0–50.0 g/U in 0.1 steps, target 72–180 mg/dL; one target, low = high).
/// - Only applied if Trio's current schedule is the one LoopFollow edited
///   (fingerprint), all-or-nothing, notification on the Trio phone.
/// - Trio uploads the schedules (always mg/dL) and their fingerprints with its
///   Nightscout profile (`trioTherapySchedules`, `trioTherapyFingerprints`),
///   so LoopFollow edits exactly what Trio stores, independent of units.
enum RemoteTherapySchedule {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case isf
        case carbRatio
        case target

        var title: String {
            switch self {
            case .isf: return "Insulin Sensitivities"
            case .carbRatio: return "Carb Ratios"
            case .target: return "Glucose Targets"
            }
        }

        /// Range and steps of Trio's editor (glucose in mg/dL).
        var range: (min: Decimal, max: Decimal, step: Decimal) {
            switch self {
            case .isf: return (9, 540, 1)
            case .carbRatio: return (1, 50, Decimal(string: "0.1")!)
            case .target: return (72, 180, 1)
            }
        }

        var unit: String {
            switch self {
            case .isf: return "mg/dL/U"
            case .carbRatio: return "g/U"
            case .target: return "mg/dL"
            }
        }
    }

    /// One entry: start in minutes after midnight, value as canonical text
    /// ("50", "12.5"), always mg/dL for glucose.
    struct Entry: Codable, Equatable, Sendable {
        let minutes: Int
        let value: String
    }

    static let maximumEntries = 48

    enum ValidationError: Error, Equatable, LocalizedError {
        case empty
        case tooManyEntries(Int)
        case firstNotMidnight
        case notInOrder
        case notOnHalfHour(Int)
        case outOfDay(Int)
        case notANumber(Int)
        case outOfRange(minutes: Int, value: Decimal, min: Decimal, max: Decimal)
        case notOnStep(minutes: Int, value: Decimal, step: Decimal)

        var errorDescription: String? {
            switch self {
            case .empty: return "no entries sent"
            case let .tooManyEntries(count): return "too many entries (\(count), max. \(RemoteTherapySchedule.maximumEntries))"
            case .firstNotMidnight: return "the first entry must start at 00:00"
            case .notInOrder: return "start times must be in order without duplicates"
            case let .notOnHalfHour(minutes): return "start time \(RemoteBasalSchedule.timeText(minutes)) is not on a full or half hour"
            case let .outOfDay(minutes): return "start time \(minutes) min is outside the day"
            case let .notANumber(minutes): return "value at \(RemoteBasalSchedule.timeText(minutes)) is not a number"
            case let .outOfRange(minutes, value, min, max):
                return "value \(RemoteAlgorithmSettings.text(value)) at \(RemoteBasalSchedule.timeText(minutes)) is outside \(RemoteAlgorithmSettings.text(min)) … \(RemoteAlgorithmSettings.text(max))"
            case let .notOnStep(minutes, value, step):
                return "value \(RemoteAlgorithmSettings.text(value)) at \(RemoteBasalSchedule.timeText(minutes)) is not in steps of \(RemoteAlgorithmSettings.text(step))"
            }
        }
    }

    /// Same switch as the basal rates.
    static func isAllowed(_ defaults: UserDefaults = .standard) -> Bool {
        RemoteBasalSchedule.isAllowed(defaults)
    }

    /// Checks entries with the rules of Trio's editor for this schedule.
    static func validate(_ entries: [Entry], kind: Kind) -> Result<[(minutes: Int, value: Decimal)], ValidationError> {
        guard !entries.isEmpty else { return .failure(.empty) }
        guard entries.count <= maximumEntries else { return .failure(.tooManyEntries(entries.count)) }
        guard entries[0].minutes == 0 else { return .failure(.firstNotMidnight) }
        let range = kind.range
        var previous = -1
        var result: [(minutes: Int, value: Decimal)] = []
        for entry in entries {
            guard entry.minutes >= 0, entry.minutes < 24 * 60 else { return .failure(.outOfDay(entry.minutes)) }
            guard entry.minutes > previous else { return .failure(.notInOrder) }
            guard entry.minutes % 30 == 0 else { return .failure(.notOnHalfHour(entry.minutes)) }
            guard let value = Decimal(string: entry.value, locale: Locale(identifier: "en_US_POSIX")) else {
                return .failure(.notANumber(entry.minutes))
            }
            guard value >= range.min, value <= range.max else {
                return .failure(.outOfRange(minutes: entry.minutes, value: value, min: range.min, max: range.max))
            }
            let steps = (value - range.min) / range.step
            var rounded = Decimal()
            var copy = steps
            NSDecimalRound(&rounded, &copy, 0, .plain)
            guard abs(NSDecimalNumber(decimal: steps - rounded).doubleValue) < 0.0001 else {
                return .failure(.notOnStep(minutes: entry.minutes, value: value, step: range.step))
            }
            result.append((entry.minutes, value))
            previous = entry.minutes
        }
        return .success(result)
    }

    /// "isf|0:50;360:45" hashed with SHA-256, first 16 hex characters.
    static func fingerprint(_ entries: [Entry], kind: Kind) -> String {
        let canonical = kind.rawValue + "|" + entries
            .sorted { $0.minutes < $1.minutes }
            .map { "\($0.minutes):\($0.value)" }
            .joined(separator: ";")
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    // MARK: Conversion from and to Trio's storage

    static func entries(from sensitivities: InsulinSensitivities) -> [Entry] {
        sensitivities.sensitivities
            .map { Entry(minutes: $0.offset, value: RemoteAlgorithmSettings.text(mgdl($0.sensitivity, units: sensitivities.units))) }
            .sorted { $0.minutes < $1.minutes }
    }

    static func entries(from ratios: CarbRatios) -> [Entry] {
        ratios.schedule
            .map { Entry(minutes: $0.offset, value: RemoteAlgorithmSettings.text($0.ratio)) }
            .sorted { $0.minutes < $1.minutes }
    }

    static func entries(from targets: BGTargets) -> [Entry] {
        targets.targets
            .map { Entry(minutes: $0.offset, value: RemoteAlgorithmSettings.text(mgdl($0.low, units: targets.units))) }
            .sorted { $0.minutes < $1.minutes }
    }

    /// Trio stores mg/dL; an old file in mmol/L is converted.
    private static func mgdl(_ value: Decimal, units: GlucoseUnits) -> Decimal {
        units == .mmolL ? value.asMgdL : value
    }

    static func startText(_ minutes: Int) -> String {
        RemoteBasalSchedule.startText(minutes)
    }

    static func sensitivities(_ values: [(minutes: Int, value: Decimal)]) -> InsulinSensitivities {
        InsulinSensitivities(
            units: .mgdL,
            userPreferredUnits: .mgdL,
            sensitivities: values.map { InsulinSensitivityEntry(sensitivity: $0.value, offset: $0.minutes, start: startText($0.minutes)) }
        )
    }

    static func carbRatios(_ values: [(minutes: Int, value: Decimal)]) -> CarbRatios {
        CarbRatios(units: .grams, schedule: values.map { CarbRatioEntry(start: startText($0.minutes), offset: $0.minutes, ratio: $0.value) })
    }

    static func targets(_ values: [(minutes: Int, value: Decimal)]) -> BGTargets {
        BGTargets(
            units: .mgdL,
            userPreferredUnits: .mgdL,
            targets: values.map { BGTargetEntry(low: $0.value, high: $0.value, start: startText($0.minutes), offset: $0.minutes) }
        )
    }

    /// Current schedules of Trio.
    static func currentEntries(_ kind: Kind, storage: FileStorage) -> [Entry] {
        switch kind {
        case .isf:
            return storage.retrieve(OpenAPS.Settings.insulinSensitivities, as: InsulinSensitivities.self).map(entries(from:)) ?? []
        case .carbRatio:
            return storage.retrieve(OpenAPS.Settings.carbRatios, as: CarbRatios.self).map(entries(from:)) ?? []
        case .target:
            return storage.retrieve(OpenAPS.Settings.bgTargets, as: BGTargets.self).map(entries(from:)) ?? []
        }
    }

    /// All schedules and fingerprints, for the Nightscout profile upload.
    static func currentSnapshot() -> (schedules: [String: [Entry]], fingerprints: [String: String])? {
        guard let storage = TrioApp.resolver.resolve(FileStorage.self) else { return nil }
        var schedules: [String: [Entry]] = [:]
        var fingerprints: [String: String] = [:]
        for kind in Kind.allCases {
            let entries = currentEntries(kind, storage: storage)
            schedules[kind.rawValue] = entries
            fingerprints[kind.rawValue] = fingerprint(entries, kind: kind)
        }
        return (schedules, fingerprints)
    }

    static func summary(_ values: [(minutes: Int, value: Decimal)], kind: Kind) -> String {
        "\(kind.title): \(values.count) entr\(values.count == 1 ? "y" : "ies") ("
            + values.map { "\(RemoteBasalSchedule.timeText($0.minutes)) \(RemoteAlgorithmSettings.text($0.value))" }.joined(separator: ", ")
            + " \(kind.unit))"
    }
}

extension TrioRemoteControl {
    @MainActor func handleSetTherapyScheduleCommand(_ payload: CommandPayload) async {
        guard RemoteTherapySchedule.isAllowed() else {
            await logError(
                "Command rejected: basic therapy changes from LoopFollow are switched off in Trio (Settings → Services → Remote Control).",
                payload: payload
            )
            return
        }
        guard let kind = payload.therapyScheduleKind, let sent = payload.therapySchedule else {
            await logError("Command rejected: no schedule in the command.", payload: payload)
            return
        }
        guard let storage = TrioApp.resolver.resolve(FileStorage.self) else {
            await logError("Command rejected: storage not available.", payload: payload)
            return
        }
        let current = RemoteTherapySchedule.currentEntries(kind, storage: storage)
        guard let fingerprint = payload.therapyFingerprint, fingerprint == RemoteTherapySchedule.fingerprint(current, kind: kind) else {
            await logError(
                "Command rejected: the \(kind.title.lowercased()) in Trio have changed since LoopFollow loaded them. Reload them in LoopFollow and try again.",
                payload: payload
            )
            return
        }
        let values: [(minutes: Int, value: Decimal)]
        switch RemoteTherapySchedule.validate(sent, kind: kind) {
        case let .success(valid): values = valid
        case let .failure(error):
            await logError("Command rejected: \(error.localizedDescription).", payload: payload)
            return
        }
        let summary = RemoteTherapySchedule.summary(values, kind: kind)
        let newEntries = values.map { RemoteTherapySchedule.Entry(minutes: $0.minutes, value: RemoteAlgorithmSettings.text($0.value)) }
        guard newEntries != current else {
            await logSuccess(
                "Remote \(kind.rawValue) schedule unchanged. \(payload.humanReadableDescription())",
                payload: payload,
                customNotificationMessage: "\(kind.title) unchanged"
            )
            return
        }

        // Through Trio's profile manager (Trio 1.1.0): the active profile keeps the
        // same values as the live settings, so a profile switch does not undo this.
        let broadcaster = TrioApp.resolver.resolve(Broadcaster.self)
        do {
            try await saveLiveTherapySettings(writesBasalSchedule: false) {
                switch kind {
                case .isf:
                    let profile = RemoteTherapySchedule.sensitivities(values)
                    storage.save(profile, as: OpenAPS.Settings.insulinSensitivities)
                    broadcaster?.notify(InsulinSensitivitiesObserver.self, on: .main) { $0.insulinSensitivitiesDidChange(profile) }
                case .carbRatio:
                    let profile = RemoteTherapySchedule.carbRatios(values)
                    storage.save(profile, as: OpenAPS.Settings.carbRatios)
                    broadcaster?.notify(CarbRatiosObserver.self, on: .main) { $0.carbRatiosDidChange(profile) }
                case .target:
                    let profile = RemoteTherapySchedule.targets(values)
                    storage.save(profile, as: OpenAPS.Settings.bgTargets)
                    broadcaster?.notify(BGTargetsObserver.self, on: .main) { $0.bgTargetsDidChange(profile) }
                }
            }
        } catch {
            await logError("Command rejected: \(error.localizedDescription)", payload: payload)
            return
        }

        debug(.remote, "Changed from LoopFollow: \(summary)")
        let content = UNMutableNotificationContent()
        content.title = String(localized: "\(kind.title) changed from LoopFollow")
        content.body = summary
        content.sound = .default
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "remote-therapy-\(Date().timeIntervalSince1970)", content: content, trigger: nil)
        )
        Task.detached(priority: .low) { [nightscoutManager] in
            try? await nightscoutManager?.uploadProfiles()
        }
        if let tidepool = TrioApp.resolver.resolve(TidepoolManager.self) {
            Task.detached(priority: .low) { await tidepool.uploadSettings() }
        }
        await logSuccess(
            "Remote command processed successfully. \(payload.humanReadableDescription())",
            payload: payload,
            customNotificationMessage: "\(kind.title) saved"
        )
    }
}
