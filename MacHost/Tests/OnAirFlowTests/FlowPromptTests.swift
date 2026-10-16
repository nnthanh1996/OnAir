import Foundation
import Testing
@testable import OnAirFlow

@Suite struct FlowPromptTests {
    @Test func listsEveryAuthorableKindWithItsSettingsAndOutputs() {
        let text = FlowPrompt.instructions()
        for kind in Catalog.v1.authorableKinds {
            #expect(text.contains(kind.id), "missing \(kind.id)")
        }
        #expect(text.contains("- cond.time: Time window. Settings: from (whole number 0-23, optional), to (whole number 0-23, optional), days (some of mon, tue, wed, thu, fri, sat, sun separated by commas, optional). Outputs: yes, no."))
        #expect(text.contains("- cond.mac: Mac is. Settings: state (one of active, idle, locked), minutes (whole number 1-120, optional). Outputs: yes, no."))
        #expect(text.contains("- cond.watch: Watch is. Settings: state (one of connected, away). Outputs: yes, no."))
        #expect(text.contains("Mac is checks whether the Mac is locked"))
        #expect(text.contains("Time window checks the time the event happened"))
        #expect(text.contains("atMost (one of low, medium, high)"))
    }

    @Test func triggersAreNotOfferedBecauseStartIsImplicit() {
        let text = FlowPrompt.instructions()
        #expect(!text.contains("trigger.notification"))
        #expect(!text.contains("trigger.approval"))
        #expect(text.contains("start"))
    }

    @Test func theStartKeyComesFromFlowSpec() {
        let text = FlowPrompt.instructions()
        #expect(text.contains("\"\(FlowSpec.startKey)\""))
        #expect(text.contains("state.any"))
    }

    @Test func eachScopeListsOnlyItsOwnKinds() throws {
        let text = FlowPrompt.instructions()
        let approvals = try #require(text.range(of: "Approval rules"))
        let notifications = try #require(text.range(of: "Notification rules"))
        let (first, second) = approvals.lowerBound < notifications.lowerBound
            ? (text[approvals.lowerBound..<notifications.lowerBound], text[notifications.lowerBound...])
            : (text[notifications.lowerBound..<approvals.lowerBound], text[approvals.lowerBound...])
        let approvalPart = approvals.lowerBound < notifications.lowerBound ? first : second
        let notificationPart = approvals.lowerBound < notifications.lowerBound ? second : first
        #expect(approvalPart.contains("cond.risk") && !notificationPart.contains("cond.risk"))
        #expect(notificationPart.contains("cond.urgency") && !approvalPart.contains("cond.urgency"))
    }

    @Test func riskyKindsAreFlagged() {
        let text = FlowPrompt.instructions()
        let line = text.split(separator: "\n").first { $0.contains("action.autoAllow") }
        #expect(line?.contains("acts without asking") == true)
        let safe = text.split(separator: "\n").first { $0.contains("action.mute") }
        #expect(safe?.contains("acts without asking") == false)
    }

    @Test func aNewKindAppearsWithoutChangingThePrompt() {
        let extra = NodeKind(id: "action.snooze", title: "Snooze", category: .action, scopes: [.feed],
                             params: [ParamSpec("minutes", .int, range: 1...60)], ports: ["next"])
        let text = FlowPrompt.instructions(catalog: Catalog(Catalog.v1.kinds + [extra]))
        #expect(text.contains("action.snooze: Snooze. Settings: minutes (whole number 1-60)."))
    }

    @Test func theTextDependsOnTheCatalogOnly() {
        #expect(FlowPrompt.instructions() == FlowPrompt.instructions())
    }

    @Test func cleanedTrimsCapsAndRejectsBlank() {
        #expect(FlowPrompt.cleaned("  mute slack \n") == "mute slack")
        #expect(FlowPrompt.cleaned(" \n\t") == nil)
        #expect(FlowPrompt.cleaned("").map { $0 } == nil)
        let long = String(repeating: "a", count: 1000)
        #expect(FlowPrompt.cleaned(long)?.count == FlowPrompt.maxRequestLength)
    }

    @Test func promptListsRoundOneKinds() {
        let text = FlowPrompt.instructions()
        for needle in ["cond.repeated", "cond.command", "cond.answered", "behavior", "remindLater", "escalateTo"] {
            #expect(text.contains(needle), "\(needle)")
        }
        #expect(text.contains("60 to 86400"))
    }
}
