import SwiftUI
import WatchClawKit

/// The screen when no question is waiting: the icon of the Mac app we last heard from in a
/// glass disc (circled by activity lights while it works) and a status line.
struct StatusScreen: View {
    let mood: Mood
    let app: SourceApp?
    let title: String
    let detail: String?

    var body: some View {
        VStack(spacing: 8) {
            if mood == .working {
                WorkingOrbit(app: app)
            } else {
                GlassDisc {
                    Mark(app: mood == .dormant ? nil : app, breathes: mood == .idle)
                        .opacity(mood == .dormant ? 0.45 : 1)
                }
            }
            Text(title)
                .font(.system(size: 15, weight: .semibold))
            if let detail {
                Text(detail)
                    .font(.system(size: 11))
                    .opacity(0.6)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .frame(maxHeight: .infinity)
    }
}

/// The app's icon inside the glass disc; it breathes gently while listening.
private struct Mark: View {
    let app: SourceApp?
    let breathes: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        let still = !breathes || reduceMotion || isLuminanceReduced
        AppIcon(app: app, size: 46, tint: .white)
            .phaseAnimator(still ? [1.0] : [1.0, 1.07]) { mark, scale in
                mark.scaleEffect(scale)
            } animation: { _ in .easeInOut(duration: 1.4) }
    }
}

/// Eight dots around the working app's glass disc; a light travels around them in the theme's
/// activity colors, leaving a fading tail.
private struct WorkingOrbit: View {
    let app: SourceApp?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.watchTheme) private var theme

    private let dots = 8
    private let radius: CGFloat = 50

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion || isLuminanceReduced)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate * 5 // steps per second
            ZStack {
                ForEach(0..<dots, id: \.self) { index in
                    dot(index, t: t)
                        .offset(x: radius * cos(angle(index)), y: radius * sin(angle(index)))
                }
                GlassDisc(size: 66) { AppIcon(app: app, size: 38, tint: .white) }
            }
            .frame(width: radius * 2 + 20, height: radius * 2 + 20)
        }
        .accessibilityLabel("Working")
    }

    /// Clockwise from the top.
    private func angle(_ index: Int) -> CGFloat { CGFloat(index) / CGFloat(dots) * 2 * .pi - .pi / 2 }

    private func dot(_ index: Int, t: Double) -> some View {
        // How recently the travelling light passed this dot: 1 = now, fading to 0 behind it.
        let behind = (t - Double(index)).truncatingRemainder(dividingBy: Double(dots))
        let heat = max(0, 1 - (behind < 0 ? behind + Double(dots) : behind) / 3)
        let colors = theme.colors.activity.map(\.color)
        let color = colors[Int(t / Double(dots)) % max(1, colors.count)]
        return Circle()
            .fill(heat > 0 ? color.opacity(0.35 + 0.65 * heat) : Color.white.opacity(0.2))
            .frame(width: 8 + 4 * heat, height: 8 + 4 * heat)
    }
}

/// Confirmation after a choice: a check that draws itself in a glass disc, and what was sent.
struct SentScreen: View {
    let label: String
    @State private var drawn = 0.0

    var body: some View {
        VStack(spacing: 8) {
            GlassDisc {
                CheckShape()
                    .trim(from: 0, to: drawn)
                    .stroke(.white, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                    .frame(width: 32, height: 23)
            }
            Text("Sent").font(.system(size: 15, weight: .semibold))
            Text(label).font(.system(size: 11)).opacity(0.6).lineLimit(2)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .frame(maxHeight: .infinity)
        .onAppear { withAnimation(.easeOut(duration: 0.45)) { drawn = 1 } }
        .accessibilityElement(children: .combine)
    }
}

/// A choice that didn't reach the Mac. The question is still waiting, so this says so and
/// offers to send the same choice again; tapping elsewhere goes back to the question.
struct NotSentScreen: View {
    let label: String
    let retry: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Spacer(minLength: 0)
            GlassDisc {
                Image(systemName: "xmark").font(.system(size: 28, weight: .semibold))
            }
            Text("Not sent").font(.system(size: 15, weight: .semibold))
            Text("Your Mac isn't reachable. “\(label)” is still waiting.")
                .font(.system(size: 11))
                .opacity(0.6)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: retry) {
                Label("Try again", systemImage: "arrow.clockwise").font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(.glassProminent)
            .tint(.red)
            .fixedSize()
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .contentShape(Rectangle())
        .onTapGesture(perform: dismiss)
        .accessibilityAction(named: "Back to the question", dismiss)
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
