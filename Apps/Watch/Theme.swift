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

/// The theme this watch uses, and the themes it can switch to. The iPhone app sends its choice
/// and its installed themes; choosing here tells the phone, so both devices use one theme.
/// Only validated themes are stored, so the watch keeps its look without the phone.
@MainActor @Observable
final class ThemeStore {
    private(set) var theme: WatchTheme
    /// Themes installed on the iPhone, offered next to the built-in ones.
    private(set) var installed: [WatchTheme]
    /// Called with the theme id the user picked on the watch, to tell the phone.
    @ObservationIgnored var onChoose: ((String) -> Void)?

    private static let key = "theme"
    private static let installedKey = "themes.installed"

    var available: [WatchTheme] { WatchTheme.builtIns + installed }

    init() {
        theme = UserDefaults.standard.data(forKey: Self.key).flatMap { try? WatchTheme.load($0) } ?? .classic
        installed = (UserDefaults.standard.array(forKey: Self.installedKey) as? [Data] ?? [])
            .compactMap { try? WatchTheme.load($0) }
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

    /// Stores the phone's installed themes (file data each); invalid ones are skipped.
    func setInstalled(_ files: [Data]) {
        let valid = files.filter { (try? WatchTheme.load($0)) != nil }
        installed = valid.compactMap { try? WatchTheme.load($0) }
        UserDefaults.standard.set(valid, forKey: Self.installedKey)
    }

    /// The user picked a theme on the watch: use it here and tell the phone.
    func choose(_ theme: WatchTheme) {
        guard theme.id != self.theme.id, let data = try? theme.fileData() else { return }
        apply(data)
        onChoose?(theme.id)
    }
}

/// The Liquid Glass look: every screen is near-black with a soft glow of the state's color,
/// so glass surfaces on top have something to refract.
struct Backdrop: View {
    let glow: Color
    /// A second, offset glow (the working screen blends two activity colors).
    var secondGlow: Color?

    var body: some View {
        ZStack {
            Color(white: 0.04)
            RadialGradient(colors: [glow, glow.opacity(0)], center: UnitPoint(x: 0.5, y: 0.34), startRadius: 0, endRadius: 190)
            if let secondGlow {
                RadialGradient(colors: [secondGlow.opacity(0.8), secondGlow.opacity(0)],
                               center: UnitPoint(x: 0.75, y: 0.6), startRadius: 0, endRadius: 150)
            }
        }
        .ignoresSafeArea()
    }
}

extension WatchTheme {
    /// The glow color behind the screen showing `mood` (the accent when that screen's color is
    /// too dark to glow, e.g. Midnight's listening screen).
    func glow(_ mood: Mood) -> Color {
        switch mood {
        case .working: colors.activity.dropFirst().first?.color ?? glow(from: screen(mood).background)
        default: glow(from: screen(mood).background)
        }
    }
}

/// A glass disc holding the screen's symbol: the app icon, the Mac, a check or a cross.
struct GlassDisc<Content: View>: View {
    var size: CGFloat = 76
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(width: size, height: size)
            .glassEffect(.clear.tint(.white.opacity(0.12)), in: .circle)
    }
}
