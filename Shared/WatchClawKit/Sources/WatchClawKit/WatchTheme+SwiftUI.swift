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
