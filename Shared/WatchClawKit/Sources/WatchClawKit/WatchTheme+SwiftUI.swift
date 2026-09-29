import SwiftUI

extension HexColor {
    public var color: Color { Color(red: red, green: green, blue: blue) }
}

extension WatchTheme.FontStyle {
    public var design: Font.Design {
        switch self {
        case .default: .default
        case .rounded: .rounded
        case .monospaced: .monospaced
        case .serif: .serif
        }
    }
}

extension EnvironmentValues {
    /// The theme watchClaw's screens draw with.
    @Entry public var watchTheme: WatchTheme = .classic
}

extension WatchTheme {
    /// The theme's signature color, shared by the watch and the iPhone app: the listening
    /// screen's color, or the first activity color when that screen is itself dark (e.g.
    /// Midnight, Terminal).
    public var accent: Color { accentHex.color }

    /// Text and symbols drawn on `accent`: black or white, whichever reads better.
    public var onAccent: Color { accentHex.luminance > 0.4 ? .black : .white }

    /// `color` as a glow on a near-black screen, or the accent when `color` is too dark to show.
    public func glow(from color: HexColor) -> Color {
        color.luminance < 0.02 ? accent : color.color
    }

    private var accentHex: HexColor {
        let listening = colors.listening.background
        return listening.luminance < 0.02 ? colors.activity.first ?? listening : listening
    }
}
