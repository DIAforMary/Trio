import Foundation
import LoopKit

// MARK: - Libre 3 minute readings (fork feature, DIAforMary/Trio)
//
// Optional, opt-in export of the Libre 3 minute readings that LibreLoop receives
// but does not forward to Trio (Trio gets about every fifth reading). They are
// uploaded with Trio's own Nightscout upload (`NightscoutManager.uploadMinuteGlucose`)
// as ordinary `BloodGlucose` entries plus `device: "Trio-LibreLoop-1min"`, so
// follower apps can tell them apart from Trio's own 5-minute entries.
//
// Design rule: the feature is purely additive. Minute readings never go into
// `GlucoseStored`, never trigger a loop and never reach the algorithm, alarms or
// statistics; Trio also filters them out when it reads glucose back from Nightscout.

enum MinuteGlucoseExport {
    /// `device` field of every uploaded minute reading. Trio's own entries have no `device` field.
    static let deviceName = "Trio-LibreLoop-1min"

    /// Keep at most 24 h of minute readings while Nightscout is unreachable.
    static let maxQueuedEntries = 1440

    /// Upper bound per upload.
    static let uploadBatchLimit = 100

    /// How many recently enqueued ids are remembered to suppress duplicates
    /// (LibreLoop notifies on every state change, not only on new readings).
    static let recentIdentifierMemory = 300

    enum Keys {
        /// UserDefaults: Bool, upload switch. Off by default.
        static let enabled = "MinuteGlucoseExport.enabled"
    }

    /// Stable id per reading: `libreloop-<sensorSerial>-<lifeCount>`.
    static func identifier(sensorSerial: String?, lifeCount: UInt16) -> String {
        "libreloop-\(sensorSerial ?? "unknown")-\(lifeCount)"
    }

    /// A minute reading in Trio's glucose model, encoded like Trio's own uploads plus the `device` marker.
    static func reading(id: String, mgdl: Int, date: Date, trend: GlucoseTrend?) -> BloodGlucose {
        BloodGlucose(
            id: id,
            sgv: mgdl,
            direction: BloodGlucose.Direction(trendType: trend),
            date: Decimal(date.timeIntervalSince1970 * 1000).rounded(),
            dateString: date,
            glucose: mgdl,
            type: "sgv",
            device: deviceName
        )
    }

    static func isMinuteReading(_ glucose: BloodGlucose) -> Bool {
        glucose.device == deviceName
    }

    /// Delay before the next attempt after `failures` consecutive failures: 1, 2, 4, 8 min, capped at 15 min.
    static func backoff(afterFailures failures: Int) -> TimeInterval {
        guard failures > 0 else { return 0 }
        return min(15.0, pow(2.0, Double(min(failures, 5) - 1))) * 60
    }
}

// MARK: - Queue

/// Pending uploads plus a bounded memory of what was already enqueued.
/// Value type; the exporter owns one instance and persists it as JSON.
struct MinuteExportQueue: Codable {
    private(set) var pending: [BloodGlucose] = []
    private(set) var recentIdentifiers: [String] = []

    init() {}

    /// Adds a reading unless it was enqueued recently. Keeps `pending` sorted
    /// oldest first and capped at `maxEntries` (oldest dropped).
    /// - Returns: `true` if the reading was added.
    @discardableResult mutating func enqueue(
        _ reading: BloodGlucose,
        maxEntries: Int = MinuteGlucoseExport.maxQueuedEntries,
        identifierMemory: Int = MinuteGlucoseExport.recentIdentifierMemory
    ) -> Bool {
        guard !recentIdentifiers.contains(reading.id) else { return false }

        recentIdentifiers.append(reading.id)
        if recentIdentifiers.count > identifierMemory {
            recentIdentifiers.removeFirst(recentIdentifiers.count - identifierMemory)
        }

        let index = pending.firstIndex { $0.dateString > reading.dateString } ?? pending.endIndex
        pending.insert(reading, at: index)

        if pending.count > maxEntries {
            pending.removeFirst(pending.count - maxEntries)
        }
        return true
    }

    /// Oldest pending readings, at most `limit`.
    func nextBatch(limit: Int = MinuteGlucoseExport.uploadBatchLimit) -> [BloodGlucose] {
        Array(pending.prefix(max(0, limit)))
    }

    /// Removes uploaded readings.
    mutating func markUploaded(_ readings: [BloodGlucose]) {
        let uploaded = Set(readings.map(\.id))
        pending.removeAll { uploaded.contains($0.id) }
    }

    /// Drops all pending readings (the id memory is kept, so readings already seen are not enqueued again).
    mutating func clearPending() {
        pending.removeAll()
    }
}
