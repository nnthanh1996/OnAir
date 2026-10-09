import Foundation

public enum DeviceRole: String, Codable, Sendable {
    case watch, phone

    /// The role of a device that doesn't say: devices that predate roles are watches.
    public static let legacyDefault: DeviceRole = .watch
}

public enum Bucket: String, Codable, Sendable, CaseIterable, Comparable {
    case urgent, high, normal, low

    private var rank: Int { Bucket.allCases.firstIndex(of: self)! }
    public static func < (a: Bucket, b: Bucket) -> Bool { a.rank < b.rank }
    /// One step towards `urgent` / `low`, clamped.
    public func shifted(by steps: Int) -> Bucket {
        Bucket.allCases[min(max(rank - steps, 0), Bucket.allCases.count - 1)]
    }
}

public enum FeedSignal: String, Codable, Sendable { case important, notImportant, opened, dismissed }

public struct FeedItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var bucket: Bucket
    /// `ActivitySource.rawValue` on the Mac side: "macApp", "terminal", "claudeCode", "otherAgent".
    public var source: String
    public var app: SourceApp?
    public var title: String
    public var summary: String
    public var date: Date
    /// Short reason shown as the "why" chip, e.g. "Approval" or "You usually mark Slack important".
    public var why: String?

    public init(id: String, bucket: Bucket, source: String, app: SourceApp?, title: String,
                summary: String, date: Date, why: String?) {
        self.id = id; self.bucket = bucket; self.source = source; self.app = app
        self.title = title; self.summary = summary; self.date = date; self.why = why
    }
}
