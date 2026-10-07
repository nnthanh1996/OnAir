import Foundation
import Testing
@testable import OnAirKit

struct FeedTests {
    @Test func bucketsSortUrgentFirst() {
        #expect([Bucket.low, .urgent, .normal, .high].sorted() == [.urgent, .high, .normal, .low])
    }

    @Test func registerWithoutRoleDecodesAsWatch() throws {
        // What an old watch sends: no "role" key at all.
        let old = try Coding.encoder.encode(Message.register(
            publicKey: Data([1]), deviceName: "W", pairingToken: "t", apnsToken: nil, role: nil))
        let decoded = try Coding.decoder.decode(Message.self, from: old)
        guard case .register(_, _, _, _, let role) = decoded else { Issue.record("not register"); return }
        #expect(role == nil)
        #expect(decoded.registerRole == .watch)
    }

    @Test func registerKeepsPhoneRole() throws {
        let m = Message.register(publicKey: Data([1]), deviceName: "P", pairingToken: "t", apnsToken: nil, role: .phone)
        let back = try Coding.decoder.decode(Message.self, from: Coding.encoder.encode(m))
        #expect(back == m)
        #expect(back.registerRole == .phone)
    }

    @Test func feedRoundTrips() throws {
        let item = FeedItem(id: "a", bucket: .urgent, source: "mac", app: nil, title: "T", summary: "S",
                            date: Date(timeIntervalSince1970: 1_700_000_000), why: "Approval")
        for m in [Message.feed(version: 3, items: [item]), .feedback(itemId: "a", signal: .important),
                  .watchCodeRequest, .watchCode(token: "x", expiresAt: Date(timeIntervalSince1970: 1_700_000_100))] {
            #expect(try Coding.decoder.decode(Message.self, from: Coding.encoder.encode(m)) == m)
        }
    }
}
