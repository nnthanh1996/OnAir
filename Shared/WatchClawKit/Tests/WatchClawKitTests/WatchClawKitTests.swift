import CryptoKit
import Foundation
import Testing
@testable import WatchClawKit

struct FrameTests {
    let key = P256.Signing.PrivateKey()
    var keys: [String: P256.Signing.PublicKey] { [key.publicKey.keyId: key.publicKey] }

    func seal(_ m: Message, now: Date = .now) throws -> Frame {
        try Frame.seal(m, keyId: key.publicKey.keyId, now: now) { try key.signature(for: $0) }
    }

    @Test func roundTripOverTheWire() throws {
        let msg = Message.choose(promptId: UUID(), optionId: "approve")
        let wire = try seal(msg).encoded()
        let env = try Frame.decode(wire).open { keys[$0] }
        #expect(env.message == msg)
    }

    @Test func tamperedPayloadIsRejected() throws {
        let f = try seal(.ask(id: UUID(), text: "pause music"))
        var bytes = f.payload
        bytes[bytes.startIndex + 10] ^= 0x01
        let tampered = Frame(keyId: f.keyId, payload: bytes, signature: f.signature)
        #expect(throws: Frame.Failure.badSignature) { try tampered.open { keys[$0] } }
    }

    @Test func unknownKeyIsRejected() throws {
        let f = try seal(.sync)
        #expect(throws: Frame.Failure.unknownKey) { try f.open { _ in nil } }
    }

    @Test func signatureFromAnotherKeyIsRejected() throws {
        // Attacker signs with their own key but claims the pinned keyId.
        let attacker = P256.Signing.PrivateKey()
        let f = try Frame.seal(.sync, keyId: key.publicKey.keyId) { try attacker.signature(for: $0) }
        #expect(throws: Frame.Failure.badSignature) { try f.open { keys[$0] } }
    }
}

struct ReplayGuardTests {
    let key = P256.Signing.PrivateKey()

    func envelope(at ts: Date) throws -> Envelope {
        let f = try Frame.seal(.sync, keyId: "k", now: ts) { try key.signature(for: $0) }
        return try f.open { _ in key.publicKey }
    }

    @Test func freshFrameAcceptedOnceThenReplayRejected() throws {
        var guard_ = ReplayGuard()
        let env = try envelope(at: .now)
        try guard_.check(env)
        #expect(throws: ReplayGuard.Failure.replayed) { try guard_.check(env) }
    }

    @Test func staleAndFutureFramesRejected() throws {
        var guard_ = ReplayGuard(window: 30)
        let now = Date.now
        #expect(throws: ReplayGuard.Failure.stale) { try guard_.check(try envelope(at: now - 31), now: now) }
        #expect(throws: ReplayGuard.Failure.stale) { try guard_.check(try envelope(at: now + 31), now: now) }
    }
}

struct BLEFramingTests {
    @Test(arguments: [23, 185, 512])
    func chunkAndReassemble(mtu: Int) throws {
        let frames = [Data(repeating: 0xAB, count: 1000), Data("hi".utf8), Data()]
        var r = BLEFraming.Reassembler()
        var out: [Data] = []
        for f in frames {
            for c in BLEFraming.chunks(f, mtu: mtu) {
                #expect(c.count <= mtu)
                out += try r.append(c)
            }
        }
        #expect(out == frames)
    }

    @Test func oversizedLengthRejected() throws {
        var r = BLEFraming.Reassembler()
        var len = UInt32(BLEFraming.maxFrameSize + 1).bigEndian
        #expect(throws: BLEFraming.Reassembler.Failure.frameTooLarge) {
            try r.append(Data(bytes: &len, count: 4))
        }
    }
}
