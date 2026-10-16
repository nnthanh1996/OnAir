import Foundation
import Testing
@testable import OnAirFlow

@Suite struct FlowSpecTests {
    private func spec(scope: Flow.Scope = .feed, blocks: [FlowSpec.Block], links: [FlowSpec.Link],
                      name: String = "Quiet Slack") -> FlowSpec {
        FlowSpec(name: name, scope: scope, blocks: blocks, links: links)
    }

    private func block(_ key: String, _ kind: String, _ settings: [String: String] = [:]) -> FlowSpec.Block {
        FlowSpec.Block(key: key, kind: kind, settings: settings.sorted { $0.key < $1.key }.map { .init(name: $0.key, value: $0.value) })
    }

    private func link(_ from: String, _ port: String, _ to: String) -> FlowSpec.Link {
        FlowSpec.Link(from: from, port: port, to: to)
    }

    private func link(_ from: String, _ to: String) -> FlowSpec.Link {
        FlowSpec.Link(from: from, port: "next", to: to)
    }

    private func invalidMessages(_ s: FlowSpec) -> [String]? {
        do { _ = try s.build(); return nil } catch AuthoringFailure.invalid(let messages) { return messages } catch { return nil }
    }

    @Test func timeWindowDaysBuildFromWordsAndRejectBadNames() throws {
        func built(_ days: String) throws -> Node {
            let s = spec(scope: .approval, blocks: [block("t", "cond.time", ["from": "9", "to": "18", "days": days])],
                         links: [link("start", "t")])
            return try s.build().nodes.first { $0.kind == "cond.time" }!
        }
        #expect(try built("mon, fri").list("days") == ["mon", "fri"])
        #expect(try built("Mon,FRI").list("days") == ["mon", "fri"])
        for bad in ["monday", "mon,xyz", "mon, mon", ""] {
            #expect(throws: AuthoringFailure.self) { try built(bad) }
        }
        // days alone, no hours, is allowed
        let s = spec(scope: .approval, blocks: [block("t", "cond.time", ["days": "sat, sun"])], links: [link("start", "t")])
        #expect(try s.build().nodes.first { $0.kind == "cond.time" }?.params == ["days": .list(["sat", "sun"])])
    }

    // MARK: a good rule

    @Test func buildsAValidDisabledDraft() throws {
        let s = spec(blocks: [block("a", "cond.app", ["app": "Slack"]), block("b", "action.mute")],
                     links: [link("start", "", "a"), link("a", "YES", "b")])
        let flow = try s.build()
        #expect(flow.status == .draft)
        #expect(flow.scope == .feed)
        #expect(flow.name == "Quiet Slack")
        #expect(flow.nodes.map(\.kind) == ["trigger.notification", "cond.app", "action.mute"])
        #expect(flow.nodes[1].params["app"] == .string("Slack"))
        #expect(flow.edges.map(\.port) == ["next", "yes"])
        #expect(FlowValidator.validate(flow).isValid)
    }

    @Test func approvalScopeGetsTheApprovalTrigger() throws {
        let s = spec(scope: .approval, blocks: [block("a", "action.askOnWatch")], links: [link("start", "a")])
        #expect(try s.build().nodes.first?.kind == "trigger.approval")
    }

    @Test func coercesSettingsByType() throws {
        let s = spec(scope: .approval, blocks: [
            block("t", "cond.time", ["from": " 22 ", "to": "7"]),
            block("r", "cond.risk", ["atMost": "Medium"]),
            block("k", "cond.keyword", ["words": "deploy, , prod "]),
            block("s", "state.named", ["name": "Waiting", "after": "90"]),
            block("x", "action.askOnWatch"),
        ], links: [link("start", "t"), link("t", "yes", "r"), link("r", "yes", "k"), link("k", "yes", "s"),
                   link("s", "x")])
        let flow = try s.build()
        func node(_ kind: String) -> Node { flow.nodes.first { $0.kind == kind }! }
        #expect(node("cond.time").params == ["from": .int(22), "to": .int(7)])
        #expect(node("cond.risk").params["atMost"] == .choice("medium"))
        #expect(node("cond.keyword").params["words"] == .list(["deploy", "prod"]))
        #expect(node("state.named").params["after"] == .duration(90))
    }

    @Test func blankNameBecomesADefaultAndLongNamesAreCut() throws {
        let blocks = [block("a", "action.mute")]
        let links = [link("start", "a")]
        #expect(try spec(blocks: blocks, links: links, name: "   ").build().name == "AI rule")
        let long = String(repeating: "x", count: 200)
        #expect(try spec(blocks: blocks, links: links, name: long).build().name.count == FlowSpec.maxNameLength)
    }

    // MARK: rejected

    @Test func rejectsNoBlocks() {
        #expect(throws: AuthoringFailure.noBlocks) { try spec(blocks: [], links: []).build() }
    }

    @Test func rejectsBlankDuplicateAndReservedBlockNames() {
        #expect(throws: AuthoringFailure.blankBlockName) {
            try spec(blocks: [block(" ", "action.mute")], links: []).build()
        }
        #expect(throws: AuthoringFailure.duplicateBlock("a")) {
            try spec(blocks: [block("a", "action.mute"), block("a", "action.pin")], links: []).build()
        }
        #expect(throws: AuthoringFailure.duplicateBlock("start")) {
            try spec(blocks: [block("start", "action.mute")], links: []).build()
        }
    }

    @Test func rejectsUnknownKindsAndTriggerBlocks() {
        #expect(throws: AuthoringFailure.unknownKind(block: "a", kind: "action.shell")) {
            try spec(blocks: [block("a", "action.shell")], links: []).build()
        }
        #expect(throws: AuthoringFailure.triggerBlock("a")) {
            try spec(blocks: [block("a", "trigger.notification")], links: []).build()
        }
    }

    @Test func rejectsUnknownAndBadSettings() {
        #expect(throws: AuthoringFailure.unknownSetting(block: "a", name: "command")) {
            try spec(blocks: [block("a", "action.mute", ["command": "rm -rf"])], links: []).build()
        }
        #expect(throws: AuthoringFailure.badSetting(block: "a", name: "from", expected: "a whole number from 0 to 23")) {
            try spec(blocks: [block("a", "cond.time", ["from": "22:00", "to": "7"])], links: []).build()
        }
        #expect(throws: AuthoringFailure.badSetting(block: "a", name: "to", expected: "a whole number from 0 to 23")) {
            try spec(blocks: [block("a", "cond.time", ["from": "1", "to": "25"])], links: []).build()
        }
        #expect(throws: AuthoringFailure.badSetting(block: "a", name: "level", expected: "one of urgent, high, normal, low")) {
            try spec(blocks: [block("a", "action.setUrgency", ["level": "very"])], links: []).build()
        }
        #expect(throws: AuthoringFailure.badSetting(block: "a", name: "app", expected: "some text")) {
            try spec(blocks: [block("a", "cond.app", ["app": "  "])], links: []).build()
        }
    }

    @Test func rejectsLinksToUnknownBlocks() {
        #expect(throws: AuthoringFailure.unknownBlock("zzz")) {
            try spec(blocks: [block("a", "action.mute")], links: [link("start", "zzz")]).build()
        }
    }

    @Test func validatorFindingsAreReportedAsReasons() throws {
        // Wrong scope: cond.risk is an approval condition.
        let wrongScope = invalidMessages(spec(blocks: [block("r", "cond.risk", ["atMost": "low"])], links: [link("start", "r")]))
        #expect(wrongScope?.count == 1)
        // Never linked: unreachable.
        let unreachable = invalidMessages(spec(blocks: [block("a", "action.mute")], links: []))
        #expect(unreachable?.count == 1)
        // Output the kind doesn't have.
        let badPort = invalidMessages(spec(blocks: [block("a", "action.mute")], links: [link("start", "maybe", "a")]))
        #expect(badPort?.count == 1)
        // A loop of conditions never ends.
        let loop = invalidMessages(spec(
            blocks: [block("a", "cond.app", ["app": "A"]), block("b", "cond.app", ["app": "B"])],
            links: [link("start", "a"), link("a", "yes", "b"), link("b", "yes", "a")]))
        #expect(loop?.count == 1)
    }

    @Test func failuresReadAsSentences() {
        #expect(AuthoringFailure.noBlocks.errorDescription?.isEmpty == false)
        #expect(AuthoringFailure.invalid(["One", "Two"]).errorDescription?.contains("One. Two") == true)
    }

    @Test func aLinkBackIntoTheStartIsRejected() {
        let s = spec(blocks: [block("a", "action.mute")], links: [link("start", "a"), link("a", "start")])
        let failure = Result { try s.build() }.failure as? AuthoringFailure
        #expect(failure == .linkIntoStart)
        #expect(failure?.errorDescription == "Nothing can lead into the start.")
    }

    @Test func modelChosenTextIsFlattenedAndCappedInMessages() {
        let key = "a\n" + String(repeating: "x ", count: 100)
        let s = spec(blocks: [block("a", "action.mute")], links: [link("start", key)])
        let text = (Result { try s.build() }.failure as? AuthoringFailure)?.errorDescription ?? ""
        #expect(!text.contains("\n"))
        #expect(text.count < 80)
        let long = AuthoringFailure.invalid([String(repeating: "word\n", count: 100)]).errorDescription ?? ""
        #expect(!long.contains("\n"))
        #expect(long.count < 220)
    }

    @Test func nameWhitespaceCollapsesBeforeTheCap() throws {
        let s = spec(blocks: [block("a", "action.mute")], links: [link("start", "a")], name: "Quiet\n\n  Slack\t now")
        #expect(try s.build().name == "Quiet Slack now")
    }

    // MARK: layout

    @Test func layoutPutsEachStepInItsOwnColumnAndSiblingsInRows() throws {
        let s = spec(blocks: [block("c", "cond.app", ["app": "Slack"]), block("p", "action.pin"), block("m", "action.mute")],
                     links: [link("start", "c"), link("c", "yes", "p"), link("c", "no", "m")])
        let flow = try s.build()
        func node(_ kind: String) -> Node { flow.nodes.first { $0.kind == kind }! }
        #expect(node("trigger.notification").x == 40)
        #expect(node("cond.app").x == 280)
        #expect(node("action.pin").x == 520)
        #expect(node("action.mute").x == 520)
        #expect(node("action.pin").y != node("action.mute").y)
        #expect(flow.nodes.allSatisfy { $0.x.truncatingRemainder(dividingBy: CanvasGeometry.grid) == 0
            && $0.y.truncatingRemainder(dividingBy: CanvasGeometry.grid) == 0 })
    }
    @Test func roundOneStateBehaviorAndConditions() throws {
        let ok = spec(blocks: [block("a", "state.named", ["name": "Held", "behavior": "hold", "after": "900"])],
                      links: [link("start", "a")])
        #expect(try ok.build().nodes.last?.choice("behavior") == "hold")

        let noAfter = spec(blocks: [block("a", "state.named", ["name": "Held", "behavior": "hold"])],
                           links: [link("start", "a")])
        #expect(invalidMessages(noAfter) != nil)

        let tinyAfter = spec(blocks: [block("a", "state.named", ["name": "Held", "behavior": "hold", "after": "5"])],
                             links: [link("start", "a")])
        #expect(throws: AuthoringFailure.badSetting(block: "a", name: "after",
                                                    expected: "a number of seconds (60 to 86400 seconds)")) {
            try tinyAfter.build()
        }

        let shortWindow = spec(scope: .approval, blocks: [
            block("a", "cond.repeated", ["count": "3", "within": "30", "by": "app"]), block("x", "action.askOnWatch")],
            links: [link("start", "a"), link("a", "yes", "x")])
        #expect(throws: AuthoringFailure.badSetting(block: "a", name: "within",
                                                    expected: "a number of seconds (60 to 86400 seconds)")) {
            try shortWindow.build()
        }

        let badAnswer = spec(scope: .approval, blocks: [
            block("a", "cond.answered", ["within": "600", "answer": "maybe"]), block("x", "action.askOnWatch")],
            links: [link("start", "a"), link("a", "yes", "x")])
        #expect(throws: AuthoringFailure.badSetting(block: "a", name: "answer",
                                                    expected: "one of allow, deny, any")) {
            try badAnswer.build()
        }
    }

    @Test func macAndWatchBlocksBuildFromAuthoredSettings() throws {
        let s = spec(scope: .approval,
                     blocks: [block("m", "cond.mac", ["state": "idle", "minutes": "10"]),
                              block("w", "cond.watch", ["state": "Away"])],
                     links: [link("start", "m"), link("m", "yes", "w")])
        let flow = try s.build()
        #expect(flow.nodes.first { $0.kind == "cond.mac" }?.params == ["state": .choice("idle"), "minutes": .int(10)])
        #expect(flow.nodes.first { $0.kind == "cond.watch" }?.params == ["state": .choice("away")])
    }

    @Test func badMacAndWatchSettingsAreRejected() {
        #expect(throws: AuthoringFailure.badSetting(block: "a", name: "state", expected: "one of active, idle, locked")) {
            try spec(blocks: [block("a", "cond.mac", ["state": "asleep"])], links: []).build()
        }
        #expect(throws: AuthoringFailure.badSetting(block: "a", name: "minutes", expected: "a whole number from 1 to 120")) {
            try spec(blocks: [block("a", "cond.mac", ["state": "idle", "minutes": "500"])], links: []).build()
        }
        #expect(throws: AuthoringFailure.badSetting(block: "a", name: "state", expected: "one of connected, away")) {
            try spec(blocks: [block("a", "cond.watch", ["state": "idle"])], links: []).build()
        }
    }
}

private extension Result {
    var failure: Failure? { if case .failure(let error) = self { error } else { nil } }
}
