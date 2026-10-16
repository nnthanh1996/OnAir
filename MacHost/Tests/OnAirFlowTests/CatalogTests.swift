import Foundation
import Testing
@testable import OnAirFlow

struct CatalogTests {
    @Test func v1HasTheExpectedKinds() {
        let ids = Set(Catalog.v1.kinds.map(\.id))
        #expect(ids == [
            "trigger.notification", "trigger.approval",
            "cond.app", "cond.source", "cond.sender", "cond.urgency", "cond.risk", "cond.time", "cond.keyword",
            "cond.repeated", "cond.command", "cond.answered", "cond.mac", "cond.watch",
            "state.named", "state.any",
            "action.setUrgency", "action.pin", "action.mute",
            "action.autoAllow", "action.autoDeny", "action.askOnWatch",
        ])
    }

    @Test func onlyDecisiveApprovalActionsAreRisky() {
        let risky = Set(Catalog.v1.kinds.filter { $0.risk == .risky }.map(\.id))
        #expect(risky == ["action.autoAllow", "action.autoDeny"])
    }

    @Test func conditionsHaveYesNoPortsAndTriggersHaveNext() {
        for k in Catalog.v1.kinds where k.category == .condition { #expect(k.ports == ["yes", "no"]) }
        for k in Catalog.v1.kinds where k.category == .trigger { #expect(k.ports == ["next"]) }
        #expect(Catalog.v1["state.named"]?.ports == ["next", "timeout"])
    }

    @Test func triggersAreScopedAndSharedKindsAreNot() {
        #expect(Catalog.v1["trigger.notification"]?.scopes == [.feed])
        #expect(Catalog.v1["trigger.approval"]?.scopes == [.approval])
        #expect(Catalog.v1["cond.keyword"]?.scopes == [.feed, .approval])
        #expect(Catalog.v1["action.mute"]?.scopes == [.feed])
        #expect(Catalog.v1["action.autoAllow"]?.scopes == [.approval])
    }

    @Test func paramSpecAcceptsOnlyItsOwnType() {
        let level = ParamSpec("level", .choice, choices: ["low", "high"])
        #expect(level.accepts(.choice("low")))
        #expect(!level.accepts(.choice("urgent")))
        #expect(!level.accepts(.string("low")))
        let hour = ParamSpec("from", .int, range: 0...23)
        #expect(hour.accepts(.int(23)))
        #expect(!hour.accepts(.int(24)))
        #expect(!ParamSpec("s", .string).accepts(.string("")))
        #expect(!ParamSpec("l", .list).accepts(.list([])))
        #expect(ParamSpec("d", .duration).accepts(.duration(1)))
        #expect(!ParamSpec("d", .duration).accepts(.duration(0)))
    }

    @Test func everyKindsParamsHaveUniqueNames() {
        for k in Catalog.v1.kinds { #expect(Set(k.params.map(\.name)).count == k.params.count) }
    }
}
