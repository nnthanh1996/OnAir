import SwiftUI

/// Moving weather over a sky: drifting clouds and a sun, stars and a moon, lightning, or rain.
///
/// Every effect is a pure function of the clock (no stored animation state), so a
/// `TimelineView` can redraw it at any moment, and it never falls out of step when a screen
/// appears again. The scene paints over the sky's own gradient. It is drawn twice: across a
/// whole screen (`SkyBackdrop`) and inside the porthole, where rain also runs down the glass.
struct WeatherScene: View {
    let weather: WatchTheme.Weather
    let state: SkyState
    let windowed: Bool
    /// The width the scene is drawn in before it is scaled to the view. The watch's 208 suits a
    /// small screen; a wide Mac window passes more so clouds and sun keep their size, not stretch.
    var logicalWidth = SceneFrame.logicalWidth

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// A dimmed always-on watch face shows a still sky rather than redrawing it.
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.weatherPaused) private var weatherPaused

    var body: some View {
        // One clock for every layer of the scene, so rain and its drops share each frame.
        TimelineView(.animation(minimumInterval: 1 / weather.frameRate,
                                paused: reduceMotion || isLuminanceReduced || weatherPaused)) { timeline in
            // Reduce Motion: one still, pleasant moment instead of motion and flashes.
            let time = reduceMotion ? 40 : timeline.date.timeIntervalSinceReferenceDate
            layers(time, Look(state: state, animated: !reduceMotion))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func layers(_ time: Double, _ look: Look) -> some View {
        switch weather {
        case .cloudy: scene(time, look, Cloudy.draw)
        case .night: scene(time, look, Night.draw)
        case .thunder: scene(time, look, Thunder.draw)
        case .rain:
            // The fine mist on the glass never moves, so it is drawn once, between the sky behind
            // the pane and the drops that land and slide over it (more of them on a whole screen).
            let density = windowed ? 1.0 : 2.2
            ZStack {
                scene(time, look, Rain.draw)
                RainGlass(logicalWidth: logicalWidth).opacity(Rain.glassOpacity(look))
                scene(time, look) { Rain.drops($0, $1, $2, $3, density: density) }
            }
        }
    }

    private func scene(_ time: Double, _ look: Look,
                       _ draw: @escaping (GraphicsContext, SceneFrame, Double, Look) -> Void) -> some View {
        Canvas { context, size in
            guard size.width > 0 else { return }
            // Draw in a fixed logical width so every effect looks the same at any size.
            let scale = size.width / logicalWidth
            var context = context
            context.scaleBy(x: scale, y: scale)
            draw(context, SceneFrame(width: logicalWidth, height: size.height / scale), time, look)
        }
    }
}

extension EnvironmentValues {
    /// Set by a host that knows its weather can't be seen (a Mac window covered by others), so
    /// the scene holds still instead of redrawing.
    @Entry public var weatherPaused = false
}

private extension WatchTheme.Weather {
    /// Drifting clouds and twinkling stars read smoothly at 20 fps; falling rain and lightning
    /// need 30. Every frame also re-blurs the glass above the sky, so fewer is kinder everywhere.
    var frameRate: Double {
        switch self {
        case .cloudy, .night: 20
        case .thunder, .rain: 30
        }
    }
}

// MARK: - Shared

private struct SceneFrame {
    static let logicalWidth = 208.0
    let width: Double
    let height: Double

    init(width: Double = logicalWidth, height: Double) {
        self.width = width
        self.height = height
    }
    /// Vertical positions are written for a 248-point-tall watch and stretched to other shapes.
    var stretch: Double { height / 248 }
}

/// How busy the weather is on this screen.
private struct Look {
    let intensity: Double
    /// 1 once a choice was sent: the weather thins and the light breaks through.
    let clear: Double
    /// Seconds between flashes or shooting stars; nil for none.
    let gap: Double?
    let animated: Bool

    init(state: SkyState, animated: Bool) {
        self.animated = animated
        switch state {
        case .working: (intensity, clear, gap) = (1, 0, 3.4)
        case .sent: (intensity, clear, gap) = (0.1, 1, nil)
        case .question: (intensity, clear, gap) = (0.5, 0, 9)
        default: (intensity, clear, gap) = (0.5, 0, 8)
        }
    }
}

private func rgb(_ r: Double, _ g: Double, _ b: Double) -> Color {
    Color(red: r / 255, green: g / 255, blue: b / 255)
}

private func mix(_ a: [Double], _ b: [Double], _ t: Double) -> Color {
    rgb(a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t)
}

private func smooth(_ x: Double) -> Double {
    let t = min(1, max(0, x))
    return t * t * (3 - 2 * t)
}

/// A soft glow: a radial gradient squashed into an ellipse.
private func blob(_ context: GraphicsContext, _ x: Double, _ y: Double, _ rx: Double, _ ry: Double,
                  _ color: Color, _ alpha: Double) {
    guard alpha > 0.003 else { return }
    var context = context
    context.translateBy(x: x, y: y)
    context.scaleBy(x: 1, y: ry / rx)
    context.fill(Path(ellipseIn: CGRect(x: -rx, y: -rx, width: 2 * rx, height: 2 * rx)),
                 with: .radialGradient(Gradient(colors: [color.opacity(min(1, alpha)), color.opacity(0)]),
                                       center: .zero, startRadius: 0, endRadius: rx))
}

private func dot(_ context: GraphicsContext, _ x: Double, _ y: Double, _ r: Double, _ color: Color) {
    context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: .color(color))
}

/// A reproducible source of "random" numbers, so a lightning bolt or a raindrop is the same
/// every time it is asked for at the same moment.
private struct Seeded {
    var state: UInt64

    init(_ seed: Int) { state = UInt64(bitPattern: Int64(seed)) &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678 }

    mutating func next() -> Double {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }

    mutating func range(_ low: Double, _ high: Double) -> Double { low + next() * (high - low) }
}

// MARK: - Cloudy

/// Puffy clouds at three depths drifting across, and a sun that orbits on a circle, rising from
/// behind the bottom clouds at the left, crossing the top and setting behind them at the right, warming the sky and the cloud edges.
private enum Cloudy {
    private struct Cloud {
        let layer: Int
        let x: Double, y: Double, scale: Double, speed: Double, alpha: Double
    }

    /// Clouds are laid out across the watch's width; a wider scene stretches that layout and repeats it.
    private static let baseSpan = SceneFrame.logicalWidth + 260
    private static let cycle = 44.0
    private static let puffs: [(Double, Double, Double, Double)] = [(-24, 5, 26, 16), (-2, -5, 32, 22), (24, 3, 27, 17), (0, 10, 44, 13)]
    private static let clouds: [Cloud] = {
        var random = Seeded(11)
        let layers: [(count: Int, y: ClosedRange<Double>, scale: ClosedRange<Double>, speed: ClosedRange<Double>, alpha: Double)] = [
            (4, 16...70, 0.5...0.7, 3...5, 0.55), (4, 60...130, 0.8...1.05, 7...10, 0.8), (3, 176...232, 1.25...1.6, 13...18, 0.95),
        ]
        return layers.enumerated().flatMap { index, layer in
            (0..<layer.count).map { i in
                Cloud(layer: index, x: Double(i) / Double(layer.count) * baseSpan + random.range(-30, 30),
                      y: random.range(layer.y.lowerBound, layer.y.upperBound),
                      scale: random.range(layer.scale.lowerBound, layer.scale.upperBound),
                      speed: random.range(layer.speed.lowerBound, layer.speed.upperBound), alpha: layer.alpha)
            }
        }
    }()
    /// The clouds far to near, grouped once rather than filtered every frame.
    private static let layers = Dictionary(grouping: clouds, by: \.layer).sorted { $0.key < $1.key }.map(\.value)

    static func draw(_ context: GraphicsContext, _ frame: SceneFrame, _ time: Double, _ look: Look) {
        let day = (time / cycle + 0.28).truncatingRemainder(dividingBy: 1)
        let u = min(1, max(0, (day - 0.08) / 0.84))
        let height = sin(.pi * u)
        let warmth = 1 - pow(height, 0.55)
        let dim = 0.55 + 0.45 * smooth(min(day, 1 - day) / 0.12)
        // The sun orbits on a circle: it rises from behind the clouds at the bottom-left, peaks near the
        // top and sets behind the clouds at the bottom-right.
        let half = frame.width / 2, rise = frame.height * 0.9, peak = frame.height * 0.1
        let radius = (half * half + rise * rise) / (2 * rise)
        let swing = acos(1 - rise / radius) * (2 * u - 1)
        let sunX = half + radius * sin(swing), sunY = peak + radius * (1 - cos(swing))
        let sun = mix([255, 250, 235], [255, 150, 92], warmth)

        // Dawn and dusk warm the theme's own sky rather than replacing it.
        context.fill(Path(CGRect(x: 0, y: 0, width: frame.width, height: frame.height)),
                     with: .linearGradient(Gradient(colors: [rgb(85, 100, 143).opacity(0.5 * warmth), rgb(227, 154, 134).opacity(0.7 * warmth),
                                                             rgb(248, 211, 166).opacity(0.85 * warmth)]),
                                           startPoint: .zero, endPoint: CGPoint(x: 0, y: frame.height)))
        blob(context, sunX, sunY, 150, 150, sun, (0.5 + 0.3 * look.clear) * (0.4 + 0.6 * dim))
        blob(context, sunX, sunY, 70, 70, sun, 0.65 + 0.25 * look.clear)

        // The sun itself sits behind the clouds, so they pass in front of it and it sets behind the bottom bank.
        blob(context, sunX, sunY, 40, 40, sun, 0.5)
        dot(context, sunX, sunY, 26, sun.opacity(0.95))
        dot(context, sunX, sunY, 17, .white.opacity(0.75 * (1 - 0.6 * warmth)))

        let body = mix([238, 243, 250], [255, 206, 170], warmth * 0.8)
        let shade = mix([96, 110, 134], [150, 108, 122], warmth)
        let span = frame.width + 260, copies = max(1, Int((frame.width / SceneFrame.logicalWidth).rounded()))
        func draw(_ cloud: Cloud, _ copy: Int) {
            let lane = Double(copy)
            let x = ((cloud.x * span / baseSpan + lane * (span / Double(copies) + 41) + cloud.speed * 1.3 * time)
                .truncatingRemainder(dividingBy: span) + span).truncatingRemainder(dividingBy: span) - 130
            let y = (cloud.y + lane * 17 + sin(time * 0.2 + cloud.x) * 2) * frame.stretch
            let alpha = cloud.alpha * (1 - 0.5 * look.clear), s = cloud.scale * (1 - 0.1 * lane)
            for (dx, dy, rx, ry) in puffs { blob(context, x + dx * s, y + dy * s, rx * s, ry * s, body, alpha * 0.9) }
            blob(context, x, y + 12 * s, 46 * s, 11 * s, shade, alpha * 0.5)
            let nearness = max(0, 1 - hypot(x - sunX, y - sunY) / 130)
            blob(context, x + (sunX > x ? 10 : -10) * s, y - 8 * s, 26 * s, 15 * s, sun, alpha * 0.6 * (0.25 + nearness))
        }
        for layer in layers {
            for copy in 0..<copies { layer.forEach { draw($0, copy) } }
        }
        blob(context, 110, frame.height + 4, 210, 62, mix([255, 255, 255], [255, 214, 176], warmth), 0.9)
        if dim < 1 {
            context.fill(Path(CGRect(x: 0, y: 0, width: frame.width, height: frame.height)),
                         with: .color(rgb(10, 16, 34).opacity((1 - dim) * 0.45)))
        }
    }
}

// MARK: - Mid night

/// Twinkling stars, a crescent moon in the top-right corner and the odd shooting star.
private enum Night {
    private struct Star { let x, y, r, speed, phase, alpha: Double }

    private static let stars: [Star] = {
        var random = Seeded(23)
        return (0..<80).map { _ in
            Star(x: random.range(0, SceneFrame.logicalWidth), y: random.range(0, 0.8), r: random.range(0.4, 1.3),
                 speed: random.range(0.4, 1.4), phase: random.range(0, 6.3), alpha: random.range(0.5, 1))
        }
    }()

    static func draw(_ context: GraphicsContext, _ frame: SceneFrame, _ time: Double, _ look: Look) {
        blob(context, 110, frame.height - 12, 190, 70, rgb(255, 180, 140), 0.6 * look.clear)
        let twinkle = 1 - 0.85 * look.clear
        for star in stars {
            let y = star.y * frame.height
            let alpha = star.alpha * (0.55 + 0.45 * sin(time * star.speed + star.phase)) * twinkle
            dot(context, star.x, y, star.r, rgb(226, 234, 255).opacity(alpha))
            if star.r > 1 { blob(context, star.x, y, 4, 4, rgb(175, 195, 255), 0.25 * alpha) }
        }
        blob(context, 40 + sin(time * 0.04) * 22, 96 * frame.stretch, 120, 26, rgb(90, 116, 190), 0.22 * (1 - look.clear))
        blob(context, 170 - sin(time * 0.05) * 22, 150 * frame.stretch, 110, 24, rgb(90, 116, 190), 0.2 * (1 - look.clear))

        let moonX = frame.width - 34 + sin(time * 0.03) * 3, moonY = 36 + sin(time * 0.05) * 2
        blob(context, moonX, moonY, 92, 92, rgb(175, 195, 255), (0.5 + 0.08 * sin(time * 0.8)) * (1 - 0.5 * look.clear))
        var crescent = Path(CGRect(x: 0, y: 0, width: frame.width, height: frame.height))
        crescent.addEllipse(in: CGRect(x: moonX + 10 - 22, y: moonY - 7.5 - 22, width: 44, height: 44))
        var moon = context
        moon.clip(to: crescent, style: FillStyle(eoFill: true))
        dot(moon, moonX, moonY, 24, rgb(233, 238, 255))

        if look.animated, let gap = look.gap { shootingStar(context, time, gap) }
    }

    private static func shootingStar(_ context: GraphicsContext, _ time: Double, _ gap: Double) {
        let index = Int((time / gap).rounded(.down))
        var random = Seeded(index &* 31 &+ 5)
        let start = Double(index) * gap + gap * (0.2 + 0.6 * random.next())
        let progress = (time - start) / 1.0
        guard (0...1).contains(progress) else { return }
        let x = random.range(20, 110), y = random.range(10, 60)
        let head = smooth(progress) * 120, alpha = sin(.pi * progress)
        let (hx, hy) = (x + head * 0.88, y + head * 0.48)
        var tail = Path()
        tail.move(to: CGPoint(x: hx - 46 * 0.88, y: hy - 46 * 0.48))
        tail.addLine(to: CGPoint(x: hx, y: hy))
        context.stroke(tail, with: .linearGradient(Gradient(colors: [rgb(207, 224, 255).opacity(0), .white.opacity(alpha)]),
                                                   startPoint: CGPoint(x: hx - 46 * 0.88, y: hy - 46 * 0.48), endPoint: CGPoint(x: hx, y: hy)),
                       style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        blob(context, hx, hy, 8, 8, rgb(175, 195, 255), 0.7 * alpha)
    }
}

// MARK: - Thunder

/// A storm cell that glows from inside before each strike, then a jagged bolt and a double
/// flash that eases away.
private enum Thunder {
    private struct Strike { var env = 0.0, pre = 0.0, tail = 0.0, bolt = 0.0 }

    static func draw(_ context: GraphicsContext, _ frame: SceneFrame, _ time: Double, _ look: Look) {
        var strike = Strike(), bolts: [[CGPoint]] = []
        if look.animated, let gap = look.gap {
            let index = Int((time / gap).rounded(.down))
            for k in (index - 1)...index {
                var random = Seeded(k &* 17 &+ 3)
                let start = Double(k) * gap + gap * (0.3 + 0.4 * random.next())
                let d = time - start
                if d < -0.7 || d > 2.2 { continue }
                if d < 0 {
                    strike.pre = max(strike.pre, smooth(1 + d / 0.7))
                } else {
                    let first = exp(-d / 0.11), second = d > 0.15 ? 0.72 * exp(-(d - 0.15) / 0.14) : 0
                    strike.env = max(strike.env, first, second)
                    strike.tail = max(strike.tail, 0.55 * exp(-d / 0.75))
                    let bolt = d < 0.7 ? max(exp(-d / 0.09), d > 0.15 ? 0.8 * exp(-(d - 0.15) / 0.11) : 0) : 0
                    if bolt > strike.bolt { strike.bolt = bolt; bolts = makeBolt(k, frame) }
                }
            }
        }
        let clear = look.clear, dark = 1 - 0.5 * clear, drift1 = sin(time * 0.07) * 14, drift2 = sin(time * 0.05 + 2) * 20
        blob(context, -20 + drift1, -6, 170, 70, rgb(14, 9, 28), 0.95 * dark)
        blob(context, 40 + drift2, 30, 95, 48, rgb(44, 32, 78), 0.9 * dark)
        blob(context, 150 - drift1, 20, 90, 55, rgb(32, 24, 62), 0.9 * dark)
        let glow = (0.14 + 0.05 * sin(time * 0.6) + 0.5 * strike.pre + 0.55 * strike.tail + 0.8 * strike.env) * (1 - clear)
        blob(context, 100, 52, 105, 52, rgb(176, 146, 245), glow * (0.6 + 0.5 * look.intensity))
        blob(context, 30 + drift2 * 0.5, frame.height - 12, 125, 52, rgb(26, 20, 48), 0.9 * (1 - 0.6 * clear))
        blob(context, 170 - drift1, frame.height - 6, 115, 46, rgb(20, 14, 38), 0.85 * (1 - 0.6 * clear))
        blob(context, 110, frame.height - 33, 150, 62, rgb(255, 206, 150), 0.75 * clear)

        if strike.bolt > 0.01 {
            let style = StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round)
            for (width, alpha, color) in [(12.0, 0.10, rgb(255, 216, 74)), (6, 0.26, rgb(255, 216, 74)),
                                          (2.6, 0.85, rgb(255, 243, 176)), (1.1, 1, Color.white)] {
                for (index, points) in bolts.enumerated() {
                    var path = Path()
                    path.addLines(points)
                    var line = style
                    line.lineWidth = index == 0 ? width : width * 0.6
                    context.stroke(path, with: .color(color.opacity(alpha * strike.bolt)), style: line)
                }
            }
        }
        let wash = 0.3 * strike.env + 0.07 * strike.tail
        if wash > 0.003 {
            context.fill(Path(CGRect(x: 0, y: 0, width: frame.width, height: frame.height)),
                         with: .color(rgb(255, 240, 190).opacity(wash)))
        }
    }

    /// The main bolt and two branches, jagged by repeatedly nudging midpoints.
    private static func makeBolt(_ seed: Int, _ frame: SceneFrame) -> [[CGPoint]] {
        var random = Seeded(seed &* 101 &+ 7)
        let startX = random.range(84, 124), endY = random.range(150, 185) * frame.stretch
        let main = jag(CGPoint(x: startX, y: -6), CGPoint(x: startX + random.range(-38, 10), y: endY), 26, 4, &random)
        var bolts = [main]
        for _ in 0..<2 {
            let from = main[Int(random.range(Double(main.count) * 0.25, Double(main.count) * 0.7))]
            let side = random.next() < 0.5 ? -1.0 : 1.0
            let to = CGPoint(x: from.x + side * random.range(22, 42), y: from.y + random.range(40, 80) * frame.stretch)
            bolts.append(jag(from, to, 10, 3, &random))
        }
        return bolts
    }

    private static func jag(_ a: CGPoint, _ b: CGPoint, _ spread: Double, _ depth: Int, _ random: inout Seeded) -> [CGPoint] {
        var points = [a, b], spread = spread
        for _ in 0..<depth {
            var next = [points[0]]
            for i in 0..<(points.count - 1) {
                next.append(CGPoint(x: (points[i].x + points[i + 1].x) / 2 + random.range(-spread, spread),
                                    y: (points[i].y + points[i + 1].y) / 2))
                next.append(points[i + 1])
            }
            points = next
            spread *= 0.55
        }
        return points
    }
}

// MARK: - Rain

/// Rain seen through a window: a blurred grey-green world with warm lights, a faint far rain,
/// beads of water stuck to the glass (`RainGlass`) and, in the porthole, drops that gather and
/// slide down it leaving a wet trail.
private enum Rain {
    private struct Layer { let count: Int, speed: Double, length: Double, alpha: Double, width: Double, seed: Int }
    private static let layers = [Layer(count: 16, speed: 120, length: 7, alpha: 0.1, width: 0.7, seed: 1)]

    /// How much of the glass's water shows: all of it in rain, none once the weather clears.
    static func glassOpacity(_ look: Look) -> Double { (1 - look.clear) * (0.6 + 0.4 * look.intensity) }

    static func draw(_ context: GraphicsContext, _ frame: SceneFrame, _ time: Double, _ look: Look) {
        let clear = look.clear, stretch = frame.stretch, drift = sin(time * 0.05) * 10
        // The out-of-focus world: a pale band at the horizon, a dark teal one below it, soft lights.
        blob(context, 100 + drift, 112 * stretch, 190, 34, rgb(226, 232, 226), 0.6 * (1 - 0.6 * clear))
        blob(context, 60 + drift, 50 * stretch, 150, 60, rgb(150, 172, 176), 0.5 * (1 - 0.6 * clear))
        blob(context, 150 - drift, 150 * stretch, 190, 70, rgb(24, 52, 54), 0.75 * (1 - 0.6 * clear))
        blob(context, 100, frame.height - 16, 170, 64, rgb(120, 150, 150), 0.5 * (1 + 0.3 * look.intensity))
        for (x, y, r, color) in [(40.0, 196.0, 17.0, rgb(255, 150, 70)), (150, 188, 20, rgb(255, 128, 60)),
                                 (100, 214, 9, rgb(255, 196, 120)), (182, 214, 11, rgb(255, 170, 90))] {
            blob(context, x + drift * 0.5, y * stretch, r, r, color, 0.55 * (1 - 0.7 * clear))
        }
        blob(context, 110, frame.height - 38, 150, 60, rgb(255, 240, 200), 0.85 * clear)

        let wind = 0.2 + sin(time * 0.25) * 0.04, travel = frame.height + 60
        for layer in layers {
            let visible = Int((Double(layer.count) * look.intensity).rounded())
            var random = Seeded(layer.seed)
            var streaks = Path()
            for i in 0..<layer.count {
                let x = random.range(-20, SceneFrame.logicalWidth + 30), y0 = random.range(0, travel)
                guard i < visible else { continue }
                let y = (y0 + layer.speed * (0.85 + 0.3 * look.intensity) * time).truncatingRemainder(dividingBy: travel) - 30
                streaks.move(to: CGPoint(x: x, y: y))
                streaks.addLine(to: CGPoint(x: x + wind * layer.length, y: y - layer.length))
            }
            context.stroke(streaks, with: .color(.white.opacity(layer.alpha * (1 - 0.8 * clear))),
                           style: StrokeStyle(lineWidth: layer.width, lineCap: .round))
        }
    }

    /// Stick-slip: a drop clings to the glass, lurches down, clings again, and gains speed as it
    /// gathers weight. Maps progress 0...1 to distance 0...1.
    private static func slide(_ progress: Double) -> Double {
        let steps = 7.0, q = pow(min(1, max(0, progress)), 1.3) * steps
        let n = q.rounded(.down)
        return min(1, (n + smooth((q - n) / 0.4)) / steps)
    }

    /// What lands and runs on the pane. Like a particle system's birth, life and death, but a pure
    /// function of the clock: drizzle lands (a tiny splash, then a bead that swells and later
    /// dries), and bigger drops gather, slide down in lurches, stretch while they move, and leave
    /// a wet trail with a few small beads behind them.
    static func drops(_ context: GraphicsContext, _ frame: SceneFrame, _ time: Double, _ look: Look, density: Double) {
        guard look.clear < 0.9 else { return }
        let open = 1 - look.clear

        for i in 0..<Int((12 + 16 * look.intensity) * density) {
            var random = Seeded(i &* 613 &+ 5)
            let life = random.range(5.5, 6.5), offset = random.range(0, life)
            let n = Int(((time + offset) / life).rounded(.down)), u = (time + offset) - Double(n) * life
            var place = Seeded(n &* 31 &+ i &* 11)
            let x = place.range(0.1, 0.9) * frame.width, y = place.range(0.05, 0.9) * frame.height, size = place.range(0.9, 1.8)
            let settle = smooth((life - u) / 1.5) * open
            if u < 0.4 {
                let ring = u / 0.4, reach = 1.5 + 4 * ring
                context.stroke(Path(ellipseIn: CGRect(x: x - reach, y: y - reach, width: 2 * reach, height: 2 * reach)),
                               with: .color(.white.opacity(0.5 * (1 - ring) * open)), lineWidth: 0.6)
            }
            bead(context, x, y, size * smooth(u / 2), settle)
        }

        for i in 0..<Int((5 + 8 * look.intensity) * density) {
            var random = Seeded(i &* 977 &+ 41)
            let length = random.range(8, 12), offset = random.range(0, length)
            let n = Int(((time + offset) / length).rounded(.down))
            let u = (time + offset) - Double(n) * length
            var place = Seeded(n &* 53 &+ i &* 7)
            let x0 = place.range(0.12, 0.88) * frame.width, y0 = place.range(0, 0.3) * frame.height
            let full = place.range(2.8, 4.2), wait = 2.5, travel = frame.height - y0 + 30
            let radius = u < wait ? 1 + (full - 1) * smooth(u / wait) : max(1.6, full - (u - wait) * 0.05)
            let progress = max(0, (u - wait) / (length - wait))
            let y = y0 + travel * slide(progress)
            guard y < frame.height + 12 else { continue }
            // A breath of wind: the path wanders a little rather than ruling a straight line.
            func sway(_ y: Double) -> Double { x0 + sin(y * 0.11 + Double(i)) * 0.5 }
            let fade = smooth(u / 0.8) * open
            let dry = (1 - smooth((u - (length - 1.5)) / 1.5)) * fade

            if y > y0 + 1 {
                var trail = Path()
                trail.move(to: CGPoint(x: sway(y0), y: y0))
                for ty in stride(from: y0 + 3, to: y, by: 3) { trail.addLine(to: CGPoint(x: sway(ty), y: ty)) }
                trail.addLine(to: CGPoint(x: sway(y), y: y))
                context.stroke(trail, with: .linearGradient(Gradient(colors: [rgb(220, 236, 234).opacity(0), rgb(220, 236, 234).opacity(0.3 * fade)]),
                                                            startPoint: CGPoint(x: x0, y: y0), endPoint: CGPoint(x: x0, y: y)),
                               style: StrokeStyle(lineWidth: radius * 0.45, lineCap: .round, lineJoin: .round))
                // What the drop leaves behind as it thins: a few small beads along its path.
                var left = Seeded(n &* 17 &+ i &* 3)
                for k in 1...5 {
                    let by = y0 + (Double(k) * 0.17 + left.range(-0.04, 0.04)) * travel, size = left.range(0.5, 1.2)
                    let side = left.range(-1.2, 1.2)
                    if by < y - 4 { bead(context, sway(by) + side, by, size, dry) }
                }
            }
            // Moving drops stretch along their path, like particles stretched to their velocity.
            let speed = (slide(progress + 0.01) - slide(progress)) * travel / (0.01 * (length - wait))
            bead(context, sway(y), y, radius * 1.1, fade, stretch: 1 + min(0.9, speed / 160))
        }
    }

    /// A bead of water as a clear lens with no outline: the world flipped inside (dark above,
    /// light below), soft shading instead of an edge and one sharp highlight. A moving drop
    /// (`stretch` > 1) becomes a tear drop: a round belly below, tapering to a point above.
    static func bead(_ context: GraphicsContext, _ x: Double, _ y: Double, _ r: Double, _ alpha: Double, stretch: Double = 1) {
        let rx = r * 0.8, ry = r * 1.08 * stretch
        let shape: Path
        if stretch > 1.05 {
            var p = Path()
            p.move(to: CGPoint(x: 0, y: -ry))
            p.addCurve(to: CGPoint(x: rx, y: ry * 0.45), control1: CGPoint(x: rx * 0.25, y: -ry * 0.35), control2: CGPoint(x: rx, y: -ry * 0.05))
            p.addCurve(to: CGPoint(x: 0, y: ry), control1: CGPoint(x: rx, y: ry * 0.85), control2: CGPoint(x: rx * 0.55, y: ry))
            p.addCurve(to: CGPoint(x: -rx, y: ry * 0.45), control1: CGPoint(x: -rx * 0.55, y: ry), control2: CGPoint(x: -rx, y: ry * 0.85))
            p.addCurve(to: CGPoint(x: 0, y: -ry), control1: CGPoint(x: -rx, y: -ry * 0.05), control2: CGPoint(x: -rx * 0.25, y: -ry * 0.35))
            shape = p
        } else {
            shape = Path(ellipseIn: CGRect(x: -rx, y: -ry, width: 2 * rx, height: 2 * ry))
        }
        var c = context
        c.translateBy(x: x, y: y)
        // A faint shadow on the pane, a little lower and wider than the drop.
        c.fill(shape.applying(CGAffineTransform(scaleX: 1.12, y: 1.08).translatedBy(x: rx * 0.2, y: ry * 0.3)),
               with: .color(.black.opacity(0.1 * alpha)))
        var lens = c
        lens.clip(to: shape)
        lens.fill(shape, with: .linearGradient(Gradient(stops: [
            .init(color: rgb(8, 18, 20).opacity(0.2 * alpha), location: 0),
            .init(color: rgb(70, 96, 98).opacity(0.04 * alpha), location: 0.5),
            .init(color: rgb(222, 238, 234).opacity(0.42 * alpha), location: 1)]),
            startPoint: CGPoint(x: 0, y: -ry), endPoint: CGPoint(x: 0, y: ry)))
        lens.fill(shape, with: .radialGradient(Gradient(stops: [
            .init(color: .clear, location: 0.3),
            .init(color: rgb(4, 12, 14).opacity(0.16 * alpha), location: 1)]),
            center: CGPoint(x: 0, y: ry * 0.15), startRadius: 0, endRadius: max(rx, ry) * 1.05))
        // Light gathering at the bottom of the drop.
        lens.fill(shape, with: .radialGradient(Gradient(colors: [rgb(240, 250, 246).opacity(0.45 * alpha), .clear]),
                                               center: CGPoint(x: 0, y: ry * 0.7), startRadius: 0, endRadius: rx * 1.1))
        if r > 1.2 {
            let h = max(0.3, r * 0.12 * min(stretch, 1.6))
            c.fill(Path(ellipseIn: CGRect(x: -rx * 0.36 - max(0.35, r * 0.16), y: -ry * 0.2 - h, width: 2 * max(0.35, r * 0.16), height: 2 * h)),
                   with: .color(.white.opacity(0.9 * alpha)))
        }
    }

    /// The fine mist on the glass: tiny still beads. Everything bigger is alive (see `drops`).
    /// Seeded, so it is the same on every screen.
    static func glass(_ context: GraphicsContext, _ frame: SceneFrame) {
        var random = Seeded(7)
        for _ in 0..<220 {
            let radius = 0.4 + 0.7 * random.next()
            let bx = random.range(0, frame.width), by = pow(random.next(), 1.2) * frame.height
            bead(context, bx, by, radius, random.range(0.6, 0.9))
        }
    }
}

/// The still water on the pane. Its own view with inputs that never change, so although it sits
/// inside the `TimelineView`, SwiftUI skips it each frame and the beads are drawn only once.
private struct RainGlass: View {
    let logicalWidth: Double

    var body: some View {
        Canvas { context, size in
            guard size.width > 0 else { return }
            let scale = size.width / logicalWidth
            var context = context
            context.scaleBy(x: scale, y: scale)
            Rain.glass(context, SceneFrame(width: logicalWidth, height: size.height / scale))
        }
    }
}
