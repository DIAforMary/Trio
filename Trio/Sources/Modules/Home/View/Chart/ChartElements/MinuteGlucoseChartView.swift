import Charts
import Foundation
import SwiftUI

/// Fork feature (DIAforMary/Trio): Libre 3 minute readings as small, faded dots behind
/// Trio's 5-minute glucose dots, with the same colors. Display only: the data comes from
/// `MinuteGlucoseStore`, never from `GlucoseStored`.
struct MinuteGlucoseChartView: ChartContent {
    let readings: [BloodGlucose]
    let units: GlucoseUnits
    let highGlucose: Decimal
    let lowGlucose: Decimal
    let currentGlucoseTarget: Decimal
    let glucoseColorScheme: GlucoseColorScheme

    var body: some ChartContent {
        ForEach(readings) { reading in
            let value = units == .mgdL ? Decimal(reading.minuteMgdl) : Decimal(reading.minuteMgdl).asMmolL
            PointMark(
                x: .value("Time", reading.dateString, unit: .second),
                y: .value("Value", value)
            )
            .foregroundStyle(color(for: reading).opacity(0.45))
            .symbolSize(7)
            .symbol(.circle)
        }
    }

    private func color(for reading: BloodGlucose) -> Color {
        GlucoseChartView.pointColor(
            glucose: Decimal(reading.minuteMgdl),
            highGlucose: highGlucose,
            lowGlucose: lowGlucose,
            currentGlucoseTarget: currentGlucoseTarget,
            glucoseColorScheme: glucoseColorScheme
        )
    }
}
