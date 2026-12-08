import Foundation

/// Workout words and numbers for the screens: durations, targets, the grouped
/// step list and how hard each step is (for the profile bars).
public enum WorkoutFormat {
    /// "8:00", "1:05:00".
    public static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        let h = s / 3600, m = (s % 3600) / 60, r = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, r) : String(format: "%d:%02d", m, r)
    }

    /// "400 m", "2.5 km", "20 km".
    public static func metres(_ meters: Double) -> String {
        if meters < 1000 { return "\(Int(meters.rounded())) m" }
        let km = meters / 1000
        return km == km.rounded() ? "\(Int(km)) km" : String(format: "%.1f km", km)
    }

    /// How long a step lasts: "8:00", "2 km", "Lap button", "until HR < 120".
    public static func duration(_ d: StepDuration) -> String {
        switch d.kind {
        case .time: return clock(d.seconds ?? 0)
        case .distance: return metres(d.meters ?? 0)
        case .lapButton: return "Lap button"
        case .hrBelow: return "until HR < \(Int(d.bpm ?? 0))"
        case .hrAbove: return "until HR > \(Int(d.bpm ?? 0))"
        }
    }

    /// "85–95 rpm", "Zone 3 · 143–164 bpm", "28–32 km/h", "no target".
    public static func target(_ t: WorkoutTarget) -> String {
        guard let r = t.range else { return "no target" }
        let span = "\(number(r.lowerBound))–\(number(r.upperBound))"
        switch t.kind {
        case .none: return "no target"
        case .hrZone: return "Zone \(t.zone ?? 0) · \(span) bpm"
        case .hrRange: return "\(span) bpm"
        case .cadence: return "\(span) rpm"
        case .speed: return "\(span) km/h"
        case .power: return "\(span) W"
        }
    }

    /// The unit after a live value.
    public static func unit(_ metric: WorkoutTarget.Metric) -> String {
        switch metric {
        case .heartRate: return "bpm"
        case .cadence: return "rpm"
        case .speed: return "km/h"
        case .power: return "W"
        }
    }

    static func number(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
    }

    /// "Sweet spot 8:00" (the target left out).
    public static func short(_ s: WorkoutStep) -> String { "\(s.name) \(duration(s.duration))" }

    /// "Recover 4:00 · no target".
    public static func line(_ s: WorkoutStep) -> String { "\(short(s)) · \(target(s.target))" }

    /// The preview's list: one line per step, a repeat as "3 × Sweet spot 8:00 / Recover 4:00".
    public static func groupedLines(_ items: [WorkoutItem]) -> [String] {
        items.map { item in
            switch item {
            case .step(let s): return line(s)
            case .repeat(let count, let steps):
                return "\(count) × " + groupedLines(steps).map { strip($0) }.joined(separator: " / ")
            }
        }
    }

    /// A repeat's inner lines without their "· no target" (kept short).
    private static func strip(_ line: String) -> String {
        line.hasSuffix(" · no target") ? String(line.dropLast(" · no target".count)) : line
    }

    /// How hard a step is, 0–1, for the profile bars: from its target where that
    /// says (zone, share of max heart rate, cadence or speed), else from its kind.
    public static func intensity(_ s: WorkoutStep, zones: HeartRateZoneTable?) -> Double {
        let t = s.target
        let fromTarget: Double?
        switch t.kind {
        case .hrZone:
            fromTarget = t.zone.map { Double($0) / 5 }
        case .hrRange:
            if let mid = t.middle, let table = zones, let max = table.zones.map(\.high).max(), max > 0 {
                let zone = table.zones.first { mid >= $0.low && mid <= $0.high }?.zone
                fromTarget = zone.map { Double($0) / 5 } ?? min(1, mid / max)
            } else {
                fromTarget = t.middle.map { min(1, $0 / 190) }
            }
        case .cadence:
            fromTarget = t.middle.map { min(1, max(0.2, ($0 - 50) / 60)) }
        case .speed:
            fromTarget = t.middle.map { min(1, max(0.2, $0 / 40)) }
        case .power:
            fromTarget = t.middle.map { min(1, max(0.2, $0 / 350)) }
        case .none:
            fromTarget = nil
        }
        if let fromTarget { return min(1, max(0.1, fromTarget)) }
        switch s.type {
        case .warmup: return 0.4
        case .interval: return 0.75
        case .recovery: return 0.25
        case .rest: return 0.15
        case .cooldown: return 0.3
        case .other: return 0.45
        }
    }
}
