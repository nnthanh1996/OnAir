import SwiftUI
import WatchClawKit

/// Long-press the status screen to pick a theme: built-in and phone-installed themes as glass
/// rows, scrolled with the Digital Crown. A tap applies one and closes; the phone follows.
struct ThemesPicker: View {
    let themes: ThemeStore
    let dismiss: () -> Void
    @FocusState private var focused: Bool
    @State private var crownValue = 0.0

    var body: some View {
        let all = themes.available
        ZStack {
            Backdrop(glow: themes.theme.accent)
            VStack(spacing: 0) {
                Text("Themes")
                    .font(.system(size: 13, weight: .semibold))
                    .opacity(0.6)
                    .padding(.top, 6)
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(all) { theme in
                            row(theme)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 4)
                    .padding(.bottom, 16)
                }
                .focusable(true)
                .focused($focused)
                .digitalCrownRotation($crownValue)
            }
        }
        .foregroundStyle(.white)
        .onAppear { focused = true }
        .accessibilityAction(.escape, dismiss)
    }

    private func row(_ theme: WatchTheme) -> some View {
        let selected = theme.id == themes.theme.id
        return Button {
            themes.choose(theme)
            dismiss()
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(theme.accent)
                    .frame(width: 22, height: 22)
                    .overlay(Image(systemName: theme.icons.mac.systemName).font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.onAccent))
                Text(theme.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .glassEffect(selected ? .clear.tint(theme.accent.opacity(0.3)) : .clear.tint(.white.opacity(0.1)),
                         in: .rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }
}
