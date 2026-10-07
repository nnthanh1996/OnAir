import Foundation
import Observation

@MainActor @Observable
public final class FeedSettings {
    public var terminalEnabled: Bool { didSet { defaults.set(terminalEnabled, forKey: "feed.terminal") } }
    public var claudeCodeEnabled: Bool { didSet { defaults.set(claudeCodeEnabled, forKey: "feed.claudeCode") } }
    public var otherAgentsEnabled: Bool { didSet { defaults.set(otherAgentsEnabled, forKey: "feed.otherAgents") } }
    public var macAppsEnabled: Bool { didSet { defaults.set(macAppsEnabled, forKey: "feed.macApps") } }
    public var smartRankingEnabled: Bool { didSet { defaults.set(smartRankingEnabled, forKey: "feed.smart") } }
    public var learningEnabled: Bool { didSet { defaults.set(learningEnabled, forKey: "feed.learn") } }
    public var keepInMenuBar: Bool { didSet { defaults.set(keepInMenuBar, forKey: "feed.menuBar") } }
    public var lastRecId: Int64 { didSet { defaults.set(NSNumber(value: lastRecId), forKey: "feed.lastRecId") } }
    public private(set) var disabledApps: Set<String> { didSet { defaults.set(Array(disabledApps), forKey: "feed.disabledApps") } }

    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        terminalEnabled = defaults.bool(forKey: "feed.terminal") || defaults.object(forKey: "feed.terminal") == nil
        claudeCodeEnabled = defaults.bool(forKey: "feed.claudeCode") || defaults.object(forKey: "feed.claudeCode") == nil
        otherAgentsEnabled = defaults.bool(forKey: "feed.otherAgents")
        macAppsEnabled = defaults.bool(forKey: "feed.macApps") || defaults.object(forKey: "feed.macApps") == nil
        smartRankingEnabled = defaults.bool(forKey: "feed.smart") || defaults.object(forKey: "feed.smart") == nil
        learningEnabled = defaults.bool(forKey: "feed.learn") || defaults.object(forKey: "feed.learn") == nil
        keepInMenuBar = defaults.bool(forKey: "feed.menuBar") || defaults.object(forKey: "feed.menuBar") == nil
        lastRecId = (defaults.object(forKey: "feed.lastRecId") as? NSNumber)?.int64Value ?? 0
        disabledApps = Set(defaults.stringArray(forKey: "feed.disabledApps") ?? [])
    }

    /// Whether a notification resume point was ever saved. False on first launch: the engine then
    /// starts from the newest notification instead of ingesting the whole history.
    public var hasStoredPosition: Bool { defaults.object(forKey: "feed.lastRecId") != nil }

    public func setApp(_ bundleID: String, enabled: Bool) {
        if enabled {
            disabledApps.remove(bundleID)
        } else {
            disabledApps.insert(bundleID)
        }
    }

    public func isEnabled(_ event: ActivityEvent) -> Bool {
        // Approvals are always enabled
        if event.kind == .approval {
            return true
        }

        switch event.source {
        case .macApp:
            return macAppsEnabled && !(event.bundleID.map(disabledApps.contains) ?? false)
        case .terminal:
            return terminalEnabled
        case .claudeCode:
            return claudeCodeEnabled
        case .otherAgent:
            return otherAgentsEnabled
        }
    }
}
