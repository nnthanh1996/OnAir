import SwiftUI
import OnAirKit

/// The screen when no question is waiting: the airplane window with the sky the theme gives
/// this state (a clear day while listening, night when not connected), the icon of the Mac app
/// we last heard from in the window, and a status line. While an agent works, lights circle the
/// window.
struct StatusScreen: View {
    let mood: Mood
    let app: SourceApp?
    let title: String
    let detail: String?

    @Environment(\.skyStyle) private var style

    var body: some View {
        VStack(spacing: 8) {
            if mood == .working {
                WorkingOrbit(app: app)
            } else {
                Porthole(width: 78) { mark }
            }
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .inkShade()
            if let detail {
                Text(detail)
                    .font(.system(size: 11))
                    .opacity(0.8)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .inkShade()
            }
        }
        .foregroundStyle(style.ink)
        .padding(.horizontal, 14)
        .frame(maxHeight: .infinity)
    }

    /// The last Mac app in the window; a clear sky until one has spoken.
    @ViewBuilder
    private var mark: some View {
        if mood != .dormant, app != nil {
            AppIcon(app: app, size: 34, tint: style.ink)
        }
    }
}

/// Eight lights around the window; one travels around them in the theme's activity colors,
/// leaving a fading tail.
private struct WorkingOrbit: View {
    let app: SourceApp?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.watchTheme) private var theme
    @Environment(\.skyStyle) private var style

    private let dots = 8
    private let radius: CGFloat = 60

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion || isLuminanceReduced)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate * 5 // steps per second
            ZStack {
                ForEach(0..<dots, id: \.self) { index in
                    dot(index, t: t)
                        .offset(x: radius * cos(angle(index)), y: radius * sin(angle(index)))
                }
                Porthole(width: 68) {
                    if app != nil { AppIcon(app: app, size: 30, tint: style.ink) }
                }
            }
            .frame(width: radius * 2 + 20, height: radius * 2 + 20)
        }
        .frame(height: 112) // the lights ring the window without taking more height than it does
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
            .fill(heat > 0 ? color.mix(with: .white, by: 0.45).opacity(0.5 + 0.5 * heat) : style.ink.opacity(0.25))
            .frame(width: 7 + 4 * heat, height: 7 + 4 * heat)
            .shadow(color: heat > 0.5 ? color.opacity(0.8) : .clear, radius: 5)
    }
}

/// Confirmation after a choice: a check that draws itself in the window, and what was sent.
struct SentScreen: View {
    let label: String
    @State private var drawn = 0.0
    @Environment(\.skyStyle) private var style

    var body: some View {
        VStack(spacing: 8) {
            Porthole(width: 78) {
                CheckShape()
                    .trim(from: 0, to: drawn)
                    .stroke(style.ink, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                    .frame(width: 26, height: 19)
            }
            Text("Sent").font(.system(size: 16, weight: .semibold)).inkShade()
            Text(label).font(.system(size: 11)).opacity(0.8).lineLimit(2).multilineTextAlignment(.center).inkShade()
        }
        .foregroundStyle(style.ink)
        .padding(.horizontal, 14)
        .frame(maxHeight: .infinity)
        .onAppear { withAnimation(.easeOut(duration: 0.45)) { drawn = 1 } }
        .accessibilityElement(children: .combine)
    }
}

/// A choice that didn't reach the Mac, in a storm. The question is still waiting, so this says
/// so and offers to send the same choice again; tapping elsewhere goes back to the question.
struct NotSentScreen: View {
    let label: String
    let retry: () -> Void
    let dismiss: () -> Void

    @Environment(\.skyStyle) private var style

    var body: some View {
        VStack(spacing: 8) {
            Spacer(minLength: 0)
            Porthole(width: 64) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Color(red: 1, green: 0.84, blue: 0.42))
                    .shadow(color: Color(red: 1, green: 0.27, blue: 0.23).opacity(0.8), radius: 8)
            }
            Text("Not sent").font(.system(size: 16, weight: .semibold)).inkShade()
            Text("Your Mac isn't reachable. “\(label)” is still waiting.")
                .font(.system(size: 11))
                .opacity(0.8)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .inkShade()
            Spacer(minLength: 0)
            Button(action: retry) {
                Label("Try again", systemImage: "arrow.clockwise").font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(.glassProminent)
            .tint(.red)
            .fixedSize()
        }
        .foregroundStyle(style.ink)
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
