import Foundation

/// Fork feature (branch `libre-1min-display`): remote commands for the insulin
/// suspend, sent by the LoopFollow test branch. Original Trio does not know these
/// command types and rejects them, so nothing happens there.
extension TrioRemoteControl {
    @MainActor func handleInsulinPauseCommand(_ payload: CommandPayload) async {
        guard let minutes = InsulinPause.validatedMinutes(payload.duration) else {
            await logError(
                "Command rejected: insulin suspend duration must be \(InsulinPause.minimumMinutes) to \(InsulinPause.maximumMinutes) minutes.",
                payload: payload
            )
            return
        }
        do {
            let state = try await InsulinPauseManager.shared.start(minutes: minutes, source: .remote)
            await logSuccess(
                "Remote command processed successfully. \(payload.humanReadableDescription())",
                payload: payload,
                customNotificationMessage: "Insulin suspended until \(state.endDate.map { InsulinPause.timeText($0) } ?? "-")"
            )
        } catch {
            await logError("Command failed: \(error.localizedDescription)", payload: payload)
        }
    }

    /// Switches the automatic insulin suspend on or off. A running suspend is
    /// not touched (use cancel_insulin_pause for that).
    @MainActor func handleSetAutoInsulinPauseCommand(_ payload: CommandPayload) async {
        let manager = InsulinPauseManager.shared
        let old = manager.autoSettings
        switch AutoInsulinPause.remoteChange(
            old,
            enabled: payload.enabled,
            thresholdMgdl: payload.autoThreshold,
            schedule: payload.autoThresholdSchedule
        ) {
        case let .failure(error):
            await logError(error.message, payload: payload)
        case let .success(settings):
            await manager.updateAutoSettings(settings, source: .remote)
            await logSuccess(
                "Remote command processed successfully. \(payload.humanReadableDescription())",
                payload: payload,
                customNotificationMessage: AutoInsulinPause.remoteConfirmation(old: old, new: manager.autoSettings)
            )
        }
    }

    @MainActor func handleCancelInsulinPauseCommand(_ payload: CommandPayload) async {
        do {
            try await InsulinPauseManager.shared.resumeNow(source: .remote)
            await logSuccess(
                "Remote command processed successfully. \(payload.humanReadableDescription())",
                payload: payload,
                customNotificationMessage: "Insulin delivery resumed"
            )
        } catch InsulinPauseManager.PauseError.notActive {
            await logSuccess(
                "Remote command processed successfully. \(payload.humanReadableDescription())",
                payload: payload,
                customNotificationMessage: "No insulin suspend was running"
            )
        } catch {
            await logError("Command failed: \(error.localizedDescription)", payload: payload)
        }
    }
}
