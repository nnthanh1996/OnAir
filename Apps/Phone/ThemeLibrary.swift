import Foundation
import Observation
import UniformTypeIdentifiers
import WatchClawKit

extension UTType {
    /// `.watchclawtheme` files (JSON), declared in the app's Info.plist.
    static let watchClawTheme = UTType(exportedAs: "com.alannguyen.watchclaw.theme", conformingTo: .json)
}

/// Built-in and installed themes, and which one the watch uses. Installed themes are stored
/// as validated `.watchclawtheme` files in the app's Application Support folder.
@MainActor @Observable
final class ThemeLibrary {
    private(set) var installed: [WatchTheme] = []
    private(set) var selectedID: String
    /// Called with the theme to show on the watch whenever the choice changes.
    @ObservationIgnored var onSelect: ((WatchTheme) -> Void)?

    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let defaults: UserDefaults

    init(
        folder: URL = URL.applicationSupportDirectory.appending(path: "Themes"),
        defaults: UserDefaults = .standard
    ) {
        self.folder = folder
        self.defaults = defaults
        selectedID = defaults.string(forKey: "theme.selected") ?? WatchTheme.classic.id
        reload()
        if !all.contains(where: { $0.id == selectedID }) { selectedID = WatchTheme.classic.id }
    }

    var all: [WatchTheme] { WatchTheme.builtIns + installed }
    var selected: WatchTheme { all.first { $0.id == selectedID } ?? .classic }

    func isBuiltIn(_ theme: WatchTheme) -> Bool { WatchTheme.builtIns.contains { $0.id == theme.id } }

    func select(_ id: String) {
        guard all.contains(where: { $0.id == id }) else { return }
        selectedID = id
        defaults.set(id, forKey: "theme.selected")
        onSelect?(selected)
    }

    /// Validates and installs theme file data (replacing an installed theme with the same id).
    @discardableResult
    func install(_ data: Data) throws -> WatchTheme {
        let theme = try WatchTheme.load(data)
        guard !WatchTheme.builtIns.contains(where: { $0.id == theme.id }) else { throw ThemeError.reservedId }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try theme.fileData().write(to: file(for: theme.id), options: .atomic)
        reload()
        if theme.id == selectedID { onSelect?(theme) } // updated in place: refresh the watch
        return theme
    }

    func delete(_ id: String) {
        guard installed.contains(where: { $0.id == id }) else { return }
        try? FileManager.default.removeItem(at: file(for: id))
        reload()
        if selectedID == id { select(WatchTheme.classic.id) }
    }

    /// A `<Name>.watchclawtheme` copy for sharing.
    func exportFile(_ theme: WatchTheme) throws -> URL {
        let safeName = theme.name.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
        let url = URL.temporaryDirectory.appending(path: "\(safeName).watchclawtheme")
        try theme.fileData().write(to: url, options: .atomic)
        return url
    }

    private func file(for id: String) -> URL {
        folder.appending(path: "\(id).watchclawtheme")
    }

    /// Loads installed files, skipping any that no longer validate.
    private func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        installed = files
            .filter { $0.pathExtension == "watchclawtheme" }
            .compactMap { try? Data(contentsOf: $0) }
            .compactMap { try? WatchTheme.load($0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
