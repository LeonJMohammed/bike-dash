import BikeDashCore
import SwiftUI

extension WorkoutStep.Kind {
    /// Each kind's colour: in the strip, the page header and the summary.
    var colour: Color {
        switch self {
        case .warmup: return Color(red: 0.35, green: 0.62, blue: 0.95)
        case .interval: return Color(red: 0.98, green: 0.45, blue: 0.20)
        case .recovery: return Color(red: 0.30, green: 0.78, blue: 0.45)
        case .rest: return Color(white: 0.55)
        case .cooldown: return Color(red: 0.45, green: 0.55, blue: 0.95)
        case .other: return Color(white: 0.7)
        }
    }

    var label: String { WorkoutStep.defaultName(self).uppercased() }
}

extension GaugeState {
    var colour: Color {
        switch self {
        case .below: return Theme.gaugeBelow
        case .inRange: return Theme.gaugeIn
        case .above: return Theme.gaugeAbove
        case .noData: return Theme.dim
        }
    }
}

/// The workout as bars: width by time, height by how hard (its target), colour
/// by kind. During the ride, finished steps are dimmed and a white line marks
/// where the rider is.
struct WorkoutProfile: View {
    let steps: [FlatStep]
    let zones: HeartRateZoneTable?
    /// The step being ridden and how far through it (0–1); nil in the preview.
    var current: Int?
    var fraction: Double = 0

    var body: some View {
        Canvas { context, size in
            let seconds = steps.map { max(20, $0.step.estimatedSeconds) }
            let total = max(1, seconds.reduce(0, +))
            let gap: CGFloat = steps.count > 60 ? 0 : 1
            var x: CGFloat = 0
            var marker: CGFloat?
            for (i, flat) in steps.enumerated() {
                let width = size.width * seconds[i] / total
                let height = size.height * WorkoutFormat.intensity(flat.step, zones: zones)
                let rect = CGRect(x: x, y: size.height - height, width: max(1, width - gap), height: height)
                var colour = flat.step.type.colour
                if let current, i < current { colour = colour.opacity(0.3) }
                context.fill(Path(rect), with: .color(colour))
                if i == current { marker = x + width * min(1, max(0, fraction)) }
                x += width
            }
            if let marker {
                context.fill(Path(CGRect(x: marker - 1.5, y: 0, width: 3, height: size.height)), with: .color(.white))
            }
        }
        .accessibilityLabel("Workout profile")
    }
}
