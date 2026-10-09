import CryptoKit
import Foundation
import Testing
@testable import OnAirKit

/// The Mac's fingerprint and the pairing-link checks every device shares.
struct MacIdentityTests {
    let key = P256.Signing.PrivateKey().publicKey

    private func info(expiresAt: Date = .now.addingTimeInterval(300)) -> PairingInfo {
        PairingInfo(hosts: ["Alans-MacBook-Pro.local"], port: 47823, macPublicKey: key.x963Representation,
                    token: "t", expiresAt: expiresAt)
    }

    private func mac(hosts: [String] = ["m.local"], key data: Data? = nil) -> PairedMac {
        PairedMac(hosts: hosts, port: 1, macPublicKey: data ?? key.x963Representation)
    }

    @Test func fingerprintIsTheFirstEightCharactersOfTheKeyId() {
        #expect(key.fingerprint.count == 8)
        #expect(key.keyId.hasPrefix(key.fingerprint))
        #expect(P256.Signing.PublicKey.fingerprint(ofKeyId: key.keyId) == key.fingerprint)
    }

    @Test func everyHolderOfTheKeyAgreesOnTheFingerprint() {
        #expect(mac().fingerprint == key.fingerprint)
        #expect(info().fingerprint == key.fingerprint)
        #expect(BLEProtocol.localName(macKeyId: key.keyId) == "OnAir-\(key.fingerprint)")
    }

    @Test func anUndecodableKeyHasNoFingerprint() {
        #expect(mac(key: Data([1, 2, 3])).fingerprint == nil)
    }

    @Test func displayNameDropsOnlyATrailingDotLocal() {
        #expect(mac(hosts: ["Alans-Mac.local", "10.0.0.2"]).displayName == "Alans-Mac")
        #expect(mac(hosts: ["x.localhost"]).displayName == "x.localhost")
        #expect(mac(hosts: ["a.local.b"]).displayName == "a.local.b")
        #expect(mac(hosts: ["10.0.0.2"]).displayName == "10.0.0.2")
        #expect(mac(hosts: []).displayName == "Mac")
    }

    @Test func aLinkIsReadIgnoringSurroundingWhitespace() {
        let code = info(expiresAt: Date(timeIntervalSince1970: 2_000_000_000)) // whole ms survive the link
        let link = code.url.absoluteString
        #expect(PairingInfo(link: "  \n\(link)\t\n") == code)
        #expect(PairingInfo.url(fromLink: " \(link)\n")?.absoluteString == link)
    }

    @Test func otherTextIsNotALink() {
        let link = info().url.absoluteString
        #expect(PairingInfo(link: link.replacingOccurrences(of: "onair://", with: "https://")) == nil)
        #expect(PairingInfo(link: "hello") == nil)
        #expect(PairingInfo(link: "") == nil)
        #expect(PairingInfo(link: "onair://pair?d=notbase64!") == nil)
    }

    @Test func expiryIsCheckedAgainstTheGivenTime() {
        let now = Date.now
        let code = info(expiresAt: now)
        #expect(code.isExpired(at: now))
        #expect(code.isExpired(at: now.addingTimeInterval(1)))
        #expect(!code.isExpired(at: now.addingTimeInterval(-1)))
    }
}
