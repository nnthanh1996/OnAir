import SwiftUI

/// A sky and the ink to write on it. Screens set it once (`.environment(\.skyStyle, …)`) and the
/// shared pieces below (porthole, chip, cabin glass) follow it.
public struct SkyStyle: Sendable, Equatable {
    public var sky: Sky
    public var ink: Color

    public init(sky: Sky, ink: Color) {
        self.sky = sky
        self.ink = ink
    }

    public init(theme: WatchTheme, state: SkyState) {
        self.init(sky: theme.sky(state), ink: theme.screenColors(state).foreground.color)
    }

    public static let storm = SkyStyle(sky: .storm, ink: .white)
}

extension EnvironmentValues {
    @Entry public var skyStyle = SkyStyle(theme: .cloudy, state: .listening)
}

extension Sky {
    /// The three colors as a vertical gradient.
    public var gradient: LinearGradient {
        LinearGradient(stops: [.init(color: top.color, location: 0), .init(color: mid.color, location: 0.5),
                               .init(color: horizon.color, location: 1)], startPoint: .top, endPoint: .bottom)
    }

    /// The tint of a pane of glass on this sky: the sky's own deep top color (cabin blue on a
    /// clear day), or white on a pale sky.
    public var glassTint: Color {
        darkText ? .white.opacity(0.42) : top.darkened(0.35).color.opacity(0.42)
    }

    /// Glass for a card that holds text: the same tint, stronger than a pane's, so the ink
    /// reads even on a pale horizon (white glass under white ink disappears there).
    public var cardTint: Color {
        darkText ? .white.opacity(0.6) : top.darkened(0.35).color.opacity(0.6)
    }
}

// MARK: - Backdrop

/// The whole-screen sky: gradient, a glow at the horizon, and clouds, stars or storm clouds.
public struct SkyBackdrop: View {
    let style: SkyStyle
    let cloudDepth: Double
    let sceneWidth: Double

    /// `cloudDepth` scales how much of the screen the cloud bank takes: 1 on a phone, less on a
    /// small screen where the text has to stay clear of it. `sceneWidth` is how wide the weather
    /// is drawn before scaling to the view: leave it on a watch or phone, raise it on a wide Mac window.
    public init(_ style: SkyStyle, cloudDepth: Double = 1, sceneWidth: Double = 208) {
        self.style = style
        self.cloudDepth = cloudDepth
        self.sceneWidth = sceneWidth
    }

    public var body: some View {
        let sky = style.sky
        GeometryReader { proxy in
            ZStack {
                sky.gradient
                RadialGradient(colors: [sky.horizon.color.opacity(0.6), .clear], center: UnitPoint(x: 0.5, y: 1),
                               startRadius: 0, endRadius: proxy.size.height * 0.75)
                if let weather = sky.weather {
                    WeatherScene(weather: weather, state: sky.state, windowed: false, logicalWidth: sceneWidth)
                } else {
                    switch sky.scene {
                    case .clouds:
                        CloudBank(tint: sky.horizon.lightened(sky.darkText ? 0.6 : 0.7).color, size: proxy.size, depth: cloudDepth)
                    case .stars:
                        StarField()
                    case .storm:
                        RadialGradient(colors: [Color(red: 1, green: 0.27, blue: 0.23).opacity(0.35), .clear],
                                       center: UnitPoint(x: 0.5, y: 0.3), startRadius: 0, endRadius: proxy.size.height * 0.55)
                        CloudBank(tint: Color(red: 0.2, green: 0.2, blue: 0.27), size: proxy.size, depth: cloudDepth)
                    }
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// Soft cumulus along the bottom of the screen.
private struct CloudBank: View {
    let tint: Color
    let size: CGSize
    let depth: Double

    var body: some View {
        ZStack {
            puff(x: 0.10, y: 0.93, width: 0.85, height: 0.30)
            puff(x: 0.52, y: 1.00, width: 1.00, height: 0.36)
            puff(x: 0.92, y: 0.94, width: 0.80, height: 0.30)
            puff(x: 0.30, y: 0.86, width: 0.55, height: 0.20)
            puff(x: 0.75, y: 0.87, width: 0.55, height: 0.20)
        }
    }

    private func puff(x: Double, y: Double, width: Double, height: Double) -> some View {
        Ellipse()
            .fill(RadialGradient(colors: [tint.opacity(0.95), tint.opacity(0.6), tint.opacity(0)],
                                 center: .center, startRadius: 0, endRadius: size.width * width / 2))
            .frame(width: size.width * width, height: size.height * height * depth)
            .position(x: size.width * x, y: size.height * (1 - (1 - y) * depth))
    }
}

/// A few stars for the night sky.
private struct StarField: View {
    private let stars: [(x: Double, y: Double, size: Double, opacity: Double)] = [
        (0.08, 0.06, 3, 0.8), (0.84, 0.10, 2, 0.7), (0.20, 0.30, 2, 0.5), (0.92, 0.36, 3, 0.7),
        (0.62, 0.05, 2, 0.5), (0.36, 0.14, 2, 0.6), (0.72, 0.24, 2, 0.5), (0.14, 0.52, 2, 0.4),
        (0.88, 0.58, 2, 0.5), (0.50, 0.40, 2, 0.35), (0.30, 0.66, 2, 0.35), (0.70, 0.72, 2, 0.4),
    ]

    var body: some View {
        GeometryReader { proxy in
            ForEach(stars.indices, id: \.self) { index in
                let star = stars[index]
                Circle()
                    .fill(.white.opacity(star.opacity))
                    .frame(width: star.size, height: star.size)
                    .position(x: proxy.size.width * star.x, y: proxy.size.height * star.y)
            }
        }
    }
}

// MARK: - Porthole

/// The airplane window: an oval pane of glass with a view of the sky, and whatever belongs
/// in the window (a symbol, a check, a bolt) on top. The same window is on the watch, the
/// iPhone and the Mac, and in the app icon.
public struct Porthole<Content: View>: View {
    @Environment(\.skyStyle) private var style
    let width: CGFloat
    let content: Content

    public init(width: CGFloat, @ViewBuilder content: () -> Content) {
        self.width = width
        self.content = content()
    }

    public var body: some View {
        let sky = style.sky
        let rim = width * 0.1
        ZStack {
            Color.clear.glassEffect(.clear.tint(sky.glassTint), in: .capsule)
            Capsule().strokeBorder(.white.opacity(0.5), lineWidth: 1.2)
            ZStack {
                sky.gradient
                LinearGradient(colors: [.white.opacity(0.28), .clear], startPoint: .topLeading, endPoint: .center)
                windowScene(sky)
                content
            }
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.3), lineWidth: 1))
            .padding(rim)
        }
        .frame(width: width, height: width * 4 / 3)
        .shadow(color: .black.opacity(0.28), radius: width * 0.16, y: width * 0.1)
    }

    /// What's outside the window.
    @ViewBuilder
    private func windowScene(_ sky: Sky) -> some View {
        if let weather = sky.weather {
            WeatherScene(weather: weather, state: sky.state, windowed: true)
        } else {
            stillScene(sky)
        }
    }

    @ViewBuilder
    private func stillScene(_ sky: Sky) -> some View {
        switch sky.scene {
        case .clouds:
            ZStack {
                cloud(x: 0.28, y: 0.92, w: 1.1, h: 0.45, tint: sky.horizon.lightened(0.7).color)
                cloud(x: 0.78, y: 0.98, w: 0.9, h: 0.40, tint: sky.horizon.lightened(0.7).color)
            }
        case .stars:
            GeometryReader { proxy in
                Circle().fill(Color(red: 0.91, green: 0.93, blue: 1).opacity(0.95))
                    .frame(width: proxy.size.width * 0.2, height: proxy.size.width * 0.2)
                    .shadow(color: Color(red: 0.69, green: 0.76, blue: 1).opacity(0.7), radius: 8)
                    .position(x: proxy.size.width * 0.66, y: proxy.size.height * 0.2)
                Circle().fill(.white.opacity(0.7)).frame(width: 2, height: 2)
                    .position(x: proxy.size.width * 0.18, y: proxy.size.height * 0.55)
            }
        case .storm:
            EmptyView()
        }
    }

    private func cloud(x: Double, y: Double, w: Double, h: Double, tint: Color) -> some View {
        GeometryReader { proxy in
            Ellipse()
                .fill(RadialGradient(colors: [tint.opacity(0.95), tint.opacity(0)], center: .center,
                                     startRadius: 0, endRadius: proxy.size.width * w / 2))
                .frame(width: proxy.size.width * w, height: proxy.size.height * h)
                .position(x: proxy.size.width * x, y: proxy.size.height * y)
        }
    }
}

// MARK: - Chip and glass

/// The live sign: a glowing red dot and ON AIR while connected, a grey OFF AIR when not.
public struct OnAirChip: View {
    @Environment(\.skyStyle) private var style
    let live: Bool

    public init(live: Bool) {
        self.live = live
    }

    public var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(live ? Color(red: 1, green: 0.27, blue: 0.23) : Color.gray)
                .frame(width: 8, height: 8)
                .shadow(color: live ? Color(red: 1, green: 0.27, blue: 0.23).opacity(0.9) : .clear, radius: 5)
            Text(live ? "ON AIR" : "OFF AIR")
                .font(.system(size: 12, weight: .bold))
                .tracking(0.6)
        }
        .foregroundStyle(style.ink)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .cabinGlass(in: .capsule)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(live ? "On air" : "Off air")
    }
}

extension View {
    /// A pane of cabin glass: tinted by the sky so the text on it stays readable, with a fine
    /// light edge.
    public func cabinGlass<S: InsettableShape>(in shape: S) -> some View {
        modifier(CabinGlass(shape: shape))
    }

    /// A soft shade under light ink, so text stays readable where it crosses the pale cloud
    /// bank. Dark ink, on a pale sky, needs none.
    public func inkShade() -> some View {
        modifier(InkShade())
    }
}

private struct InkShade: ViewModifier {
    @Environment(\.skyStyle) private var style

    func body(content: Content) -> some View {
        let sky = style.sky
        content.shadow(color: sky.darkText ? .clear : sky.top.darkened(0.5).color.opacity(0.55), radius: 3, y: 1)
    }
}

private struct CabinGlass<S: InsettableShape>: ViewModifier {
    @Environment(\.skyStyle) private var style
    let shape: S

    func body(content: Content) -> some View {
        content
            .glassEffect(.clear.tint(style.sky.glassTint), in: shape)
            .overlay(shape.strokeBorder(.white.opacity(style.sky.darkText ? 0.5 : 0.35), lineWidth: 1))
    }
}
