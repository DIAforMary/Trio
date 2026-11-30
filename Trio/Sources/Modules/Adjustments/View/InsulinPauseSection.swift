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
        pauseSection
        automaticSection
    }

    private var pauseSection: some View {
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
                    if let reason = state.reason {
                        Text(reason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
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

    // MARK: - Automatic insulin pause

    private var autoEnabled: Binding<Bool> {
        Binding(
            get: { manager.autoSettings.enabled },
            set: { value in Task { @MainActor in await manager.setAutoEnabled(value, source: .trio) } }
        )
    }

    private var autoThreshold: Binding<Int> {
        Binding(
            get: { manager.autoSettings.thresholdMgdl },
            set: { value in
                var settings = manager.autoSettings
                settings.thresholdMgdl = value
                Task { @MainActor in await manager.updateAutoSettings(settings, source: .trio) }
            }
        )
    }

    private var autoMinimumIOB: Binding<Double> {
        Binding(
            get: { NSDecimalNumber(decimal: manager.autoSettings.minimumIOB).doubleValue },
            set: { value in
                var settings = manager.autoSettings
                settings.minimumIOB = Decimal((value * 10).rounded() / 10)
                Task { @MainActor in await manager.updateAutoSettings(settings, source: .trio) }
            }
        )
    }

    private var automaticSection: some View {
        Section {
            Toggle("Automatic insulin pause", isOn: autoEnabled)
            if manager.autoSettings.enabled {
                Stepper(
                    value: autoThreshold,
                    in: AutoInsulinPause.Settings.thresholdRange,
                    step: 5
                ) {
                    HStack {
                        Text("Minute reading below")
                        Spacer()
                        Text("\(manager.autoSettings.thresholdMgdl) mg/dL").foregroundStyle(.secondary)
                    }
                }
                Stepper(
                    value: autoMinimumIOB,
                    in: 0.5 ... 3,
                    step: 0.5
                ) {
                    HStack {
                        Text("and IOB at least")
                        Spacer()
                        Text("\(AutoInsulinPause.iobText(manager.autoSettings.minimumIOB)) U").foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Text("Pause")
                    Spacer()
                    Text("\(manager.autoSettings.minutes) min").foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Automatic Insulin Pause")
        } footer: {
            Text(
                "Needs Libre 3 minute readings. Starts the insulin pause when two minute readings in a row are below the limit and IOB (from the last loop, max. 15 min old) is at least the set amount. Not again within 30 min after a pause ended. Can also be switched on/off and cancelled from LoopFollow. A pause only stops further insulin: treat lows as usual."
            )
        }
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
