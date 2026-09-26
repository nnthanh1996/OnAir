import SwiftUI
import WatchClawKit

/// The iPhone app's Liquid Glass look, matching the watch: near-black with a soft glow of a
/// color, so glass cards and buttons on top have something to refract.
struct Backdrop: View {
    let glow: Color
    /// Where the glow sits (unit point in the screen).
    var center = UnitPoint(x: 0.5, y: 0.1)

    var body: some View {
        ZStack {
            Color(white: 0.03)
            RadialGradient(colors: [glow, glow.opacity(0)], center: center, startRadius: 0, endRadius: 520)
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// A glass card: the content padded inside a rounded Liquid Glass shape.
    func glassCard(padding: CGFloat = 14, cornerRadius: CGFloat = 26) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
    }
}

/// A small picture of the watch in `theme`, drawn like the watch app: a dark screen with the
/// theme's glow, a glass disc with the Mac symbol, and a status line.
struct MiniWatch: View {
    let theme: WatchTheme
    var label = "Listening"
    /// The glow, when it should differ from the theme's (e.g. grey while not connected).
    var glow: Color?

    var body: some View {
        let glow = glow ?? theme.phoneGlow
        RoundedRectangle(cornerRadius: 22, style: .continuous)
            .fill(Color(white: 0.04))
            .overlay(RadialGradient(colors: [glow, glow.opacity(0)], center: UnitPoint(x: 0.5, y: 0.36),
                                    startRadius: 0, endRadius: 70))
            .overlay {
                VStack(spacing: 5) {
                    Image(systemName: theme.icons.mac.systemName)
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .glassEffect(.clear.tint(.white.opacity(0.12)), in: .circle)
                    Text(label)
                        .font(.system(size: 9, weight: .semibold, design: theme.font.design))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 1.5))
            .frame(width: 76, height: 90)
            .accessibilityHidden(true)
    }
}

extension WatchTheme {
    /// The glow the watch shows while listening: the theme's listening color, or its first
    /// activity color when the listening screen is itself dark (e.g. Midnight, Terminal).
    var phoneGlow: Color {
        let listening = colors.listening.background
        let isDark = (listening.red + listening.green + listening.blue) / 3 < 0.15
        return (isDark ? colors.activity.first ?? listening : listening).color
    }
}
