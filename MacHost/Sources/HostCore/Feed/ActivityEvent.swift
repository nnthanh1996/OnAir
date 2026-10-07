import Foundation

public enum ActivitySource: String, Codable, Sendable, CaseIterable {
    case macApp
    case terminal
    case claudeCode
    case otherAgent
}

public struct ActivityEvent: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case approval
        case notification
        case agent
    }

    public var id: String
    public var source: ActivitySource
    public var kind: Kind
    public var bundleID: String?
    public var appName: String?
    public var sender: String?
    public var title: String
    public var body: String
    public var date: Date
    public var grouped: Int
    /// Something is waiting on the user (set by `onair notify --level attention`).
    public var needsAttention: Bool

    public init(id: String, source: ActivitySource, kind: Kind, bundleID: String?, appName: String?, sender: String?,
                title: String, body: String, date: Date, grouped: Int, needsAttention: Bool = false) {
        self.id = id
        self.source = source
        self.kind = kind
        self.bundleID = bundleID
        self.appName = appName
        self.sender = sender
        self.title = title
        self.body = body
        self.date = date
        self.grouped = grouped
        self.needsAttention = needsAttention
    }
}
