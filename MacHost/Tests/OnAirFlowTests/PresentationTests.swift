import Foundation
import Testing
@testable import OnAirFlow

struct PresentationTests {
    let catalog = Catalog.v1

    // MARK: tint and palette

    @Test func tintFollowsCategoryAndRisk() throws {
        #expect(try #require(catalog["trigger.approval"]).tint == .trigger)
        #expect(try #require(catalog["cond.app"]).tint == .condition)
        #expect(try #require(catalog[KindID.state]).tint == .state)
        #expect(try #require(catalog["action.mute"]).tint == .action)
        #expect(try #require(catalog["action.autoAllow"]).tint == .risky)
        #expect(try #require(catalog["action.autoDeny"]).tint == .risky)
    }

    @Test func paletteHasConditionsStatesActionsButNoTrigger() {
        let sections = Palette.sections(for: .approval, catalog: catalog)
        #expect(sections.map(\.title) == ["Conditions", "States", "Actions"])
        #expect(sections.flatMap(\.kinds).allSatisfy { $0.category != .trigger })
    }

    @Test func paletteOnlyOffersKindsValidForTheScope() {
        let feed = Palette.sections(for: .feed, catalog: catalog).flatMap(\.kinds).map(\.id)
        #expect(feed.contains("cond.sender"))
        #expect(!feed.contains("cond.risk"))
        #expect(!feed.contains("action.autoAllow"))
        let approval = Palette.sections(for: .approval, catalog: catalog).flatMap(\.kinds).map(\.id)
        #expect(approval.contains("cond.risk"))
        #expect(!approval.contains("cond.sender"))
        #expect(!approval.contains("action.mute"))
    }

    @Test func riskyActionsComeAfterSafeOnes() throws {
        let actions = try #require(Palette.sections(for: .approval, catalog: catalog).first { $0.category == .action })
        #expect(actions.kinds.map(\.risk) == [.safe, .risky, .risky])
        #expect(actions.kinds.first?.id == "action.askOnWatch")
    }

    // MARK: inspector

    @Test func labelsSplitCamelCase() {
        #expect(Inspector.label("atMost") == "At most")
        #expect(Inspector.label("atLeast") == "At least")
        #expect(Inspector.label("from") == "From")
        #expect(Inspector.label("words") == "Words")
    }

    @Test func fieldsFollowTheParamSchema() throws {
        let time = Inspector.fields(for: try #require(catalog["cond.time"]))
        #expect(time.map(\.label) == ["From", "To", "Days"])
        #expect(time.filter { $0.label != "Days" }.allSatisfy { $0.control == .number(0...23) && !$0.required })
        #expect(time.allSatisfy { !$0.required })

        let risk = Inspector.fields(for: try #require(catalog["cond.risk"]))
        #expect(risk.first?.control == .picker(["low", "medium", "high"]))

        let words = Inspector.fields(for: try #require(catalog["cond.keyword"]))
        #expect(words.first?.control == .tags)

        let state = Inspector.fields(for: try #require(catalog[KindID.state]))
        #expect(state.map(\.control) == [.text, .duration, .picker(Catalog.behaviors), .duration, .picker(["watch", "iphone"])])
        #expect(state.map(\.required) == [true, false, false, false, false])

        #expect(Inspector.fields(for: try #require(catalog["action.pin"])).isEmpty)
    }

    @Test func everyCatalogParamHasAControlThatMatchesItsType() {
        for kind in catalog.kinds {
            let fields = Inspector.fields(for: kind)
            #expect(fields.count == kind.params.count)
            for (spec, field) in zip(kind.params, fields) {
                switch (spec.type, field.control) {
                case (.string, .text), (.int, .number), (.bool, .toggle), (.choice, .picker),
                     (.list, .tags), (.duration, .duration): break
                default: Issue.record("\(kind.id).\(spec.name) has control \(field.control)")
                }
            }
        }
    }

    @Test func defaultsAreValidWhereTheyExist() {
        for kind in catalog.kinds {
            for spec in kind.params {
                if let value = Inspector.defaultValue(for: spec) {
                    #expect(spec.accepts(value), "\(kind.id).\(spec.name)")
                }
            }
        }
        #expect(Inspector.defaultValue(for: ParamSpec("level", .choice, choices: ["urgent", "high"])) == .choice("urgent"))
        #expect(Inspector.defaultValue(for: ParamSpec("h", .int, range: 3...9)) == .int(3))
        #expect(Inspector.defaultValue(for: ParamSpec("n", .int)) == .int(0))
        #expect(Inspector.defaultValue(for: ParamSpec("on", .bool)) == .bool(false))
        #expect(Inspector.defaultValue(for: ParamSpec("after", .duration)) == .duration(60))
        #expect(Inspector.defaultValue(for: ParamSpec("app", .string)) == nil)
        #expect(Inspector.defaultValue(for: ParamSpec("words", .list)) == nil)
    }

    @Test func summariesAreShortAndReadable() throws {
        let time = Node(kind: "cond.time", params: ["from": .int(22), "to": .int(7)])
        #expect(Inspector.summary(for: time, kind: try #require(catalog["cond.time"])) == "Every day · 22:00–07:00")
        let words = Node(kind: "cond.keyword", params: ["words": .list(["deploy", "prod"])])
        #expect(Inspector.summary(for: words, kind: try #require(catalog["cond.keyword"])) == "Words: deploy, prod")
        let state = Node(kind: KindID.state, params: ["name": .string("Waiting"), "after": .duration(300)])
        #expect(Inspector.summary(for: state, kind: try #require(catalog[KindID.state])) == "Name: Waiting · After: 5 min")
        let short = Node(kind: KindID.state, params: ["name": .string("Quick"), "after": .duration(45)])
        #expect(Inspector.summary(for: short, kind: try #require(catalog[KindID.state])) == "Name: Quick · After: 45 s")
        #expect(Inspector.summary(for: Node(kind: "trigger.notification"), kind: try #require(catalog["trigger.notification"])) == "")
    }

    @Test func actionsReadAsTitlePlusSummary() {
        let urgent = ActionInvocation(kind: "action.setUrgency", params: ["level": .choice("urgent")])
        #expect(Inspector.describe(urgent, catalog: catalog) == "Set urgency · Level: urgent")
        #expect(Inspector.describe(ActionInvocation(kind: "action.mute"), catalog: catalog) == "Mute")
        #expect(Inspector.describe(ActionInvocation(kind: "action.future"), catalog: catalog) == "action.future")
    }

    // MARK: issue messages

    @Test func everyIssueHasAFriendlyMessageAndTheRightNode() {
        let n = UUID(), m = UUID()
        let cases: [(FlowIssue, String, UUID?)] = [
            (.noTrigger, "Add a starting block", nil),
            (.multipleTriggers, "Only one starting block is allowed", nil),
            (.cycle, "The rule loops back on itself", nil),
            (.unreachable(node: n), "Not connected to the start", n),
            (.missingParam(node: n, name: "atMost"), "“At most” is required", n),
            (.badParam(node: n, name: "from"), "“From” has a value that isn't allowed", n),
            (.unknownParam(node: n, name: "zzz"), "Unknown setting “Zzz”", n),
            (.unknownKind(node: n, kind: "x.y"), "This block isn't supported", n),
            (.wrongScope(node: n), "This block can't be used in this kind of rule", n),
            (.unknownPort(node: n, port: "maybe"), "This block has no “maybe” output", n),
            (.duplicatePort(node: n, port: "yes"), "“yes” leads to the same block twice", n),
            (.edgeIntoAny(node: n), "Nothing can lead into Any state", n),
            (.danglingEdge(from: n, to: m), "A connection points at a missing block", nil),
        ]
        for (issue, message, node) in cases {
            #expect(issue.message == message)
            #expect(issue.node == node)
        }
    }

    @Test func linkCaptionsReadLikeTheDesign() {
        var d = FlowDraft.blank(scope: .approval, name: "x")
        let t = d.flow.nodes[0].id
        let a = d.addNode(KindID.state, at: CanvasPoint(x: 240, y: 40))!
        let b = d.addNode(KindID.state, at: CanvasPoint(x: 460, y: 40))!
        d.addLink(from: t, to: a); d.addLink(from: a, to: b)
        let ta = Link(from: t, port: "next", to: a, rule: nil).id
        let ab = Link(from: a, port: "next", to: b, rule: nil).id
        func caption(_ id: String) -> String { LinkCaption.text(for: d.links.links.first { $0.id == id }!, in: d.flow, catalog: .v1) }
        #expect(caption(ta) == "Choose…")
        let rule = d.setRule(ta, kind: "cond.source")!
        d.setParam(rule, "source", .choice("claudeCode"))
        #expect(caption(ta) == "IF Source is Claude code")
        d.setRule(ab, kind: "action.autoAllow")
        #expect(caption(ab) == "Auto-allow")
        d.setTimer(ab, seconds: 300)
        #expect(caption(ab) == "Time passed · 5 min")
    }

    func timeNode(from: Int? = nil, to: Int? = nil, days: [String]? = nil) -> Node {
        var p: [String: Param] = [:]
        if let from { p["from"] = .int(from) }
        if let to { p["to"] = .int(to) }
        if let days { p["days"] = .list(days) }
        return Node(kind: "cond.time", params: p)
    }

    @Test func timeWindowCaptionsReadInWords() throws {
        func caption(_ n: Node) throws -> String { try #require(TimeWindow(n)).caption }
        #expect(try caption(timeNode(from: 9, to: 18, days: ["mon", "tue", "wed", "thu", "fri"])) == "Weekdays · 09:00–18:00")
        #expect(try caption(timeNode(days: ["sat", "sun"])) == "Weekends · all day")
        #expect(try caption(timeNode(from: 22, to: 7)) == "Every day · 22:00–07:00")
        #expect(try caption(timeNode(from: 9, to: 12, days: ["tue", "wed", "thu"])) == "Tue–Thu · 09:00–12:00")
        #expect(try caption(timeNode(days: ["mon", "wed", "fri"])) == "Mon, Wed, Fri · all day")
        #expect(try caption(timeNode(days: ["mon", "tue"])) == "Mon, Tue · all day")
        #expect(try caption(timeNode(days: TimeWindow.dayNames)) == "Every day · all day")
        #expect(try caption(timeNode()) == "Every day · all day")
        // Order in the stored list does not matter.
        #expect(try caption(timeNode(days: ["fri", "mon", "wed"])) == "Mon, Wed, Fri · all day")
    }

    @Test func timeWindowSummaryAndLinkCaptionUseTheCaption() throws {
        let kind = try #require(Catalog.v1["cond.time"])
        let n = timeNode(from: 9, to: 18, days: ["mon", "tue", "wed", "thu", "fri"])
        #expect(Inspector.summary(for: n, kind: kind) == "Weekdays · 09:00–18:00")
        // An invalid window keeps the generic per-setting text.
        #expect(Inspector.summary(for: timeNode(from: 9), kind: kind) == "From: 9")

        var d = FlowDraft.blank(scope: .approval, name: "x")
        let t = d.flow.nodes[0].id
        let a = d.addNode(KindID.state, at: CanvasPoint(x: 240, y: 40))!
        d.addLink(from: t, to: a)
        let ta = Link(from: t, port: "next", to: a, rule: nil).id
        let rule = d.setRule(ta, kind: "cond.time")!
        d.setParam(rule, "from", .int(22)); d.setParam(rule, "to", .int(7))
        #expect(LinkCaption.text(for: d.links.links.first { $0.id == ta }!, in: d.flow, catalog: .v1)
                == "IF Time window · Every day · 22:00–07:00")
    }

    @Test func macAndWatchCaptionsReadInWords() throws {
        func summary(_ kind: String, _ p: [String: Param]) -> String {
            Inspector.summary(for: Node(kind: kind, params: p), kind: Catalog.v1[kind]!)
        }
        #expect(summary("cond.mac", ["state": .choice("locked")]) == "Mac locked")
        #expect(summary("cond.mac", ["state": .choice("locked"), "minutes": .int(9)]) == "Mac locked")
        #expect(summary("cond.mac", ["state": .choice("idle")]) == "Mac idle 5 min")
        #expect(summary("cond.mac", ["state": .choice("idle"), "minutes": .int(15)]) == "Mac idle 15 min")
        #expect(summary("cond.mac", ["state": .choice("active")]) == "Mac active in last 5 min")
        #expect(summary("cond.watch", ["state": .choice("connected")]) == "Watch connected")
        #expect(summary("cond.watch", ["state": .choice("away")]) == "Watch away")
    }

    @Test func macAndWatchLinkChipsReadIfCaption() {
        var d = FlowDraft.blank(scope: .approval, name: "x")
        let t = d.flow.nodes[0].id
        let a = d.addNode(KindID.state, at: CanvasPoint(x: 240, y: 40))!
        d.addLink(from: t, to: a)
        let id = Link(from: t, port: "next", to: a, rule: nil).id
        func caption() -> String { LinkCaption.text(for: d.links.links.first { $0.id == id }!, in: d.flow, catalog: .v1) }
        let rule = d.setRule(id, kind: "cond.mac")!
        d.setParam(rule, "state", .choice("idle"))
        #expect(caption() == "IF Mac idle 5 min")
        d.setParam(rule, "minutes", .int(10))
        #expect(caption() == "IF Mac idle 10 min")
        let watch = d.setRule(id, kind: "cond.watch")!
        d.setParam(watch, "state", .choice("away"))
        #expect(caption() == "IF Watch away")
    }
}
