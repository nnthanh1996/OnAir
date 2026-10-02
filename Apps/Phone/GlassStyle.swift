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
