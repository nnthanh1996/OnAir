import Foundation
import OnAirKit

public struct RankedItem: Sendable, Equatable {
    public var event: ActivityEvent
    public var score: Double
    public var bucket: Bucket
    public var summary: String
    /// A source weight, keyword or approval fired; needed for model promotion.
    public var ruleHit: Bool
    public var why: String?

    public init(event: ActivityEvent, score: Double, bucket: Bucket, summary: String, ruleHit: Bool, why: String?) {
        self.event = event; self.score = score; self.bucket = bucket
        self.summary = summary; self.ruleHit = ruleHit; self.why = why
    }
}

public struct Ranker: Sendable {
    public static let defaultWeights: [String: Double] = [
        "com.apple.MobileSMS": 60,
        "com.apple.mail": 45,
        "com.tinyspeck.slackmacgap": 50,
        "com.apple.iCal": 55,
        "terminal": 40,
        "claudeCode": 50,
        "otherAgent": 30,
    ]

    static let keywords = ["urgent", "asap", "failed", "error", "down", "outage",
                           "verification code", "security", "payment", "deadline", "blocked"]

    private let sourceWeights: [String: Double]
    private let now: @Sendable () -> Date

    public init(sourceWeights: [String: Double] = Ranker.defaultWeights, now: @escaping @Sendable () -> Date = { .now }) {
        self.sourceWeights = sourceWeights
        self.now = now
    }

    public func rank(_ event: ActivityEvent) -> RankedItem {
        let summary = Ranker.firstLine(event.body).isEmpty ? Ranker.firstLine(event.title) : Ranker.firstLine(event.body)
        if event.kind == .approval {
            return RankedItem(event: event, score: 100, bucket: .urgent, summary: summary, ruleHit: true, why: "Approval")
        }
        var base = 20.0
        var hit = false
        if let b = event.bundleID, let w = sourceWeights[b] {
            base = w; hit = true
        } else if let w = sourceWeights[event.source.rawValue] {
            base = w; hit = true
        }
        let haystack = (event.title + "\n" + event.body).lowercased()
        var why: String?
        if let k = Ranker.keywords.first(where: { haystack.contains($0) }) {
            base += 25; hit = true; why = "Keyword: \(k)"
        }
        if event.needsAttention, why == nil {
            base += 35; hit = true; why = "Needs you"
        }
        let ageMinutes = max(0, now().timeIntervalSince(event.date)) / 60
        let score = base - min(ageMinutes * 0.25, 30)
        return RankedItem(event: event, score: score, bucket: Ranker.bucket(for: score),
                          summary: summary, ruleHit: hit, why: why)
    }

    public static func firstLine(_ text: String, limit: Int = 80) -> String {
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return String(line.prefix(limit))
    }

    /// Bucket thresholds: >= 80 urgent, >= 55 high, >= 25 normal, else low.
    public static func bucket(for score: Double) -> Bucket {
        if score >= 80 { return .urgent }
        if score >= 55 { return .high }
        if score >= 25 { return .normal }
        return .low
    }
}
