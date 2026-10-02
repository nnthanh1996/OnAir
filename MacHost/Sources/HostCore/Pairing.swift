import CryptoKit
import Foundation
import Observation
import SystemConfiguration
import OnAirKit

/// Pairing has two gates: the device must present the single-use token from the QR code
/// on the Mac's screen, and then the user must approve the named device on the Mac.
@MainActor @Observable
public final class Pairing {
    /// The offer currently shown as a QR code, if any.
    public private(set) var offer: PairingInfo?
    /// Name of the device waiting for the user's approval, if any.
    public private(set) var awaitingApproval: String?
    /// What that device says it is (an iPhone or an Apple Watch), so the prompt can name it.
    public private(set) var awaitingRole: DeviceRole?
    /// When that request is auto-denied.
    public private(set) var approvalExpiresAt: Date?

    @ObservationIgnored private var approval: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var approvalRequest: UUID?
    @ObservationIgnored private let identity: Identity
    /// The Wi‑Fi port offered in pairing codes; set to the one the listener actually bound.
    @ObservationIgnored public var port: UInt16

    public init(identity: Identity, port: UInt16) {
        self.identity = identity
        self.port = port
    }

    /// Starts a new pairing window, replacing any previous token.
    @discardableResult
    public func begin(ttl: TimeInterval = 120, now: Date = .now) -> PairingInfo {
        let token = Data(SymmetricKey(size: .bits128).withUnsafeBytes { Array($0) }).base64EncodedString()
        let offer = PairingInfo(
            hosts: Self.localHostNames(), port: port,
            macPublicKey: identity.publicKey.x963Representation, token: token, expiresAt: now + ttl
        )
        self.offer = offer
        return offer
    }

    public func end() {
        offer = nil
    }

    /// Accepts the token at most once; any presentation, right or wrong, closes the window
    /// so a token can't be brute-forced or reused.
    func consume(_ token: String, now: Date = .now) -> Bool {
        guard let offer else { return false }
        self.offer = nil
        return offer.token == token && now < offer.expiresAt
    }

    /// Suspends until the user approves or denies on the Mac (auto-deny after `timeout`).
    func requestApproval(deviceName: String, role: DeviceRole = .watch, timeout: Duration = .seconds(60)) async -> Bool {
        guard approval == nil else { return false }
        let request = UUID()
        return await withCheckedContinuation { continuation in
            approval = continuation
            approvalRequest = request
            awaitingApproval = deviceName
            awaitingRole = role
            approvalExpiresAt = .now + Double(timeout.components.seconds)
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                // Only time out *this* request, not a later one.
                if self?.approvalRequest == request { self?.decide(false) }
            }
        }
    }

    public func decide(_ approved: Bool) {
        guard let approval else { return }
        self.approval = nil
        approvalRequest = nil
        awaitingApproval = nil
        awaitingRole = nil
        approvalExpiresAt = nil
        approval.resume(returning: approved)
    }

    static func localHostNames() -> [String] {
        guard let name = SCDynamicStoreCopyLocalHostName(nil) as String? else { return ["localhost"] }
        return ["\(name).local"]
    }
}
