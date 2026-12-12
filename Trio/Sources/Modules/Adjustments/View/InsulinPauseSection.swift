import SwiftUI

/// Fork feature (branch `libre-1min-display`): "Insulin Suspend" sections, shown
/// in Settings → Algorithm → Insulin Suspend (`InsulinSuspendSettingsView`). Suspends the pump for 15 … 120 minutes and
/// resumes it automatically; plus the automatic insulin suspend settings.
struct InsulinPauseSection: View {
    @ObservedObject private var manager = InsulinPauseManager.shared
    @State private var minutes = 30
    @State private var showStartConfirmation = false
    @State private var showResumeConfirmation = false
    @State private var actionError: String?
    @State private var showScheduleEditor = false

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
            Text("Insulin Suspend")
        } footer: {
            Text(
                "Suspends the pump: no basal, no SMB, no bolus. Trio resumes automatically after the chosen time (max. 2 h) and notifies you. Resuming needs the pump in Bluetooth range."
            )
        }
        .alert("Suspend insulin for \(minutes) min?", isPresented: $showStartConfirmation) {
            Button("Insulin suspend", role: .destructive) { start() }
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
                    .foregroundStyle(state.isAutomatic ? .red : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.isAutomatic ? "Automatic insulin suspend" : "Insulin suspended").bold()
                    if let resumeAt = state.resumeAtMgdl {
                        Text("Until glucose ≥ \(resumeAt) mg/dL")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if let mgdl = state.lastReadingMgdl, let date = state.lastReadingDate {
                            Text("Last reading \(mgdl) mg/dL at \(InsulinPause.timeText(date))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if let endDate = state.endDate, let remaining = state.remaining(at: context.date), remaining > 0 {
                        Text(
                            "Resumes at \(InsulinPause.timeText(endDate)) · in \(InsulinPause.remainingText(remaining))"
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
            Label("Insulin suspend", systemImage: "pause.circle")
                .foregroundStyle(.orange)
        }
        .disabled(manager.isBusy)
    }

    // MARK: - Automatic insulin suspend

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
            Toggle("Automatic insulin suspend", isOn: autoEnabled)
            if manager.autoSettings.enabled {
                if !manager.autoSettings.hasSchedule {
                    Stepper(
                        value: autoThreshold,
                        in: AutoInsulinPause.Settings.thresholdRange,
                        step: 5
                    ) {
                        HStack {
                            Text("Minute reading at or below")
                            Spacer()
                            Text("\(manager.autoSettings.thresholdMgdl) mg/dL").foregroundStyle(.secondary)
                        }
                    }
                }
                Button {
                    showScheduleEditor = true
                } label: {
                    HStack {
                        Text("Limit by time of day").foregroundStyle(.primary)
                        Spacer()
                        Text(
                            manager.autoSettings.hasSchedule
                                ? String(localized: "now \(manager.autoSettings.at(Date()).thresholdMgdl) mg/dL")
                                : String(localized: "off")
                        )
                        .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
                    }
                }
                .sheet(isPresented: $showScheduleEditor) {
                    AutoSuspendScheduleView()
                }
                Stepper(
                    value: autoMinimumIOB,
                    in: 0 ... 3,
                    step: 0.5
                ) {
                    HStack {
                        Text("and IOB at least")
                        Spacer()
                        Text(
                            manager.autoSettings.usesIOB
                                ? "\(AutoInsulinPause.iobText(manager.autoSettings.minimumIOB)) U"
                                : String(localized: "not required")
                        )
                        .foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Text("Ends at")
                    Spacer()
                    Text("first reading ≥ \(AutoInsulinPause.resumeMgdl(manager.autoSettings.at(Date()))) mg/dL").foregroundStyle(.secondary)
                }
                if let decision = manager.lastDecision {
                    Text("Last low reading: \(decision)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if !manager.autoArmed, manager.state?.isAutomatic != true {
                    Text(
                        "Waiting for glucose ≥ \(manager.autoSettings.at(Date()).thresholdMgdl) mg/dL before it can start again (the last automatic suspend was ended with \"Resume insulin\")."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Automatic Insulin Suspend")
        } footer: {
            Text(
                "Needs Libre 3 minute readings. Starts the insulin suspend when two minute readings in a row are at or below the limit. Optional: also require IOB (from the last loop, max. 15 min old) of at least the set amount; 0 U = not required (default). No fixed time: insulin resumes at the first reading at or above the same limit (≥ \(AutoInsulinPause.resumeMgdl(manager.autoSettings)) mg/dL), or after 30 min without readings. A manual bolus (Trio, Watch, Shortcuts, LoopFollow) always goes through: a running automatic suspend is ended for it, and none starts while the bolus is delivered. The same applies when a basal rate change or a temp basal makes the pump deliver again: if glucose is still at or below the limit, insulin is suspended again at once. Only after \"Resume insulin\" (here, on the red panel or in LoopFollow) does it wait until glucose has been at or above the limit. Shown as a red bar on the home screen and in LoopFollow. Can also be switched on/off and cancelled from LoopFollow. A suspend only stops further insulin: treat lows as usual."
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

/// Fork feature (branch `libre-1min-display`): Settings → Algorithm →
/// "Insulin Suspend" (moved here from Adjustments → Overrides).
struct InsulinSuspendSettingsView: View {
    @Environment(\.colorScheme) var colorScheme
    @Environment(AppState.self) var appState

    var body: some View {
        Form {
            InsulinPauseSection()
                .listRowBackground(Color.chart)
        }
        .scrollContentBackground(.hidden)
        .background(appState.trioBackgroundColor(for: colorScheme))
        .navigationTitle("Insulin Suspend")
        .navigationBarTitleDisplayMode(.automatic)
    }
}

/// Fork feature (branch `libre-1min-display`): limit of the automatic insulin
/// suspend by time of day, edited like basal rates (half-hour steps). Shown as
/// a sheet with its own navigation, so nothing resets the rows before "Save".
struct AutoSuspendScheduleView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var manager = InsulinPauseManager.shared
    @State private var editor = AutoInsulinPause.ScheduleEditor(rows: [])
    @State private var problem: String?
    @State private var loaded = false

    private static let startTimes = Array(stride(from: 0, to: 24 * 60, by: AutoInsulinPause.Settings.scheduleStepMinutes))

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(editor.rows.indices, id: \.self) { index in
                        row(index)
                    }
                    .onDelete { offsets in editor.delete(at: offsets) }
                    Button("Add") { editor.add() }
                        .disabled(!editor.canAdd)
                } footer: {
                    Text(
                        "Each limit (60–140 mg/dL) applies from its start time until the next row. A running automatic suspend keeps the limit it started with. Can also be changed from LoopFollow (Remote → Insulin Suspend)."
                    )
                }
                if let problem {
                    Section { Text(problem).foregroundStyle(.red) }
                }
                if manager.autoSettings.hasSchedule {
                    Section {
                        Button("Use one limit all day (\(manager.autoSettings.thresholdMgdl) mg/dL)", role: .destructive) {
                            var settings = manager.autoSettings
                            settings.thresholdSchedule = nil
                            Task { @MainActor in
                                await manager.updateAutoSettings(settings, source: .trio)
                                dismiss()
                            }
                        }
                    }
                }
            }
            .navigationTitle("Limit by time of day")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                }
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            editor = AutoInsulinPause.ScheduleEditor(settings: manager.autoSettings)
        }
    }

    private func row(_ index: Int) -> some View {
        HStack {
            if index == 0 {
                Text("00:00")
            } else {
                Picker("", selection: Binding(
                    get: { editor.minutes(at: index) },
                    set: { editor.setMinutes($0, at: index) }
                )) {
                    ForEach(Self.startTimes, id: \.self) { minutes in
                        Text(AutoInsulinPause.timeText(minutes)).tag(minutes)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            Spacer()
            Stepper(
                value: Binding(
                    get: { editor.limit(at: index) },
                    set: { editor.setLimit($0, at: index) }
                ),
                in: AutoInsulinPause.Settings.thresholdRange,
                step: 5
            ) {
                Text("≤ \(editor.limit(at: index)) mg/dL").frame(maxWidth: .infinity, alignment: .trailing)
            }
            .fixedSize()
        }
    }

    private func save() {
        switch editor.applied(to: manager.autoSettings) {
        case let .failure(error):
            problem = error.message
        case let .success(settings):
            problem = nil
            Task { @MainActor in
                await manager.updateAutoSettings(settings, source: .trio)
                dismiss()
            }
        }
    }
}
