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
    /// The theme OnAir's screens draw with.
    @Entry public var watchTheme: WatchTheme = .cloudy
}

extension WatchTheme {
    /// The theme's signature color, shared by the watch, the iPhone and the Mac: its first
    /// activity color (pale blue in Cloudy). Buttons and marks that should stand out use it.
    public var accent: Color { accentHex.color }

    /// Text and symbols drawn on `accent`: black or white, whichever reads better.
    public var onAccent: Color { accentHex.luminance > 0.4 ? .black : .white }

    private var accentHex: HexColor { colors.activity.first ?? colors.listening.background }
}
