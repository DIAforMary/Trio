import CoreData
import LoopKit
import SwiftUI

struct CurrentGlucoseView: View {
    let timerDate: Date
    let units: GlucoseUnits
    let alarm: GlucoseAlarm?
    let lowGlucose: Decimal
    let highGlucose: Decimal
    let cgmAvailable: Bool
    var currentGlucoseTarget: Decimal
    let glucoseColorScheme: GlucoseColorScheme
    let glucose: [GlucoseStored] // This contains the last two glucose values, no matter if its manual or a cgm reading

    /// Drives the outer ring.
    var cgmProgress: DeviceLifecycleProgress?
    /// CGM status highlight, rendered verbatim.
    var cgmStatus: CgmDisplayState?
    /// Sensor expiration — fallback tag when `cgmStatus` is nil.
    var cgmSensorExpiresAt: Date?
    /// Wall-clock end of the warmup window. Drives the warmup countdown tag.
    var cgmWarmupEndsAt: Date?

    /// Fork feature (DIAforMary/Trio, branch libre-1min-display): Libre 3
    /// minute readings of the last 15 minutes (oldest first) and how the
    /// bubble shows them. DISPLAY ONLY: nothing here is stored, uploaded or
    /// passed on; `glucose` (5-minute values from GlucoseStored) stays the
    /// source for the arrow, freshness, staleness and everything outside
    /// this view. With mode `.off` the bubble is exactly original Trio.
    var minuteReadings: [MinuteGlucoseReading] = []
    var minuteBubbleMode: MinuteBubbleMode = .off

    @State private var rotationDegrees: Double = 0.0
    @State private var angularGradient = AngularGradient(colors: [
        Color(red: 0.7215686275, green: 0.3411764706, blue: 1),
        Color(red: 0.6235294118, green: 0.4235294118, blue: 0.9803921569),
        Color(red: 0.4862745098, green: 0.5450980392, blue: 0.9529411765),
        Color(red: 0.3411764706, green: 0.6666666667, blue: 0.9254901961),
        Color(red: 0.262745098, green: 0.7333333333, blue: 0.9137254902),
        Color(red: 0.7215686275, green: 0.3411764706, blue: 1)
    ], center: .center, startAngle: .degrees(270), endAngle: .degrees(-90))

    @Environment(\.colorScheme) var colorScheme

    var body: some View {
        let triangleColor = Color(red: 0.262745098, green: 0.7333333333, blue: 0.9137254902)

        if cgmAvailable {
            if let stale = stalenessState {
                // Compact error/transition state — same styles as the
                // empty-state "Add CGM" layout below, just colored by tier.
                VStack(alignment: .center, spacing: 12) {
                    HStack {
                        Image(systemName: stale.imageName)
                            .font(.body)
                            .imageScale(.large)
                            .foregroundStyle(stale.color)
                    }
                    HStack {
                        Text(stale.label)
                            .font(.caption).bold()
                            .foregroundStyle(stale.color)
                    }
                }.frame(alignment: .top)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(stale.label))
            } else {
                // Bobble renders at 0.9 to leave breathing room for the right
                // panel + pump view siblings; the compact and empty-state
                // branches above and below already fit at 1.0.
                bobbleAndTag(triangleColor: triangleColor)
                    .scaleEffect(0.9)
            }
        } else {
            VStack(alignment: .center, spacing: 12) {
                HStack
                    {
                        // no cgm defined so display a generic CGM
                        Image(systemName: "sensor.tag.radiowaves.forward.fill").font(.body).imageScale(.large)
                    }
                HStack {
                    Text("Add CGM").font(.caption).bold()
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 100)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.frame(alignment: .top)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Add CGM"))
                .accessibilityAddTraits(.isButton)
        }
    }

    @ViewBuilder private func bobbleAndTag(triangleColor: Color) -> some View {
        ZStack {
            Circle()
                .fill(triangleColor)
                .frame(width: 124, height: 124)
                .blur(radius: 24)
                .opacity(colorScheme == .dark ? 0.32 : 0.20)

            if let progress = cgmProgress, shouldShowArc {
                SensorLifecycleArcView(
                    progress: progress.percentComplete,
                    progressState: progress.progressState
                )
            }

            TrendShape(gradient: angularGradient, color: triangleColor, showArrow: true, cutouts: trendCutouts)
                .rotationEffect(.degrees(rotationDegrees))

            VStack(alignment: .center) {
                bobbleContent()
            }
        }
        .overlay(alignment: .bottom) {
            // Overlay (not VStack) so the tag doesn't push siblings down;
            // hidden when the trend arrow rotates toward 6 o'clock.
            if let tag = tagLabel, !trendIsDownward {
                SensorStatusTagView(text: tag.text, theme: tag.theme, iconSystemName: tag.icon)
                    .offset(y: 14)
                    .zIndex(1)
            }
        }
        .onChange(of: glucose.last?.directionEnum) {
            withAnimation {
                switch glucose.last?.directionEnum {
                case .doubleUp,
                     .singleUp,
                     .tripleUp:
                    rotationDegrees = -90
                case .fortyFiveUp:
                    rotationDegrees = -45
                case .flat:
                    rotationDegrees = 0
                case .fortyFiveDown:
                    rotationDegrees = 45
                case .doubleDown,
                     .singleDown,
                     .tripleDown:
                    rotationDegrees = 90
                case nil,
                     .notComputable,
                     .rateOutOfRange:
                    rotationDegrees = 0
                default:
                    rotationDegrees = 0
                }
            }
        }
        // read the value, range, trend, delta and age as one element instead of fragments
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(bobbleAccessibilityLabel))
    }

    /// Newest fresh minute reading for the bubble, or `nil` (then the bubble
    /// shows plain 5-minute data). Only while the 5-minute reading itself is
    /// fresh, so all staleness handling stays with the 5-minute data.
    private var minuteInfo: MinuteBubbleInfo? {
        guard minuteBubbleMode != .off, isReadingFresh else { return nil }
        return MinuteBubbleInfo.make(readings: minuteReadings, lastFiveMinuteDate: glucose.last?.date, now: Date())
    }

    /// `true` when the big number shows the minute reading.
    private var showsMinuteAsMainValue: Bool {
        minuteBubbleMode == .mainValue && minuteInfo != nil
    }

    /// Delta for the minute reading as main value: change over the last
    /// 5 minutes of minute readings, so it keeps the usual 5-minute meaning.
    private func minuteDelta(_ info: MinuteBubbleInfo) -> String {
        guard let change = info.fiveMinuteDelta else { return "--" }
        let value = units == .mmolL ? Decimal(change).asMmolL : Decimal(change)
        return deltaFormatter.string(from: value as NSNumber) ?? "--"
    }

    private func minuteValueString(_ mgdl: Int) -> String {
        if mgdl >= 400 { return "HIGH" }
        return units == .mgdL ? Decimal(mgdl).description : Decimal(mgdl).formattedAsMmolL
    }

    private var delta: String {
        guard glucose.count >= 2 else {
            return "--"
        }

        let lastGlucose = Decimal(glucose.last?.glucose ?? 0)
        let secondLastGlucose = Decimal(glucose.first?.glucose ?? 0)
        return (lastGlucose - secondLastGlucose).formattedDelta(for: units)
    }

    /// Spoken trend from the CGM direction arrow (which is otherwise image-only).
    private var trendDescription: String? {
        switch glucose.last?.directionEnum {
        case .doubleUp,
             .tripleUp:
            return String(localized: "rising quickly", comment: "Accessibility: glucose trend")
        case .singleUp:
            return String(localized: "rising", comment: "Accessibility: glucose trend")
        case .fortyFiveUp:
            return String(localized: "rising slowly", comment: "Accessibility: glucose trend")
        case .flat:
            return String(localized: "steady", comment: "Accessibility: glucose trend")
        case .fortyFiveDown:
            return String(localized: "falling slowly", comment: "Accessibility: glucose trend")
        case .singleDown:
            return String(localized: "falling", comment: "Accessibility: glucose trend")
        case .doubleDown,
             .tripleDown:
            return String(localized: "falling quickly", comment: "Accessibility: glucose trend")
        default:
            return nil
        }
    }

    /// Spoken range so the glucose value isn't conveyed by color alone.
    private func rangeDescription(for glucoseValue: Int16) -> String {
        let value = Decimal(glucoseValue)
        if value < lowGlucose {
            return String(localized: "below range", comment: "Accessibility: glucose range")
        }
        if value > highGlucose {
            return String(localized: "above range", comment: "Accessibility: glucose range")
        }
        return String(localized: "in range", comment: "Accessibility: glucose range")
    }

    /// One combined VoiceOver description for the bobble, e.g.
    /// "Glucose 79 mg/dL, in range, falling, delta -2, 1 minute ago".
    private var bobbleAccessibilityLabel: String {
        guard let glucoseValue = glucose.last?.glucose, let date = glucose.last?.date, isReadingFresh else {
            return String(localized: "Glucose unavailable", comment: "Accessibility: no fresh glucose")
        }
        // Fork feature (libre-1min-display)
        if let info = minuteInfo {
            if minuteBubbleMode == .minuteWithFootnote {
                return minuteFootnoteAccessibilityText(info)
            }
            if minuteBubbleMode == .mainValue {
                var parts = [
                    String(localized: "Glucose, 1-minute reading") + " \(minuteValueString(info.mgdl)) \(units.rawValue)"
                ]
                let change = minuteDelta(info)
                if change != "--" { parts.append(String(localized: "change over 5 minutes") + " \(change)") }
                parts.append(TimeAgoFormatter.minutesAgoAccessible(from: info.date))
                return parts.joined(separator: ", ")
            }
        }
        let valueString = glucoseValue == 400
            ? String(localized: "high", comment: "Accessibility: glucose is at the top of the scale")
            : Decimal(glucoseValue).formatted(for: units)
        var parts = [String(localized: "Glucose", comment: "Accessibility: glucose label") + " \(valueString) \(units.rawValue)"]
        parts.append(rangeDescription(for: glucoseValue))
        if let trend = trendDescription { parts.append(trend) }
        if delta != "--" {
            parts.append(String(localized: "delta", comment: "Accessibility: glucose delta") + " \(delta)")
        }
        parts.append(date.formattedSpokenTimeAgo())
        // Fold in the sensor-lifecycle tag (warmup countdown, "expired", "stabilizing") so
        // it is spoken; the visual tag is a child that the ignore above would otherwise drop.
        if let tag = tagLabel, !trendIsDownward, !tag.text.isEmpty {
            parts.append(tag.spoken)
        }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder private func bobbleContent() -> some View {
        if minuteBubbleMode == .minuteWithFootnote, let info = minuteInfo {
            minuteFootnoteContent(info)
        } else if showsMinuteAsMainValue, let info = minuteInfo {
            minuteMainValueContent(info)
        } else {
            fiveMinuteContent()
        }
    }

    /// Fork feature (libre-1min-display): big number = newest minute reading,
    /// delta = change over 5 minutes, small "1-min" marker.
    @ViewBuilder private func minuteMainValueContent(_ info: MinuteBubbleInfo) -> some View {
        Text("1-min")
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle(.secondary)
        HStack {
            Text(minuteValueString(info.mgdl))
                .font(.system(size: 40, weight: .bold, design: .rounded))
                .foregroundStyle(glucoseColor(for: Int16(clamping: info.mgdl)))
        }
        HStack {
            Group {
                Text(TimeAgoFormatter.minutesAgo(from: info.date))
                Text(minuteDelta(info))
            }
            .font(.callout).fontWeight(.bold)
            .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.9) : Color.secondary)
        }
        .frame(alignment: .top)
    }

    /// Fork feature (libre-1min-display), mode "Minute value with 5-min footnote":
    ///
    ///        118        ← newest minute reading (big)
    ///      #3 (+2)      ← reading number in the 5-minute cycle, change from the previous minute reading
    ///   5-min 112 (+6)  ← last 5-minute value, total change since it
    @ViewBuilder private func minuteFootnoteContent(_ info: MinuteBubbleInfo) -> some View {
        Text(minuteValueString(info.mgdl))
            .font(.system(size: 40, weight: .bold, design: .rounded))
            .foregroundStyle(glucoseColor(for: Int16(clamping: info.mgdl)))
            .lineLimit(1)
            .minimumScaleFactor(0.7)

        VStack(spacing: 0) {
            Text(minuteNumberLine(info))
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.9) : Color.secondary)
            if let footnote = fiveMinuteFootnote(info) {
                Text(footnote)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    /// Position of the reading in the 5-minute cycle: #1 … #4 for the minute
    /// readings after a 5-minute reading, #5 for the 5-minute reading itself.
    private func minuteNumber(_ info: MinuteBubbleInfo) -> Int? {
        guard let minutes = info.minutesAfterFiveMinuteReading else { return nil }
        return minutes <= 0 ? 5 : minutes
    }

    /// Signed change in display units, "±0" when equal.
    private func signedChange(_ change: Int) -> String {
        guard change != 0 else { return "±0" }
        let converted = units == .mmolL ? Decimal(change).asMmolL : Decimal(change)
        return (deltaFormatter.string(from: converted as NSNumber) ?? "\(change)")
            .trimmingCharacters(in: .whitespaces)
    }

    /// "#3 (+2)": reading number and change from the previous minute reading.
    private func minuteNumberLine(_ info: MinuteBubbleInfo) -> String {
        let change = info.oneMinuteDelta.map { signedChange($0) } ?? "--"
        guard let number = minuteNumber(info) else { return "(\(change))" }
        return "#\(number) (\(change))"
    }

    /// "5-min 112 (+6)": last 5-minute value and the total change from it to
    /// the newest minute reading. `nil` without a 5-minute value.
    private func fiveMinuteFootnote(_ info: MinuteBubbleInfo) -> String? {
        guard let fiveMinuteValue = glucose.last?.glucose else { return nil }
        let total = info.mgdl - Int(fiveMinuteValue)
        return "5-min \(minuteValueString(Int(fiveMinuteValue))) (\(signedChange(total)))"
    }

    private func minuteFootnoteAccessibilityText(_ info: MinuteBubbleInfo) -> String {
        var parts = [String(localized: "Glucose, 1-minute reading") + " \(minuteValueString(info.mgdl)) \(units.rawValue)"]
        if let number = minuteNumber(info) {
            parts.append(String(localized: "reading") + " \(number) " + String(localized: "of 5"))
        }
        if let change = info.oneMinuteDelta {
            parts.append(String(localized: "change from previous minute") + " \(signedChange(change))")
        }
        if let footnote = fiveMinuteFootnote(info) {
            parts.append(footnote)
        }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder private func fiveMinuteContent() -> some View {
        HStack {
            if let glucoseValue = glucose.last?.glucose, isReadingFresh {
                let displayGlucose = Decimal(glucoseValue).formatted(for: units)
                Text(glucoseValue == 400 ? "HIGH" : displayGlucose)
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .foregroundStyle(glucoseColor(for: glucoseValue))
            } else {
                Text("– –")
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
        if let date = glucose.last?.date, isReadingFresh {
            HStack {
                Group {
                    Text(date.formattedTimeAgo())
                    Text(delta)
                }
                .font(.callout).fontWeight(.bold)
                .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.9) : Color.secondary)
            }
            .frame(alignment: .top)
        }
    }

    /// Matches `APSManager`'s loop-input freshness gate — readings older than
    /// 12 minutes (one missed CGM transmission on a 5-min schedule) get
    /// masked to dashes. Handles warmup + sensor failure naturally: no
    /// fresh data → no number on the bobble.
    private var isReadingFresh: Bool {
        guard let date = glucose.last?.date else { return false }
        return Date().timeIntervalSince(date) < 12 * 60
    }

    private var trendIsDownward: Bool { rotationDegrees >= 90 }

    private var trendCutouts: Int {
        switch glucose.last?.directionEnum {
        case .doubleDown,
             .doubleUp: 1
        case .tripleDown,
             .tripleUp: 2
        default: 0
        }
    }

    /// Error/transition states (sensor expired, sensor failure, signal loss,
    /// stabilizing, etc.) collapse the bobble to a compact symbol-over-label
    /// view — the bobble's purpose is to show glucose, so a fresh-reading-less
    /// bobble with arc + dashes obscures rather than informs. Warmup is the
    /// exception: it's a short, expected lifecycle phase and the arc + tag
    /// countdown carry useful info, so the bobble stays.
    private var stalenessState: (imageName: String, label: String, color: Color)? {
        guard !isReadingFresh,
              !isInWarmup,
              let status = cgmStatus,
              !status.imageName.isEmpty
        else { return nil }
        let color: Color
        switch status.status {
        case .critical: color = .loopRed
        case .warning: color = .orange
        case .normal: color = .secondary
        }
        // LibreLoop/G7 split labels with "\n" for their two-line native pills;
        // collapse to spaces so the compact label reads cleanly.
        let oneLine = status.localizedMessage.replacingOccurrences(of: "\n", with: " ")
        return (status.imageName, oneLine, color)
    }

    /// A status the user has to act on — sensor issue, signal loss, failure.
    /// Not gated by sensor age: it is the reason the readings stopped making
    /// sense, whether the sensor is on day two or day ten.
    private var statusDemandsAttention: Bool {
        guard let status = cgmStatus else { return false }
        return status.status != .normal
    }

    /// Arc shown for warmup, the last 48 h of a time-based sensor (incl.
    /// grace period), or any non-normal state from a battery-based manager.
    private var shouldShowArc: Bool {
        // Bridge faults must remain visible even with fresh glucose and a distant expiry.
        if cgmStatus?.alwaysShow == true { return true }
        if isInWarmup { return true }
        if let expiresAt = cgmSensorExpiresAt {
            return expiresAt.timeIntervalSinceNow <= 48 * 60 * 60
        }
        return cgmProgress?.progressState != .normalCGM
    }

    /// Prefer structured bridge state; retain the string fallback for existing LoopKit managers.
    private var isInWarmup: Bool {
        if let isWarmingUp = cgmStatus?.isWarmingUp { return isWarmingUp }
        guard let message = cgmStatus?.localizedMessage else { return false }
        let lowered = message.lowercased()
        return lowered.contains("warming up") || lowered.contains("warmup")
    }

    private var isStabilizing: Bool {
        cgmStatus?.localizedMessage.lowercased().contains("stabilizing") ?? false
    }

    /// Warmup → hourglass + countdown; stabilizing → hourglass + "Stabilizing"
    /// (no countdown — duration is sensor-driven); outside warmup/stabilizing
    /// the tag is gated to the same 48h window as the arc.
    private var tagLabel: (text: String, spoken: String, theme: SensorStatusTagTheme, icon: String?)? {
        if isInWarmup {
            if let endsAt = cgmWarmupEndsAt {
                let remaining = Duration.seconds(endsAt.timeIntervalSinceNow)
                return (
                    remaining.formattedTimeSpan(.largestTwoUnits),
                    remaining.formattedSpokenTimeSpan(.largestTwoUnits),
                    .orange,
                    "hourglass"
                )
            }
            return ("Warming up", "Warming up", .orange, "hourglass")
        }
        if isStabilizing {
            return ("Stabilizing", "Stabilizing", .orange, "hourglass")
        }
        if let status = cgmStatus {
            // Only the normal tier is gated to the arc's 48h window; a warning
            // or critical status has to show whatever the sensor's age.
            guard statusDemandsAttention || shouldShowArc else { return nil }
            // LibreLoop's cgmStatusHighlight uses "\n" to split two-line pill
            // labels ("Signal\nLoss", "Sensor\nWarmup"); we render in a
            // single-line tag, so collapse newlines to spaces here.
            let oneLine = status.localizedMessage.replacingOccurrences(of: "\n", with: " ")
            return (oneLine, oneLine, theme(for: status.status), nil)
        }
        guard shouldShowArc else { return nil }
        if let expiresAt = cgmSensorExpiresAt {
            let remaining = Duration.seconds(expiresAt.timeIntervalSinceNow)
            let theme: SensorStatusTagTheme
            switch cgmProgress?.progressState {
            case .critical: theme = .red
            case .warning: theme = .orange
            default: theme = .green
            }
            return (
                remaining.formattedTimeSpan(.largestTwoUnits),
                remaining.formattedSpokenTimeSpan(.largestTwoUnits),
                theme,
                nil
            )
        }
        return nil
    }

    private func theme(for status: CgmDisplayStatus) -> SensorStatusTagTheme {
        switch status {
        case .critical: return .red
        case .warning: return .orange
        case .normal: return .secondary
        }
    }

    private func glucoseColor(for glucoseValue: Int16) -> Color {
        // TODO: workaround for now: set low value to 55, to have dynamic color shades between 55 and user-set low (approx. 70); same for high glucose
        let hardCodedLow = Decimal(55)
        let hardCodedHigh = Decimal(220)
        let isDynamicColorScheme = glucoseColorScheme == .dynamicColor
        guard Decimal(glucoseValue) <= lowGlucose || Decimal(glucoseValue) >= highGlucose else {
            return Color.primary
        }
        return Trio.getDynamicGlucoseColor(
            glucoseValue: Decimal(glucoseValue),
            highGlucoseColorValue: isDynamicColorScheme ? hardCodedHigh : highGlucose,
            lowGlucoseColorValue: isDynamicColorScheme ? hardCodedLow : lowGlucose,
            targetGlucose: currentGlucoseTarget,
            glucoseColorScheme: glucoseColorScheme
        )
    }
}

struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()

        path.move(to: CGPoint(x: rect.midX, y: rect.minY + 15))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))

        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY), control: CGPoint(x: rect.midX, y: rect.midY + 10))

        path.closeSubpath()

        return path
    }
}

struct TrendShape: View {
    @Environment(\.colorScheme) var colorScheme

    let gradient: AngularGradient
    let color: Color
    var showArrow: Bool = true
    var cutouts: Int = 0

    var body: some View {
        HStack(alignment: .center) {
            ZStack {
                Group {
                    CircleShape(gradient: gradient)
                    if showArrow {
                        TriangleShape(color: color, cutouts: cutouts)
                    }
                }.shadow(color: Color.black.opacity(colorScheme == .dark ? 0.75 : 0.33), radius: colorScheme == .dark ? 5 : 3)
                CircleShape(gradient: gradient)
            }
        }
    }
}

struct CircleShape: View {
    @Environment(\.colorScheme) var colorScheme

    let gradient: AngularGradient

    var body: some View {
        Circle()
            .stroke(gradient, lineWidth: 6)
            .background(Circle().fill(Color.chart))
            .frame(width: 130, height: 130)
    }
}

struct TriangleShape: View {
    @Environment(\.colorScheme) var colorScheme

    let color: Color
    var cutouts = 0

    var body: some View {
        Triangle().fill(color)
            .overlay { CutArrow(cutouts: cutouts).fill(colorScheme == .dark ? Color.bgDarkBlue : Color(.systemGray6)) }
            .frame(width: 35, height: 35)
            .rotationEffect(.degrees(90))
            .offset(x: 85)
    }
}

/// The one (double) or two (triple) smaller arrows laid on `Triangle`.
struct CutArrow: Shape {
    let cutouts: Int

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let x = rect.midX
        func hole(tip: CGFloat, base: CGFloat, halfWidth: CGFloat) {
            path.move(to: CGPoint(x: x, y: rect.minY + rect.height * tip))
            path.addLine(to: CGPoint(x: x + rect.width * halfWidth, y: rect.minY + rect.height * base))
            path.addLine(to: CGPoint(x: x - rect.width * halfWidth, y: rect.minY + rect.height * base))
            path.closeSubpath()
        }
        if cutouts == 1 {
            hole(tip: 21 / 35, base: 27.5 / 35, halfWidth: 5 / 35)
        } else if cutouts == 2 {
            hole(tip: 19.5 / 35, base: 23.5 / 35, halfWidth: 3.5 / 35)
            hole(tip: 25 / 35, base: 29.5 / 35, halfWidth: 5.5 / 35)
        }
        return path
    }
}
