import Foundation

/// What the watch tells the iPhone app about itself: which Mac it's paired with, how it's
/// connected, and the questions waiting for an answer. Sent over WatchConnectivity (the
/// user's own devices, encrypted by Apple) whenever it changes.
public struct WatchSnapshot: Codable, Sendable, Equatable {
    public enum Connection: Codable, Sendable, Equatable {
        case unpaired
        case pairing
        case connecting
        case connected(LinkKind)
        case offline(String)
    }

    /// A waiting question, without its options: the phone only shows the queue.
    public struct PendingQuestion: Codable, Sendable, Equatable, Identifiable {
        public let id: UUID
        public let title: String
        /// The asking app's name, or the source ("cli", "agent", "openclaw", …).
        public let from: String
        public let risk: Risk
        public let expiresAt: Date

        public init(_ prompt: Prompt) {
            id = prompt.id
            title = prompt.title
            from = prompt.app?.name ?? prompt.source
            risk = prompt.risk
            expiresAt = prompt.expiresAt
        }
    }

    public struct PairedMac: Codable, Sendable, Equatable {
        /// e.g. "Alans-MacBook-Pro" (from its .local host name).
        public let name: String
        /// Short fingerprint of the Mac's pinned key, to tell Macs apart.
        public let fingerprint: String

        public init(name: String, fingerprint: String) {
            self.name = name
            self.fingerprint = fingerprint
        }
    }

    public let mac: PairedMac?
    public let connection: Connection
    public let pending: [PendingQuestion]
    public let updatedAt: Date

    public init(mac: PairedMac?, connection: Connection, pending: [PendingQuestion], updatedAt: Date = .now) {
        self.mac = mac
        self.connection = connection
        self.pending = pending
        self.updatedAt = updatedAt
    }

    /// Application-context key.
    public static let contextKey = "snapshot"

    public func encoded() throws -> Data { try Coding.encoder.encode(self) }
    public static func decode(_ data: Data) throws -> WatchSnapshot { try Coding.decoder.decode(Self.self, from: data) }
}

extension LinkKind: Codable {}
