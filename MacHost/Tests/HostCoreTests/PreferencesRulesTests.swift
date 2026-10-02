import Testing
@testable import HostCore

struct PreferencesRulesTests {
    let names = ["com.slack": "Slack", "com.apple.mail": "Mail"]

    @Test func appListMergesSeenAndDisabledSortedByName() {
        let list = PreferencesRules.appList(seen: ["com.slack", "com.apple.mail"],
                                            disabled: ["com.slack", "com.gone.app"], name: { names[$0] })
        #expect(list.map(\.name) == ["com.gone.app", "Mail", "Slack"])
        #expect(list.map(\.enabled) == [false, true, false])
    }

    @Test func appListIsEmptyWhenNothingSeen() {
        #expect(PreferencesRules.appList(seen: [], disabled: [], name: { _ in nil }).isEmpty)
    }

    @Test func rankingStatusDescribesLearning() {
        #expect(PreferencesRules.rankingStatus(modelStatus: "Rules only", learningEnabled: true, learnedEvents: 0, problem: nil)
                == "Rules only · Nothing learned yet")
        #expect(PreferencesRules.rankingStatus(modelStatus: "Rules only", learningEnabled: true, learnedEvents: 1, problem: nil)
                == "Rules only · 1 choice learned")
        #expect(PreferencesRules.rankingStatus(modelStatus: "Model unavailable", learningEnabled: false, learnedEvents: 9, problem: "Oops")
                == "Model unavailable · Learning is off · Oops")
        #expect(PreferencesRules.rankingStatus(modelStatus: "X", learningEnabled: true, learnedEvents: 12, problem: nil)
                == "X · 12 choices learned")
    }
}
