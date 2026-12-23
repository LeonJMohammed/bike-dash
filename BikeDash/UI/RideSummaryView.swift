import BikeDashCore
import SwiftUI

/// A finished ride's numbers, in the same tile style as the ride screen.
struct RideSummaryView: View {
    let record: RideRecord
    /// Set right after a ride: a DONE button that clears it for the next one.
    var onDone: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    Text(title)
                        .font(Theme.label)
                        .foregroundStyle(Color.white)
                        .padding(.vertical, 14)
                    HorizontalRule()
                    pair("DISTANCE", RideFormat.distance(record.distance), "MOVING TIME", RideFormat.clock(record.movingTime))
                    HorizontalRule()
                    pair(
                        "AVG SPEED", record.averageSpeed.map { RideFormat.speed($0) } ?? "--",
                        "MAX SPEED", RideFormat.speed(record.maxSpeed)
                    )
                    HorizontalRule()
                    if record.indoor == true {
                        pair("AVG PACE", RideFormat.pace(record.averagePace), "ELAPSED", RideFormat.clock(record.elapsedTime))
                    } else {
                        pair("ASCENT", RideFormat.metres(record.ascent), "AVG PACE", RideFormat.pace(record.averagePace))
                    }
                    HorizontalRule()
                    pair(
                        "AVG HR", record.averageHeartRate.map { "\($0)" } ?? "--",
                        "MAX HR", record.maxHeartRate.map { "\($0)" } ?? "--"
                    )
                    HorizontalRule()
                    Text(footnote)
                        .font(.footnote)
                        .foregroundStyle(Theme.dim)
                        .multilineTextAlignment(.center)
                        .padding(.vertical, 12)
                    if let workout = record.workout {
                        HorizontalRule()
                        WorkoutSummarySection(result: workout)
                            .padding(.vertical, 14)
                    }
                    if !record.splits.isEmpty {
                        HorizontalRule()
                        SplitsTable(laps: record.splits)
                            .padding(.vertical, 14)
                    }
                }
            }
            if let onDone {
                Button(action: onDone) {
                    Text("DONE")
                        .font(Theme.buttonTitle)
                        .frame(maxWidth: .infinity, minHeight: 76)
                        .background(Theme.red)
                        .foregroundStyle(Color.white)
                }
                .buttonStyle(.plain)
            }
        }
        .background(Color.black.ignoresSafeArea())
    }

    /// Elapsed time, then the route and the battery used, when there are any.
    private var footnote: String {
        var lines = ["Elapsed \(RideFormat.clock(record.elapsedTime)) · Garmin has the full record"]
        if record.indoor == true { lines.append("Indoor ride: distance from the rear wheel on the trainer") }
        if let routeName = record.routeName { lines.append("Route: \(routeName)") }
        if let battery = record.batteryText { lines.append(battery) }
        return lines.joined(separator: "\n")
    }

    private var title: String {
        if onDone != nil { return record.indoor == true ? "INDOOR RIDE FINISHED" : "RIDE FINISHED" }
        return record.startedAt
            .formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute())
            .uppercased()
    }

    private func pair(_ leftLabel: String, _ leftValue: String, _ rightLabel: String, _ rightValue: String) -> some View {
        HStack(spacing: 0) {
            MetricTile(label: leftLabel, value: leftValue, size: 54)
            VerticalRule()
            MetricTile(label: rightLabel, value: rightValue, size: 54)
        }
        .frame(height: 110)
    }
}

/// The workout ridden: total time, steps done or skipped, time in the target,
/// and each step planned against actual with its averages and time in range.
struct WorkoutSummarySection: View {
    let result: WorkoutResult

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("WORKOUT · \(result.name.uppercased())")
                .font(Theme.label)
                .foregroundStyle(Theme.workout)
                .lineLimit(2)
            HStack(spacing: 0) {
                MetricTile(label: "TIME", value: WorkoutFormat.clock(result.seconds), size: 40)
                VerticalRule()
                MetricTile(label: "IN TARGET", value: result.scoreText ?? "--", size: 40)
                VerticalRule()
                MetricTile(label: "STEPS", value: "\(result.completed)/\(result.total)", size: 40)
            }
            .frame(height: 90)
            Text(stepsLine)
                .font(.footnote)
                .foregroundStyle(Theme.dim)
            Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("STEP").gridColumnAlignment(.leading)
                    Text("PLAN")
                    Text("TIME")
                    Text("BPM")
                    Text("RPM")
                    Text("KM/H")
                    Text("IN")
                }
                .font(Theme.tileLabel)
                .foregroundStyle(Theme.dim)
                ForEach(result.steps.filter { $0.status != .notReached }) { step in
                    GridRow {
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2).fill(step.kind.colour).frame(width: 5, height: 16)
                            Text(step.name).lineLimit(1)
                        }
                        .gridColumnAlignment(.leading)
                        Text(step.planned).foregroundStyle(Theme.dim)
                        Text(WorkoutFormat.clock(step.seconds))
                            .foregroundStyle(step.status == .skipped ? Theme.warning : Color.white)
                        Text(step.averageHeartRate.map { "\(Int($0.rounded()))" } ?? "--")
                        Text(step.averageCadence.map { "\(Int($0.rounded()))" } ?? "--")
                        Text(step.averageSpeedKph.map { String(format: "%.1f", $0) } ?? "--")
                        Text(step.inRange.map { "\(Int(($0 * 100).rounded()))%" } ?? "–")
                    }
                    .font(.system(size: 17, weight: .semibold).width(.condensed).monospacedDigit())
                    .foregroundStyle(Color.white)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
    }

    private var stepsLine: String {
        var parts = ["\(result.completed) of \(result.total) steps done"]
        if result.skipped > 0 { parts.append("\(result.skipped) skipped (orange)") }
        if result.endedEarly { parts.append("ended early") }
        return parts.joined(separator: " · ") + ". Kept on this phone only; the watch has the recording."
    }
}

/// Every lap of the ride: distance, moving time, average speed, heart rate
/// and cadence (while pedalling).
struct SplitsTable: View {
    let laps: [Lap]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("SPLITS")
                .font(Theme.label)
                .foregroundStyle(Color.white)
            Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("LAP").gridColumnAlignment(.leading)
                    Text("KM")
                    Text("TIME")
                    Text("KM/H")
                    Text("BPM")
                    Text("RPM")
                }
                .font(Theme.tileLabel)
                .foregroundStyle(Theme.dim)
                ForEach(laps) { lap in
                    GridRow {
                        Text("\(lap.number)")
                        Text(RideFormat.distance(lap.distance))
                        Text(RideFormat.clock(lap.movingTime))
                        Text(lap.averageSpeed.map { RideFormat.speed($0) } ?? "--")
                        Text(lap.averageHeartRate.map { "\($0)" } ?? "--")
                        Text(lap.averageCadence.map { "\($0)" } ?? "--")
                    }
                    .font(.system(size: 20, weight: .semibold).width(.condensed).monospacedDigit())
                    .foregroundStyle(Color.white)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
    }
}
