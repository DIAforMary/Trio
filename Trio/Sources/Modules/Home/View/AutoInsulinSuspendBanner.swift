import SwiftUI

/// Fork feature (branch `libre-1min-display`): red "Automatic insulin suspend"
/// panel on the home screen, in the place of the override / temp target panel,
/// for as long as an automatic insulin suspend runs (until the first reading ≥ the limit, default 80 mg/dL).
/// Otherwise shows `fallback` (the original adjustment panel) unchanged.
struct AutoInsulinSuspendBanner<Fallback: View>: View {
    @ObservedObject private var manager = InsulinPauseManager.shared
    @State private var showResumeConfirmation = false
    private let fallback: () -> Fallback

    init(@ViewBuilder fallback: @escaping () -> Fallback) {
        self.fallback = fallback
    }

    var body: some View {
        if let state = manager.state, state.isAutomatic {
            panel(state)
        } else {
            fallback()
        }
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
                Text("Automatic insulin suspend")
                    .font(.subheadline).fontWeight(.semibold)
                    .foregroundStyle(Color.red)
                Text(detailText(state))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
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
            Text("Ends the automatic insulin suspend. It starts again only after glucose has been at or above the limit.")
        }
    }

    private func detailText(_ state: InsulinPause.State) -> String {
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
