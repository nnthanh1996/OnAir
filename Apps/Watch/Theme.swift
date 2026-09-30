import Observation
import SwiftUI
import OnAirKit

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

extension Mood {
    /// Which of the theme's skies this mood flies in.
    var skyState: SkyState {
        switch self {
        case .dormant: .offline
        case .idle: .listening
        case .working: .working
        case .chosen: .sent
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
        // A theme that has since been archived (chosen before the weather themes) gives way to the default.
        theme = UserDefaults.standard.data(forKey: Self.key).flatMap { try? WatchTheme.load($0) }
            .flatMap { stored in WatchTheme.archived.contains { $0.id == stored.id } ? nil : stored } ?? .cloudy
        installed = (UserDefaults.standard.array(forKey: Self.installedKey) as? [Data] ?? [])
            .compactMap { try? WatchTheme.load($0) }
        #if DEBUG
        // Preview a built-in theme without the phone:
        //   xcrun simctl launch <watch> com.alannguyen.onair.watch -themePreview onair.thunder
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
