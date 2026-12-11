import Foundation
import LoopKit
import OmnipodKit

/// Fork feature (branch `libre-1min-display`): Omnipod pod change.
///
/// Deactivating a pod suspends it, and that suspend reached Nightscout as a
/// `PumpSuspend` note without a matching resume, so LoopFollow showed a red
/// "Manual insulin suspend" bar for the whole pod change. Instead Trio now
/// tracks the pod change itself:
/// - Start: the Omnipod pump manager has no pod in use any more (deactivated,
///   discarded, faulted, or a new pod not set up yet). Trio uploads the note
///   `Pump site change started` and shows a yellow "Pump site change" panel.
/// - End: a pod is in use again (new pod set up), or a different pump is used.
///   Trio uploads `Pump site change ended: …`.
/// - During the change Trio's insulin suspend does nothing: a running suspend
///   ends (there is no pod to resume), and the automatic suspend does not start.
/// LoopFollow shows a yellow "Pump site change" bar from these notes and hides
/// the pump suspend of the deactivation.
enum PumpSiteChange {
    static let startNote = "Pump site change started"
    static let endNotePrefix = "Pump site change ended"
    static let endNoteNewPod = "\(endNotePrefix): new pod active"
    static let endNoteOtherPump = "\(endNotePrefix): other pump in use"
    static let sinceKey = "PumpSiteChange.since"

    /// What the pump manager says about the pod.
    enum PodStatus: Equatable {
        /// An Omnipod pod is set up and delivers insulin.
        case inUse
        /// Omnipod pump manager without a pod in use.
        case noPod
        /// A pump manager that is not an Omnipod.
        case otherPump
        /// No pump manager at all (e.g. while switching pumps): no decision.
        case unknown
    }

    enum Transition: Equatable {
        case none
        case start
        case end(note: String)
    }

    /// Whether the pod change starts, ends or stays as it is.
    /// - Parameter inProgress: a pod change is running (start note sent).
    static func transition(inProgress: Bool, pod: PodStatus) -> Transition {
        switch (inProgress, pod) {
        case (false, .noPod): return .start
        case (true, .inUse): return .end(note: endNoteNewPod)
        case (true, .otherPump): return .end(note: endNoteOtherPump)
        default: return .none
        }
    }

    /// Pod status from what an Omnipod pump manager reports.
    /// - Parameters:
    ///   - isOmnipod: the pump manager is an `OmniPumpManager`.
    ///   - hasPodState: the pump manager has a pod (`state.podState != nil`).
    ///   - basalDeliveryState: `status.basalDeliveryState`. OmnipodKit reports
    ///     `.active(.distantPast)` for a pod that is not active (faulted,
    ///     deactivated or setup not complete) and for no pod at all.
    static func podStatus(
        isOmnipod: Bool,
        hasPodState: Bool,
        basalDeliveryState: PumpManagerStatus.BasalDeliveryState?
    ) -> PodStatus {
        guard isOmnipod else { return .otherPump }
        guard hasPodState else { return .noPod }
        if case let .active(date) = basalDeliveryState, date == .distantPast { return .noPod }
        return .inUse
    }

    static func podStatus(of pump: PumpManager?) -> PodStatus {
        guard let pump else { return .unknown }
        guard let omni = pump as? OmniPumpManager else { return .otherPump }
        return podStatus(
            isOmnipod: true,
            hasPodState: omni.state.podState != nil,
            basalDeliveryState: omni.status.basalDeliveryState
        )
    }

    static func loadSince(_ defaults: UserDefaults = .standard) -> Date? {
        defaults.object(forKey: sinceKey) as? Date
    }

    static func saveSince(_ date: Date?, _ defaults: UserDefaults = .standard) {
        if let date {
            defaults.set(date, forKey: sinceKey)
        } else {
            defaults.removeObject(forKey: sinceKey)
        }
    }

    /// "Pump site change · since 14:05"
    static func panelText(since: Date) -> String {
        "since \(InsulinPause.timeText(since))"
    }
}

/// Fork feature (branch `libre-1min-display`): the meal name of a carb entry.
///
/// Trio already uploads a carb entry's note to Nightscout (`notes` and
/// `foodType`), and LoopFollow shows it. The note is now also filled from the
/// meal presets that were picked (e.g. "2× Pizza, Apple") when no note was
/// typed, and LoopFollow can send a meal name with a remote meal.
enum MealName {
    /// Longest name/note stored with a meal.
    static let maximumLength = 50
    /// Marker of a meal entered remotely from LoopFollow (upstream Trio).
    static let remoteMarker = "📡"

    /// The note stored with a meal: the typed note if there is one, otherwise
    /// the picked presets in the order they were first picked, with a count
    /// for presets picked more than once. `nil` if there is neither.
    static func note(typed: String?, presets: [String]) -> String? {
        if let typed = clean(typed) { return typed }
        var order: [String] = []
        var counts: [String: Int] = [:]
        for preset in presets {
            guard let name = clean(preset) else { continue }
            if counts[name] == nil { order.append(name) }
            counts[name, default: 0] += 1
        }
        guard !order.isEmpty else { return nil }
        let text = order.map { name in
            let count = counts[name] ?? 1
            return count > 1 ? "\(count)× \(name)" : name
        }.joined(separator: ", ")
        return limited(text)
    }

    /// Meal name field after "Add to Treatments" in Meal Presets: the
    /// presets' name ("2× Pizza, Apple") if the field is empty, otherwise
    /// added after what is there ("Dinner, 2× Pizza"); unchanged if no
    /// preset was picked or the field already contains that name.
    static func fieldAfterAddingPresets(current: String, presets: [String]) -> String {
        guard let names = note(typed: nil, presets: presets) else { return current }
        guard let existing = clean(current) else { return names }
        if existing.contains(names) { return existing }
        return limited("\(existing), \(names)")
    }

    /// Note for a meal sent from LoopFollow: "📡" or "📡 Pizza".
    static func remoteNote(name: String?) -> String {
        guard let name = clean(name) else { return remoteMarker }
        return limited("\(remoteMarker) \(name)")
    }

    /// Trimmed, single-line text; `nil` if empty.
    static func clean(_ text: String?) -> String? {
        guard let text else { return nil }
        let oneLine = text.components(separatedBy: .newlines).joined(separator: " ")
        let trimmed = oneLine.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : limited(trimmed)
    }

    /// Cut to `maximumLength` characters, ending in "…" if cut.
    static func limited(_ text: String) -> String {
        guard text.count > maximumLength else { return text }
        return String(text.prefix(maximumLength - 1)) + "…"
    }
}
