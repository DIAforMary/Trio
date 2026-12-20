import SwiftUI

/// Settings > Nightscout > 1-Minute Readings (Libre 3) (fork feature, DIAforMary/Trio).
struct MinuteExportView: View {
    @ObservedObject private var exporter = MinuteGlucoseExporter.shared

    @State private var enabled = false
    @State private var showInChart = false
    @State private var bubbleMode: MinuteBubbleMode = .off

    @Environment(\.colorScheme) var colorScheme
    @Environment(AppState.self) var appState

    var body: some View {
        List {
            Section(
                header: Text("Upload"),
                footer: Text(
                    "Uploads the Libre 3 minute readings that Trio does not upload itself, marked as 1-minute readings. Follower apps made for 5-minute data then show smaller deltas, and their fast-drop alarms may not fire."
                )
            ) {
                Toggle("Upload minute readings", isOn: $enabled)
                    .onChange(of: enabled) { _, newValue in
                        if newValue != exporter.isEnabled { exporter.setEnabled(newValue) }
                    }
            }
            .listRowBackground(Color.chart)

            Section(
                header: Text("Appearance"),
                footer: Text("Display only: the algorithm, bolus calculator and alarms keep using the 5-minute readings.")
            ) {
                Toggle("Show minute readings in chart", isOn: $showInChart)
                    .onChange(of: showInChart) { _, newValue in
                        MinuteGlucoseStore.shared.setShownInChart(newValue)
                    }

                Picker("Glucose bubble", selection: $bubbleMode) {
                    Text("5-minute value only").tag(MinuteBubbleMode.off)
                    Text("Minute value with 5-min footnote").tag(MinuteBubbleMode.minuteWithFootnote)
                    Text("Minute reading as main value").tag(MinuteBubbleMode.mainValue)
                }
                .onChange(of: bubbleMode) { _, newValue in
                    MinuteGlucoseStore.shared.setBubbleMode(newValue)
                }
            }
            .listRowBackground(Color.chart)

            if enabled {
                Section(header: Text("Status")) {
                    if exporter.status.isNightscoutUploadOff {
                        statusRow("Upload Glucose", String(localized: "Off"))
                    }
                    statusRow("Waiting to upload", "\(exporter.status.pendingCount)")
                    statusRow("Last upload", exporter.status.lastUploadAt?.formatted(date: .omitted, time: .standard) ?? "–")
                    if let lastError = exporter.status.lastError {
                        Text(lastError)
                            .font(.footnote)
                            .foregroundColor(.orange)
                    }
                }
                .listRowBackground(Color.chart)
            }
        }
        .navigationTitle("1-Minute Readings (Libre 3)")
        .navigationBarTitleDisplayMode(.automatic)
        .scrollContentBackground(.hidden)
        .background(appState.trioBackgroundColor(for: colorScheme))
        .onAppear {
            enabled = exporter.isEnabled
            showInChart = MinuteGlucoseStore.shared.isShownInChart
            bubbleMode = MinuteGlucoseStore.shared.bubbleMode
        }
    }

    private func statusRow(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundColor(.secondary)
        }
    }
}
