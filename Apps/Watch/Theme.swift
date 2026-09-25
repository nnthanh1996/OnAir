import Observation
import SwiftUI
import WatchClawKit

/// What the screen expresses. See `WatchModel.mood` for when each applies.
enum Mood: Hashable {
    /// Not connected.
    case dormant
    /// Connected, nothing going on.
    case idle
    /// An agent on the Mac is busy.
    case working
    /// A choice was just sent.
    case chosen
}

extension WatchTheme {
    /// The colors for the screen showing `mood`.
    func screen(_ mood: Mood) -> ScreenColors {
        switch mood {
        case .dormant: colors.notConnected
        case .idle: colors.listening
        case .working: colors.working
        case .chosen: colors.sent
        }
    }
}

/// The theme this watch uses, chosen in the iPhone app and kept here so the watch keeps its
/// look without the phone. Only validated themes are stored.
@MainActor @Observable
final class ThemeStore {
    private(set) var theme: WatchTheme

    private static let key = "theme"

    init() {
        theme = UserDefaults.standard.data(forKey: Self.key).flatMap { try? WatchTheme.load($0) } ?? .classic
        #if DEBUG
        // Preview a built-in theme without the phone:
        //   xcrun simctl launch <watch> com.alannguyen.watchclaw.watch -themePreview watchclaw.midnight
        if let id = UserDefaults.standard.string(forKey: "themePreview"),
           let preview = WatchTheme.builtIns.first(where: { $0.id == id }) {
            theme = preview
        }
        #endif
    }

    /// Applies theme file data from the phone; ignores anything that doesn't validate.
    func apply(_ data: Data) {
        guard let theme = try? WatchTheme.load(data) else { return }
        self.theme = theme
        UserDefaults.standard.set(data, forKey: Self.key)
    }
}

/// The curved button that closes the bottom of the screen, as in the reference's "확인" cap.
struct CapButton: View {
    let title: String
    var systemImage: String?
    let fill: Color
    let foreground: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                Text(title)
            } icon: {
                if let systemImage { Image(systemName: systemImage) }
            }
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(foreground)
                .frame(maxWidth: .infinity)
                .capBackground(fill)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension View {
    /// Pads the view into a bottom cap: a wide ellipse whose top arc follows the screen's curve.
    func capBackground(_ fill: Color) -> some View {
        padding(.top, 6)
            .padding(.bottom, 8)
            .background {
                GeometryReader { proxy in
                    Ellipse()
                        .fill(fill)
                        .frame(width: proxy.size.width * 1.6, height: proxy.size.height * 2.6)
                        .position(x: proxy.size.width / 2, y: proxy.size.height * 1.3)
                }
            }
    }
}
