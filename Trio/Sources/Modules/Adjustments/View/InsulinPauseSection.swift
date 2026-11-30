import SwiftUI

/// Fork feature (branch `libre-1min-display`): "Insulin Pause" section at the
/// top of Adjustments → Overrides. Suspends the pump for 15 … 120 minutes and
/// resumes it automatically.
struct InsulinPauseSection: View {
    @ObservedObject private var manager = InsulinPauseManager.shared
    @State private var minutes = 30
    @State private var showStartConfirmation = false
    @State private var showResumeConfirmation = false
    @State private var actionError: String?

    var body: some View {
        Section {
            if let state = manager.state {
                activeContent(state)
            } else {
                inactiveContent
            }
            if manager.isBusy {
                HStack {
                    ProgressView()
                    Text("Talking to the pump …").foregroundStyle(.secondary)
                }
            }
            if let error = actionError ?? manager.lastError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Insulin Pause")
        } footer: {
            Text(
                "Suspends the pump: no basal, no SMB, no bolus. Trio resumes automatically after the chosen time (max. 2 h) and notifies you. Resuming needs the pump in Bluetooth range."
            )
        }
        .alert("Pause insulin for \(minutes) min?", isPresented: $showStartConfirmation) {
            Button("Pause insulin", role: .destructive) { start() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "The pump stops all insulin delivery until \(InsulinPause.timeText(InsulinPause.endDate(startingAt: Date(), minutes: minutes))). Trio then resumes it automatically."
            )
        }
        .alert("Resume insulin now?", isPresented: $showResumeConfirmation) {
            Button("Resume insulin") { resume() }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private func activeContent(_ state: InsulinPause.State) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 12) {
                Image(systemName: "pause.circle.fill")
                    .font(.title)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Insulin paused").bold()
                    if state.remaining(at: context.date) > 0 {
                        Text(
                            "Resumes at \(InsulinPause.timeText(state.endDate)) · in \(InsulinPause.remainingText(state.remaining(at: context.date)))"
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    } else {
                        Text("Resuming …")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Text("Started \(state.source.label) at \(InsulinPause.timeText(state.startDate))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        Button {
            showResumeConfirmation = true
        } label: {
            Label("Resume insulin now", systemImage: "play.circle")
        }
        .disabled(manager.isBusy)
    }

    @ViewBuilder private var inactiveContent: some View {
        Picker("Duration", selection: $minutes) {
            ForEach(InsulinPause.offeredMinutes, id: \.self) { value in
                Text("\(value) min").tag(value)
            }
        }
        Button {
            showStartConfirmation = true
        } label: {
            Label("Pause insulin", systemImage: "pause.circle")
                .foregroundStyle(.orange)
        }
        .disabled(manager.isBusy)
    }

    private func start() {
        actionError = nil
        Task { @MainActor in
            do {
                try await manager.start(minutes: minutes, source: .trio)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func resume() {
        actionError = nil
        Task { @MainActor in
            do {
                try await manager.resumeNow(source: .trio)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }
}
