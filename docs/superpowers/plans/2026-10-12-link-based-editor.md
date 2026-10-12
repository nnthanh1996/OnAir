# Link-based rule editor Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the block-and-port rule editor with places joined by links; each link carries one condition or action picked from a list on the link.

**Architecture:** A link is a view over the existing flow JSON (`place → rule node → place`), so the validator, AI authoring, dry run and storage are unchanged. The engine gains fan-out (several links per port, first passing one wins). `FlowLinks` projects a flow into links, cards and wires; `FlowDraft` gets link operations; the canvas draws links with chips and a picker popover.

**Tech Stack:** Swift 6.2, SwiftUI (macOS 26), SwiftPM `MacHost` (products `OnAirFlow`, `HostCore`), Swift Testing, XcodeGen for the `OnAirMac` target.

**Spec:** `docs/superpowers/specs/2026-10-12-link-based-editor-design.md` (amends `2026-10-09-rule-flows-design.md`).

## Global Constraints

- Work in the worktree `/Users/alannguyen/Documents/Alan's Project/watchClaw/.claude/worktrees/mac-app`, branch `refactor/architecture-pass`. Do not push. Do not merge or open any PR.
- No attribution lines in commit messages.
- `OnAirFlow` is Foundation-only: no SwiftUI, AppKit or Foundation Models import. SwiftUI lives in `MacHost/Sources/OnAirHost` (the `OnAirMac` Xcode target).
- Tests: `cd MacHost && swift test` (baseline 552 tests, 67 suites, all pass). Tests never read the real notification database.
- Build the app: `cd Apps && xcodegen generate && xcodebuild -project OnAir.xcodeproj -scheme OnAirMac -destination 'platform=macOS' -derivedDataPath /private/tmp/claude-501/onair-dd build`.
- Trust boundary unchanged: the picker offers catalog kinds only; `FlowStore.save` still forces draft; risky nodes (also on links) still require the Mac-side confirm.
- Existing flows (including AI-made ones with `no` branches, chains and fan-in) must open and run with identical results.
- The working tree already holds uncommitted editor fixes: `FlowEditorModel.addNode(_:at:)`, the app picker and auto-hiding inspector in `InspectorView`, the canvas `dropDestination`, and the palette button without `.draggable`. Task 1 commits them first, as a separate commit, before any new work.

## Review Focus

Most likely first. Each line has a test in the task named.

1. A link dropped on empty canvas creates a new state that is valid and linked (Task 2).
2. An AI-made flow with `yes`/`no` branches opens as cards, and the engine returns the same outcome as before (Tasks 1, 2).
3. Deleting a place removes its links and their hidden rule nodes, leaving no unreachable orphan (Task 2).
4. A state allows one timer: a second "Time passed" is rejected, and clearing a timer removes `after` (Task 2).
5. Replacing a link's rule keeps its position in the fan-out order, so priority does not silently change (Task 2).
6. Fan-out where every link fails is "no match", not an error (Task 1).

## File Structure

- Modify `MacHost/Sources/OnAirFlow/Engine.swift`: fan-out in `walk`.
- Modify `MacHost/Sources/OnAirFlow/Validator.swift`: duplicate-port key includes the target.
- Create `MacHost/Sources/OnAirFlow/Editing/FlowLinks.swift`: `Link`, `FlowLinks.project`.
- Modify `MacHost/Sources/OnAirFlow/Editing/FlowDraft.swift`: `flow` setter `internal`, shared default-params helper, `removeNode` drops links.
- Create `MacHost/Sources/OnAirFlow/Editing/FlowDraft+Links.swift`: link operations.
- Modify `MacHost/Sources/OnAirFlow/Canvas/CanvasGeometry.swift`: `linkStart`, `midpoint`, `isEmpty`.
- Modify `MacHost/Sources/OnAirFlow/Canvas/Inspector.swift`: `valueText`. Modify `Presentation.swift`: `LinkCaption`.
- Modify `MacHost/Sources/HostCore/Flows/FlowEditorModel.swift`: link selection, `endConnection` for places, rule operations.
- Create `MacHost/Sources/OnAirHost/Rules/NodeFieldsForm.swift` (extracted from `InspectorView`), `LinkChipView.swift`, `LinkPickerView.swift`. Modify `FlowCanvasView.swift`, `FlowEditorView.swift`, `InspectorView.swift`.
- Tests: `OnAirFlowTests/EngineTests.swift`, `ValidatorTests.swift`, new `FlowLinksTests.swift`, `FlowDraftLinkTests.swift`, `CanvasGeometryTests.swift`, `PresentationTests.swift`; `HostCoreTests/FlowEditorModelTests.swift`.

---

### Task 1: Commit pending fixes, engine fan-out, validator, FlowLinks

**Files:**
- Modify: `MacHost/Sources/OnAirFlow/Engine.swift` (`walk`), `MacHost/Sources/OnAirFlow/Validator.swift:62`
- Create: `MacHost/Sources/OnAirFlow/Editing/FlowLinks.swift`
- Test: `MacHost/Tests/OnAirFlowTests/EngineTests.swift`, `ValidatorTests.swift`, `FlowLinksTests.swift`

**Interfaces:**
- Produces: `Link { from, port, to: ..; rule: Node?; id: String }` where `id == "\(from.uuidString)>\(to.uuidString)"`; `FlowLinks { links: [Link]; cards: [Node]; wires: [Edge] }`; `FlowLinks.project(_ flow: Flow, catalog: Catalog = .v1) -> FlowLinks`.

- [ ] **Step 1: Commit the pending editor fixes alone**

```bash
cd "/Users/alannguyen/Documents/Alan's Project/watchClaw/.claude/worktrees/mac-app/MacHost" && swift test 2>&1 | tail -3
git add -A MacHost && git commit -m "Editor fixes: app picker, auto-hiding inspector, add-at-point, click-to-add palette"
```
Expected: tests pass, one commit.

- [ ] **Step 2: Write the failing engine tests** (append to `EngineTests`)

```swift
    // MARK: fan-out

    /// trigger ─┬─ risk ≤ low? ─yes→ Low
    ///          └─────────────────────→ Other   (order of `first` decides)
    func fanOut(guardedFirst: Bool) -> (Flow, low: UUID, other: UUID) {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.risk", ["atMost": .choice("low")])
        let low = b.add(KindID.state, ["name": .string("Low")])
        let other = b.add(KindID.state, ["name": .string("Other")])
        if guardedFirst { b.link(t, to: c); b.link(t, to: other) } else { b.link(t, to: other); b.link(t, to: c) }
        b.link(c, "yes", to: low)
        return (b.flow(scope: .approval), low, other)
    }

    @Test func firstPassingLinkWins() {
        let (flow, low, other) = fanOut(guardedFirst: true)
        #expect(engine.run(flow, event: approval(risk: "low"), state: nil).newState == low)
        #expect(engine.run(flow, event: approval(risk: "high"), state: nil).newState == other)
    }

    @Test func linkOrderIsPriority() {
        let (flow, _, other) = fanOut(guardedFirst: false)
        #expect(engine.run(flow, event: approval(risk: "low"), state: nil).newState == other)
    }

    @Test func aFailingConditionWithoutANoWireFallsToTheNextLink() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c1 = b.add("cond.risk", ["atMost": .choice("low")])
        let c2 = b.add("cond.source", ["source": .choice("claudeCode")])
        let ask = b.add("action.askOnWatch")
        b.link(t, to: c1); b.link(t, to: c2); b.link(c1, "yes", to: ask); b.link(c2, "yes", to: ask)
        let out = engine.run(b.flow(scope: .approval), event: approval(risk: "high"), state: nil)
        #expect(out.actions.map(\.kind) == ["action.askOnWatch"]) // c1 fails, c2 passes
    }

    @Test func whenEveryLinkFailsNothingMatches() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c1 = b.add("cond.risk", ["atMost": .choice("low")])
        let c2 = b.add("cond.source", ["source": .choice("terminal")])
        let ask = b.add("action.askOnWatch")
        b.link(t, to: c1); b.link(t, to: c2); b.link(c1, "yes", to: ask); b.link(c2, "yes", to: ask)
        let out = engine.run(b.flow(scope: .approval), event: approval(risk: "high"), state: nil)
        #expect(!out.matched)
        #expect(out.trace.last?.port == "no") // the last failed condition is recorded, as before
    }
```

- [ ] **Step 3: Run to verify they fail**

Run: `cd MacHost && swift test --filter EngineTests 2>&1 | tail -15`
Expected: `firstPassingLinkWins` and the fall-through tests FAIL (the engine follows only the first edge).

- [ ] **Step 4: Implement fan-out.** Replace the body of `walk` in `Engine.swift` with:

```swift
    /// Returns false when the walk ended abnormally (step limit, unknown or dangling node).
    private func walk(_ flow: Flow, from start: UUID, port startPort: String, event: FlowEvent, into out: inout Outcome) -> Bool {
        var current = start
        var port = startPort
        for _ in 0..<Self.stepLimit {
            // Several links may leave one port. They are tried in order and the first that passes is
            // taken. A failing condition with a "no" wire decides (the branching shape); one without
            // lets the next link have its turn.
            var taken: (node: Node, kind: NodeKind, exit: String)?
            var failed: Node?
            for edge in flow.edges where edge.from == current && edge.port == port {
                guard let node = flow.node(edge.to), let kind = catalog[node.kind] else { return false }
                if kind.category == .condition {
                    if matches(node, event) { taken = (node, kind, "yes"); break }
                    if flow.edge(from: node.id, port: "no") != nil { taken = (node, kind, "no"); break }
                    failed = failed ?? node
                    continue
                }
                taken = (node, kind, "next")
                break
            }
            guard let (node, kind, exit) = taken else {
                if let failed { out.trace.append(TraceStep(node: failed.id, port: "no")) }
                return true // no link, or none passed: a normal end
            }
            switch kind.category {
            case .trigger:
                out.trace.append(TraceStep(node: node.id, port: exit))
            case .condition:
                out.trace.append(TraceStep(node: node.id, port: exit))
            case .action:
                out.actions.append(ActionInvocation(kind: node.kind, params: node.params))
                out.trace.append(TraceStep(node: node.id, port: exit))
            case .state:
                out.newState = node.id
                out.trace.append(TraceStep(node: node.id, port: nil))
                return true
            }
            current = node.id
            port = exit
        }
        return false
    }
```

- [ ] **Step 5: Validator test and change.** In `ValidatorTests.edgeProblems`, change the duplicate line to `b.link(c, "yes", to: a)` (same target twice) and add:

```swift
    @Test func severalLinksOnOnePortAreAllowedToDifferentTargets() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let s1 = b.add(KindID.state, ["name": .string("A")])
        let s2 = b.add(KindID.state, ["name": .string("B")])
        b.link(t, to: s1); b.link(t, to: s2)
        #expect(FlowValidator.validate(b.flow(scope: .approval)).isValid)
    }
```
In `Validator.swift` change the key to `"\(edge.from)|\(edge.port)|\(edge.to)"`.

- [ ] **Step 6: Run engine and validator tests**

Run: `cd MacHost && swift test --filter "EngineTests|ValidatorTests" 2>&1 | tail -8`
Expected: PASS, including every earlier engine test unchanged.

- [ ] **Step 7: Write the failing `FlowLinksTests.swift`**

```swift
import Foundation
import Testing
@testable import OnAirFlow

struct FlowLinksTests {
    @Test func aPlainLinkIsAPlaceToPlaceEdge() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval"), s = b.add(KindID.state, ["name": .string("A")])
        b.link(t, to: s)
        let p = FlowLinks.project(b.flow(scope: .approval))
        #expect(p.links == [Link(from: t, port: "next", to: s, rule: nil)])
        #expect(p.cards.map(\.id) == [t, s])
        #expect(p.wires.isEmpty)
    }

    @Test func aRuleBetweenTwoPlacesCollapsesIntoItsLink() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.risk", ["atMost": .choice("low")])
        let s = b.add(KindID.state, ["name": .string("A")])
        b.link(t, to: c); b.link(c, "yes", to: s)
        let p = FlowLinks.project(b.flow(scope: .approval))
        #expect(p.links.count == 1)
        #expect(p.links[0].rule?.id == c)
        #expect(p.links[0].to == s)
        #expect(p.cards.map(\.id) == [t, s]) // the rule has no card
        #expect(p.wires.isEmpty)
    }

    @Test func anActionBetweenTwoPlacesCollapsesToo() {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let a = b.add("action.pin")
        let s = b.add(KindID.state, ["name": .string("Pinned")])
        b.link(t, to: a); b.link(a, "next", to: s)
        #expect(FlowLinks.project(b.flow(scope: .feed)).links.first?.rule?.id == a)
    }

    @Test func aBranchingFlowStaysAsCards() {
        var b = FlowBuilder() // the shape the AI draws: risk? yes → allow, no → ask
        let t = b.add("trigger.approval")
        let c = b.add("cond.risk", ["atMost": .choice("low")])
        let a = b.add("action.autoAllow"), k = b.add("action.askOnWatch")
        b.link(t, to: c); b.link(c, "yes", to: a); b.link(c, "no", to: k)
        let p = FlowLinks.project(b.flow(scope: .approval))
        #expect(p.links.isEmpty)
        #expect(p.cards.count == 4)
        #expect(p.wires.count == 3)
    }

    @Test func aChainOfRulesStaysAsCards() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c1 = b.add("cond.risk", ["atMost": .choice("low")])
        let c2 = b.add("cond.source", ["source": .choice("terminal")])
        let s = b.add(KindID.state, ["name": .string("A")])
        b.link(t, to: c1); b.link(c1, "yes", to: c2); b.link(c2, "yes", to: s)
        let p = FlowLinks.project(b.flow(scope: .approval))
        #expect(p.links.isEmpty) // c1 → c2 is not place to place
        #expect(p.cards.count == 4)
    }

    @Test func linkIDsAreStableAndFanOutKeepsEdgeOrder() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let s1 = b.add(KindID.state, ["name": .string("A")]), s2 = b.add(KindID.state, ["name": .string("B")])
        b.link(t, to: s2); b.link(t, to: s1)
        let p = FlowLinks.project(b.flow(scope: .approval))
        #expect(p.links.map(\.to) == [s2, s1])
        #expect(p.links[0].id == "\(t.uuidString)>\(s2.uuidString)")
    }
}
```

- [ ] **Step 8: Run to verify failure** — `swift test --filter FlowLinksTests` fails to compile (no `Link`).

- [ ] **Step 9: Create `FlowLinks.swift`**

```swift
import Foundation

/// A path from one place (the trigger or a state) to another, with at most one rule on it.
/// Stored as ordinary nodes and edges: `from → rule → to`, or a single edge when there is no rule.
public struct Link: Equatable, Identifiable, Sendable {
    public var from: UUID
    /// The port the link leaves `from` by: `next`, or `timeout` for a timed transition.
    public var port: String
    public var to: UUID
    public var rule: Node?

    public init(from: UUID, port: String, to: UUID, rule: Node?) {
        self.from = from; self.port = port; self.to = to; self.rule = rule
    }

    /// Identifies the pair, not the port or the rule, so it survives a rule change.
    public var id: String { "\(from.uuidString)>\(to.uuidString)" }
}

/// How the editor sees a flow: places joined by links, plus whatever cannot be shown as a link.
public struct FlowLinks: Equatable, Sendable {
    public var links: [Link]
    /// Blocks to draw: places, and rule nodes that do not collapse into a link.
    public var cards: [Node]
    /// Edges that touch a card rule node, drawn as wires between ports.
    public var wires: [Edge]

    /// A rule node collapses into a link when exactly one place leads into it and it leads on to
    /// exactly one other place by its `yes` (condition) or `next` (action) port. Anything else — a
    /// `no` branch, a chain, a fan-in, an action that ends the flow — stays a card, so flows made
    /// before links existed, and the AI's, open unchanged.
    public static func project(_ flow: Flow, catalog: Catalog = .v1) -> FlowLinks {
        func category(_ id: UUID) -> Category? { flow.node(id).flatMap { catalog[$0.kind] }?.category }
        func isPlace(_ id: UUID) -> Bool { category(id) == .trigger || category(id) == .state }
        func acceptsInput(_ id: UUID) -> Bool { flow.node(id).flatMap { catalog[$0.kind] }.map(CanvasGeometry.acceptsInput) ?? false }

        var collapsed: [UUID: UUID] = [:] // rule node → the place its link ends at
        for node in flow.nodes {
            guard let cat = category(node.id), cat == .condition || cat == .action else { continue }
            let inbound = flow.edges.filter { $0.to == node.id }
            let outbound = flow.edges.filter { $0.from == node.id }
            guard inbound.count == 1, outbound.count == 1, isPlace(inbound[0].from),
                  outbound[0].port == (cat == .condition ? "yes" : "next"),
                  isPlace(outbound[0].to), acceptsInput(outbound[0].to), outbound[0].to != inbound[0].from
            else { continue }
            collapsed[node.id] = outbound[0].to
        }

        var links: [Link] = []
        for edge in flow.edges where isPlace(edge.from) {
            if let rule = flow.node(edge.to), let end = collapsed[rule.id] {
                links.append(Link(from: edge.from, port: edge.port, to: end, rule: rule))
            } else if isPlace(edge.to) {
                links.append(Link(from: edge.from, port: edge.port, to: edge.to, rule: nil))
            }
        }
        let cards = flow.nodes.filter { collapsed[$0.id] == nil }
        let wires = flow.edges.filter {
            collapsed[$0.from] == nil && collapsed[$0.to] == nil && !(isPlace($0.from) && isPlace($0.to))
        }
        return FlowLinks(links: links, cards: cards, wires: wires)
    }
}
```

- [ ] **Step 10: Run the full suite and commit**

Run: `cd MacHost && swift test 2>&1 | tail -4`
Expected: all pass.

```bash
git add -A && git commit -m "Engine fan-out, per-target duplicate ports, and the link projection"
```

---

### Task 2: FlowDraft link operations and editor model

**Files:**
- Modify: `OnAirFlow/Editing/FlowDraft.swift`, `OnAirFlow/Canvas/CanvasGeometry.swift`, `OnAirFlow/Canvas/Inspector.swift`, `OnAirFlow/Canvas/Presentation.swift`, `HostCore/Flows/FlowEditorModel.swift`
- Create: `OnAirFlow/Editing/FlowDraft+Links.swift`
- Test: `OnAirFlowTests/FlowDraftLinkTests.swift`, `CanvasGeometryTests.swift`, `PresentationTests.swift`, `HostCoreTests/FlowEditorModelTests.swift`

**Interfaces:**
- Consumes: `Link`, `FlowLinks.project` (Task 1).
- Produces on `FlowDraft`: `var links: FlowLinks`; `addLink(from:to:) -> Bool`; `setRule(_ linkID: String, kind: String) -> UUID?`; `setTimer(_ linkID: String, seconds: Double) -> Bool`; `clearRule(_ linkID: String) -> Bool`; `removeLink(_ linkID: String) -> Bool`; `isPlace(_ id: UUID) -> Bool`.
- Produces on `CanvasGeometry`: `linkStart(of: Node) -> CanvasPoint`; `midpoint(of: CanvasCurve) -> CanvasPoint`; `isEmpty(at: CanvasPoint, in: Flow) -> Bool`.
- Produces `LinkCaption.text(for: Link, in: Flow, catalog: Catalog) -> String` and `Inspector.valueText(for: Node, kind: NodeKind) -> String`.
- Produces on `FlowEditorModel`: `selectedLink: String?`; `links: FlowLinks`; `setRule(_:kind:) -> UUID?`; `setTimer(_:)`; `clearRule(_:)`; `removeLink(_:)`; `endConnection` creates links for places.

- [ ] **Step 1: Failing tests, `FlowDraftLinkTests.swift`**

```swift
import Foundation
import Testing
@testable import OnAirFlow

struct FlowDraftLinkTests {
    /// Approval draft with a trigger and two named states A and B.
    func draft() -> (FlowDraft, t: UUID, a: UUID, b: UUID) {
        var d = FlowDraft.blank(scope: .approval, name: "Links")
        let t = d.flow.nodes[0].id
        let a = d.addNode(KindID.state, at: CanvasPoint(x: 240, y: 40))!
        let b = d.addNode(KindID.state, at: CanvasPoint(x: 460, y: 40))!
        d.setParam(a, "name", .string("A")); d.setParam(b, "name", .string("B"))
        return (d, t, a, b)
    }

    @Test func addLinkMakesAPlainEdgeAndRefusesBadEnds() {
        var (d, t, a, b) = draft()
        #expect(d.addLink(from: t, to: a))
        #expect(d.flow.edges == [Edge(from: t, port: "next", to: a)])
        #expect(!d.addLink(from: t, to: a))   // the pair already has a link
        #expect(!d.addLink(from: a, to: a))   // itself
        #expect(!d.addLink(from: a, to: t))   // a trigger takes no input
        #expect(d.addLink(from: t, to: b))    // fan-out is fine
        #expect(d.report.isValid)
    }

    @Test func setRuleInsertsAHiddenRuleNodeAndReplacesIt() throws {
        var (d, t, a, _) = draft()
        d.addLink(from: t, to: a)
        let id = Link(from: t, port: "next", to: a, rule: nil).id
        let first = try #require(d.setRule(id, kind: "cond.risk"))
        #expect(d.links.links.first?.rule?.id == first)
        #expect(d.flow.node(first)?.params == ["atMost": .choice("low")])
        let second = try #require(d.setRule(id, kind: "action.autoAllow"))
        #expect(d.flow.node(first) == nil)           // the old rule is gone
        #expect(d.links.links.first?.rule?.id == second)
        #expect(d.links.cards.allSatisfy { $0.kind == KindID.state || $0.kind.hasPrefix("trigger") }) // rules have no card
        #expect(d.report.riskyNodes == [second]) // use the report's risky-node accessor; adjust the name to the real API
        #expect(d.report.isValid)
    }

    @Test func setRuleRefusesOutOfScopeAndNonRuleKinds() {
        var (d, t, a, _) = draft()
        d.addLink(from: t, to: a)
        let id = Link(from: t, port: "next", to: a, rule: nil).id
        #expect(d.setRule(id, kind: "action.mute") == nil)       // feed only
        #expect(d.setRule(id, kind: KindID.state) == nil)        // not a rule
        #expect(d.setRule("nope", kind: "cond.risk") == nil)
        #expect(d.flow.nodes.count == 3)
    }

    @Test func replacingARuleKeepsTheLinksPlaceInTheFanOutOrder() throws {
        var (d, t, a, b) = draft()
        d.addLink(from: t, to: a); d.addLink(from: t, to: b)
        let idA = Link(from: t, port: "next", to: a, rule: nil).id
        d.setRule(idA, kind: "cond.risk")
        #expect(d.links.links.map(\.to) == [a, b]) // A still first
        d.setRule(idA, kind: "cond.time")
        #expect(d.links.links.map(\.to) == [a, b])
    }

    @Test func clearRuleAndRemoveLink() throws {
        var (d, t, a, _) = draft()
        d.addLink(from: t, to: a)
        let id = Link(from: t, port: "next", to: a, rule: nil).id
        d.setRule(id, kind: "cond.risk")
        #expect(d.clearRule(id))
        #expect(d.flow.nodes.count == 3)
        #expect(d.flow.edges == [Edge(from: t, port: "next", to: a)])
        #expect(d.removeLink(id))
        #expect(d.flow.edges.isEmpty)
        #expect(!d.removeLink(id))
    }

    @Test func removingAPlaceRemovesItsLinksAndHiddenRules() {
        var (d, t, a, b) = draft()
        d.addLink(from: t, to: a); d.addLink(from: a, to: b)
        d.setRule(Link(from: t, port: "next", to: a, rule: nil).id, kind: "cond.risk")
        d.setRule(Link(from: a, port: "next", to: b, rule: nil).id, kind: "action.askOnWatch")
        #expect(d.removeNode(a))
        #expect(d.flow.nodes.map(\.id) == [t, b])   // no orphan rule nodes
        #expect(d.flow.edges.isEmpty)
        #expect(d.report.isValid)
    }

    @Test func aTimerMovesTheLinkToTheTimeoutPortAndSetsAfter() throws {
        var (d, t, a, b) = draft()
        d.addLink(from: t, to: a); d.addLink(from: a, to: b)
        let id = Link(from: a, port: "next", to: b, rule: nil).id
        #expect(d.setTimer(id, seconds: 120))
        #expect(d.links.links.last?.port == "timeout")
        #expect(d.flow.node(a)?.params["after"] == .duration(120))
        #expect(d.report.isValid)
        #expect(d.clearRule(id))
        #expect(d.flow.node(a)?.params["after"] == nil)
        #expect(d.links.links.last?.port == "next")
    }

    @Test func aStateAllowsOneTimerAndOnlyStatesHaveTimers() {
        var (d, t, a, b) = draft()
        let c = d.addNode(KindID.state, at: CanvasPoint(x: 680, y: 40))!
        d.setParam(c, "name", .string("C"))
        d.addLink(from: t, to: a); d.addLink(from: a, to: b); d.addLink(from: a, to: c)
        let ab = Link(from: a, port: "next", to: b, rule: nil).id
        let ac = Link(from: a, port: "next", to: c, rule: nil).id
        #expect(d.setTimer(ab, seconds: 60))
        #expect(!d.setTimer(ac, seconds: 60))
        #expect(!d.setTimer(Link(from: t, port: "next", to: a, rule: nil).id, seconds: 60)) // from the trigger
    }

    @Test func settingARuleOnATimerLinkLeavesTheTimeoutPort() throws {
        var (d, t, a, b) = draft()
        d.addLink(from: t, to: a); d.addLink(from: a, to: b)
        let id = Link(from: a, port: "next", to: b, rule: nil).id
        d.setTimer(id, seconds: 60)
        d.setRule(id, kind: "cond.risk")
        #expect(d.flow.node(a)?.params["after"] == nil)
        #expect(d.links.links.last?.port == "next")
    }
}
```
(The `cards` assertion in `setRuleInsertsAHiddenRuleNode...` is awkward; replace it with `#expect(d.links.cards.allSatisfy { $0.kind == KindID.state || $0.kind.hasPrefix("trigger") })`.)

- [ ] **Step 2: Run to verify failure** — compile errors for `addLink` etc.

- [ ] **Step 3: Modify `FlowDraft.swift`.**
  - `public private(set) var flow: Flow` → `public internal(set) var flow: Flow`.
  - Extract the default-param seeding into `static func defaultParams(for kind: NodeKind) -> [String: Param]` (the existing loop over required specs with `Inspector.defaultValue`) and use it in `addNode`.
  - In `removeNode`, after the trigger guard and before removing, call `dropLinks(touching: id)`.

- [ ] **Step 4: Create `FlowDraft+Links.swift`**

```swift
import Foundation

/// Link operations. A link is `from → rule → to` stored as plain nodes and edges, so every
/// operation here edits ordinary flow data and leaves the flow sound.
extension FlowDraft {
    public var links: FlowLinks { FlowLinks.project(flow, catalog: catalog) }

    /// The trigger and the states: the blocks links join.
    public func isPlace(_ id: UUID) -> Bool {
        guard let kind = flow.node(id).flatMap({ catalog[$0.kind] }) else { return false }
        return kind.category == .trigger || kind.category == .state
    }

    /// Draws a plain link. False, changing nothing, for a link to itself, from a block that is not a
    /// place, to anything but a state, or between a pair that is already linked.
    @discardableResult
    public mutating func addLink(from: UUID, to: UUID) -> Bool {
        guard from != to, isPlace(from), let target = flow.node(to), let kind = catalog[target.kind],
              kind.category == .state, CanvasGeometry.acceptsInput(kind),
              !links.links.contains(where: { $0.from == from && $0.to == to })
        else { return false }
        flow.edges.append(Edge(from: from, port: "next", to: to))
        return true
    }

    /// Puts a condition or action on the link, replacing its rule or timer. Returns the rule's node
    /// id so the caller can show its settings; nil, changing nothing, for an unknown link or a
    /// kind that is not a condition or action allowed in this flow.
    @discardableResult
    public mutating func setRule(_ linkID: String, kind kindID: String) -> UUID? {
        guard let link = links.links.first(where: { $0.id == linkID }), let kind = catalog[kindID],
              kind.category == .condition || kind.category == .action, kind.scopes.contains(flow.scope),
              let from = flow.node(link.from), let to = flow.node(link.to)
        else { return nil }
        let at = CanvasGeometry.snapped(CanvasPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2))
        let rule = Node(kind: kindID, params: Self.defaultParams(for: kind), x: at.x, y: at.y)
        let index = detach(link)
        flow.nodes.append(rule)
        flow.edges.insert(Edge(from: link.from, port: "next", to: rule.id), at: index)
        flow.edges.append(Edge(from: rule.id, port: kind.category == .condition ? "yes" : "next", to: link.to))
        return rule.id
    }

    /// Makes the link a timed transition: it leaves its state by `timeout` once `seconds` have
    /// passed. A state has one timer, and only a named state can have one.
    @discardableResult
    public mutating func setTimer(_ linkID: String, seconds: Double) -> Bool {
        guard seconds > 0, let link = links.links.first(where: { $0.id == linkID }),
              flow.node(link.from)?.kind == KindID.state,
              !links.links.contains(where: { $0.from == link.from && $0.port == "timeout" && $0.id != linkID })
        else { return false }
        let index = detach(link)
        flow.edges.insert(Edge(from: link.from, port: "timeout", to: link.to), at: index)
        setParam(link.from, "after", .duration(seconds))
        return true
    }

    /// Back to a plain link that always passes.
    @discardableResult
    public mutating func clearRule(_ linkID: String) -> Bool {
        guard let link = links.links.first(where: { $0.id == linkID }) else { return false }
        let index = detach(link)
        flow.edges.insert(Edge(from: link.from, port: "next", to: link.to), at: index)
        return true
    }

    @discardableResult
    public mutating func removeLink(_ linkID: String) -> Bool {
        guard let link = links.links.first(where: { $0.id == linkID }) else { return false }
        detach(link)
        return true
    }

    mutating func dropLinks(touching id: UUID) {
        for link in links.links where link.from == id || link.to == id { removeLink(link.id) }
    }

    /// Removes the link's edges, its rule node and any timer, and returns where in `flow.edges` its
    /// first edge was, so a replacement keeps the link's place in the fan-out order.
    @discardableResult
    private mutating func detach(_ link: Link) -> Int {
        let entry = link.rule?.id ?? link.to
        var kept: [Edge] = []
        var index = flow.edges.count
        for edge in flow.edges {
            let isEntry = edge.from == link.from && edge.port == link.port && edge.to == entry
            let isExit = link.rule.map { edge.from == $0.id } ?? false
            if isEntry { index = kept.count }
            if !isEntry && !isExit { kept.append(edge) }
        }
        flow.edges = kept
        if let rule = link.rule { flow.nodes.removeAll { $0.id == rule.id } }
        if link.port == "timeout" { setParam(link.from, "after", nil) }
        return min(index, kept.count)
    }
}
```

- [ ] **Step 5: Geometry and presentation, tests first.** Append to `CanvasGeometryTests`:

```swift
    @Test func linksLeaveTheMiddleOfTheRightEdge() {
        let n = Node(kind: KindID.state, x: 100, y: 40)
        #expect(CanvasGeometry.linkStart(of: n) == CanvasPoint(x: 100 + CanvasGeometry.nodeWidth, y: 40 + CanvasGeometry.nodeHeight / 2))
    }

    @Test func midpointIsTheCurvesCentre() {
        let c = CanvasGeometry.curve(from: CanvasPoint(x: 0, y: 0), to: CanvasPoint(x: 200, y: 100))
        #expect(CanvasGeometry.midpoint(of: c) == CanvasPoint(x: 100, y: 50))
    }

    @Test func aSpotIsEmptyWhenNoBlockCoversIt() {
        let flow = Flow(name: "x", scope: .approval, nodes: [Node(kind: "trigger.approval", x: 40, y: 40)])
        #expect(!CanvasGeometry.isEmpty(at: CanvasPoint(x: 100, y: 60), in: flow))
        #expect(CanvasGeometry.isEmpty(at: CanvasPoint(x: 400, y: 400), in: flow))
    }
```
Append to `PresentationTests`:

```swift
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
```
Implement in `CanvasGeometry`:

```swift
    /// Where a link leaves a place: the middle of its right edge.
    public static func linkStart(of node: Node) -> CanvasPoint {
        CanvasPoint(x: node.x + nodeWidth, y: node.y + nodeHeight / 2)
    }

    /// The point halfway along a curve (t = 0.5), where a link's chip sits.
    public static func midpoint(of c: CanvasCurve) -> CanvasPoint {
        CanvasPoint(x: (c.start.x + 3 * c.control1.x + 3 * c.control2.x + c.end.x) / 8,
                    y: (c.start.y + 3 * c.control1.y + 3 * c.control2.y + c.end.y) / 8)
    }

    /// True when no block covers `p`: a link dropped here makes a new state.
    public static func isEmpty(at p: CanvasPoint, in flow: Flow) -> Bool {
        !flow.nodes.contains { p.x >= $0.x && p.x <= $0.x + nodeWidth && p.y >= $0.y && p.y <= $0.y + nodeHeight }
    }
```
In `Inspector` add (public, next to `summary`):

```swift
    /// "Claude code": just the values, for a link chip. Empty when the block has no settings.
    public static func valueText(for node: Node, kind: NodeKind) -> String {
        kind.params.compactMap { spec in
            node.params[spec.name].map { value in
                if case .choice(let c) = value { return label(c) }
                return format(value)
            }
        }.joined(separator: " ")
    }
```
In `Presentation.swift` add:

```swift
/// The text on a link's chip.
public enum LinkCaption {
    public static func text(for link: Link, in flow: Flow, catalog: Catalog) -> String {
        if let rule = link.rule, let kind = catalog[rule.kind] {
            let values = Inspector.valueText(for: rule, kind: kind)
            let body = values.isEmpty ? kind.title : "\(kind.title) \(values)"
            return kind.category == .condition ? "IF \(body)" : body
        }
        if link.port == "timeout", let after = flow.node(link.from)?.duration("after") {
            return "Time passed · " + (after >= 60 ? "\(Int(after / 60)) min" : "\(Int(after)) s")
        }
        return "Choose…"
    }
}
```
(A condition with a missing required value reads "IF App is"; that is fine, the picker shows the field.)

- [ ] **Step 6: Run `swift test --filter "FlowDraftLinkTests|CanvasGeometryTests|PresentationTests"`** — expect PASS. Fix any slip in the test helper assertions rather than the semantics above.

- [ ] **Step 7: Failing model tests** (append to `FlowEditorModelTests`)

```swift
    // MARK: links

    @Test func draggingFromAPlaceOntoAStateMakesASelectedLink() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let state = try #require(m.addNode(KindID.state, at: CanvasPoint(x: 400, y: 100)))
        let trigger = m.flow.nodes[0].id
        m.beginConnection(from: trigger, port: "next", at: CanvasPoint(x: 220, y: 70))
        #expect(m.endConnection(at: CanvasPoint(x: 450, y: 120)))
        #expect(m.links.links.count == 1)
        #expect(m.selectedLink == m.links.links[0].id) // the picker opens on it
        #expect(m.links.links[0].to == state)
        #expect(m.isDirty)
    }

    @Test func droppingOnEmptyCanvasCreatesANamedState() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let trigger = m.flow.nodes[0].id
        m.beginConnection(from: trigger, port: "next", at: CanvasPoint(x: 220, y: 70))
        #expect(m.endConnection(at: CanvasPoint(x: 600, y: 300)))
        #expect(m.flow.nodes.count == 2)
        let made = try #require(m.flow.nodes.last)
        #expect(made.kind == KindID.state)
        #expect(made.string("name") == "New state")
        #expect(m.draft.report.isValid)
    }

    @Test func droppingOnTheTriggerCreatesNothing() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let trigger = m.flow.nodes[0].id
        _ = try #require(m.addNode(KindID.state, at: CanvasPoint(x: 400, y: 100)))
        m.beginConnection(from: m.flow.nodes[1].id, port: "next", at: CanvasPoint(x: 600, y: 130))
        #expect(!m.endConnection(at: CanvasPoint(x: 60, y: 60))) // over the trigger
        #expect(m.flow.nodes.count == 2)
        _ = trigger
    }

    @Test func pickingARuleEditsTheSelectedLinkAndDeleteRemovesIt() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        _ = try #require(m.addNode(KindID.state, at: CanvasPoint(x: 400, y: 100)))
        m.beginConnection(from: m.flow.nodes[0].id, port: "next", at: CanvasPoint(x: 220, y: 70))
        m.endConnection(at: CanvasPoint(x: 450, y: 120))
        let id = try #require(m.selectedLink)
        let rule = try #require(m.setRule(id, kind: "cond.risk"))
        #expect(m.links.links[0].rule?.id == rule)
        #expect(m.removeSelected())
        #expect(m.links.links.isEmpty)
        #expect(m.selectedLink == nil)
    }

    @Test func selectingABlockDeselectsTheLink() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let s = try #require(m.addNode(KindID.state, at: CanvasPoint(x: 400, y: 100)))
        m.selectedLink = "x"
        m.selection = s
        #expect(m.selectedLink == nil)
    }

    @Test func legacyPortWiresStillConnectCards() throws {
        let (m, _, url) = make(FlowBuilder.quietApprovals()); defer { removeFlowTestDir(url) }
        let cond = try #require(m.flow.nodes.first { $0.kind == "cond.risk" })
        #expect(m.links.cards.contains { $0.id == cond.id }) // branching shape stays a card
    }
```
(If `FlowBuilder.quietApprovals()` is not branching, build the branching flow inline as in `EngineTests.quiet()`.)

- [ ] **Step 8: Implement in `FlowEditorModel`.**

```swift
    /// The link whose picker is open, by `Link.id`. Mutually exclusive with `selection`.
    public var selectedLink: String? {
        didSet { if selectedLink != nil, selection != nil { selection = nil } }
    }
    public var links: FlowLinks { draft.links }
```
Change `selection` to `public var selection: UUID? { didSet { if selection != nil, selectedLink != nil { selectedLink = nil } } }`.

Replace `endConnection`:

```swift
    /// Finishes the drag. True when a link or wire was made; dropping anywhere else changes nothing.
    /// From a place, a drop on a state links to it, and a drop on empty canvas makes a new state
    /// there and links to that. From a rule card's port it makes a wire, as before.
    @discardableResult
    public func endConnection(at point: CanvasPoint) -> Bool {
        guard let wire = pending else { return false }
        pending = nil
        let target = CanvasGeometry.inputNode(at: point, in: draft.flow, catalog: draft.catalog, excluding: wire.from)
        guard draft.isPlace(wire.from), wire.port == "next" else {
            guard let target, draft.connect(from: wire.from, port: wire.port, to: target) else { return false }
            edited()
            return true
        }
        var end = target
        if end == nil, CanvasGeometry.isEmpty(at: point, in: draft.flow) {
            let corner = CanvasPoint(x: point.x - CanvasGeometry.nodeWidth / 2, y: point.y - CanvasGeometry.nodeHeight / 2)
            end = draft.addNode(KindID.state, at: CanvasPoint(x: max(0, corner.x), y: max(0, corner.y)))
            if let end { draft.setParam(end, "name", .string("New state")) }
        }
        guard let end else { return false }
        if draft.flow.node(end).flatMap({ draft.catalog[$0.kind] })?.category == .state {
            guard draft.addLink(from: wire.from, to: end) else { return false }
            selectedLink = Link(from: wire.from, port: "next", to: end, rule: nil).id
        } else if !draft.connect(from: wire.from, port: wire.port, to: end) {
            return false
        }
        edited()
        return true
    }
```
Note: a created state whose link then fails (it can't, `addLink` only fails for an existing pair, impossible for a new node) is fine.

Add:

```swift
    @discardableResult
    public func setRule(_ linkID: String, kind: String) -> UUID? {
        guard let id = draft.setRule(linkID, kind: kind) else { return nil }
        edited()
        return id
    }

    @discardableResult
    public func setTimer(_ linkID: String, seconds: Double = 300) -> Bool {
        guard draft.setTimer(linkID, seconds: seconds) else { return false }
        edited()
        return true
    }

    public func clearRule(_ linkID: String) { if draft.clearRule(linkID) { edited() } }

    @discardableResult
    public func removeLink(_ linkID: String) -> Bool {
        guard draft.removeLink(linkID) else { return false }
        if selectedLink == linkID { selectedLink = nil }
        edited()
        return true
    }
```
and make `removeSelected` start with `if let link = selectedLink { return removeLink(link) }`.

- [ ] **Step 9: Run the full suite and commit**

Run: `cd MacHost && swift test 2>&1 | tail -4` — expect all pass.

```bash
git add -A && git commit -m "Link operations on the draft and editor model"
```

---

### Task 3: Canvas, palette, chips and picker

**Files:**
- Create: `OnAirHost/Rules/NodeFieldsForm.swift`, `LinkChipView.swift`, `LinkPickerView.swift`
- Modify: `OnAirHost/Rules/FlowCanvasView.swift`, `FlowEditorView.swift`, `InspectorView.swift`

**Interfaces:**
- Consumes: everything produced in Task 2.
- This task has no unit tests (SwiftUI); it is verified by building and by the manual check in Step 6.

- [ ] **Step 1: Extract `NodeFieldsForm`.** Move `fieldRow`, `durationRow` and `pickAppName` from `InspectorView` into a new `struct NodeFieldsForm: View { @Bindable var model: FlowEditorModel; let node: Node; let kind: NodeKind }` whose body is `ForEach(Inspector.fields(for: kind), id: \.name) { fieldRow(node, $0, kind) }` inside a `VStack(alignment: .leading, spacing: 12)`. Move the code verbatim; `InspectorView` then uses `NodeFieldsForm(model: model, node: node, kind: kind)` in place of the `ForEach`. Behavior must not change.

- [ ] **Step 2: `LinkChipView.swift`**

```swift
import HostCore
import OnAirFlow
import SwiftUI

/// The pill on a link: the rule it carries, or "Choose…" when it has none. Clicking opens the picker.
struct LinkChipView: View {
    @Bindable var model: FlowEditorModel
    let link: Link

    var body: some View {
        let kind = link.rule.flatMap { model.draft.catalog[$0.kind] }
        let text = LinkCaption.text(for: link, in: model.flow, catalog: model.draft.catalog)
        let tint: Color? = kind?.tint.color ?? (link.port == "timeout" ? Tint.condition.color : nil)
        Button { model.selectedLink = link.id } label: {
            Text(tint == nil ? "＋ \(text)" : text)
                .font(.system(.caption, design: .rounded, weight: .semibold))
                .foregroundStyle(tint == nil ? Color.primary : .white)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(tint?.opacity(0.9) ?? Color.white.opacity(0.18), in: .capsule)
                .overlay(Capsule().strokeBorder(Color.white.opacity(model.selectedLink == link.id ? 1 : 0.4),
                                                style: StrokeStyle(lineWidth: model.selectedLink == link.id ? 2 : 1,
                                                                   dash: tint == nil ? [4, 3] : [])))
        }
        .buttonStyle(.plain)
        .popover(isPresented: Binding(
            get: { model.selectedLink == link.id },
            set: { if !$0, model.selectedLink == link.id { model.selectedLink = nil } }),
                 arrowEdge: .bottom) {
            LinkPickerView(model: model, linkID: link.id)
        }
        .accessibilityLabel("Link rule: \(text)")
    }
}
```

- [ ] **Step 3: `LinkPickerView.swift`**

```swift
import HostCore
import OnAirFlow
import SwiftUI

/// The list on a link: Conditions and Actions from the catalog, plus "Time passed…" for a state.
struct LinkPickerView: View {
    @Bindable var model: FlowEditorModel
    let linkID: String
    @State private var tab: Category = .condition

    private var link: Link? { model.links.links.first { $0.id == linkID } }

    var body: some View {
        if let link {
            VStack(alignment: .leading, spacing: 10) {
                header(link)
                Picker("", selection: $tab) {
                    Text("Conditions").tag(Category.condition)
                    Text("Actions").tag(Category.action)
                }
                .pickerStyle(.segmented).labelsHidden()
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        if tab == .condition, model.flow.node(link.from)?.kind == KindID.state { timeRow(link) }
                        ForEach(kinds(), id: \.id) { kind in row(kind, link) }
                    }
                }
                .frame(maxHeight: 220)
                settings(link)
                HStack {
                    Button("No rule") { model.clearRule(linkID) }.buttonStyle(.glass)
                    Spacer()
                    Button("Delete link", role: .destructive) { model.removeLink(linkID) }.buttonStyle(.glass)
                }
            }
            .padding(14).frame(width: 290)
            .onAppear { tab = link.rule.flatMap { model.draft.catalog[$0.kind]?.category } == .action ? .action : .condition }
        }
    }

    private func header(_ link: Link) -> some View {
        let from = name(link.from), to = name(link.to)
        return Text("LINK · \(from) → \(to)").font(.system(.caption, design: .rounded, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private func name(_ id: UUID) -> String {
        guard let node = model.flow.node(id), let kind = model.draft.catalog[node.kind] else { return "?" }
        return node.string("name") ?? kind.title
    }

    private func kinds() -> [NodeKind] {
        Palette.sections(for: model.flow.scope, catalog: model.draft.catalog)
            .filter { $0.category == tab }.flatMap(\.kinds)
    }

    private func row(_ kind: NodeKind, _ link: Link) -> some View {
        Button { model.setRule(linkID, kind: kind.id) } label: {
            HStack {
                Circle().fill(kind.tint.color).frame(width: 10, height: 10)
                Text(kind.title).font(.system(.callout, design: .rounded, weight: .medium))
                Spacer(minLength: 0)
                if link.rule?.kind == kind.id { Image(systemName: "checkmark") }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.1), in: .rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    private func timeRow(_ link: Link) -> some View {
        Button { model.setTimer(linkID) } label: {
            HStack {
                Circle().fill(Tint.condition.color).frame(width: 10, height: 10)
                Text("Time passed…").font(.system(.callout, design: .rounded, weight: .medium))
                Spacer(minLength: 0)
                if link.port == "timeout" { Image(systemName: "checkmark") }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.1), in: .rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func settings(_ link: Link) -> some View {
        if let rule = link.rule, let kind = model.draft.catalog[rule.kind] {
            if kind.risk == .risky {
                Label("Acts without asking you", systemImage: "exclamationmark.shield.fill")
                    .font(.caption).foregroundStyle(Tint.risky.color)
            }
            if !kind.params.isEmpty { Divider(); NodeFieldsForm(model: model, node: rule, kind: kind) }
            ForEach(Array(model.issues(for: rule.id).enumerated()), id: \.offset) { _, issue in
                Label(issue.message, systemImage: "exclamationmark.circle.fill").font(.caption).foregroundStyle(.red)
            }
        } else if link.port == "timeout", let after = model.flow.node(link.from)?.duration("after") {
            Divider()
            Stepper(value: Binding(
                get: { max(1, Int((after / 60).rounded())) },
                set: { model.setParam(link.from, "after", .duration(Double($0) * 60)) }), in: 1...1440) {
                Text("After \(max(1, Int((after / 60).rounded()))) min")
            }
        }
    }
}
```

- [ ] **Step 4: Rewrite `FlowCanvasView`** so that it:
  - computes `let projection = model.links` once per body, and draws, in this order: `grid`; `ForEach(projection.wires)` through the existing `edgeShape`; `ForEach(projection.links) { LinkView }`; `pendingShape`; `ForEach(projection.cards) { NodeCardView }`.
  - keeps `@State private var drag: NodeDrag?` (`struct NodeDrag { let id: UUID; var translation: CGSize }`) and a helper `shown(_ node: Node) -> Node` that returns the node moved by `drag.translation` when `drag?.id == node.id`. Cards receive `shown(node)`; links and wires read node positions through `shown` too, so they follow the block while it is dragged.
  - changes `Edge.wireID` to `"\(from.uuidString)/\(port)/\(to.uuidString)"` (fan-out can repeat a port).
  - removes the `.dropDestination` (the palette no longer drags).
  - pending wire from a place starts at `CanvasGeometry.linkStart(of:)`; from a card port, at `outputAnchor` as now.
  - defines `LinkView` (private struct in the same file): for a `Link`, builds `curve = CanvasGeometry.curve(from: linkStart(of: shown(from)), to: inputAnchor(of: shown(to)))`, draws `WireShape(curve:)` with `allowsHitTesting(false)` (accent and 3 pt when the link is lit: `model.highlight` contains `from`, `to` and the rule node if any; otherwise white 0.7, 2 pt; dashed when the link has no rule), and overlays `LinkChipView(model:link:)` with `.position(x: mid.x, y: mid.y)` where `mid = CanvasGeometry.midpoint(of: curve)`.

  `NodeCardView` changes:
  - takes `let onDrag: (CGSize) -> Void` and `let onDrop: (CGSize) -> Void`, drops its `@State dragStart`.
  - the body gesture becomes `DragGesture(minimumDistance: 4, coordinateSpace: .named(space))` with `.onChanged { if model.selection != node.id { model.selection = node.id }; onDrag($0.translation) }` and `.onEnded { onDrop($0.translation) }`.
  - for a place (`model.draft.isPlace(node.id)`) it draws a single link handle (a 16 pt circle with the kind's tint border) at the right edge, vertically centred, instead of per-port handles. Its drag calls `model.beginConnection(from: node.id, port: "next", at:)`, `dragConnection`, `endConnection` exactly as the port handles do now, and has the accessibility label `Drag to another block to link`.
  - non-place cards keep `portHandle` unchanged.

  The canvas passes `onDrag: { drag = NodeDrag(id: node.id, translation: $0) }` and `onDrop: { t in drag = nil; if let n = model.flow.node(node.id) { model.moveNode(node.id, to: CanvasPoint(x: n.x + t.width, y: n.y + t.height)) } }`. The model is therefore touched once per drag, on release, where `moveNode` clamps and snaps.

- [ ] **Step 5: `FlowEditorView`.** In `palette`, list only the states section: `Palette.sections(...).filter { $0.category == .state }`, titled by `SectionTitle`; add under it a caption `Text("Drag from the dot on a block to another block to link them. Click the link to pick a condition or action.").font(.caption).foregroundStyle(.secondary)`. Leave the toolbar, dry run and conditional inspector as they are (the inspector shows only for a selected card, which are now places and uncollapsed rule nodes).

- [ ] **Step 6: Build, test and check by hand**

```bash
cd "/Users/alannguyen/Documents/Alan's Project/watchClaw/.claude/worktrees/mac-app/Apps" && xcodegen generate && xcodebuild -project OnAir.xcodeproj -scheme OnAirMac -destination 'platform=macOS' -derivedDataPath /private/tmp/claude-501/onair-dd build 2>&1 | tail -5
cd ../MacHost && swift test 2>&1 | tail -3
open /private/tmp/claude-501/onair-dd/Build/Products/Debug/OnAir.app
```
Manual checklist (computer-use, bundle id `com.alannguyen.onair.host`; "New rule" is a menu button, click it in the foreground): (1) clicking "State" in the palette adds a block; (2) dragging a block moves it without stutter and its links follow; (3) drag from the trigger's dot to a state: a dashed link appears and the picker opens; (4) pick "Risk is" then an action on another link; chips update; (5) drag a link to empty canvas: a "New state" appears; (6) select a link, press Delete: it goes; (7) open an AI-made or older rule: it shows blocks with yes/no ports, as before; (8) Dry run lights the links it passed.

- [ ] **Step 7: Commit**

```bash
git add -A && git commit -m "Link-based canvas: places, draggable links, chips and the rule picker"
```
