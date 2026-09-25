import AppKit
import CoreBluetooth
import Observation
import Security
import Speech

/// The macOS permissions watchClaw Host relies on, read from the system, with a way to ask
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
        case keychain, bluetooth, localNetwork, speech, music
        var id: Self { self }

        var title: String {
            switch self {
            case .keychain: "Keychain"
            case .bluetooth: "Bluetooth"
            case .localNetwork: "Local Network"
            case .speech: "Speech Recognition"
            case .music: "Automation: Music"
            }
        }

        var purpose: String {
            switch self {
            case .keychain: "Keeps this Mac's identity key and your saved tokens"
            case .bluetooth: "Reaches your watch when Wi‑Fi isn't available"
            case .localNetwork: "Talks to your watch over Wi‑Fi"
            case .speech: "Turns what you say on the watch into text, on this Mac"
            case .music: "Lets approved requests play or pause Music"
            }
        }

        var symbol: String {
            switch self {
            case .keychain: "key.fill"
            case .bluetooth: "dot.radiowaves.left.and.right"
            case .localNetwork: "network"
            case .speech: "waveform"
            case .music: "music.note"
            }
        }

        /// The System Settings privacy page for this permission.
        var settingsURL: URL {
            let anchor = switch self {
            case .keychain: "Privacy"
            case .bluetooth: "Privacy_Bluetooth"
            case .localNetwork: "Privacy_LocalNetwork"
            case .speech: "Privacy_SpeechRecognition"
            case .music: "Privacy_Automation"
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
    private(set) var signing: Signing = .temporary

    @ObservationIgnored private let keychainLoaded: () -> Bool
    @ObservationIgnored private let anyWatchConnected: () -> Bool

    init(keychainLoaded: @escaping () -> Bool, anyWatchConnected: @escaping () -> Bool) {
        self.keychainLoaded = keychainLoaded
        self.anyWatchConnected = anyWatchConnected
        refresh()
    }

    func refresh() {
        statuses[.keychain] = keychainLoaded() ? .allowed : .denied
        statuses[.bluetooth] = switch CBManager.authorization {
        case .allowedAlways: .allowed
        case .denied, .restricted: .denied
        default: .notAsked
        }
        statuses[.localNetwork] = anyWatchConnected() ? .allowed : .unknown("Shown once a watch connects")
        statuses[.speech] = switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: .allowed
        case .denied, .restricted: .denied
        default: .notAsked
        }
        statuses[.music] = Self.musicStatus(ask: false)
        signing = Self.currentSigning()
    }

    /// Asks macOS for `item` when it can still ask; otherwise opens its System Settings page.
    func request(_ item: Item) async {
        switch (item, statuses[item]) {
        case (.speech, .notAsked):
            _ = await Self.requestSpeechAuthorization()
        case (.music, .notAsked), (.music, .unknown):
            // Blocks while the consent dialog is up, so off the main actor.
            _ = await Task.detached { Self.musicStatus(ask: true) }.value
        default:
            NSWorkspace.shared.open(item.settingsURL)
        }
        refresh()
    }

    /// Asks for everything still unanswered in one sitting, so macOS won't interrupt later.
    func requestAllMissing() async {
        for item in [Item.speech, .music] where statuses[item] != .allowed {
            await request(item)
        }
    }

    // MARK: System checks

    /// macOS answers on a background queue. Declared nonisolated so the callback isn't tied to
    /// the main actor (Swift traps when a main-actor closure runs elsewhere).
    nonisolated private static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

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
