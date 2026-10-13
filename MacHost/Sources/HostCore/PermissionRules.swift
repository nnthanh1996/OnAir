import CoreBluetooth
import CoreServices
import Foundation
import Security

/// Whether this Mac's secrets (its identity key and saved tokens) are loaded from the Keychain.
public enum KeychainAccess: Equatable, Sendable {
    /// Not read yet: no watch is paired, so nothing needs the Mac's key until pairing.
    case notNeeded
    /// Reading, which may wait for the macOS "allow access" dialog.
    case waiting
    case allowed
    case failed(String)
}

/// How a macOS permission stands, as Preferences › Permissions shows it.
public enum PermissionStatus: Equatable, Sendable {
    case allowed
    case denied
    case notAsked
    /// macOS can't tell yet (e.g. Music isn't running, or no watch connected yet).
    case unknown(String)
}

/// The macOS permissions OnAir relies on.
public enum PermissionItem: String, CaseIterable, Identifiable, Sendable {
    case keychain, bluetooth, localNetwork, music, fullDiskAccess
    public var id: Self { self }

    public var title: String {
        switch self {
        case .keychain: "Keychain"
        case .bluetooth: "Bluetooth"
        case .localNetwork: "Local Network"
        case .music: "Automation: Music"
        case .fullDiskAccess: "Full Disk Access"
        }
    }

    public var purpose: String {
        switch self {
        case .keychain: "Keeps this Mac's identity key and your saved tokens"
        case .bluetooth: "Reaches your watch when Wi‑Fi isn't available"
        case .localNetwork: "Talks to your watch over Wi‑Fi"
        case .music: "Lets approved requests play or pause Music"
        case .fullDiskAccess: "Lets OnAir read your Mac's notifications so it can rank them for your iPhone."
        }
    }

    public var symbol: String {
        switch self {
        case .keychain: "key.fill"
        case .bluetooth: "dot.radiowaves.left.and.right"
        case .localNetwork: "network"
        case .music: "music.note"
        case .fullDiskAccess: "internaldrive"
        }
    }

    /// The anchor of this permission's System Settings privacy page.
    public var settingsAnchor: String {
        switch self {
        case .keychain: "Privacy"
        case .bluetooth: "Privacy_Bluetooth"
        case .localNetwork: "Privacy_LocalNetwork"
        case .music: "Privacy_Automation"
        case .fullDiskAccess: "Privacy_AllFiles"
        }
    }

    /// The System Settings privacy page for this permission.
    public var settingsURL: URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?\(settingsAnchor)")!
    }
}

/// How well macOS will remember permissions across rebuilds, by how the app is signed.
public enum SigningKind: Equatable, Sendable {
    /// Temporary (ad-hoc) signature: macOS asks for everything again after each rebuild.
    case temporary
    /// Stable certificate without an Apple Team ID: privacy permissions are remembered,
    /// but the Keychain ties access to each build and asks again.
    case localCertificate
    /// Apple Development/Developer ID certificate: everything is remembered.
    case team(String)

    /// The short answer to "Remembered after updates".
    public var summary: String {
        switch self {
        case .team: "Everything"
        case .localCertificate: "Privacy only"
        case .temporary: "No"
        }
    }

    public var explanation: String {
        switch self {
        case .team(let team):
            "Signed with your Apple Development certificate (team \(team)), so macOS remembers the Keychain and privacy answers when OnAir is rebuilt."
        case .localCertificate:
            "Privacy answers are remembered, but the Keychain asks for your password after each rebuild: it only trusts builds signed with an Apple Team ID. Add your Apple ID in Xcode › Settings › Accounts (free) to get an Apple Development certificate, then start OnAir with run-host.sh again."
        case .temporary:
            "This build has a temporary signature, so macOS asks again after every rebuild. Start OnAir with run-host.sh."
        }
    }
}

/// The pure decisions behind Preferences › Permissions; the app reads the system and asks.
public enum PermissionRules {
    /// What a permission row's button does.
    public enum Action: Equatable, Sendable {
        /// Ask macOS directly (its dialog), e.g. the Keychain or Automation.
        case allow
        /// Only System Settings can change it.
        case openSettings

        public var label: String {
            switch self {
            case .allow: "Allow…"
            case .openSettings: "Open Settings…"
            }
        }
    }

    public static func status(forKeychain access: KeychainAccess) -> PermissionStatus {
        switch access {
        case .allowed: .allowed
        case .failed: .denied
        case .waiting: .unknown("Waiting for you: enter your password and click Always Allow")
        case .notNeeded: .notAsked
        }
    }

    public static func status(forBluetooth authorization: CBManagerAuthorization) -> PermissionStatus {
        switch authorization {
        case .allowedAlways: .allowed
        case .denied, .restricted: .denied
        default: .notAsked
        }
    }

    /// Local Network has no API: once a device reaches OnAir over Wi‑Fi, it's allowed.
    public static func status(forLocalNetwork anyDeviceConnected: Bool) -> PermissionStatus {
        anyDeviceConnected ? .allowed : .unknown("Shown once a device connects")
    }

    /// The result of `AEDeterminePermissionToAutomateTarget` for Music.
    public static func status(forAutomation result: OSStatus) -> PermissionStatus {
        switch result {
        case noErr: .allowed
        case OSStatus(errAEEventNotPermitted): .denied
        case OSStatus(errAEEventWouldRequireUserConsent): .notAsked
        case OSStatus(procNotFound): .unknown("Checked when Music is running")
        default: .unknown("")
        }
    }

    public static func status(forFullDiskAccess allowed: Bool) -> PermissionStatus {
        allowed ? .allowed : .denied
    }

    /// Privacy permissions follow the signing certificate; Keychain access is only stable with
    /// an Apple Team ID (otherwise the Keychain records each build's cdhash).
    public static func signing(flags: UInt32, hasCertificates: Bool, teamID: String?) -> SigningKind {
        guard flags & SecCodeSignatureFlags.adhoc.rawValue == 0, hasCertificates else { return .temporary }
        if let teamID { return .team(teamID) }
        return .localCertificate
    }

    /// What "Allow All Needed" asks for, in order: only what a dialog can grant (the rest needs
    /// System Settings), and not the Keychain while its dialog is already up.
    public static func missingToRequest(statuses: [PermissionItem: PermissionStatus],
                                        keychainWaiting: Bool) -> [PermissionItem] {
        [PermissionItem.keychain, .music].filter { item in
            statuses[item] != .allowed && !(item == .keychain && keychainWaiting)
        }
    }

    /// A row's button, or nil when there's nothing to do: it's allowed, or the Keychain dialog
    /// is up (the Keychain is only ever asked through its dialog, never System Settings).
    public static func action(for item: PermissionItem, status: PermissionStatus,
                              keychainWaiting: Bool) -> Action? {
        guard status != .allowed, !(item == .keychain && keychainWaiting) else { return nil }
        return status == .notAsked || item == .music || item == .keychain ? .allow : .openSettings
    }
}
