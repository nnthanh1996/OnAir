import Foundation
import Testing
@testable import HostCore

@MainActor
struct FeedSettingsTests {
    func make() -> (FeedSettings, UserDefaults) {
        let d = UserDefaults(suiteName: UUID().uuidString)!
        return (FeedSettings(defaults: d), d)
    }
    func event(_ s: ActivitySource, _ id: String? = nil) -> ActivityEvent {
        ActivityEvent(id: "x", source: s, kind: .notification, bundleID: id, appName: nil, sender: nil,
                      title: "t", body: "", date: .now, grouped: 1)
    }

    @Test func defaults() {
        let (s, _) = make()
        #expect(s.terminalEnabled && s.claudeCodeEnabled && s.macAppsEnabled && !s.otherAgentsEnabled)
        #expect(s.smartRankingEnabled && s.learningEnabled && s.keepInMenuBar)
        #expect(s.lastRecId == 0)
    }

    @Test func valuesPersist() {
        let (s, d) = make()
        s.otherAgentsEnabled = true; s.lastRecId = 42; s.setApp("com.slack", enabled: false)
        let again = FeedSettings(defaults: d)
        #expect(again.otherAgentsEnabled && again.lastRecId == 42 && again.disabledApps == ["com.slack"])
    }

    @Test func storedPositionIsKnownOnlyOnceSaved() {
        let (s, d) = make()
        #expect(!s.hasStoredPosition)
        s.lastRecId = 0
        #expect(s.hasStoredPosition && FeedSettings(defaults: d).hasStoredPosition)
    }

    @Test func filtersBySourceAndApp() {
        let (s, _) = make()
        s.setApp("com.slack", enabled: false)
        #expect(!s.isEnabled(event(.macApp, "com.slack")))
        #expect(s.isEnabled(event(.macApp, "com.apple.mail")))
        #expect(!s.isEnabled(event(.otherAgent)))
        s.terminalEnabled = false
        #expect(!s.isEnabled(event(.terminal)))
    }
}
