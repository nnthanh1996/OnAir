import CryptoKit
import Foundation
import Security
import WatchClawKit

/// Arbitrary JSON, for OpenClaw gateway payloads whose shape watchClaw only partly reads.
public enum JSONValue: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value):
            // Integral numbers (timestamps, counts) go out without a fraction.
            if value == value.rounded(), abs(value) < 9e15 { try container.encode(Int64(value)) } else { try container.encode(value) }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let object) = self { return object[key] } else { return nil }
    }

    public var string: String? { if case .string(let value) = self { value } else { nil } }
    public var number: Double? { if case .number(let value) = self { value } else { nil } }
    public var array: [JSONValue]? { if case .array(let value) = self { value } else { nil } }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}

/// One gateway WebSocket frame: `req` (id, method, params), `res` (id, ok, payload/error) or
/// `event` (event, payload). Protocol v4.
struct GatewayFrame: Codable, Sendable {
    var type: String
    var id: String?
    var method: String?
    var params: JSONValue?
    var ok: Bool?
    var payload: JSONValue?
    var error: JSONValue?
    var event: String?

    static func request(_ method: String, params: JSONValue) -> GatewayFrame {
        GatewayFrame(type: "req", id: UUID().uuidString, method: method, params: params)
    }
}

/// watchClaw's device identity toward OpenClaw: an Ed25519 key, as OpenClaw's own clients use.
/// deviceId = hex SHA-256 of the raw public key; key and signatures travel as base64url.
public struct OpenClawIdentity: Sendable {
    let privateKey: Curve25519.Signing.PrivateKey

    public init(privateKey: Curve25519.Signing.PrivateKey) {
        self.privateKey = privateKey
    }

    public var deviceId: String {
        SHA256.hash(data: privateKey.publicKey.rawRepresentation).map { String(format: "%02x", $0) }.joined()
    }

    public var publicKeyBase64URL: String { privateKey.publicKey.rawRepresentation.base64URL }

    func sign(_ payload: String) throws -> String {
        try privateKey.signature(for: Data(payload.utf8)).base64URL
    }

    /// The v2 device-auth payload. OpenClaw's Swift clients sign v2 because every gateway
    /// verifies it (v3 adds platform metadata that older gateways don't check).
    static func authPayload(
        deviceId: String, clientId: String, clientMode: String, role: String,
        scopes: [String], signedAtMs: Int64, token: String?, nonce: String
    ) -> String {
        ["v2", deviceId, clientId, clientMode, role, scopes.joined(separator: ","),
         String(signedAtMs), token ?? "", nonce].joined(separator: "|")
    }

    private static let service = "watchClaw.openclaw.device"

    /// Loads the Ed25519 key from the Keychain, creating it on first use.
    public static func loadOrCreate() throws -> OpenClawIdentity {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecReturnData: true]
        var item: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &item) {
        case errSecSuccess:
            guard let data = item as? Data else { throw IdentityError.keychain(errSecDecode) }
            return OpenClawIdentity(privateKey: try Curve25519.Signing.PrivateKey(rawRepresentation: data))
        case errSecItemNotFound:
            let identity = OpenClawIdentity(privateKey: Curve25519.Signing.PrivateKey())
            let add: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                kSecAttrLabel: "watchClaw OpenClaw device key", kSecValueData: identity.privateKey.rawRepresentation,
            ]
            let status = SecItemAdd(add as CFDictionary, nil)
            guard status == errSecSuccess else { throw IdentityError.keychain(status) }
            return identity
        case let status:
            throw IdentityError.keychain(status)
        }
    }
}
