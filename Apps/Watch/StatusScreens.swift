import SwiftUI
import WatchClawKit

/// The screen when no question is waiting: the icon of the Mac app we last heard from (inside
/// the activity dots while it works) and a status line.
struct StatusScreen: View {
    let mood: Mood
    let app: SourceApp?
    let title: String
    let detail: String?
    @Environment(\.watchTheme) private var theme

    var body: some View {
        let foreground = theme.screen(mood).foreground.color
        VStack(spacing: 10) {
            Spacer(minLength: 0)
            Group {
                if mood == .working {
                    WorkingDots(app: app)
                } else {
                    Mark(app: mood == .dormant ? nil : app, tint: mood == .dormant ? foreground.opacity(0.35) : foreground,
                         breathes: mood == .idle)
                        .opacity(mood == .dormant ? 0.6 : 1)
                }
            }
            .frame(height: 84)
            Text(title)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(foreground)
            if let detail {
                Text(detail)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(foreground.opacity(0.65))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
    }
}

/// The app's icon, big like the reference's logo screen; it breathes gently while listening.
private struct Mark: View {
    let app: SourceApp?
    let tint: Color
    let breathes: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        let still = !breathes || reduceMotion || isLuminanceReduced
        AppIcon(app: app, size: 72, tint: tint)
            .phaseAnimator(still ? [1.0] : [1.0, 1.07]) { mark, scale in
                mark.scaleEffect(scale)
            } animation: { _ in .easeInOut(duration: 1.4) }
    }
}

/// A 3×3 grid (like the reference's pattern-lock screen) whose dots light up one after
/// another, in the theme's activity colors, around the working app's icon.
private struct WorkingDots: View {
    let app: SourceApp?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.watchTheme) private var theme

    /// Visiting order: a loop around the edge, so the light travels like a pen stroke.
    private let path = [0, 1, 2, 5, 8, 7, 6, 3]
    private var colors: [Color] { theme.colors.activity.map(\.color) }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion || isLuminanceReduced)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate * 5 // steps per second
            Grid(horizontalSpacing: 16, verticalSpacing: 16) {
                ForEach(0..<3) { row in
                    GridRow {
                        ForEach(0..<3) { column in
                            dot(row * 3 + column, t: t)
                        }
                    }
                }
            }
        }
        .accessibilityLabel("Working")
    }

    @ViewBuilder
    private func dot(_ index: Int, t: Double) -> some View {
        if index == 4 {
            AppIcon(app: app, size: 30, tint: theme.colors.working.foreground.color)
        } else {
            travellingDot(index, t: t)
        }
    }

    private func travellingDot(_ index: Int, t: Double) -> some View {
        // How recently the travelling light passed this dot: 1 = now, fading to 0 behind it.
        let heat: Double = {
            guard let step = path.firstIndex(of: index) else { return 0 }
            let behind = (t - Double(step)).truncatingRemainder(dividingBy: Double(path.count))
            return max(0, 1 - (behind < 0 ? behind + Double(path.count) : behind) / 3)
        }()
        let color = colors[Int(t / Double(path.count)) % colors.count]
        return Circle()
            .fill(heat > 0 ? color.opacity(0.35 + 0.65 * heat) : theme.colors.working.foreground.color.opacity(0.25))
            .frame(width: 12 + 6 * heat, height: 12 + 6 * heat)
            .frame(width: 18, height: 18)
    }
}

/// Confirmation after a choice: a check that draws itself, and what was sent.
struct SentScreen: View {
    let label: String
    @State private var drawn = 0.0
    @Environment(\.watchTheme) private var theme

    var body: some View {
        let foreground = theme.colors.sent.foreground.color
        VStack(spacing: 12) {
            Spacer(minLength: 0)
            CheckShape()
                .trim(from: 0, to: drawn)
                .stroke(foreground, style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
                .frame(width: 70, height: 50)
            Text("Sent")
                .font(.system(size: 17, weight: .bold))
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .opacity(0.75)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 16)
        .onAppear { withAnimation(.easeOut(duration: 0.45)) { drawn = 1 } }
        .accessibilityElement(children: .combine)
    }
}

private struct CheckShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.width * 0.38, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}
