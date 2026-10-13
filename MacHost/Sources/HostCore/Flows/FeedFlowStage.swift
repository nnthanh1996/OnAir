import Foundation
import OnAirFlow
import OnAirKit

/// Maps feed items to flow events and applies a feed flow's actions. Pure.
enum FeedFlowStage {
    static func flowEvent(for item: RankedItem) -> FlowEvent {
        let e = item.event
        return FlowEvent(scope: .feed, source: e.source.rawValue, app: e.appName, bundleID: e.bundleID,
                         sender: e.sender, urgency: item.bucket.rawValue,
                         text: e.title + "\n" + e.body, date: e.date)
    }

    /// The item after `actions`, or nil when a flow muted it.
    static func apply(_ actions: [ActionInvocation], to item: RankedItem, flowName: String) -> RankedItem? {
        var item = item
        for action in actions {
            switch action.kind {
            case "action.mute":
                return nil
            case "action.pin":
                item.bucket = .urgent
                item.score = 100
                item.why = "Pinned by rule"
            case "action.setUrgency":
                if case .choice(let level)? = action.params["level"], let bucket = Bucket(rawValue: level) {
                    item.bucket = bucket
                    item.why = "Rule: \(flowName)"
                }
            default:
                break // approval actions never come out of a feed flow
            }
        }
        return item
    }

    /// One item standing for many held ones: counts and app names only, never titles or bodies.
    static func digest(of items: [RankedItem], date: Date) -> RankedItem {
        let counts = Dictionary(grouping: items) { $0.event.appName ?? "Other" }.mapValues(\.count)
        let body = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        let title = items.count == 1 ? "1 notification" : "\(items.count) notifications"
        let event = ActivityEvent(id: "digest:\(UUID().uuidString)", source: .macApp, kind: .notification,
                                  bundleID: nil, appName: nil, sender: nil, title: title, body: body,
                                  date: date, grouped: items.count)
        return RankedItem(event: event, score: 30, bucket: .normal, summary: body, ruleHit: false, why: "Held by rule")
    }
}
