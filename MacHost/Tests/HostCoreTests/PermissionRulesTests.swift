import CoreBluetooth
import CoreServices
import Foundation
import Security
import Testing
@testable import HostCore

/// Pure permission rules only: nothing here reads the system, the Keychain or the notification database.
struct PermissionRulesTests {
    @Test func keychainStatus() {
        #expect(PermissionRules.status(forKeychain: .allowed) == .allowed)
        #expect(PermissionRules.status(forKeychain: .failed("no")) == .denied)
        #expect(PermissionRules.status(forKeychain: .notNeeded) == .notAsked)
        #expect(PermissionRules.status(forKeychain: .waiting)
            == .unknown("Waiting for you: enter your password and click Always Allow"))
    }

    @Test func bluetoothStatus() {
        #expect(PermissionRules.status(forBluetooth: .allowedAlways) == .allowed)
        #expect(PermissionRules.status(forBluetooth: .denied) == .denied)
        #expect(PermissionRules.status(forBluetooth: .restricted) == .denied)
        #expect(PermissionRules.status(forBluetooth: .notDetermined) == .notAsked)
    }

    @Test func localNetworkAndFullDiskAccessStatus() {
        #expect(PermissionRules.status(forLocalNetwork: true) == .allowed)
        #expect(PermissionRules.status(forLocalNetwork: false) == .unknown("Shown once a device connects"))
        #expect(PermissionRules.status(forFullDiskAccess: true) == .allowed)
        #expect(PermissionRules.status(forFullDiskAccess: false) == .denied)
    }

    @Test func automationStatus() {
        #expect(PermissionRules.status(forAutomation: noErr) == .allowed)
        #expect(PermissionRules.status(forAutomation: OSStatus(errAEEventNotPermitted)) == .denied)
        #expect(PermissionRules.status(forAutomation: OSStatus(errAEEventWouldRequireUserConsent)) == .notAsked)
        #expect(PermissionRules.status(forAutomation: OSStatus(procNotFound)) == .unknown("Checked when Music is running"))
        #expect(PermissionRules.status(forAutomation: -1) == .unknown(""))
    }

    @Test func signingKind() {
        let adhoc = SecCodeSignatureFlags.adhoc.rawValue
        #expect(PermissionRules.signing(flags: adhoc, hasCertificates: true, teamID: "T") == .temporary)
        #expect(PermissionRules.signing(flags: 0, hasCertificates: false, teamID: "T") == .temporary)
        #expect(PermissionRules.signing(flags: 0, hasCertificates: true, teamID: nil) == .localCertificate)
        #expect(PermissionRules.signing(flags: 0, hasCertificates: true, teamID: "ABCDE12345") == .team("ABCDE12345"))
        #expect(SigningKind.team("X").summary == "Everything")
        #expect(SigningKind.team("X").explanation.contains("team X"))
        #expect(SigningKind.localCertificate.summary == "Privacy only")
        #expect(SigningKind.temporary.summary == "No")
    }

    @Test func allowAllAsksOnlyDialogPermissionsAndSkipsAWaitingKeychain() {
        let none: [PermissionItem: PermissionStatus] = [:]
        #expect(PermissionRules.missingToRequest(statuses: none, keychainWaiting: false) == [.keychain, .music])
        #expect(PermissionRules.missingToRequest(statuses: none, keychainWaiting: true) == [.music])
        let allowed: [PermissionItem: PermissionStatus] = [.keychain: .allowed, .music: .allowed, .bluetooth: .denied]
        #expect(PermissionRules.missingToRequest(statuses: allowed, keychainWaiting: false).isEmpty)
    }

    @Test func rowAction() {
        #expect(PermissionRules.action(for: .bluetooth, status: .allowed, keychainWaiting: false) == nil)
        #expect(PermissionRules.action(for: .keychain, status: .unknown("w"), keychainWaiting: true) == nil)
        #expect(PermissionRules.action(for: .keychain, status: .denied, keychainWaiting: false) == .allow)
        #expect(PermissionRules.action(for: .music, status: .denied, keychainWaiting: false) == .allow)
        #expect(PermissionRules.action(for: .bluetooth, status: .notAsked, keychainWaiting: false) == .allow)
        #expect(PermissionRules.action(for: .bluetooth, status: .denied, keychainWaiting: false) == .openSettings)
        #expect(PermissionRules.action(for: .fullDiskAccess, status: .denied, keychainWaiting: true) == .openSettings)
        #expect(PermissionRules.Action.allow.label == "Allow…")
        #expect(PermissionRules.Action.openSettings.label == "Open Settings…")
    }

    @Test func settingsPages() {
        #expect(PermissionItem.fullDiskAccess.settingsURL.absoluteString
            == "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
        #expect(Set(PermissionItem.allCases.map(\.settingsAnchor)).count == PermissionItem.allCases.count)
    }
}
