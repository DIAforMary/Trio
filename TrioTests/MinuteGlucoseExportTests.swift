import Foundation
import LoopKit
import Testing

@testable import Trio

/// Fork feature (DIAforMary/Trio): Libre 3 minute readings uploaded with Trio's own
/// Nightscout upload. Covers the reading model, the marker and the upload queue.
@Suite("MinuteGlucoseExport: readings, marker and upload queue") struct MinuteGlucoseExportTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func reading(_ lifeCount: UInt16, secondsFromStart: TimeInterval = 0, mgdl: Int = 100) -> BloodGlucose {
        MinuteGlucoseExport.reading(
            id: MinuteGlucoseExport.identifier(sensorSerial: "SN1", lifeCount: lifeCount),
            mgdl: mgdl,
            date: start.addingTimeInterval(secondsFromStart),
            trend: .flat
        )
    }

    // MARK: - Reading model

    @Test("A minute reading is a Trio sgv entry with the minute marker") func readingFields() {
        let value = reading(42, mgdl: 123)
        #expect(value.id == "libreloop-SN1-42")
        #expect(value.sgv == 123)
        #expect(value.glucose == 123)
        #expect(value.type == "sgv")
        #expect(value.direction == .flat)
        #expect(value.device == "Trio-LibreLoop-1min")
        #expect(value.date == 1_800_000_000_000)
        #expect(value.dateString == start)
        #expect(MinuteGlucoseExport.isMinuteReading(value))
    }

    @Test("Timestamps use the same millisecond rounding as Trio's own uploads") func dateMilliseconds() {
        let date = Date(timeIntervalSince1970: 1_800_000_000.4567)
        let value = MinuteGlucoseExport.reading(id: "x", mgdl: 100, date: date, trend: nil)
        #expect(value.date == Decimal(date.timeIntervalSince1970 * 1000).rounded())
    }

    @Test("Trend uses Trio's own direction mapping", arguments: [
        (GlucoseTrend.upUp, BloodGlucose.Direction.singleUp),
        (GlucoseTrend.up, BloodGlucose.Direction.fortyFiveUp),
        (GlucoseTrend.flat, BloodGlucose.Direction.flat),
        (GlucoseTrend.down, BloodGlucose.Direction.fortyFiveDown),
        (GlucoseTrend.downDown, BloodGlucose.Direction.singleDown)
    ]) func directionMapping(trend: GlucoseTrend, expected: BloodGlucose.Direction) {
        #expect(MinuteGlucoseExport.reading(id: "x", mgdl: 100, date: start, trend: trend).direction == expected)
        #expect(BloodGlucose.Direction(trendType: trend) == expected)
    }

    @Test("Unknown trend uploads as NONE") func unknownTrend() {
        #expect(MinuteGlucoseExport.reading(id: "x", mgdl: 100, date: start, trend: nil).direction == BloodGlucose.Direction.none)
    }

    // MARK: - Upload format (Trio's encoder)

    @Test("Upload document: Trio's sgv fields plus device") func uploadEncoding() throws {
        let data = try JSONCoding.encoder.encode([reading(7, mgdl: 140)])
        let array = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let object = try #require(array.first)
        #expect(object["device"] as? String == "Trio-LibreLoop-1min")
        #expect(object["type"] as? String == "sgv")
        #expect(object["sgv"] as? Int == 140)
        #expect((object["date"] as? NSNumber)?.int64Value == 1_800_000_000_000)
        #expect(object["direction"] as? String == "Flat")
        #expect(object["dateString"] is String)
    }

    @Test("Trio's own entries still upload without a device field") func ownEntriesUnchanged() throws {
        let own = BloodGlucose(sgv: 110, direction: .flat, date: 1_800_000_000_000, dateString: start, glucose: 110, type: "sgv")
        let object = try #require(try JSONSerialization.jsonObject(with: JSONCoding.encoder.encode(own)) as? [String: Any])
        #expect(object["device"] == nil)
        #expect(!MinuteGlucoseExport.isMinuteReading(own))
    }

    @Test("Entries read back from Nightscout keep device, so minute readings can be filtered") func decodeDevice() throws {
        let json = Data(#"""
        [{"_id":"a","sgv":120,"date":1800000000000,"dateString":"2027-01-15T08:00:00.000Z","type":"sgv","device":"Trio-LibreLoop-1min"},
         {"_id":"b","sgv":118,"date":1799999700000,"dateString":"2027-01-15T07:55:00.000Z","type":"sgv"},
         {"_id":"c","sgv":117,"date":1799999640000,"dateString":"2027-01-15T07:54:00.000Z","type":"sgv","device":"xDrip-DexcomG6"}]
        """#.utf8)
        let entries = try JSONCoding.decoder.decode([BloodGlucose].self, from: json)
        #expect(entries.map(\.device) == ["Trio-LibreLoop-1min", nil, "xDrip-DexcomG6"])
        #expect(entries.filter { !MinuteGlucoseExport.isMinuteReading($0) }.map(\.legacyId) == ["b", "c"])
    }

    // MARK: - Queue

    @Test("Queue ignores duplicates and keeps oldest first") func queueDedupAndOrder() {
        var queue = MinuteExportQueue()
        let added10 = queue.enqueue(reading(10, secondsFromStart: 600))
        let added8 = queue.enqueue(reading(8, secondsFromStart: 480))
        let added9 = queue.enqueue(reading(9, secondsFromStart: 540))
        let addedDuplicate = queue.enqueue(reading(9, secondsFromStart: 540))
        #expect(added10 && added8 && added9)
        #expect(!addedDuplicate)
        #expect(queue.pending.map(\.id) == ["libreloop-SN1-8", "libreloop-SN1-9", "libreloop-SN1-10"])
    }

    @Test("Queue drops the oldest readings above the cap") func queueCap() {
        var queue = MinuteExportQueue()
        for lifeCount in UInt16(1) ... 5 {
            queue.enqueue(reading(lifeCount, secondsFromStart: TimeInterval(lifeCount) * 60), maxEntries: 3)
        }
        #expect(queue.pending.map(\.id) == ["libreloop-SN1-3", "libreloop-SN1-4", "libreloop-SN1-5"])
    }

    @Test("Uploaded readings leave the queue; cleared readings are not re-added") func queueUploadAndClear() {
        var queue = MinuteExportQueue()
        for lifeCount in UInt16(1) ... 4 {
            queue.enqueue(reading(lifeCount, secondsFromStart: TimeInterval(lifeCount) * 60))
        }
        let batch = queue.nextBatch(limit: 2)
        #expect(batch.map(\.id) == ["libreloop-SN1-1", "libreloop-SN1-2"])
        queue.markUploaded(batch)
        #expect(queue.pending.count == 2)

        queue.clearPending()
        #expect(queue.pending.isEmpty)
        let readdedCleared = queue.enqueue(reading(4, secondsFromStart: 240))
        let addedNew = queue.enqueue(reading(5, secondsFromStart: 300))
        #expect(!readdedCleared)
        #expect(addedNew)
    }

    @Test("Queue survives a JSON round trip with Trio's coder") func queuePersistence() throws {
        var queue = MinuteExportQueue()
        queue.enqueue(reading(1, mgdl: 99))
        let restored = try JSONCoding.decoder.decode(MinuteExportQueue.self, from: JSONCoding.encoder.encode(queue))
        #expect(restored.pending.map(\.id) == ["libreloop-SN1-1"])
        #expect(restored.pending.first?.sgv == 99)
        #expect(restored.pending.first?.device == MinuteGlucoseExport.deviceName)
        #expect(restored.recentIdentifiers == queue.recentIdentifiers)
    }

    @Test("Backoff grows 1, 2, 4, 8 min and caps at 15 min") func backoff() {
        #expect(MinuteGlucoseExport.backoff(afterFailures: 0) == 0)
        #expect(MinuteGlucoseExport.backoff(afterFailures: 1) == 60)
        #expect(MinuteGlucoseExport.backoff(afterFailures: 2) == 120)
        #expect(MinuteGlucoseExport.backoff(afterFailures: 4) == 480)
        #expect(MinuteGlucoseExport.backoff(afterFailures: 5) == 900)
        #expect(MinuteGlucoseExport.backoff(afterFailures: 50) == 900)
    }
}

/// Fork feature (DIAforMary/Trio): separate store for chart dots and the glucose bubble.
@Suite("MinuteGlucoseStore: separate minute-reading buffer") struct MinuteReadingBufferTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func reading(_ id: Int, minutesAgo: Double, mgdl: Int = 100) -> BloodGlucose {
        MinuteGlucoseExport.reading(id: "r\(id)", mgdl: mgdl, date: now.addingTimeInterval(-minutesAgo * 60), trend: nil)
    }

    @Test("Buffer ignores duplicates and keeps oldest first") func dedupAndOrder() {
        var buffer = MinuteReadingBuffer()
        let addedA = buffer.add(reading(1, minutesAgo: 1), now: now)
        let addedB = buffer.add(reading(3, minutesAgo: 3), now: now)
        let addedC = buffer.add(reading(2, minutesAgo: 2), now: now)
        let addedDuplicate = buffer.add(reading(2, minutesAgo: 2), now: now)
        #expect(addedA && addedB && addedC)
        #expect(!addedDuplicate)
        #expect(buffer.readings.map(\.id) == ["r3", "r2", "r1"])
    }

    @Test("Buffer drops readings older than the retention window") func retention() {
        var buffer = MinuteReadingBuffer()
        buffer.add(reading(1, minutesAgo: 30), now: now, retention: 3600)
        let addedTooOld = buffer.add(reading(2, minutesAgo: 90), now: now, retention: 3600)
        #expect(!addedTooOld)
        // A later "now" pushes the first reading out of the window.
        buffer.add(reading(3, minutesAgo: 0), now: now.addingTimeInterval(45 * 60), retention: 3600)
        #expect(buffer.readings.map(\.id) == ["r3"])
    }

    @Test("Buffer caps the number of readings") func cap() {
        var buffer = MinuteReadingBuffer()
        for index in 1 ... 5 {
            buffer.add(reading(index, minutesAgo: Double(10 - index)), now: now, maxCount: 3)
        }
        #expect(buffer.readings.map(\.id) == ["r3", "r4", "r5"])
    }

    @Test("Buffer survives a JSON round trip with Trio's coder") func persistence() throws {
        var buffer = MinuteReadingBuffer()
        buffer.add(reading(1, minutesAgo: 1, mgdl: 87), now: now)
        let restored = try JSONCoding.decoder.decode(MinuteReadingBuffer.self, from: JSONCoding.encoder.encode(buffer))
        #expect(restored.readings.map(\.id) == ["r1"])
        #expect(restored.readings.first?.minuteMgdl == 87)
    }
}

/// Fork feature (DIAforMary/Trio): what the glucose bubble shows.
@Suite("MinuteBubbleInfo: minute reading in the glucose bubble") struct MinuteBubbleInfoTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// Readings every minute, newest `newestSecondsAgo` before now.
    private func readings(_ values: [Int], newestSecondsAgo: TimeInterval = 20) -> [BloodGlucose] {
        values.enumerated().map { index, value in
            let minutesBeforeNewest = Double(values.count - 1 - index)
            return MinuteGlucoseExport.reading(
                id: "r\(index)",
                mgdl: value,
                date: now.addingTimeInterval(-newestSecondsAgo - minutesBeforeNewest * 60),
                trend: nil
            )
        }
    }

    @Test("Newest reading, minutes after the 5-minute reading, and 5-minute delta") func basic() throws {
        // 7 readings: 100 ... 112; newest is 112, the one 5 minutes earlier is 102.
        let list = readings([100, 102, 104, 106, 108, 110, 112])
        let fiveMinuteDate = list[3].dateString // 5-minute reading = 106, 3 minutes before newest
        let info = try #require(MinuteBubbleInfo.make(readings: list, lastFiveMinuteDate: fiveMinuteDate, now: now))
        #expect(info.mgdl == 112)
        #expect(info.minutesAfterFiveMinuteReading == 3)
        #expect(info.fiveMinuteDelta == 10)
        #expect(info.oneMinuteDelta == 2)
    }

    @Test("No 1-minute change when the previous reading is too far back") func noOneMinuteDelta() throws {
        let newest = MinuteGlucoseExport.reading(id: "b", mgdl: 120, date: now.addingTimeInterval(-20), trend: nil)
        let old = MinuteGlucoseExport.reading(id: "a", mgdl: 100, date: now.addingTimeInterval(-20 - 5 * 60), trend: nil)
        let info = try #require(MinuteBubbleInfo.make(readings: [old, newest], lastFiveMinuteDate: nil, now: now))
        #expect(info.oneMinuteDelta == nil)
        #expect(info.fiveMinuteDelta == 20)
    }

    @Test("Newest reading equal to the 5-minute reading gives position 0") func sameAsFiveMinute() throws {
        let list = readings([100, 101])
        let info = try #require(MinuteBubbleInfo.make(readings: list, lastFiveMinuteDate: list[1].dateString, now: now))
        #expect(info.minutesAfterFiveMinuteReading == 0)
    }

    @Test("No delta without a reading about 5 minutes earlier") func noDelta() throws {
        let list = readings([100, 102, 104])
        let info = try #require(MinuteBubbleInfo.make(readings: list, lastFiveMinuteDate: nil, now: now))
        #expect(info.fiveMinuteDelta == nil)
        #expect(info.minutesAfterFiveMinuteReading == nil)
    }

    @Test("Stale or missing minute readings fall back (nil)") func stale() {
        #expect(MinuteBubbleInfo.make(readings: [], lastFiveMinuteDate: now, now: now) == nil)
        let old = readings([100, 101], newestSecondsAgo: 4 * 60)
        #expect(MinuteBubbleInfo.make(readings: old, lastFiveMinuteDate: now, now: now) == nil)
    }
}
