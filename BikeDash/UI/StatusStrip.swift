import BikeDashCore
import SwiftUI

/// The strip above the numbers: is each Bluetooth link up (heart rate, speed,
/// cadence), and is GPS in use. Before a ride it holds the OUTDOOR / INDOOR
/// switch; on an indoor ride, an INDOOR badge.
struct StatusStrip: View {
    let ride: RideController
    let now: Date
    @AppStorage(Theme.rideThemeKey) private var themeSetting = RideTheme.default.rawValue

    var body: some View {
        HStack(spacing: 14) {
            StatusDot(label: "HR", color: heartRateColor)
            StatusDot(label: "SPEED", color: sensorColor(.speed))
            StatusDot(label: "CADENCE", color: sensorColor(.cadence))
            Spacer(minLength: 0)
            if ride.session.state == .idle {
                // Before a ride: the OUTDOOR / INDOOR switch (the GPS badge would crowd it).
                ModeSwitch(indoor: ride.indoor) { ride.setIndoor(!ride.indoor) }
            } else if ride.session.indoor {
                Badge(text: "INDOOR", fill: Theme.indoor, ink: .black)
            } else {
                switch ride.speedSource {
                case .gpsFallback: Badge(text: "GPS FALLBACK", fill: Theme.warning, ink: .black)
                case .gps:
                    if RideTheme(stored: themeSetting).outlinesControls {
                        Text("GPS")
                            .font(Theme.tileLabel)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .overlay(Capsule().strokeBorder(Theme.outline, lineWidth: 1))
                            .foregroundStyle(Color.white)
                    } else {
                        Badge(text: "GPS", fill: Color(white: 0.22), ink: .white)
                    }
                case .sensor: EmptyView()
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
    }

    /// Green with a reading, orange while it looks or waits, grey when Bluetooth is unavailable.
    private var heartRateColor: Color {
        if ride.heartRate.bpm(at: now) != nil { return Theme.ok }
        switch ride.heartRate.state {
        case .bluetoothOff, .notAllowed, .unsupported: return Theme.dim
        default: return Theme.warning
        }
    }

    /// Green when connected, orange while waiting for it to wake up, grey when
    /// none is paired or Bluetooth is unavailable.
    private func sensorColor(_ role: CyclingSensorService.Role) -> Color {
        guard ride.sensors.bluetooth == .on, let link = ride.sensors.link(role) else { return Theme.dim }
        return link == .connected ? Theme.ok : Theme.warning
    }
}

private struct StatusDot: View {
    let label: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 9, height: 9)
            Text(label)
                .font(Theme.tileLabel)
                .foregroundStyle(color == Theme.dim ? Theme.dim : Color.white)
        }
    }
}

private struct Badge: View {
    let text: String
    let fill: Color
    let ink: Color

    var body: some View {
        Text(text)
            .font(Theme.tileLabel)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(fill, in: Capsule())
            .foregroundStyle(ink)
    }
}

/// Before a ride: OUTDOOR or INDOOR, a tap switches. Indoors (a wheel-on
/// trainer) speed and distance come from the wheel sensor only, with no GPS.
private struct ModeSwitch: View {
    let indoor: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 5) {
                Image(systemName: indoor ? "house.fill" : "sun.max.fill")
                    .font(.system(size: 12, weight: .bold))
                Text(indoor ? "INDOOR" : "OUTDOOR")
                    .font(Theme.tileLabel)
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.dim)
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
            .overlay(Capsule().strokeBorder(indoor ? Theme.indoor : Theme.outline, lineWidth: 1.5))
            .foregroundStyle(indoor ? Theme.indoor : Color.white)
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(indoor ? "Indoor ride" : "Outdoor ride")
        .accessibilityHint("Switches between outdoor and indoor")
    }
}
