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
}
