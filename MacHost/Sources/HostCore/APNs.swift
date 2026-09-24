import CryptoKit
import Foundation
import WatchClawKit

/// Token-based APNs credentials (an Apple Developer "Apple Push Notifications service" key).
public struct APNsCredentials: Sendable {
    public let teamId: String
    public let keyId: String
    public let privateKey: P256.Signing.PrivateKey
    /// The receiving app's bundle identifier (the watch app).
    public let topic: String
    /// Development builds get tokens for the sandbox environment.
    public let sandbox: Bool

    public init(teamId: String, keyId: String, privateKey: P256.Signing.PrivateKey, topic: String, sandbox: Bool) {
        self.teamId = teamId
        self.keyId = keyId
        self.privateKey = privateKey
        self.topic = topic
        self.sandbox = sandbox
    }

    /// Identifies a credential set; a new one needs a new sender (and a new provider token).
    var fingerprint: String { "\(teamId)/\(keyId)/\(topic)/\(sandbox)/\(privateKey.publicKey.keyId)" }
}

public enum APNsResult: Equatable, Sendable {
    case sent
    /// The token is no longer valid for this app (uninstalled, or re-registered).
    case unregistered
    case rejected(status: Int, reason: String)
}

/// Sends wake-up notifications straight to Apple: the Mac is its own APNs provider.
///
/// The notification says only that *a* decision is waiting; the question itself travels over
/// the device's own link once the app opens, so its content never passes through Apple.
public actor APNsSender {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private let credentials: APNsCredentials
    private let transport: Transport
    private var providerToken: (jwt: String, issuedAt: Date)?

    public init(credentials: APNsCredentials, transport: @escaping Transport = { try await URLSession.shared.data(for: $0) }) {
        self.credentials = credentials
        self.transport = transport
    }

    public func notifyDecisionWaiting(deviceToken: Data, promptId: UUID, expiresAt: Date, now: Date = .now) async throws -> APNsResult {
        let host = credentials.sandbox ? "api.sandbox.push.apple.com" : "api.push.apple.com"
        let tokenHex = deviceToken.map { String(format: "%02x", $0) }.joined()
        var request = URLRequest(url: URL(string: "https://\(host)/3/device/\(tokenHex)")!)
        request.httpMethod = "POST"
        request.setValue("bearer \(try providerJWT(now: now))", forHTTPHeaderField: "authorization")
        request.setValue(credentials.topic, forHTTPHeaderField: "apns-topic")
        request.setValue("alert", forHTTPHeaderField: "apns-push-type")
        request.setValue("10", forHTTPHeaderField: "apns-priority")
        // Pointless once the prompt has expired; Apple drops it instead of delivering late.
        request.setValue(String(Int(expiresAt.timeIntervalSince1970)), forHTTPHeaderField: "apns-expiration")
        request.setValue(promptId.uuidString, forHTTPHeaderField: "apns-collapse-id")
        request.httpBody = Self.payload(promptId: promptId)

        let (data, response) = try await transport(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let reason = (try? JSONDecoder().decode([String: String].self, from: data))?["reason"] ?? ""
        switch status {
        case 200:
            return .sent
        case 410:
            return .unregistered
        case 400 where reason == "BadDeviceToken" || reason == "DeviceTokenNotForTopic":
            return .unregistered
        case 403 where reason == "ExpiredProviderToken":
            providerToken = nil
            return .rejected(status: status, reason: reason)
        default:
            return .rejected(status: status, reason: reason)
        }
    }

    /// ES256 provider token. Apple wants it refreshed between 20 and 60 minutes; more
    /// frequent refreshes are throttled, so it is reused for 50 minutes.
    func providerJWT(now: Date) throws -> String {
        if let providerToken, now.timeIntervalSince(providerToken.issuedAt) < 50 * 60 {
            return providerToken.jwt
        }
        let header = try JSONSerialization.data(
            withJSONObject: ["alg": "ES256", "kid": credentials.keyId], options: .sortedKeys)
        let claims = try JSONSerialization.data(
            withJSONObject: ["iss": credentials.teamId, "iat": Int(now.timeIntervalSince1970)] as [String: Any],
            options: .sortedKeys)
        let signingInput = header.base64URL + "." + claims.base64URL
        let signature = try credentials.privateKey.signature(for: Data(signingInput.utf8))
        let jwt = signingInput + "." + signature.rawRepresentation.base64URL
        providerToken = (jwt, now)
        return jwt
    }

    static func payload(promptId: UUID) -> Data {
        let body: [String: Any] = [
            "aps": [
                "alert": ["title": "watchClaw", "body": "A decision is waiting"],
                "sound": "default",
            ],
            "promptId": promptId.uuidString,
        ]
        return (try? JSONSerialization.data(withJSONObject: body, options: .sortedKeys)) ?? Data()
    }
}
