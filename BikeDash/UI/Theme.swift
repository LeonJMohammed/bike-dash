import SwiftUI

/// The bike-computer look: black, big white condensed numbers, red buttons.
enum Theme {
    static let red = Color(red: 0.80, green: 0.0, blue: 0.0)
    static let darkRed = Color(red: 0.55, green: 0.0, blue: 0.0)
    static let divider = Color(white: 0.25)
    static let dim = Color(white: 0.55)
    static let warning = Color.orange
    static let paused = Color.yellow
    static let ok = Color.green
    /// Thin outlines in the OLED black ride theme.
    static let outline = Color(white: 0.35)
    /// The route line and route markers: the app icon's cyan (#06b6d4).
    static let route = Color(red: 0.024, green: 0.714, blue: 0.831)
    /// The workout button, rows and line: lime, apart from the route's cyan.
    static let workout = Color(red: 0.64, green: 0.90, blue: 0.21)
    /// Indoor mode (the switch and the INDOOR badge): violet, apart from the others.
    static let indoor = Color(red: 0.66, green: 0.55, blue: 0.98)
    /// The target gauge, as on a Garmin Edge: blue below, green in range, red above.
    static let gaugeBelow = Color(red: 0.23, green: 0.53, blue: 1.0)
    static let gaugeIn = Color(red: 0.20, green: 0.80, blue: 0.35)
    static let gaugeAbove = Color(red: 0.95, green: 0.22, blue: 0.20)

    /// Settings keys (read with @AppStorage).
    static let rideThemeKey = "rideTheme"
    static let albumColourKey = "musicAlbumColour"

    /// Tall bold numbers.
    static func number(_ size: CGFloat) -> Font {
        .system(size: size, weight: .bold).width(.condensed).monospacedDigit()
    }

    static let label = Font.system(size: 17, weight: .medium)
    static let buttonTitle = Font.system(size: 30, weight: .heavy).width(.condensed)
    static let buttonSubtitle = Font.system(size: 16, weight: .semibold).width(.condensed)
    static let barLabel = Font.system(size: 22, weight: .heavy).width(.condensed)
    static let tileLabel = Font.system(size: 14, weight: .semibold).width(.condensed)
    static let pillLabel = Font.system(size: 17, weight: .heavy).width(.condensed)
}

extension EnvironmentValues {
    /// Set on the ride screen in indoor mode: the lines and labels take this
    /// colour (the numbers stay white), so an indoor ride looks different at a glance.
    @Entry var rideAccent: Color? = nil
}

extension Theme {
    /// A dividing line: grey, or the ride accent dimmed a little.
    static func rule(_ accent: Color?) -> Color {
        accent.map { $0.opacity(0.7) } ?? divider
    }
}

struct HorizontalRule: View {
    @Environment(\.rideAccent) private var accent

    var body: some View {
        Theme.rule(accent).frame(height: 1)
    }
}

struct VerticalRule: View {
    @Environment(\.rideAccent) private var accent

    var body: some View {
        Theme.rule(accent).frame(width: 1)
    }
}

/// A label over a big number, centred in its cell.
struct MetricTile: View {
    let label: String
    let value: String
    let size: CGFloat
    var labelColor: Color = .white
    @Environment(\.rideAccent) private var accent

    var body: some View {
        VStack(spacing: size * 0.06) {
            Text(label)
                .font(Theme.label)
                .foregroundStyle(labelColor == .white ? (accent ?? .white) : labelColor)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(value)
                .font(Theme.number(size))
                .foregroundStyle(value == "--" ? Theme.dim : Color.white)
                .lineLimit(1)
                .minimumScaleFactor(0.4)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
