import Foundation
import OnAirKit

/// The one line of JSON a local tool sends over the socket.
public enum LocalRequest: Codable, Sendable, Equatable {
    /// `onair ask`: answered with an `AskResponse` once the prompt resolves.
    case ask(AskRequest)
    /// `onair activity`: answered at once with an `ActivityAck`.
    case activity(ActivityReport)
    /// `onair notify`: a one-way message for the feed, answered at once with an `ActivityAck`.
    case notify(NotifyRequest)
    /// `onair mcp`: the agent-sourced part of the feed, answered with a `FeedReply`.
    case feed
}

public struct FeedReply: Codable, Sendable, Equatable {
    public var items: [FeedItem]
    public init(items: [FeedItem]) { self.items = items }
}

/// A one-way message from a tool (e.g. a Claude Code hook) that needs no answer.
public struct NotifyRequest: Codable, Sendable, Equatable {
    public enum Level: String, Codable, Sendable { case info, attention }

    public var title: String
    public var body: String?
    /// `attention` ranks above routine updates: something is waiting on the user.
    public var level: Level
    /// Bundle id of the app that sent it, so the feed can show its icon.
    public var appBundleID: String?

    public init(title: String, body: String? = nil, level: Level = .info, appBundleID: String? = nil) {
        self.title = title
        self.body = body
        self.level = level
        self.appBundleID = appBundleID
    }

    /// Why the request is unusable, or nil when it can be delivered.
    public var problem: String? {
        guard (1...200).contains(title.trimmingCharacters(in: .whitespacesAndNewlines).count) else {
            return "title must be 1–200 characters"
        }
        guard (body?.count ?? 0) <= 1000 else { return "body must be at most 1000 characters" }
        return nil
    }
}

/// An agent reporting that it started or finished working.
public struct ActivityReport: Codable, Sendable, Equatable {
    /// Distinguishes concurrent agents, e.g. an agent session id.
    public var id: String
    public var working: Bool
    /// Bundle id of the app the agent runs in, so the watch can show its icon.
    public var appBundleID: String?

    public init(id: String = "default", working: Bool, appBundleID: String? = nil) {
        self.id = id
        self.working = working
        self.appBundleID = appBundleID
    }

    public var isValid: Bool { (1...128).contains(id.count) }
}

public struct ActivityAck: Codable, Sendable, Equatable {
    public var ok: Bool
    public var message: String?

    public init(ok: Bool, message: String? = nil) {
        self.ok = ok
        self.message = message
    }
}

/// The question sent by `onair ask`.
public struct AskRequest: Codable, Sendable, Equatable {
    public var title: String
    public var body: String?
    public var options: [String]
    public var timeout: TimeInterval
    public var risk: Risk
    /// Bundle id of the app asking, so the watch can show its icon.
    public var appBundleID: String?

    public init(
        title: String, body: String? = nil, options: [String] = ["Approve", "Deny"],
        timeout: TimeInterval = 120, risk: Risk = .low, appBundleID: String? = nil
    ) {
        self.title = title
        self.body = body
        self.options = options
        self.timeout = timeout
        self.risk = risk
        self.appBundleID = appBundleID
    }

    /// Validates the request and turns it into a Prompt. Option ids are "1", "2", … in order.
    public func prompt(source: String = "cli", now: Date = .now, app: SourceApp? = nil) throws(AskRequestError) -> Prompt {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...200).contains(title.count) else { throw AskRequestError("title must be 1–200 characters") }
        guard (body?.count ?? 0) <= 1000 else { throw AskRequestError("body must be at most 1000 characters") }
        let labels = options.map { $0.trimmingCharacters(in: .whitespaces) }
        guard (1...6).contains(labels.count), labels.allSatisfy({ (1...40).contains($0.count) }) else {
            throw AskRequestError("give 1–6 options, each 1–40 characters")
        }
        guard (5...3600).contains(timeout) else { throw AskRequestError("timeout must be 5–3600 seconds") }
        return Prompt(
            source: source, title: title, body: body,
            options: labels.enumerated().map { Option(id: String($0.offset + 1), label: $0.element) },
            risk: risk, expiresAt: now + timeout, app: app
        )
    }
}

public struct AskRequestError: Error, Equatable {
    public let message: String
    init(_ message: String) { self.message = message }
}

/// One line of JSON sent back to `onair ask`.
public struct AskResponse: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable {
        case answered, expired, cancelled, rejected
    }

    public var status: Status
    public var option: Option?
    public var message: String?

    public init(_ outcome: PromptHub.Outcome) {
        switch outcome {
        case .answered(let option): self.status = .answered; self.option = option
        case .expired: self.status = .expired
        case .cancelled: self.status = .cancelled
        }
    }

    public static func rejected(_ message: String) -> AskResponse {
        var r = AskResponse(.cancelled)
        r.status = .rejected
        r.message = message
        return r
    }
}
