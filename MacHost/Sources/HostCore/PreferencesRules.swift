import Foundation

/// The per-app list in Preferences › Listen to, and the Smart ranking status text.
public enum PreferencesRules {
    public struct AppEntry: Equatable, Identifiable, Sendable {
        public let bundleID: String
        public let name: String
        public let enabled: Bool
        public var id: String { bundleID }
    }

    /// Apps OnAir has seen plus apps already switched off (so one can always be switched back on,
    /// even after a relaunch), sorted by name. `name` falls back to the bundle id.
    public static func appList(seen: Set<String>, disabled: Set<String>,
                               name: (String) -> String?) -> [AppEntry] {
        seen.union(disabled)
            .map { AppEntry(bundleID: $0, name: name($0) ?? $0, enabled: !disabled.contains($0)) }
            .sorted {
                let order = $0.name.localizedCaseInsensitiveCompare($1.name)
                return order == .orderedSame ? $0.bundleID < $1.bundleID : order == .orderedAscending
            }
    }

    /// One line under Smart ranking: the model status, what has been learned, and any problem.
    public static func rankingStatus(modelStatus: String, learningEnabled: Bool,
                                     learnedEvents: Int, problem: String?) -> String {
        var parts = [modelStatus]
        if !learningEnabled {
            parts.append("Learning is off")
        } else if learnedEvents == 0 {
            parts.append("Nothing learned yet")
        } else {
            parts.append(learnedEvents == 1 ? "1 choice learned" : "\(learnedEvents) choices learned")
        }
        if let problem { parts.append(problem) }
        return parts.joined(separator: " · ")
    }
}
