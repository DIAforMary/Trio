import CryptoKit
import Foundation
import HealthKit
import LoopKit
import UserNotifications

/// Fork feature (branch `libre-1min-display`): the settings of Settings →
/// Algorithm (Autosens, SMB, Dynamic Settings, Target Behavior, Additionals)
/// can be changed from the LoopFollow test branch with the remote command
/// `set_algorithm_settings`. Protected like every remote command and in
/// addition:
///
/// - switched off by default ("Allow algorithm setting changes from
///   LoopFollow" in Settings → Services → Remote Control);
/// - only the settings listed here, each within the range and steps of Trio's
///   own setting screens (`PickerSettingsProvider`);
/// - only applied if Trio's current algorithm settings are the ones LoopFollow
///   showed (fingerprint), so an old command never overwrites newer settings;
/// - all-or-nothing: one invalid value rejects the whole command;
/// - a changed DIA is sent to the pump first, like in Trio's screen;
/// - shown on the Trio phone as a notification.
///
/// LoopFollow reads the current values and the fingerprint from the profile
/// Trio uploads to Nightscout (`trioAlgorithmSettings`,
/// `trioAlgorithmFingerprint`). Original Trio does not know the command.
enum RemoteAlgorithmSettings {
    enum Kind {
        case bool(WritableKeyPath<Preferences, Bool>)
        case decimal(WritableKeyPath<Preferences, Decimal>, KeyPath<DecimalPickerSettings, PickerSetting>)
        /// Duration of insulin action (pump settings, synced with the pump).
        case dia
    }

    struct Setting {
        let key: String
        let kind: Kind
    }

    /// Every remotely changeable setting, keyed like Trio's `Preferences`.
    static let all: [Setting] = [
        // Autosens
        Setting(key: "autosensMax", kind: .decimal(\.autosensMax, \.autosensMax)),
        Setting(key: "autosensMin", kind: .decimal(\.autosensMin, \.autosensMin)),
        Setting(key: "rewindResetsAutosens", kind: .bool(\.rewindResetsAutosens)),
        // Super Micro Bolus (SMB)
        Setting(key: "enableSMBAlways", kind: .bool(\.enableSMBAlways)),
        Setting(key: "enableSMBWithCOB", kind: .bool(\.enableSMBWithCOB)),
        Setting(key: "enableSMBWithTemptarget", kind: .bool(\.enableSMBWithTemptarget)),
        Setting(key: "enableSMBAfterCarbs", kind: .bool(\.enableSMBAfterCarbs)),
        Setting(key: "allowSMBWithHighTemptarget", kind: .bool(\.allowSMBWithHighTemptarget)),
        Setting(key: "enableSMB_high_bg", kind: .bool(\.enableSMB_high_bg)),
        Setting(key: "enableSMB_high_bg_target", kind: .decimal(\.enableSMB_high_bg_target, \.enableSMB_high_bg_target)),
        Setting(key: "maxSMBBasalMinutes", kind: .decimal(\.maxSMBBasalMinutes, \.maxSMBBasalMinutes)),
        Setting(key: "maxUAMSMBBasalMinutes", kind: .decimal(\.maxUAMSMBBasalMinutes, \.maxUAMSMBBasalMinutes)),
        Setting(key: "maxDeltaBGthreshold", kind: .decimal(\.maxDeltaBGthreshold, \.maxDeltaBGthreshold)),
        Setting(key: "bolusIncrement", kind: .decimal(\.bolusIncrement, \.bolusIncrement)),
        Setting(key: "enableUAM", kind: .bool(\.enableUAM)),
        // Dynamic Settings
        Setting(key: "useNewFormula", kind: .bool(\.useNewFormula)),
        Setting(key: "sigmoid", kind: .bool(\.sigmoid)),
        Setting(key: "adjustmentFactor", kind: .decimal(\.adjustmentFactor, \.adjustmentFactor)),
        Setting(key: "adjustmentFactorSigmoid", kind: .decimal(\.adjustmentFactorSigmoid, \.adjustmentFactorSigmoid)),
        Setting(key: "weightPercentage", kind: .decimal(\.weightPercentage, \.weightPercentage)),
        Setting(key: "tddAdjBasal", kind: .bool(\.tddAdjBasal)),
        // Target Behavior
        Setting(key: "highTemptargetRaisesSensitivity", kind: .bool(\.highTemptargetRaisesSensitivity)),
        Setting(key: "lowTemptargetLowersSensitivity", kind: .bool(\.lowTemptargetLowersSensitivity)),
        Setting(key: "sensitivityRaisesTarget", kind: .bool(\.sensitivityRaisesTarget)),
        Setting(key: "resistanceLowersTarget", kind: .bool(\.resistanceLowersTarget)),
        Setting(key: "halfBasalExerciseTarget", kind: .decimal(\.halfBasalExerciseTarget, \.halfBasalExerciseTarget)),
        // Additionals
        Setting(key: "maxDailySafetyMultiplier", kind: .decimal(\.maxDailySafetyMultiplier, \.maxDailySafetyMultiplier)),
        Setting(key: "currentBasalSafetyMultiplier", kind: .decimal(\.currentBasalSafetyMultiplier, \.currentBasalSafetyMultiplier)),
        Setting(key: "useCustomPeakTime", kind: .bool(\.useCustomPeakTime)),
        Setting(key: "insulinPeakTime", kind: .decimal(\.insulinPeakTime, \.insulinPeakTime)),
        Setting(key: "dia", kind: .dia),
        Setting(key: "skipNeutralTemps", kind: .bool(\.skipNeutralTemps)),
        Setting(key: "unsuspendIfNoTemp", kind: .bool(\.unsuspendIfNoTemp)),
        Setting(key: "smbDeliveryRatio", kind: .decimal(\.smbDeliveryRatio, \.smbDeliveryRatio)),
        Setting(key: "smbInterval", kind: .decimal(\.smbInterval, \.smbInterval)),
        Setting(key: "min5mCarbimpact", kind: .decimal(\.min5mCarbimpact, \.min5mCarbimpact)),
        Setting(key: "remainingCarbsFraction", kind: .decimal(\.remainingCarbsFraction, \.remainingCarbsFraction)),
        Setting(key: "remainingCarbsCap", kind: .decimal(\.remainingCarbsCap, \.remainingCarbsCap)),
        Setting(key: "noisyCGMTargetMultiplier", kind: .decimal(\.noisyCGMTargetMultiplier, \.noisyCGMTargetMultiplier))
    ]

    static let allowKey = "TrioRemoteControl.allowRemoteAlgorithmSettings"
    static let uploadedFingerprintKey = "TrioRemoteControl.uploadedAlgorithmFingerprint"

    static func isAllowed(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: allowKey)
    }

    static func setAllowed(_ allowed: Bool, _ defaults: UserDefaults = .standard) {
        defaults.set(allowed, forKey: allowKey)
    }

    static func setting(_ key: String) -> Setting? {
        all.first { $0.key == key }
    }

    enum ValidationError: Error, Equatable, LocalizedError {
        case empty
        case unknownSetting(String)
        case notABool(String)
        case notANumber(String)
        case outOfRange(key: String, value: Decimal, min: Decimal, max: Decimal)
        case notOnStep(key: String, value: Decimal, step: Decimal)

        var errorDescription: String? {
            switch self {
            case .empty: return "no settings sent"
            case let .unknownSetting(key): return "\(key) cannot be changed remotely"
            case let .notABool(key): return "\(key) must be on or off"
            case let .notANumber(key): return "\(key) must be a number"
            case let .outOfRange(key, value, min, max):
                return "\(key) \(RemoteAlgorithmSettings.text(value)) is outside \(RemoteAlgorithmSettings.text(min)) … \(RemoteAlgorithmSettings.text(max))"
            case let .notOnStep(key, value, step):
                return "\(key) \(RemoteAlgorithmSettings.text(value)) is not in steps of \(RemoteAlgorithmSettings.text(step))"
            }
        }
    }

    /// A checked change, ready to apply.
    enum Change: Equatable {
        case bool(key: String, value: Bool)
        case decimal(key: String, value: Decimal)
        case dia(Decimal)

        var key: String {
            switch self {
            case let .bool(key, _),
                 let .decimal(key, _): return key
            case .dia: return "dia"
            }
        }
    }

    /// Checks the sent values: known setting, right type, Trio's range and steps.
    static func validate(
        _ values: [String: String],
        pickers: DecimalPickerSettings = PickerSettingsProvider.shared.settings
    ) -> Result<[Change], ValidationError> {
        guard !values.isEmpty else { return .failure(.empty) }
        var changes: [Change] = []
        for key in values.keys.sorted() {
            let raw = values[key]!.trimmingCharacters(in: .whitespaces)
            guard let setting = setting(key) else { return .failure(.unknownSetting(key)) }
            switch setting.kind {
            case .bool:
                guard raw == "true" || raw == "false" else { return .failure(.notABool(key)) }
                changes.append(.bool(key: key, value: raw == "true"))
            case let .decimal(_, pickerPath):
                switch checkedDecimal(key: key, raw: raw, picker: pickers[keyPath: pickerPath]) {
                case let .success(value): changes.append(.decimal(key: key, value: value))
                case let .failure(error): return .failure(error)
                }
            case .dia:
                switch checkedDecimal(key: key, raw: raw, picker: pickers.dia) {
                case let .success(value): changes.append(.dia(value))
                case let .failure(error): return .failure(error)
                }
            }
        }
        return .success(changes)
    }

    private static func checkedDecimal(key: String, raw: String, picker: PickerSetting) -> Result<Decimal, ValidationError> {
        guard let value = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")) else {
            return .failure(.notANumber(key))
        }
        guard value >= picker.min, value <= picker.max else {
            return .failure(.outOfRange(key: key, value: value, min: picker.min, max: picker.max))
        }
        // On Trio's picker grid: (value - min) / step is a whole number.
        let steps = (value - picker.min) / picker.step
        var rounded = Decimal()
        var copy = steps
        NSDecimalRound(&rounded, &copy, 0, .plain)
        guard abs(NSDecimalNumber(decimal: steps - rounded).doubleValue) < 0.0001 else {
            return .failure(.notOnStep(key: key, value: value, step: picker.step))
        }
        return .success(value)
    }

    /// Applies the checked changes to a copy of the preferences (DIA is
    /// applied separately, because it goes to the pump).
    static func applying(_ changes: [Change], to preferences: Preferences) -> Preferences {
        var result = preferences
        for change in changes {
            guard let setting = setting(change.key) else { continue }
            switch (change, setting.kind) {
            case let (.bool(_, value), .bool(path)): result[keyPath: path] = value
            case let (.decimal(_, value), .decimal(path, _)): result[keyPath: path] = value
            default: break
            }
        }
        return result
    }

    /// Current values of all settings as text (`"1.2"`, `"true"`).
    static func currentValues(preferences: Preferences, dia: Decimal) -> [String: String] {
        var result: [String: String] = [:]
        for setting in all {
            switch setting.kind {
            case let .bool(path): result[setting.key] = preferences[keyPath: path] ? "true" : "false"
            case let .decimal(path, _): result[setting.key] = text(preferences[keyPath: path])
            case .dia: result[setting.key] = text(dia)
            }
        }
        return result
    }

    /// Canonical number text: at most 3 decimals, no trailing zeros ("1.2", "30", "0.35").
    static func text(_ value: Decimal) -> String {
        var rounded = Decimal()
        var copy = value
        NSDecimalRound(&rounded, &copy, 3, .plain)
        return NSDecimalNumber(decimal: rounded).stringValue
    }

    /// Fingerprint of all current values: "key=value;…" (sorted) hashed with
    /// SHA-256, first 16 hex characters.
    static func fingerprint(_ values: [String: String]) -> String {
        let canonical = values.keys.sorted().map { "\($0)=\(values[$0]!)" }.joined(separator: ";")
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    /// Only the settings whose value really changes.
    static func effectiveChanges(_ changes: [Change], current: [String: String]) -> [Change] {
        changes.filter { change in
            switch change {
            case let .bool(key, value): return current[key] != (value ? "true" : "false")
            case let .decimal(key, value): return current[key] != text(value)
            case let .dia(value): return current["dia"] != text(value)
            }
        }
    }

    static func summary(_ changes: [Change]) -> String {
        let parts = changes.map { change -> String in
            switch change {
            case let .bool(key, value): return "\(key) \(value ? "on" : "off")"
            case let .decimal(key, value): return "\(key) \(text(value))"
            case let .dia(value): return "DIA \(text(value)) h"
            }
        }
        return parts.joined(separator: ", ")
    }

    /// Current values and fingerprint, for the Nightscout profile upload.
    static func currentSnapshot() -> (values: [String: String], fingerprint: String)? {
        guard let settings = TrioApp.resolver.resolve(SettingsManager.self) else { return nil }
        let values = currentValues(preferences: settings.preferences, dia: settings.pumpSettings.insulinActionCurve)
        return (values, fingerprint(values))
    }

    /// Called on Trio's heartbeat: uploads the profile again when the algorithm
    /// settings changed in Trio since the last upload, so LoopFollow always
    /// sees the current values.
    static func uploadIfChanged() async {
        let autoSuspend = await MainActor.run { InsulinPauseManager.shared.autoSettings }
        guard let snapshot = currentSnapshot(),
              UserDefaults.standard.string(forKey: uploadedFingerprintKey)
              != uploadKey(algorithmFingerprint: snapshot.fingerprint, autoSuspend: autoSuspend),
              let nightscout = TrioApp.resolver.resolve(NightscoutManager.self)
        else { return }
        do {
            try await nightscout.uploadProfiles()
        } catch {
            debug(.nightscout, "Algorithm settings upload failed: \(error)")
        }
    }

    /// What a profile upload contained: the algorithm fingerprint plus the
    /// automatic insulin suspend's on/off, limit and limit schedule
    /// ("…|auto=1:80", "…|auto=1:80:0=75,360=85"), so a change of any of
    /// them uploads the profile again.
    static func uploadKey(algorithmFingerprint: String, autoSuspend: AutoInsulinPause.Settings) -> String {
        var key = "\(algorithmFingerprint)|auto=\(autoSuspend.enabled ? 1 : 0):\(autoSuspend.thresholdMgdl)"
        if let schedule = autoSuspend.thresholdSchedule, !schedule.isEmpty {
            key += ":" + schedule.map { "\($0.minutes)=\($0.mgdl)" }.joined(separator: ",")
        }
        return key
    }

    /// Remembers what the last profile upload contained.
    static func didUpload(fingerprint: String) {
        UserDefaults.standard.set(fingerprint, forKey: uploadedFingerprintKey)
    }
}

extension TrioRemoteControl {
    @MainActor func handleSetAlgorithmSettingsCommand(_ payload: CommandPayload) async {
        guard RemoteAlgorithmSettings.isAllowed() else {
            await logError(
                "Command rejected: algorithm setting changes from LoopFollow are switched off in Trio (Settings → Services → Remote Control).",
                payload: payload
            )
            return
        }
        guard let sent = payload.algorithmSettings else {
            await logError("Command rejected: no settings in the command.", payload: payload)
            return
        }
        let current = RemoteAlgorithmSettings.currentValues(
            preferences: settings.preferences,
            dia: settings.pumpSettings.insulinActionCurve
        )
        guard let fingerprint = payload.algorithmFingerprint, fingerprint == RemoteAlgorithmSettings.fingerprint(current) else {
            await logError(
                "Command rejected: the algorithm settings in Trio have changed since LoopFollow loaded them. Reload them in LoopFollow and try again.",
                payload: payload
            )
            return
        }
        let changes: [RemoteAlgorithmSettings.Change]
        switch RemoteAlgorithmSettings.validate(sent) {
        case let .success(valid): changes = RemoteAlgorithmSettings.effectiveChanges(valid, current: current)
        case let .failure(error):
            await logError("Command rejected: \(error.localizedDescription).", payload: payload)
            return
        }
        guard !changes.isEmpty else {
            await logSuccess(
                "Remote algorithm settings unchanged. \(payload.humanReadableDescription())",
                payload: payload,
                customNotificationMessage: "Algorithm settings unchanged"
            )
            return
        }

        // DIA goes to the pump first (with the unchanged delivery limits); if
        // that fails nothing is changed.
        for case let .dia(newDIA) in changes {
            do {
                try await saveDIA(newDIA)
            } catch {
                await logError("Command failed: the pump did not accept the new DIA (\(error.localizedDescription)).", payload: payload)
                return
            }
        }
        settings.preferences = RemoteAlgorithmSettings.applying(changes, to: settings.preferences)

        let summary = RemoteAlgorithmSettings.summary(changes)
        debug(.remoteControl, "Algorithm settings changed from LoopFollow: \(summary)")
        notifyAlgorithmChangeOnPhone(summary)
        Task.detached(priority: .low) { [nightscoutManager] in
            try? await nightscoutManager?.uploadProfiles()
        }
        if let tidepool = TrioApp.resolver.resolve(TidepoolManager.self) {
            Task.detached(priority: .low) { await tidepool.uploadSettings() }
        }
        await logSuccess(
            "Remote command processed successfully. \(payload.humanReadableDescription())",
            payload: payload,
            customNotificationMessage: "Algorithm settings saved: \(summary)"
        )
    }

    /// Like Trio's Additionals screen: DIA is saved with the pump settings
    /// after the delivery limits were synced with the pump.
    private func saveDIA(_ dia: Decimal) async throws {
        guard let storage = TrioApp.resolver.resolve(FileStorage.self) else { return }
        let current = settings.pumpSettings
        func save(_ pumpSettings: PumpSettings) {
            storage.save(pumpSettings, as: OpenAPS.Settings.settings)
            TrioApp.resolver.resolve(Broadcaster.self)?.notify(PumpSettingsObserver.self, on: .main) {
                $0.pumpSettingsDidChange(pumpSettings)
            }
        }
        guard let pump = TrioApp.resolver.resolve(APSManager.self)?.pumpManager else {
            save(PumpSettings(insulinActionCurve: dia, maxBolus: current.maxBolus, maxBasal: current.maxBasal))
            return
        }
        let limits = DeliveryLimits(
            maximumBasalRate: HKQuantity(unit: .internationalUnitsPerHour, doubleValue: Double(current.maxBasal)),
            maximumBolus: HKQuantity(unit: .internationalUnit(), doubleValue: Double(current.maxBolus))
        )
        let actual: DeliveryLimits = try await withCheckedThrowingContinuation { continuation in
            pump.syncDeliveryLimits(limits: limits) { result in
                switch result {
                case let .success(actual): continuation.resume(returning: actual)
                case let .failure(error): continuation.resume(throwing: error)
                }
            }
        }
        save(PumpSettings(
            insulinActionCurve: dia,
            maxBolus: Decimal(actual.maximumBolus?.doubleValue(for: .internationalUnit()) ?? Double(current.maxBolus)),
            maxBasal: Decimal(actual.maximumBasalRate?.doubleValue(for: .internationalUnitsPerHour) ?? Double(current.maxBasal))
        ))
    }

    private func notifyAlgorithmChangeOnPhone(_ summary: String) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Algorithm settings changed from LoopFollow")
        content.body = summary
        content.sound = .default
        let request = UNNotificationRequest(identifier: "remote-algorithm-\(Date().timeIntervalSince1970)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
