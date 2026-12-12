import Foundation

struct EncryptedPushMessage: Decodable {
    let encryptedData: String

    enum CodingKeys: String, CodingKey {
        case encryptedData = "encrypted_data"
    }
}

struct CommandPayload: Decodable, Sendable {
    var user: String
    var commandType: TrioRemoteControl.CommandType
    var timestamp: TimeInterval
    var bolusAmount: Decimal?
    var target: Int?
    var duration: Int?
    var carbs: Int?
    var protein: Int?
    var fat: Int?
    var overrideName: String?
    var scheduledTime: TimeInterval?
    /// Fork (libre-1min-display): on/off for `set_auto_insulin_pause`.
    var enabled: Bool?
    /// Fork (libre-1min-display): glucose limit (mg/dL) for `set_auto_insulin_pause`.
    var autoThreshold: Int?
    /// Fork: limit by time of day for `set_auto_insulin_pause` (empty = remove it).
    var autoThresholdSchedule: [AutoInsulinPause.ThresholdEntry]?
    /// Fork (libre-1min-display): new basal rates for `set_basal_schedule`.
    var basalSchedule: [RemoteBasalSchedule.Entry]?
    /// Fork (libre-1min-display): fingerprint of the basal rates LoopFollow edited.
    var basalFingerprint: String?
    /// Fork (libre-1min-display): changed algorithm settings for `set_algorithm_settings`.
    var algorithmSettings: [String: String]?
    /// Fork (libre-1min-display): fingerprint of the algorithm settings LoopFollow showed.
    var algorithmFingerprint: String?
    /// Fork (libre-1min-display): ISF / carb ratio / target schedule for `set_therapy_schedule`.
    var therapyScheduleKind: RemoteTherapySchedule.Kind?
    var therapySchedule: [RemoteTherapySchedule.Entry]?
    var therapyFingerprint: String?
    /// Fork (libre-1min-display): meal name typed in LoopFollow for `meal`.
    var mealName: String?
    var returnNotification: ReturnNotificationInfo?

    struct ReturnNotificationInfo: Decodable, Sendable {
        let productionEnvironment: Bool
        let deviceToken: String
        let bundleId: String
        let teamId: String
        let keyId: String
        let apnsKey: String

        enum CodingKeys: String, CodingKey {
            case productionEnvironment = "production_environment"
            case deviceToken = "device_token"
            case bundleId = "bundle_id"
            case teamId = "team_id"
            case keyId = "key_id"
            case apnsKey = "apns_key"
        }
    }

    enum CodingKeys: String, CodingKey {
        case user
        case timestamp
        case target
        case duration
        case carbs
        case protein
        case fat
        case overrideName
        case enabled
        case autoThreshold = "auto_threshold"
        case autoThresholdSchedule = "auto_threshold_schedule"
        case basalSchedule = "basal_schedule"
        case basalFingerprint = "basal_fingerprint"
        case algorithmSettings = "algorithm_settings"
        case algorithmFingerprint = "algorithm_fingerprint"
        case therapyScheduleKind = "therapy_schedule_kind"
        case therapySchedule = "therapy_schedule"
        case therapyFingerprint = "therapy_fingerprint"
        case mealName = "meal_name"
        case commandType = "command_type"
        case bolusAmount = "bolus_amount"
        case scheduledTime = "scheduled_time"
        case returnNotification = "return_notification"
    }

    func humanReadableDescription() -> String {
        var description = "User: \(user). Command Type: \(commandType.description). "

        if let override = overrideName {
            description += "Override Name: \(override). "
        }

        switch commandType {
        case .bolus:
            if let amount = bolusAmount {
                description += "Bolus Amount: \(amount) units."
            } else {
                description += "Bolus Amount: unknown."
            }
        case .tempTarget:
            let targetDesc = target != nil ? "\(target!) mg/dL" : "unknown target"
            let durationDesc = duration != nil ? "\(duration!) minutes" : "unknown duration"
            description += "Temp Target: \(targetDesc), Duration: \(durationDesc)."
        case .cancelTempTarget:
            description += "Cancel Temp Target command."
        case .meal:
            let carbsDesc = carbs != nil ? "\(carbs!)g carbs" : "unknown carbs"
            let fatDesc = fat != nil ? "\(fat!)g fat" : "unknown fat"
            let proteinDesc = protein != nil ? "\(protein!)g protein" : "unknown protein"
            description += "Meal with \(carbsDesc), \(fatDesc), \(proteinDesc)."
            if let mealName = MealName.clean(mealName) { description += " Name: \(mealName)." }
        case .startOverride:
            if let override = overrideName {
                description += "Start Override: \(override)."
            } else {
                description += "Start Override: unknown override name."
            }
        case .cancelOverride:
            description += "Cancel Override command."
        case .insulinPause:
            let durationDesc = duration != nil ? "\(duration!) minutes" : "unknown duration"
            description += "Insulin Suspend: \(durationDesc)."
        case .cancelInsulinPause:
            description += "Cancel Insulin Suspend command."
        case .setAutoInsulinPause:
            var parts: [String] = []
            if let enabled { parts.append(enabled ? "on" : "off") }
            if let autoThreshold { parts.append("limit \(autoThreshold) mg/dL") }
            if let autoThresholdSchedule {
                parts.append(
                    autoThresholdSchedule.isEmpty
                        ? "limit by time of day removed"
                        : "limit by time of day \(AutoInsulinPause.scheduleText(autoThresholdSchedule))"
                )
            }
            description += "Automatic Insulin Suspend: \(parts.isEmpty ? "unknown" : parts.joined(separator: ", "))."
        case .setBasalSchedule:
            description += "Basal Rates: \(basalSchedule.map { RemoteBasalSchedule.summary($0) } ?? "none")."
        case .setAlgorithmSettings:
            description += "Algorithm Settings: \(algorithmSettings.map { $0.keys.sorted().joined(separator: ", ") } ?? "none")."
        case .setTherapySchedule:
            description += "\(therapyScheduleKind?.title ?? "Therapy schedule"): \(therapySchedule?.count ?? 0) entries."
        }

        if let scheduledTime = scheduledTime {
            let date = Date(timeIntervalSince1970: scheduledTime)
            let formatter = DateFormatter()
            formatter.dateStyle = .short
            formatter.timeStyle = .short
            let dateString = formatter.string(from: date)
            description += " Scheduled for: \(dateString)."
        }

        return description
    }
}

extension TrioRemoteControl {
    enum CommandType: String, Codable {
        case bolus
        case tempTarget = "temp_target"
        case cancelTempTarget = "cancel_temp_target"
        case meal
        case startOverride = "start_override"
        case cancelOverride = "cancel_override"
        // Fork (libre-1min-display): sent by the LoopFollow test branch
        case insulinPause = "insulin_pause"
        case cancelInsulinPause = "cancel_insulin_pause"
        case setAutoInsulinPause = "set_auto_insulin_pause"
        case setBasalSchedule = "set_basal_schedule"
        case setAlgorithmSettings = "set_algorithm_settings"
        case setTherapySchedule = "set_therapy_schedule"

        var description: String {
            switch self {
            case .bolus:
                return "Bolus"
            case .tempTarget:
                return "Temporary Target"
            case .cancelTempTarget:
                return "Cancel Temporary Target"
            case .meal:
                return "Meal"
            case .startOverride:
                return "Start Override"
            case .cancelOverride:
                return "Cancel Override"
            case .insulinPause:
                return "Insulin Suspend"
            case .cancelInsulinPause:
                return "Cancel Insulin Suspend"
            case .setAutoInsulinPause:
                return "Automatic Insulin Suspend"
            case .setBasalSchedule:
                return "Basal Rates"
            case .setAlgorithmSettings:
                return "Algorithm Settings"
            case .setTherapySchedule:
                return "Therapy Schedule"
            }
        }
    }
}
