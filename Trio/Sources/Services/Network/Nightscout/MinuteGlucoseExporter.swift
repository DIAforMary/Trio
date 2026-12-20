import Combine
import Foundation
import LibreLoop
import LoopKit
import LoopKitUI

// MARK: - Libre 3 minute readings: exporter (fork feature, DIAforMary/Trio)
//
// Listens to LibreLoop's public `LibreLoopStateObserver` hook, which fires for every
// reading the sensor delivers (independent of LibreLoop's forwarding throttle):
// - every live reading goes to `MinuteGlucoseStore` (chart dots, glucose bubble) and
//   to the automatic insulin suspend;
// - when the upload is switched on, the readings LibreLoop did not forward to Trio are
//   queued and uploaded with Trio's own Nightscout upload (`NightscoutManager`).
//
// Nothing here writes to Trio's glucose store or talks to the algorithm.
// See MinuteGlucoseExport.swift for the design rules.

final class MinuteGlucoseExporter: ObservableObject {
    static let shared = MinuteGlucoseExporter()

    struct Status: Equatable {
        var pendingCount = 0
        var lastUploadAt: Date?
        /// Trio's own Nightscout glucose upload is off or Nightscout is not set up: nothing is sent.
        var isNightscoutUploadOff = false
        var lastError: String?
    }

    /// Published on the main thread for the settings screen.
    @Published private(set) var status = Status()
    /// `true` while the active CGM can deliver minute readings (Libre 3 / 3+ via LibreLoop).
    /// Published on the main thread; the settings only appear then.
    @Published private(set) var isMinuteCGMActive = false

    // Accessed on `workQueue` only.
    private let workQueue = DispatchQueue(label: "MinuteGlucoseExporter.workQueue")
    private var exportQueue = MinuteExportQueue()
    private var uploadInFlight = false
    private var consecutiveFailures = 0
    private var nextAttemptAt = Date.distantPast
    private var lastUploadAt: Date?
    private var isNightscoutUploadOff = false
    private var lastError: String?
    private var nightscoutManager: NightscoutManager?

    // Accessed on the main thread only.
    private weak var observedManager: LibreLoopCGMManager?

    private let defaults: UserDefaults
    private let queueFileURL: URL?

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        queueFileURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("MinuteGlucoseExport", isDirectory: true)
            .appendingPathComponent("queue.json")

        workQueue.async { [weak self] in
            self?.loadQueue()
            self?.publishStatus()
        }
    }

    // MARK: - Settings

    var isEnabled: Bool {
        defaults.bool(forKey: MinuteGlucoseExport.Keys.enabled)
    }

    /// Switches the upload on or off. Switching it off drops readings still waiting.
    func setEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: MinuteGlucoseExport.Keys.enabled)
        info(.nightscout, "Upload of Libre 3 minute readings switched \(enabled ? "on" : "off")")

        workQueue.async { [weak self] in
            guard let self else { return }
            self.consecutiveFailures = 0
            self.nextAttemptAt = .distantPast
            self.lastError = nil
            if enabled {
                self.uploadIfNeeded()
            } else {
                self.exportQueue.clearPending()
                self.persistQueue()
            }
            self.publishStatus()
        }
    }

    // MARK: - CGM manager

    /// Called by `PluginSource` whenever its CGM manager is set or replaced.
    /// Observes the manager only if it is LibreLoop (Libre 3 / 3+): of Trio's CGMs, only its
    /// driver gives access to the minute readings it does not forward to Trio.
    func attach(to cgmManager: CGMManagerUI?, nightscoutManager: NightscoutManager) {
        workQueue.async { [weak self] in
            self?.nightscoutManager = nightscoutManager
        }
        let libreLoop = cgmManager as? LibreLoopCGMManager
        DispatchQueue.main.async { [weak self] in
            guard let self, self.observedManager !== libreLoop else { return }
            self.observedManager?.removeStateObserver(self)
            self.observedManager = libreLoop
            self.isMinuteCGMActive = libreLoop != nil
            libreLoop?.addStateObserver(self)
            if libreLoop != nil {
                debug(.cgm, "Libre 3 minute readings: listening to LibreLoop")
            }
        }
    }

    /// LibreLoop trend in LoopKit terms, as LibreLoop reports it for the readings it forwards.
    static func trendType(for trend: LibreLoopGlucoseSample.Trend) -> GlucoseTrend? {
        switch trend {
        case .risingQuickly: return .upUp
        case .rising: return .up
        case .stable: return .flat
        case .falling: return .down
        case .fallingQuickly: return .downDown
        case .notDetermined: return nil
        }
    }

    // MARK: - Queue and upload (workQueue)

    private func handleNewReading(_ reading: BloodGlucose) {
        dispatchPrecondition(condition: .onQueue(workQueue))
        guard exportQueue.enqueue(reading) else { return }
        persistQueue()
        publishStatus()
        uploadIfNeeded()
    }

    private func uploadIfNeeded() {
        dispatchPrecondition(condition: .onQueue(workQueue))
        guard isEnabled, !uploadInFlight, Date() >= nextAttemptAt, let nightscoutManager else { return }

        let batch = exportQueue.nextBatch()
        guard !batch.isEmpty else { return }

        uploadInFlight = true
        Task { [weak self] in
            let result: Result<Bool, Error>
            do {
                result = try .success(await nightscoutManager.uploadMinuteGlucose(batch))
            } catch {
                result = .failure(error)
            }
            self?.workQueue.async {
                self?.finishUpload(batch: batch, result: result)
            }
        }
    }

    private func finishUpload(batch: [BloodGlucose], result: Result<Bool, Error>) {
        dispatchPrecondition(condition: .onQueue(workQueue))
        uploadInFlight = false

        switch result {
        case .success(true):
            exportQueue.markUploaded(batch)
            consecutiveFailures = 0
            nextAttemptAt = .distantPast
            lastUploadAt = Date()
            isNightscoutUploadOff = false
            lastError = nil
            persistQueue()
            publishStatus()
            uploadIfNeeded() // continue with the backlog, if any
        case .success(false):
            // Trio's glucose upload is off: keep the readings and look again later.
            isNightscoutUploadOff = true
            nextAttemptAt = Date().addingTimeInterval(MinuteGlucoseExport.backoff(afterFailures: 5))
            publishStatus()
        case let .failure(error):
            consecutiveFailures += 1
            nextAttemptAt = Date().addingTimeInterval(MinuteGlucoseExport.backoff(afterFailures: consecutiveFailures))
            lastError = error.localizedDescription
            warning(.nightscout, "Upload of \(batch.count) Libre 3 minute readings failed, will retry", error: error)
            publishStatus()
        }
    }

    private func publishStatus() {
        dispatchPrecondition(condition: .onQueue(workQueue))
        let snapshot = Status(
            pendingCount: exportQueue.pending.count,
            lastUploadAt: lastUploadAt,
            isNightscoutUploadOff: isNightscoutUploadOff,
            lastError: lastError
        )
        DispatchQueue.main.async { [weak self] in
            if self?.status != snapshot {
                self?.status = snapshot
            }
        }
    }

    // MARK: - Persistence (workQueue)

    private func loadQueue() {
        guard let queueFileURL, let data = try? Data(contentsOf: queueFileURL),
              let stored = try? JSONCoding.decoder.decode(MinuteExportQueue.self, from: data)
        else { return }
        exportQueue = stored
    }

    private func persistQueue() {
        guard let queueFileURL else { return }
        do {
            try FileManager.default.createDirectory(at: queueFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONCoding.encoder.encode(exportQueue).write(to: queueFileURL, options: .atomic)
        } catch {
            warning(.storage, "Could not save the Libre 3 minute reading upload queue", error: error)
        }
    }
}

// MARK: - LibreLoop observer

extension MinuteGlucoseExporter: LibreLoopStateObserver {
    /// LibreLoop calls this on the main thread after every state change, including each new minute reading.
    func libreLoopCGMManager(
        _: LibreLoopCGMManager,
        didUpdate state: LibreLoopCGMManagerState,
        latestSample: LibreLoopGlucoseSample?
    ) {
        // Only live readings; skip readings the sensor itself flagged as faulty
        // (LibreLoop does not forward those to Trio either).
        guard let sample = latestSample, sample.source == .realtime, !sample.hasBlockingIssue else { return }

        let reading = MinuteGlucoseExport.reading(
            id: MinuteGlucoseExport.identifier(sensorSerial: state.sensorSerial, lifeCount: sample.lifeCount),
            mgdl: Int(sample.valueMgDL), // truncated like Trio's own glucose values
            date: sample.date,
            trend: Self.trendType(for: sample.trend)
        )

        // Display only, in a separate store (never in Trio's glucose table).
        MinuteGlucoseStore.shared.record(reading)

        // Automatic insulin suspend (off unless switched on): checks this reading.
        InsulinPauseManager.minuteReading(id: reading.id, date: sample.date, mgdl: Int(sample.valueMgDL))

        // Trio uploads the readings LibreLoop forwards to it itself; send only the ones
        // LibreLoop held back. Until LibreLoop has decided (not forwarded and no skip
        // reason yet), wait: it notifies again once the outcome is set.
        guard isEnabled, !sample.wasForwarded, sample.forwardSkipReason != nil else { return }

        workQueue.async { [weak self] in
            self?.handleNewReading(reading)
        }
    }
}
