import AppKit
import CoreBluetooth
import HostCore
import Observation
import Security

/// The macOS permissions OnAir Host relies on, read from the system, with a way to ask
/// for each. macOS remembers these per code signature, so `signing` also says whether they'll
/// survive a rebuild.
@MainActor @Observable
final class Permissions {
    typealias Status = PermissionStatus
    typealias Item = PermissionItem
    typealias Signing = SigningKind

    private(set) var statuses: [Item: Status] = [:]
    /// The Keychain dialog is up (or the Keychain is being read).
    var keychainWaiting: Bool { keychain() == .waiting }
    private(set) var signing: Signing = .temporary

    @ObservationIgnored private let keychain: () -> KeychainAccess
    @ObservationIgnored private let unlockKeychain: () async -> Void
    @ObservationIgnored private let anyDeviceConnected: () -> Bool
    @ObservationIgnored private let fullDiskAccess: @Sendable () -> Bool
    @ObservationIgnored private let touchNotifications: @Sendable () -> Void
    @ObservationIgnored private var fullDiskAccessRecheck = FullDiskAccessRecheck()

    /// `fullDiskAccess` and `touchNotifications` default to the real notification database.
    /// The decisions behind each status live in `PermissionRules` (HostCore), which is tested;
    /// this class only reads the system and asks.
    init(keychain: @escaping () -> KeychainAccess, unlockKeychain: @escaping () async -> Void,
         anyDeviceConnected: @escaping () -> Bool,
         fullDiskAccess: @escaping @Sendable () -> Bool = { NotificationReader().hasAccess() },
         touchNotifications: @escaping @Sendable () -> Void = { _ = try? NotificationReader().read(after: .max) }) {
        self.keychain = keychain
        self.unlockKeychain = unlockKeychain
        self.anyDeviceConnected = anyDeviceConnected
        self.fullDiskAccess = fullDiskAccess
        self.touchNotifications = touchNotifications
        refresh()
    }

    /// Reads every status again. Full Disk Access is only checked again on activation when the
    /// user may have changed it (see `FullDiskAccessRecheck`).
    func refresh(_ trigger: FullDiskAccessRecheck.Trigger = .explicit) {
        statuses[.keychain] = PermissionRules.status(forKeychain: keychain())
        statuses[.bluetooth] = PermissionRules.status(forBluetooth: CBManager.authorization)
        statuses[.localNetwork] = PermissionRules.status(forLocalNetwork: anyDeviceConnected())
        statuses[.music] = Self.musicStatus(ask: false)
        signing = Self.currentSigning()
        // Opening the notification database copies it, so never on the main actor and not on
        // every activation; the row updates when the check finishes.
        guard fullDiskAccessRecheck.shouldCheck(trigger) else { return }
        let check = fullDiskAccess
        Task { [weak self] in
            let allowed = await Task.detached { check() }.value
            self?.statuses[.fullDiskAccess] = PermissionRules.status(forFullDiskAccess: allowed)
        }
    }

    /// Asks macOS for `item` when it can still ask; otherwise opens its System Settings page.
    func request(_ item: Item) async {
        switch (item, statuses[item]) {
        case (.keychain, _):
            // Asking again shows the macOS dialog; it can't be granted from System Settings.
            await unlockKeychain()
        case (.music, .notAsked), (.music, .unknown):
            // Asking needs Music running: launch it and give it a moment, without blocking a thread.
            if Self.launchMusicIfNeeded() { try? await Task.sleep(for: .seconds(2)) }
            // Blocks while the consent dialog is up, so off the main actor.
            _ = await Task.detached { Self.musicStatus(ask: true) }.value
        case (.fullDiskAccess, _):
            // Trying the database once usually makes macOS list OnAir under Full Disk Access.
            // It doesn't always, so also reveal the app: the user can drag it into the list
            // or add it with the + button.
            let touch = touchNotifications
            await Task.detached { touch() }.value
            fullDiskAccessRecheck.openedSettings()
            NSWorkspace.shared.open(item.settingsURL)
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        default:
            fullDiskAccessRecheck.openedSettings()
            NSWorkspace.shared.open(item.settingsURL)
        }
        refresh()
    }

    /// Asks for everything still unanswered in one sitting, so macOS won't interrupt later.
    func requestAllMissing() async {
        for item in PermissionRules.missingToRequest(statuses: statuses, keychainWaiting: keychainWaiting) {
            await request(item)
        }
    }

    // MARK: System checks

    nonisolated private static let musicBundleID = "com.apple.Music"

    /// Launches Music in the background unless it's running; true when it launched it.
    private static func launchMusicIfNeeded() -> Bool {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: musicBundleID).isEmpty,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: musicBundleID)
        else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        return true
    }

    /// Apple Events consent for Music; `ask` shows the consent dialog (Music must be running).
    nonisolated private static func musicStatus(ask: Bool) -> Status {
        let bundleID = musicBundleID
        var target = AEAddressDesc()
        let data = Array(bundleID.utf8)
        guard AECreateDesc(typeApplicationBundleID, data, data.count, &target) == noErr else { return .unknown("") }
        defer { AEDisposeDesc(&target) }
        return PermissionRules.status(forAutomation: AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, ask))
    }

    /// Reads this app's signature; `PermissionRules.signing` decides what it means.
    nonisolated private static func currentSigning() -> Signing {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [String: Any]
        else { return .temporary }
        let flags = (info[kSecCodeInfoFlags as String] as? UInt32) ?? 0
        let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
        return PermissionRules.signing(flags: flags, hasCertificates: !certificates.isEmpty,
                                       teamID: info[kSecCodeInfoTeamIdentifier as String] as? String)
    }
}
