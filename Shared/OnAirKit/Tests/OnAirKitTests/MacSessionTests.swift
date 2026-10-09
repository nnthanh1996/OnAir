import Foundation
import Testing
@testable import OnAirKit

@MainActor
struct MacSessionTests {
    @Test func startsUnpairedWithoutAStoredMac() {
        let d = UserDefaults(suiteName: UUID().uuidString)!
        let s = MacSession(role: .phone, deviceName: { "iPhone" }, defaults: d)
        #expect(s.status == .unpaired)
        #expect(s.mac == nil)
    }

    @Test func existingWatchPairingIsReadFromTheOldKey() throws {
        let d = UserDefaults(suiteName: UUID().uuidString)!
        let mac = PairedMac(hosts: ["m.local"], port: 1, macPublicKey: Data([4]))
        d.set(try JSONEncoder().encode(mac), forKey: "pairedMac") // the key WatchModel has always used
        let s = MacSession(role: .watch, deviceName: { "Watch" }, defaults: d)
        #expect(s.mac == mac)
        #expect(s.status == .offline("Not connected"))
    }

    @Test func voiceTurnOverAnUnpairedSessionSaysSo() async {
        let s = MacSession(role: .watch, deviceName: { "Watch" }, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let voice = VoiceTurn(session: s)
        #expect(await voice.start("what's waiting") == .speak(VoiceLines.notPaired))
        #expect(!voice.isActive)
    }

    @Test func invalidPairingLinkIsReportedNotThrown() async {
        let s = MacSession(role: .phone, deviceName: { "iPhone" }, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        await s.pair(with: URL(string: "https://example.com")!, apnsToken: nil)
        #expect(s.notice == "Invalid pairing link")
        #expect(s.status == .unpaired)
    }
}
