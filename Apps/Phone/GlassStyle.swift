import SwiftUI
import OnAirKit

extension View {
    /// A card of cabin glass: the content padded and centered inside a rounded pane that takes
    /// the sky's tint, so the text on it stays readable.
    func glassCard(padding: CGFloat = 16, cornerRadius: CGFloat = 28) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
            .cabinGlass(in: .rect(cornerRadius: cornerRadius))
    }
}

/// A secondary button on the sky, of the same cabin glass as the cards around it, in the sky's
/// ink. (The system glass button turns into a dark slab in a dark color scheme and writes in the
/// pale theme accent.) Use inside a `SkyScreen`, which provides the sky and the ink.
struct CabinGlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .contentShape(.capsule)
            .cabinGlass(in: .capsule)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == CabinGlassButtonStyle {
    static var cabinGlass: Self { .init() }
}

/// The sky a screen flies in: the theme's sky for the state, with its ink.
struct SkyScreen<Content: View>: View {
    let theme: WatchTheme
    let state: SkyState
    @ViewBuilder let content: Content

    var body: some View {
        let style = SkyStyle(theme: theme, state: state)
        ZStack {
            SkyBackdrop(style)
            content
        }
        .foregroundStyle(style.ink)
        .environment(\.skyStyle, style)
    }
}
