import Foundation

/// Fork feature (branch `libre-1min-display`): remote commands for the insulin
/// pause, sent by the LoopFollow test branch. Original Trio does not know these
/// command types and rejects them, so nothing happens there.
extension TrioRemoteControl {
    @MainActor func handleInsulinPauseCommand(_ payload: CommandPayload) async {
        guard let minutes = InsulinPause.validatedMinutes(payload.duration) else {
            await logError(
                "Command rejected: insulin pause duration must be \(InsulinPause.minimumMinutes) to \(InsulinPause.maximumMinutes) minutes.",
                payload: payload
            )
            return
        }
        do {
            let state = try await InsulinPauseManager.shared.start(minutes: minutes, source: .remote)
            await logSuccess(
                "Remote command processed successfully. \(payload.humanReadableDescription())",
                payload: payload,
                customNotificationMessage: "Insulin paused until \(InsulinPause.timeText(state.endDate))"
            )
        } catch {
            await logError("Command failed: \(error.localizedDescription)", payload: payload)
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
                customNotificationMessage: "No insulin pause was running"
            )
        } catch {
            await logError("Command failed: \(error.localizedDescription)", payload: payload)
        }
    }
}
