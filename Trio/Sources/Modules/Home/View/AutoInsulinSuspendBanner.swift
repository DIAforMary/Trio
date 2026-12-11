import SwiftUI

/// Fork feature (branch `libre-1min-display`): red insulin suspend panel on the
/// home screen, in the place of the override / temp target panel, for as long
/// as an insulin suspend runs:
/// - "Automatic insulin suspend" until the first reading ≥ the limit (default 80 mg/dL),
/// - "Manual insulin suspend" (started in Trio or from LoopFollow) until its end time.
/// Otherwise shows `fallback` (the original adjustment panel) unchanged.
struct AutoInsulinSuspendBanner<Fallback: View>: View {
    @ObservedObject private var manager = InsulinPauseManager.shared
    @State private var showResumeConfirmation = false
    private let fallback: () -> Fallback

    init(@ViewBuilder fallback: @escaping () -> Fallback) {
        self.fallback = fallback
    }

    var body: some View {
        if let state = manager.state {
            panel(state)
        } else if let since = manager.pumpSiteChangeSince {
            siteChangePanel(since: since)
        } else {
            fallback()
        }
    }

    /// Yellow "Pump site change" panel while no pod is in use (see `PumpSiteChange`).
    private func siteChangePanel(since: Date) -> some View {
        HStack {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.yellow)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.yellow.opacity(0.18)))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text("Pump site change")
                    .font(.subheadline).fontWeight(.semibold)
                    .foregroundStyle(Color.yellow)
                Text(PumpSiteChange.panelText(since: since))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(height: HomeLayout.bottomPanelHeight)
        .glassPanel(tint: .yellow, tintOpacity: 0.22, strokeOpacity: 0.45)
        .accessibilityElement(children: .combine)
    }

    private func panel(_ state: InsulinPause.State) -> some View {
        HStack {
            Image(systemName: "pause.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.red)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.red.opacity(0.18)))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(state.isAutomatic ? "Automatic insulin suspend" : "Manual insulin suspend")
                    .font(.subheadline).fontWeight(.semibold)
                    .foregroundStyle(Color.red)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(detailText(state, now: context.date))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }

            Spacer()

            Image(systemName: "xmark.app")
                .font(.title)
                .padding(.trailing, 8)
                .onTapGesture { showResumeConfirmation = true }
                .accessibilityLabel(Text("Resume insulin"))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { showResumeConfirmation = true }
        }
        .padding(.horizontal, 10)
        .frame(height: HomeLayout.bottomPanelHeight)
        .glassPanel(tint: .red, tintOpacity: 0.22, strokeOpacity: 0.45)
        .alert("Resume insulin now?", isPresented: $showResumeConfirmation) {
            Button("Resume insulin") {
                Task { @MainActor in try? await manager.resumeNow(source: .trio) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if state.isAutomatic {
                Text("Ends the automatic insulin suspend. It starts again only after glucose has been at or above the limit.")
            } else {
                Text("Ends the manual insulin suspend now.")
            }
        }
    }

    private func detailText(_ state: InsulinPause.State, now: Date) -> String {
        guard state.isAutomatic else {
            var parts = [String(localized: "since \(InsulinPause.timeText(state.startDate))")]
            if let endDate = state.endDate {
                parts.append(String(localized: "until \(InsulinPause.timeText(endDate))"))
                if let remaining = state.remaining(at: now), remaining > 0 {
                    parts.append(InsulinPause.remainingText(remaining))
                }
            }
            return parts.joined(separator: " · ")
        }
        var parts = [
            String(localized: "until ≥ \(state.resumeAtMgdl ?? AutoInsulinPause.resumeMgdl(manager.autoSettings)) mg/dL"),
            String(localized: "since \(InsulinPause.timeText(state.startDate))")
        ]
        if let mgdl = state.lastReadingMgdl {
            parts.append(String(localized: "now \(mgdl)"))
        }
        return parts.joined(separator: " · ")
    }
}
