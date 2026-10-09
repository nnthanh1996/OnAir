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
    enum Status: Equatable {
        case allowed
        case denied
        case notAsked
        /// macOS can't tell yet (e.g. Music isn't running, or no watch connected yet).
        case unknown(String)
    }

    enum Item: String, CaseIterable, Identifiable {
        case keychain, bluetooth, localNetwork, music, fullDiskAccess
        var id: Self { self }

        var title: String {
            switch self {
            case .keychain: "Keychain"
            case .bluetooth: "Bluetooth"
            case .localNetwork: "Local Network"
            case .music: "Automation: Music"
            case .fullDiskAccess: "Full Disk Access"
            }
        }

        var purpose: String {
            switch self {
            case .keychain: "Keeps this Mac's identity key and your saved tokens"
            case .bluetooth: "Reaches your watch when Wi‑Fi isn't available"
            case .localNetwork: "Talks to your watch over Wi‑Fi"
            case .music: "Lets approved requests play or pause Music"
            case .fullDiskAccess: "Lets OnAir read your Mac's notifications so it can rank them for your iPhone."
            }
        }

        var symbol: String {
            switch self {
            case .keychain: "key.fill"
            case .bluetooth: "dot.radiowaves.left.and.right"
            case .localNetwork: "network"
            case .music: "music.note"
            case .fullDiskAccess: "internaldrive"
            }
        }

        /// The System Settings privacy page for this permission.
        var settingsURL: URL {
            let anchor = switch self {
            case .keychain: "Privacy"
            case .bluetooth: "Privacy_Bluetooth"
            case .localNetwork: "Privacy_LocalNetwork"
            case .music: "Privacy_Automation"
            case .fullDiskAccess: "Privacy_AllFiles"
            }
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
        }
    }

    /// How well macOS will remember permissions across rebuilds, by how the app is signed.
    enum Signing: Equatable {
        /// Temporary (ad-hoc) signature: macOS asks for everything again after each rebuild.
        case temporary
        /// Stable certificate without an Apple Team ID: privacy permissions are remembered,
        /// but the Keychain ties access to each build and asks again.
        case localCertificate
        /// Apple Development/Developer ID certificate: everything is remembered.
        case team(String)
    }

    private(set) var statuses: [Item: Status] = [:]
    /// The Keychain dialog is up (or the Keychain is being read).
    var keychainWaiting: Bool { keychain() == .waiting }
    private(set) var signing: Signing = .temporary

    @ObservationIgnored private let keychain: () -> KeychainAccess
    @ObservationIgnored private let unlockKeychain: () async -> Void
    @ObservationIgnored private let anyDeviceConnected: () -> Bool
    @ObservationIgnored private let fullDiskAccess: @Sendable () -> Bool
    @ObservationIgnored private let touchNotifications: @Sendable () -> Void

    /// `fullDiskAccess` and `touchNotifications` default to the real notification database;
    /// tests pass fakes so they never read it.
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

    func refresh() {
        statuses[.keychain] = switch keychain() {
        case .allowed: .allowed
        case .failed: .denied
        case .waiting: .unknown("Waiting for you: enter your password and click Always Allow")
        case .notNeeded: .notAsked
        }
        statuses[.bluetooth] = switch CBManager.authorization {
        case .allowedAlways: .allowed
        case .denied, .restricted: .denied
        default: .notAsked
        }
        statuses[.localNetwork] = anyDeviceConnected() ? .allowed : .unknown("Shown once a device connects")
        statuses[.music] = Self.musicStatus(ask: false)
        signing = Self.currentSigning()
        // Opening the notification database copies it, so never on the main actor; the row
        // updates when the check finishes.
        let check = fullDiskAccess
        Task { [weak self] in
            let allowed = await Task.detached { check() }.value
            self?.statuses[.fullDiskAccess] = allowed ? .allowed : .denied
        }
    }

    /// Asks macOS for `item` when it can still ask; otherwise opens its System Settings page.
    func request(_ item: Item) async {
        switch (item, statuses[item]) {
        case (.keychain, _):
            // Asking again shows the macOS dialog; it can't be granted from System Settings.
            await unlockKeychain()
        case (.music, .notAsked), (.music, .unknown):
            // Blocks while the consent dialog is up, so off the main actor.
            _ = await Task.detached { Self.musicStatus(ask: true) }.value
        case (.fullDiskAccess, _):
            // Trying the database once usually makes macOS list OnAir under Full Disk Access.
            // It doesn't always, so also reveal the app: the user can drag it into the list
            // or add it with the + button.
            let touch = touchNotifications
            await Task.detached { touch() }.value
            NSWorkspace.shared.open(item.settingsURL)
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        default:
            NSWorkspace.shared.open(item.settingsURL)
        }
        refresh()
    }

    /// Asks for everything still unanswered in one sitting, so macOS won't interrupt later.
    func requestAllMissing() async {
        for item in [Item.keychain, .music] where statuses[item] != .allowed && !(item == .keychain && keychainWaiting) {
            await request(item)
        }
    }

    // MARK: System checks

    /// Apple Events consent for Music. Asking launches Music if it isn't running.
    nonisolated private static func musicStatus(ask: Bool) -> Status {
        let bundleID = "com.apple.Music"
        if ask, NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = false
                return configuration
            }())
            Thread.sleep(forTimeInterval: 2)
        }
        var target = AEAddressDesc()
        let data = Array(bundleID.utf8)
        guard AECreateDesc(typeApplicationBundleID, data, data.count, &target) == noErr else { return .unknown("") }
        defer { AEDisposeDesc(&target) }
        switch AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, ask) {
        case noErr: return .allowed
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(errAEEventWouldRequireUserConsent): return .notAsked
        case OSStatus(procNotFound): return .unknown("Checked when Music is running")
        default: return .unknown("")
        }
    }

    /// Privacy permissions follow the signing certificate; Keychain access is only stable with
    /// an Apple Team ID (otherwise the Keychain records each build's cdhash).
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
        guard flags & SecCodeSignatureFlags.adhoc.rawValue == 0, !certificates.isEmpty else { return .temporary }
        if let team = info[kSecCodeInfoTeamIdentifier as String] as? String { return .team(team) }
        return .localCertificate
    }
}
