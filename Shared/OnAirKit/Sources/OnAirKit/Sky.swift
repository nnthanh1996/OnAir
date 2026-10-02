import Foundation

/// Which screen a sky is for.
public enum SkyState: Sendable, CaseIterable {
    case listening, working, question, sent, offline
}

/// What fills a sky besides its color: clouds by day, stars by night, dark clouds in a storm.
public enum SkyScene: Sendable, Equatable {
    case clouds, stars, storm
}

/// The backdrop of a screen: three colors from the top of the sky down to the horizon.
public struct Sky: Sendable, Equatable {
    public var top: HexColor
    public var mid: HexColor
    public var horizon: HexColor
    /// The text on this sky is dark (a pale theme), so glass on it is tinted light.
    public var darkText: Bool
    public var scene: SkyScene
    /// Animated weather over the sky, and the screen it is for (how busy it gets).
    public var weather: WatchTheme.Weather?
    public var state: SkyState

    public init(top: HexColor, mid: HexColor, horizon: HexColor, darkText: Bool = false, scene: SkyScene = .clouds,
                weather: WatchTheme.Weather? = nil, state: SkyState = .listening) {
        self.top = top
        self.mid = mid
        self.horizon = horizon
        self.darkText = darkText
        self.scene = scene
        self.weather = weather
        self.state = state
    }

    /// A choice that couldn't be sent. Red on purpose in every theme: it must read as a failure.
    public static let storm = Sky(top: "#14141F", mid: "#3A2233", horizon: "#8A2E36", scene: .storm)
}

extension WatchTheme {
    /// The colors the theme gives one screen.
    public func screenColors(_ state: SkyState) -> ScreenColors {
        switch state {
        case .listening: colors.listening
        case .working: colors.working
        case .question: colors.question
        case .sent: colors.sent
        case .offline: colors.notConnected
        }
    }

    /// The sky for a screen: the theme's own three colors, or one derived from the screen's
    /// color (darker above, lighter at the horizon) for themes that don't define one.
    public func sky(_ state: SkyState) -> Sky {
        let screen = screenColors(state)
        let stops = screen.sky.flatMap { $0.count == 3 ? $0 : nil }
            ?? [screen.background.darkened(0.35), screen.background, screen.background.lightened(0.4)]
        return Sky(top: stops[0], mid: stops[1], horizon: stops[2],
                   darkText: screen.foreground.luminance < 0.4,
                   scene: state == .offline ? .stars : .clouds,
                   weather: state == .offline ? nil : weather, state: state)
    }
}
