import BikeDashCore
import SwiftUI

/// The workout page, after the Garmin Edge's: the step and where it sits, the
/// target gauge (blue below, green in range, red above) with the live value,
/// what's left of the step, heart rate, cadence, speed and workout time, the
/// next step, and the workout's bars with a marker. PREV, NEXT and END below.
struct WorkoutPage: View {
    let ride: RideController
    let runner: WorkoutRunner
    /// Indoors: violet labels and lines.
    @Environment(\.rideAccent) private var accent

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date
            VStack(spacing: 0) {
                StatusStrip(ride: ride, now: now)
                HorizontalRule()
                if runner.isRunning, let flat = runner.engine.current {
                    running(flat, now: now)
                } else {
                    finished
                }
            }
        }
    }

    // MARK: - Running

    private func running(_ flat: FlatStep, now: Date) -> some View {
        let engine = runner.engine
        let gauge = engine.mainGauge
        let secondary = engine.secondaryGauge
        return VStack(spacing: 0) {
            header(flat, engine: engine)
            HorizontalRule()
            if let gauge {
                TargetGaugeView(gauge: gauge, large: true, nudge: runner.nudge)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                if let secondary {
                    TargetGaugeView(gauge: secondary, large: false, nudge: nil)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 8)
                }
                HorizontalRule()
            }
            remaining(engine)
            HorizontalRule()
            fields(now: now, engine: engine, tall: gauge == nil)
            HorizontalRule()
            Text("Next: " + (engine.upcoming.map { WorkoutFormat.line($0.step) } ?? "workout done"))
                .font(.system(size: 18, weight: .semibold).width(.condensed))
                .foregroundStyle(Color.white.opacity(0.85))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            WorkoutProfile(steps: engine.steps, zones: engine.zones, current: engine.index, fraction: fraction(engine))
                .frame(height: 34)
                .padding(.horizontal, 14)
                .padding(.bottom, 6)
            controls
        }
    }

    private func header(_ flat: FlatStep, engine: WorkoutEngine) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 3)
                .fill(flat.step.type.colour)
                .frame(width: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(flat.step.name.uppercased())
                    .font(.system(size: 28, weight: .heavy).width(.condensed))
                    .foregroundStyle(flat.step.type.colour)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                HStack(spacing: 10) {
                    Text("Step \(flat.number) of \(engine.steps.count)")
                    if let n = flat.repeatIteration, let of = flat.repeatCount {
                        Text("\(WorkoutStep.defaultName(flat.step.type)) \(n) of \(of)")
                    }
                }
                .font(Theme.tileLabel)
                .foregroundStyle(Theme.dim)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(height: 64)
    }

    @ViewBuilder
    private func remaining(_ engine: WorkoutEngine) -> some View {
        VStack(spacing: 4) {
            switch engine.progress {
            case .time(let left, let fraction):
                bigNumber(WorkoutFormat.clock(left), label: "STEP TIME LEFT")
                ProgressBar(fraction: fraction)
            case .distance(let left, let fraction):
                bigNumber(WorkoutFormat.metres(left), label: "STEP DISTANCE LEFT")
                ProgressBar(fraction: fraction)
            case .open(let elapsed):
                bigNumber(WorkoutFormat.clock(elapsed), label: "TAP NEXT WHEN READY")
            case .heartRate(let elapsed, let bpm, let above):
                bigNumber(WorkoutFormat.clock(elapsed), label: "UNTIL HEART RATE \(above ? "ABOVE" : "BELOW") \(Int(bpm))")
            case nil:
                EmptyView()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    private func bigNumber(_ value: String, label: String) -> some View {
        VStack(spacing: 0) {
            Text(label)
                .font(Theme.label)
                .foregroundStyle(accent ?? Color.white)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(value)
                .font(Theme.number(78))
                .foregroundStyle(Color.white)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
    }

    private func fields(now: Date, engine: WorkoutEngine, tall: Bool) -> some View {
        let bpm = ride.heartRate.bpm(at: now)
        let cadence = ride.sensors.cadence(at: now)
        let speed = ride.speed(at: now)
        let size: CGFloat = tall ? 64 : 44
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                MetricTile(label: "HEART RATE", value: bpm.map(String.init) ?? "--", size: size)
                VerticalRule()
                MetricTile(label: "CADENCE", value: cadence.map { RideFormat.cadence($0) } ?? "--", size: size)
            }
            HorizontalRule()
            HStack(spacing: 0) {
                MetricTile(label: "SPEED", value: speed.map { RideFormat.speed($0) } ?? "--", size: size)
                VerticalRule()
                MetricTile(label: "WORKOUT TIME", value: RideFormat.clock(engine.elapsed), size: size)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var controls: some View {
        HStack(spacing: 10) {
            PillButton(symbol: "backward.end.fill", title: "PREV") { runner.previous() }
            PillButton(symbol: "forward.end.fill", title: "NEXT") { runner.next() }
            Spacer(minLength: 0)
            HoldButton(title: "HOLD TO END") { ride.endWorkout() }
        }
        .padding(.horizontal, 12)
        .frame(height: 60)
    }

    private func fraction(_ engine: WorkoutEngine) -> Double {
        switch engine.progress {
        case .time(_, let f), .distance(_, let f): return f
        default: return 0.5
        }
    }

    // MARK: - Done

    private var finished: some View {
        let result = runner.engine.result()
        return VStack(spacing: 16) {
            Spacer()
            Text(runner.engine.endedEarly ? "WORKOUT ENDED" : "WORKOUT COMPLETE")
                .font(.system(size: 40, weight: .heavy).width(.condensed))
                .foregroundStyle(Theme.workout)
            Text(result.name)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.white)
            HStack(spacing: 0) {
                MetricTile(label: "TIME", value: WorkoutFormat.clock(result.seconds), size: 44)
                VerticalRule()
                MetricTile(label: "IN TARGET", value: result.scoreText ?? "--", size: 44)
            }
            .frame(height: 100)
            Text("\(result.completed) of \(result.total) steps done" + (result.skipped > 0 ? ", \(result.skipped) skipped" : ""))
                .font(.headline)
                .foregroundStyle(Theme.dim)
            Text("The ride goes on. The whole workout is in the summary when you stop.")
                .font(.subheadline)
                .foregroundStyle(Theme.dim)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            PillButton(symbol: "xmark", title: "CLOSE WORKOUT PAGE") { ride.closeWorkoutPage() }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// The target as a horizontal gauge: the range marked in the middle, a marker
/// at the live value, coloured blue below, green in range, red above; the live
/// value large beside it and the range under it.
struct TargetGaugeView: View {
    let gauge: TargetGauge
    let large: Bool
    let nudge: NudgeDirection?

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: large ? 12 : 9) {
                GeometryReader { geo in
                    let span = displaySpan
                    let width = geo.size.width
                    let x = { (v: Double) in CGFloat((v - span.lowerBound) / (span.upperBound - span.lowerBound)) * width }
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color(white: 0.18))
                        Rectangle()
                            .fill(Theme.gaugeIn.opacity(gauge.state == .noData ? 0.25 : 0.45))
                            .frame(width: max(2, x(gauge.high) - x(gauge.low)))
                            .offset(x: x(gauge.low))
                        if let value = gauge.value {
                            let v = min(max(value, span.lowerBound), span.upperBound)
                            Capsule()
                                .fill(gauge.state.colour)
                                .frame(width: 8, height: geo.size.height + 10)
                                .offset(x: x(v) - 4)
                        }
                    }
                }
                .frame(height: large ? 26 : 16)
                Text(nudgeText ?? gauge.rangeText)
                    .font(large ? .system(size: 20, weight: .bold).width(.condensed) : Theme.tileLabel)
                    .foregroundStyle(nudgeText != nil ? gauge.state.colour : Color.white.opacity(0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            VStack(alignment: .trailing, spacing: 0) {
                Text(gauge.value.map { WorkoutFormat.number(for: $0, metric: gauge.metric) } ?? "--")
                    .font(Theme.number(large ? 64 : 34))
                    .foregroundStyle(gauge.state.colour)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Text(gauge.metric == .power ? "NO POWER SOURCE" : WorkoutFormat.unit(gauge.metric).uppercased())
                    .font(Theme.tileLabel)
                    .foregroundStyle(Theme.dim)
            }
            .frame(width: large ? 130 : 90, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private var nudgeText: String? {
        switch nudge {
        case .speedUp: return "SPEED UP"
        case .slowDown: return "SLOW DOWN"
        case nil: return nil
        }
    }

    /// The range in the middle third, with room either side.
    private var displaySpan: ClosedRange<Double> {
        let width = max(gauge.high - gauge.low, max(1, gauge.high * 0.08))
        return (gauge.low - width)...(gauge.high + width)
    }
}

private struct ProgressBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(white: 0.18))
                Capsule().fill(Theme.workout)
                    .frame(width: geo.size.width * min(1, max(0, fraction)))
            }
        }
        .frame(height: 8)
    }
}

/// A pill that needs a 1-second press (END), so a bump can't end the workout.
private struct HoldButton: View {
    let title: String
    let action: () -> Void
    @State private var pressing = false

    var body: some View {
        Text(title)
            .font(Theme.pillLabel)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 14)
            .frame(height: 48)
            .background {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Color.black
                        Theme.red.frame(width: pressing ? geo.size.width : 0)
                            .animation(pressing ? .linear(duration: 1) : .easeOut(duration: 0.15), value: pressing)
                    }
                }
                .clipShape(Capsule())
                .overlay { Capsule().strokeBorder(Theme.darkRed, lineWidth: 2) }
            }
            .foregroundStyle(Color.white)
            .contentShape(Capsule())
            .onLongPressGesture(minimumDuration: 1.0, maximumDistance: 40, perform: action,
                                onPressingChanged: { pressing = $0 })
    }
}

/// The full-screen workout banner: "NEXT" with the step coming in the last 3
/// seconds, the new step for 3 seconds after a change, and the end.
struct WorkoutBannerView: View {
    let banner: WorkoutRunner.Banner

    var body: some View {
        VStack(spacing: 14) {
            Text(title)
                .font(.system(size: 34, weight: .heavy).width(.condensed))
                .foregroundStyle(Color.black.opacity(0.7))
            Text(text)
                .font(.system(size: 52, weight: .heavy).width(.condensed))
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .minimumScaleFactor(0.5)
                .foregroundStyle(Color.black)
                .padding(.horizontal, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.workout)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        switch banner {
        case .upcoming: return "NEXT"
        case .now: return "NOW"
        case .done: return "WORKOUT"
        }
    }

    private var text: String {
        switch banner {
        case .upcoming(let line), .now(let line): return line.replacingOccurrences(of: " · ", with: "\n")
        case .done: return "COMPLETE"
        }
    }
}

extension WorkoutFormat {
    /// A live value as the gauge shows it: speed to a tenth, the rest whole.
    static func number(for value: Double, metric: WorkoutTarget.Metric) -> String {
        metric == .speed ? String(format: "%.1f", value) : String(Int(value.rounded()))
    }
}
