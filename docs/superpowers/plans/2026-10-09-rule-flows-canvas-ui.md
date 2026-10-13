# Rule Flows Canvas UI Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A "Rules" pane in the Mac host app: a list of flows, a glassy node-graph canvas editor with a palette and an inspector, dry run on recent in-memory events, and enable-with-confirm for risky flows.

**Architecture:** Everything testable is pure or observable and lives outside SwiftUI: geometry, palette, inspector description and the editing operations go in `OnAirFlow` (Foundation only); the list, editor and dry-run models go in `HostCore` (`@MainActor @Observable`). The SwiftUI views in `OnAirHost` only draw those models and forward gestures. Flows keep being saved through the existing `FlowStore`, so the trust rules (save always demotes to draft; only `enable` enables) hold without new code paths.

**Tech Stack:** Swift 6.2, macOS 26, SwiftPM, Swift Testing, SwiftUI with the Cloudy-sky `glassEffect`, XcodeGen for the app target.

**Spec:** `docs/superpowers/specs/2026-10-09-rule-flows-design.md` (section "Canvas UI", "Dry run", "Enable"). Plan 1 (engine) is done: `docs/superpowers/plans/2026-10-09-rule-flows-engine.md`. Mockups: Brilliant canvas "OnAir — Flight UI redesign", artboards "Rules · Editor", "Rules · List", "Rules · Framework".

## Global Constraints

- Swift 6.2, `platforms: [.macOS(.v26)]`. `OnAirFlow` imports Foundation only: no SwiftUI, AppKit, Observation, or HostCore.
- Only the Mac UI creates, edits or enables flows. No new protocol message, socket command or CLI verb may touch `FlowStore`.
- `FlowStore.save` always stores a draft. Editing an enabled flow therefore turns it off until it is enabled again (spec: "Editing an enabled flow returns it to draft until re-enabled"). The editor must say so before the user saves.
- A flow with risky nodes (`action.autoAllow`, `action.autoDeny`) is enabled only after an explicit confirm button on the Mac that lists what the flow can do.
- Dry run replays events already held in memory through `Engine.run(..., state: nil)`. It performs no actions and never reads the notification database. Traces hold node ids and ports only.
- Notification text and sender names are never written to `flows.json`, logs or the trace. Dry-run rows may show an item's app and title on screen only.
- Colors by category, exact: trigger dark blue `Color(red: 0.12, green: 0.2, blue: 0.31)`, condition amber `Color(red: 0.93, green: 0.62, blue: 0.13)`, state blue `Color(red: 0.24, green: 0.5, blue: 0.92)`, action green `Color(red: 0.2, green: 0.7, blue: 0.45)`, risky red `Color(red: 0.86, green: 0.27, blue: 0.27)`.
- UI is glassy like the rest of the Mac app: `GlassCard`, `.skyGlass(in:)`, `.buttonStyle(.glass)`, fonts `.system(.body, design: .rounded, weight: .medium)`.
- Tests use Swift Testing (`import Testing`, `@testable import`), `@MainActor struct …Tests` where main-actor types are involved, and scratch files from `flowTestURL()` + `removeFlowTestDir(_:)`. Tests never read the real notification database or open System Settings.
- Baseline before this plan: `swift test` in `MacHost` = 421 tests in 57 suites, all passing. Every task ends with the full suite green.
- Commit messages carry no attribution line.

## Review Focus

Inputs and conditions the spec implies but the task tests would not otherwise reach. Each line is pinned by a test in the task named in brackets.

1. **Deleting the trigger.** A flow with no start block can never run and cannot be repaired from a palette that has no trigger. `removeNode` refuses the trigger. [Task 4]
2. **Connecting into the wrong place.** Dropping a wire on a trigger, on "Any state", on its own source, or on empty canvas must do nothing and leave the old edge in place. [Task 4, Task 8]
3. **Re-wiring a port.** A port has at most one edge (the validator rejects `duplicatePort`). Connecting an already-wired port replaces the edge instead of creating an invalid flow. [Task 4]
4. **Deleting a block that has wires.** Its edges go with it, so the flow never has a dangling edge. [Task 4]
5. **Dry run on a broken or empty situation.** An invalid flow must not run; no recent items must say so instead of showing "0 matched" as if it were a result. [Task 6]
6. **Editing an enabled flow.** The user is told before saving that the rule turns off, and the list shows it as a draft afterwards. [Task 8]
7. **Enable without confirm.** A risky flow must come back as `needsConfirmation` with the risky blocks listed; the store must still be draft. [Task 7]
8. **Reordering at the ends.** Moving the first rule up or the last down is a no-op, and reordering touches only the rules of that scope. [Task 5, Task 7]

## Rulings

Decisions the spec leaves open, and everything deliberately left out. Executors do not reopen these.

| # | Ruling | Reason / cost if wrong |
|---|---|---|
| R1 | Scope (feed or approvals) is chosen when the rule is created and cannot change. | A scope change would invalidate most nodes. Cost: delete and recreate. |
| R2 | The palette lists conditions, states and actions only. The trigger is seeded when a rule is created. | The validator allows exactly one trigger; a palette entry that always fails is noise. |
| R3 | Blocks are added by clicking a palette entry (placed by `CanvasGeometry.freeSpot`), not by drag from the palette. | Click-to-add is testable; a drag source needs UI-only code. Cost: one extra drag to place. |
| R4 | Connections are made by dragging from an output port to a block. They are removed with the "Disconnect" buttons in the inspector, not by hit-testing curves. | Curve hit-testing is UI-only and fiddly. |
| R5 | A new rule exists only in the editor until the first Save. | Avoids half-made drafts in the list. |
| R6 | "Create with AI" is not in this plan's UI. Plan 3 adds the button. | Spec delivery order. |
| R7 | A feed dry run replays the feed's current items, which are already post-rule: items an enabled rule muted are gone and pinned items already carry the pinned bucket. | `FeedEngine.ranked` holds post-rule items. Documented in the panel footnote. |
| R8 | Past approvals carry no recorded risk, so an approval dry run uses one what-if sample per risk level (and an optional app name). | Honest about what is known. |
| R9 | Stateful flows are not simulated across steps. A row that ends in a state shows "Moves to state X". | The timer service that calls `Engine.advance` is not built yet. |
| R10 | Enabled rules are ordered per scope by (priority, name). Reordering rewrites priorities `0…n-1` of that scope's enabled rules only. A rule enabled later keeps its own priority; ties sort by name. | Matches `FlowStore.enabled`. |
| R11 | Duplicating a flow is not included. | YAGNI for v1. |

Carried over from plan 1 and still deferred (not this plan): `Outcome.failed` and the "N enabled rules skipped" problem-log message; an "answered by rule" activity record; a state-only feed match shadowing lower-priority flows; the timer service that calls `Engine.advance`; asynchronous state-file writes; validator reporting of duplicate node ids; recursion depth in the cycle check; the `Catalog.init` trap on duplicate ids; demote-on-load for a hand-edited `flows.json`; documenting that approval app matching is by display name only; the deferred node kinds (device role, route to watch or iPhone, Mac action).

## File Structure

| Path | Action | Responsibility |
|---|---|---|
| `MacHost/Sources/HostCore/MainWindowRules.swift` | Modify | Add the `.rules` pane |
| `MacHost/Tests/HostCoreTests/MainWindowRulesTests.swift` | Modify | Pane list expectation |
| `MacHost/Sources/OnAirFlow/Canvas/CanvasGeometry.swift` | Create | Pure canvas math: snapping, anchors, hit-tests, curves, free spot |
| `MacHost/Sources/OnAirFlow/Canvas/Presentation.swift` | Create | `Tint`, palette sections |
| `MacHost/Sources/OnAirFlow/Canvas/Inspector.swift` | Create | Inspector fields, labels, defaults, summaries, action text |
| `MacHost/Sources/OnAirFlow/Canvas/IssueMessages.swift` | Create | `FlowIssue.node` and `FlowIssue.message` |
| `MacHost/Sources/OnAirFlow/Editing/FlowDraft.swift` | Create | Value-type editing operations on a flow |
| `MacHost/Tests/OnAirFlowTests/CanvasGeometryTests.swift` | Create | Geometry tests |
| `MacHost/Tests/OnAirFlowTests/PresentationTests.swift` | Create | Tint, palette, inspector, messages tests |
| `MacHost/Tests/OnAirFlowTests/FlowDraftTests.swift` | Create | Editing tests |
| `MacHost/Sources/HostCore/Flows/FlowStore.swift` | Modify | `setPriorities` |
| `MacHost/Tests/HostCoreTests/FlowStoreTests.swift` | Modify | `setPriorities` tests |
| `MacHost/Sources/HostCore/Flows/DryRun.swift` | Create | Samples, rows, result, `DryRun.run` |
| `MacHost/Sources/HostCore/Feed/FeedEngine.swift` | Modify | `recentSamples(limit:)` |
| `MacHost/Tests/HostCoreTests/DryRunTests.swift` | Create | Dry run tests |
| `MacHost/Tests/HostCoreTests/FeedFlowTests.swift` | Modify | `recentSamples` test |
| `MacHost/Sources/HostCore/Flows/FlowListModel.swift` | Create | List rows, enable/disable/delete/reorder/new |
| `MacHost/Tests/HostCoreTests/FlowListModelTests.swift` | Create | List model tests |
| `MacHost/Sources/HostCore/Flows/FlowEditorModel.swift` | Create | Editor state: selection, wiring, save, dry run |
| `MacHost/Tests/HostCoreTests/FlowEditorModelTests.swift` | Create | Editor model tests |
| `Apps/project.yml` | Modify | Link the `OnAirFlow` product into `OnAirMac` |
| `MacHost/Sources/OnAirHost/Rules/RuleTint.swift` | Create | `Tint` → `Color` |
| `MacHost/Sources/OnAirHost/Rules/RulesView.swift` | Create | The list pane and the enable-confirm sheet |
| `MacHost/Sources/OnAirHost/Rules/FlowEditorView.swift` | Create | Toolbar, palette, three-column layout |
| `MacHost/Sources/OnAirHost/Rules/FlowCanvasView.swift` | Create | Canvas, edges, node cards, ports |
| `MacHost/Sources/OnAirHost/Rules/InspectorView.swift` | Create | Field controls for the selected block |
| `MacHost/Sources/OnAirHost/Rules/DryRunPanel.swift` | Create | Dry-run results and trace selection |
| `MacHost/Sources/OnAirHost/MainWindow.swift` | Modify | `.rules` case in `detail` |

---

### Task 1: The Rules pane

**Files:**
- Modify: `MacHost/Sources/HostCore/MainWindowRules.swift`
- Modify: `MacHost/Tests/HostCoreTests/MainWindowRulesTests.swift:62`
- Modify: `MacHost/Sources/OnAirHost/MainWindow.swift:134-141`

**Interfaces:**
- Produces: `MainWindowPane.rules` (title "Rules", symbol `point.3.connected.trianglepath.dotted`), placed between `.activity` and `.preferences`.

- [ ] **Step 1: Update the test first**

In `MainWindowRulesTests.swift`, change the `allCases` assertion in `commandCommaSelectsPreferences` to:

```swift
        #expect(MainWindowPane.allCases == [.approvals, .devices, .activity, .rules, .preferences])
```

Add a new test below it:

```swift
    @Test func rulesPaneHasATitleAndSymbol() {
        #expect(MainWindowPane.rules.title == "Rules")
        #expect(MainWindowPane.rules.symbol == "point.3.connected.trianglepath.dotted")
        #expect(MainWindowPane.rules.keyEquivalent == nil)
    }
```

- [ ] **Step 2: Run to verify it fails**

Run: `cd MacHost && swift test --filter MainWindowRulesTests 2>&1 | tail -15`
Expected: compile error "type 'MainWindowPane' has no member 'rules'".

- [ ] **Step 3: Add the case**

In `MainWindowRules.swift` change `case approvals, devices, activity, preferences` to `case approvals, devices, activity, rules, preferences`, add `case .rules: "Rules"` to `title` (between `.activity` and `.preferences`) and `case .rules: "point.3.connected.trianglepath.dotted"` to `symbol`.

In `OnAirHost/MainWindow.swift`, in the `detail` switch add, between `.activity` and `.preferences`:

```swift
        case .rules: Text("Rules")
```

(a placeholder; Task 9 replaces it).

- [ ] **Step 4: Run to verify it passes**

Run: `cd MacHost && swift test 2>&1 | tail -5`
Expected: all tests pass (422 tests).

- [ ] **Step 5: Commit**

```bash
git add MacHost/Sources/HostCore/MainWindowRules.swift MacHost/Tests/HostCoreTests/MainWindowRulesTests.swift MacHost/Sources/OnAirHost/MainWindow.swift
git commit -m "Add the Rules pane to the Mac main window sidebar"
```

---

### Task 2: Canvas geometry

**Files:**
- Create: `MacHost/Sources/OnAirFlow/Canvas/CanvasGeometry.swift`
- Test: `MacHost/Tests/OnAirFlowTests/CanvasGeometryTests.swift`

**Interfaces:**
- Consumes: `Flow`, `Node`, `NodeKind`, `Catalog`, `Category`, `KindID`.
- Produces:
  - `CanvasPoint(x: Double, y: Double)` — `Equatable, Sendable`.
  - `CanvasCurve(start, control1, control2, end: CanvasPoint)`.
  - `CanvasGeometry.nodeWidth` 176, `.nodeHeight` 60, `.grid` 20.
  - `snapped(_ value: Double) -> Double`, `snapped(_ p: CanvasPoint) -> CanvasPoint`.
  - `inputAnchor(of node: Node) -> CanvasPoint`.
  - `outputAnchor(of node: Node, port: String, kind: NodeKind) -> CanvasPoint?`.
  - `acceptsInput(_ kind: NodeKind) -> Bool`.
  - `inputNode(at p: CanvasPoint, in flow: Flow, catalog: Catalog, excluding: UUID?) -> UUID?`.
  - `curve(from: CanvasPoint, to: CanvasPoint) -> CanvasCurve`.
  - `freeSpot(in flow: Flow) -> CanvasPoint`.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import OnAirFlow

struct CanvasGeometryTests {
    let catalog = Catalog.v1

    @Test func snapsToTheGrid() {
        #expect(CanvasGeometry.snapped(29) == 20)
        #expect(CanvasGeometry.snapped(31) == 40)
        #expect(CanvasGeometry.snapped(-9) == 0)
        #expect(CanvasGeometry.snapped(CanvasPoint(x: 51, y: 69)) == CanvasPoint(x: 60, y: 60))
    }

    @Test func inputAnchorIsTheLeftMiddle() {
        let node = Node(kind: "cond.app", x: 100, y: 200)
        #expect(CanvasGeometry.inputAnchor(of: node) == CanvasPoint(x: 100, y: 230))
    }

    @Test func outputPortsSpreadDownTheRightEdge() throws {
        let node = Node(kind: "cond.risk", x: 0, y: 0)
        let kind = try #require(catalog["cond.risk"])
        #expect(CanvasGeometry.outputAnchor(of: node, port: "yes", kind: kind) == CanvasPoint(x: 176, y: 20))
        #expect(CanvasGeometry.outputAnchor(of: node, port: "no", kind: kind) == CanvasPoint(x: 176, y: 40))
        #expect(CanvasGeometry.outputAnchor(of: node, port: "maybe", kind: kind) == nil)
    }

    @Test func aSinglePortSitsInTheMiddle() throws {
        let node = Node(kind: "action.pin", x: 20, y: 40)
        let kind = try #require(catalog["action.pin"])
        #expect(CanvasGeometry.outputAnchor(of: node, port: "next", kind: kind) == CanvasPoint(x: 196, y: 70))
    }

    @Test func triggersAndAnyStateTakeNoInput() throws {
        #expect(!CanvasGeometry.acceptsInput(try #require(catalog["trigger.notification"])))
        #expect(!CanvasGeometry.acceptsInput(try #require(catalog[KindID.any])))
        #expect(CanvasGeometry.acceptsInput(try #require(catalog[KindID.state])))
        #expect(CanvasGeometry.acceptsInput(try #require(catalog["cond.app"])))
        #expect(CanvasGeometry.acceptsInput(try #require(catalog["action.mute"])))
    }

    @Test func inputNodeFindsTheTopmostBlockUnderThePoint() {
        let trigger = Node(kind: "trigger.notification", x: 0, y: 0)
        let below = Node(kind: "action.mute", x: 200, y: 0)
        let above = Node(kind: "action.pin", x: 220, y: 10) // drawn later, so on top
        let flow = Flow(name: "t", scope: .feed, nodes: [trigger, below, above])
        #expect(CanvasGeometry.inputNode(at: CanvasPoint(x: 230, y: 30), in: flow, catalog: catalog, excluding: nil) == above.id)
        #expect(CanvasGeometry.inputNode(at: CanvasPoint(x: 205, y: 5), in: flow, catalog: catalog, excluding: nil) == below.id)
    }

    @Test func inputNodeSkipsTriggersTheExcludedNodeAndEmptyCanvas() {
        let trigger = Node(kind: "trigger.notification", x: 0, y: 0)
        let mute = Node(kind: "action.mute", x: 200, y: 0)
        let flow = Flow(name: "t", scope: .feed, nodes: [trigger, mute])
        #expect(CanvasGeometry.inputNode(at: CanvasPoint(x: 10, y: 10), in: flow, catalog: catalog, excluding: nil) == nil) // trigger
        #expect(CanvasGeometry.inputNode(at: CanvasPoint(x: 210, y: 10), in: flow, catalog: catalog, excluding: mute.id) == nil)
        #expect(CanvasGeometry.inputNode(at: CanvasPoint(x: 600, y: 600), in: flow, catalog: catalog, excluding: nil) == nil)
    }

    @Test func curveBendsByHalfTheDistanceButNeverLessThanForty() {
        let far = CanvasGeometry.curve(from: CanvasPoint(x: 0, y: 0), to: CanvasPoint(x: 400, y: 100))
        #expect(far.control1 == CanvasPoint(x: 200, y: 0))
        #expect(far.control2 == CanvasPoint(x: 200, y: 100))
        let near = CanvasGeometry.curve(from: CanvasPoint(x: 0, y: 0), to: CanvasPoint(x: 10, y: 0))
        #expect(near.control1 == CanvasPoint(x: 40, y: 0))
        #expect(near.control2 == CanvasPoint(x: -30, y: 0))
    }

    @Test func freeSpotStartsAtTheCornerThenGoesRightOfTheRightmostBlock() {
        #expect(CanvasGeometry.freeSpot(in: Flow(name: "t", scope: .feed)) == CanvasPoint(x: 40, y: 40))
        let nodes = [Node(kind: "trigger.notification", x: 40, y: 40), Node(kind: "action.mute", x: 300, y: 80)]
        #expect(CanvasGeometry.freeSpot(in: Flow(name: "t", scope: .feed, nodes: nodes)) == CanvasPoint(x: 536, y: 80))
    }
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `cd MacHost && swift test --filter CanvasGeometryTests 2>&1 | tail -10`
Expected: compile error "cannot find 'CanvasGeometry' in scope".

- [ ] **Step 3: Implement**

```swift
import Foundation

public struct CanvasPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

/// A cubic Bézier between two ports.
public struct CanvasCurve: Equatable, Sendable {
    public var start: CanvasPoint
    public var control1: CanvasPoint
    public var control2: CanvasPoint
    public var end: CanvasPoint
}

/// The canvas's pure math. Blocks are `nodeWidth` × `nodeHeight` rectangles whose top-left corner
/// is the node's `x`/`y`. Input is on the left edge, outputs are spread down the right edge.
public enum CanvasGeometry {
    public static let nodeWidth = 176.0
    public static let nodeHeight = 60.0
    public static let grid = 20.0

    public static func snapped(_ value: Double) -> Double {
        let result = (value / grid).rounded() * grid
        return result == 0 ? 0 : result // no negative zero
    }

    public static func snapped(_ p: CanvasPoint) -> CanvasPoint {
        CanvasPoint(x: snapped(p.x), y: snapped(p.y))
    }

    public static func inputAnchor(of node: Node) -> CanvasPoint {
        CanvasPoint(x: node.x, y: node.y + nodeHeight / 2)
    }

    /// Nil when `kind` has no such port.
    public static func outputAnchor(of node: Node, port: String, kind: NodeKind) -> CanvasPoint? {
        guard let index = kind.ports.firstIndex(of: port) else { return nil }
        let y = node.y + nodeHeight * Double(index + 1) / Double(kind.ports.count + 1)
        return CanvasPoint(x: node.x + nodeWidth, y: y)
    }

    /// Triggers start a flow and "any state" is a source only, so nothing may lead into them.
    public static func acceptsInput(_ kind: NodeKind) -> Bool {
        kind.category != .trigger && kind.id != KindID.any
    }

    /// The block under `p` that a wire may end on. Later nodes draw on top, so they win.
    public static func inputNode(at p: CanvasPoint, in flow: Flow, catalog: Catalog, excluding: UUID?) -> UUID? {
        flow.nodes.last { node in
            guard node.id != excluding, let kind = catalog[node.kind], acceptsInput(kind) else { return false }
            return p.x >= node.x && p.x <= node.x + nodeWidth && p.y >= node.y && p.y <= node.y + nodeHeight
        }?.id
    }

    public static func curve(from a: CanvasPoint, to b: CanvasPoint) -> CanvasCurve {
        let offset = max(40, abs(b.x - a.x) / 2)
        return CanvasCurve(start: a, control1: CanvasPoint(x: a.x + offset, y: a.y),
                           control2: CanvasPoint(x: b.x - offset, y: b.y), end: b)
    }

    /// Where a new block goes: the corner for the first one, otherwise right of the rightmost block.
    public static func freeSpot(in flow: Flow) -> CanvasPoint {
        guard let rightmost = flow.nodes.max(by: { $0.x < $1.x }) else { return CanvasPoint(x: 40, y: 40) }
        return CanvasPoint(x: rightmost.x + nodeWidth + 60, y: rightmost.y)
    }
}
```

- [ ] **Step 4: Run to verify it passes**

Run: `cd MacHost && swift test --filter CanvasGeometryTests 2>&1 | tail -5`
Expected: PASS, 9 tests.

- [ ] **Step 5: Full suite, then commit**

Run: `cd MacHost && swift test 2>&1 | tail -3` — all pass.

```bash
git add MacHost/Sources/OnAirFlow/Canvas/CanvasGeometry.swift MacHost/Tests/OnAirFlowTests/CanvasGeometryTests.swift
git commit -m "Add pure canvas geometry for the rule editor"
```

---

### Task 3: Palette, inspector description and issue messages

**Files:**
- Create: `MacHost/Sources/OnAirFlow/Canvas/Presentation.swift`
- Create: `MacHost/Sources/OnAirFlow/Canvas/Inspector.swift`
- Create: `MacHost/Sources/OnAirFlow/Canvas/IssueMessages.swift`
- Test: `MacHost/Tests/OnAirFlowTests/PresentationTests.swift`

**Interfaces:**
- Consumes: `Catalog`, `NodeKind`, `ParamSpec`, `Param`, `ActionInvocation`, `FlowIssue`, `Category`.
- Produces:
  - `Tint` (`trigger, condition, state, action, risky`) and `NodeKind.tint`.
  - `PaletteSection(category: Category, title: String, kinds: [NodeKind])` and `Palette.sections(for scope: Flow.Scope, catalog: Catalog) -> [PaletteSection]`.
  - `InspectorField(name, label, control, required)` with `InspectorField.Control` = `.text`, `.number(ClosedRange<Int>?)`, `.toggle`, `.picker([String])`, `.tags`, `.duration`.
  - `Inspector.fields(for kind: NodeKind) -> [InspectorField]`, `Inspector.label(_ name: String) -> String`, `Inspector.defaultValue(for spec: ParamSpec) -> Param?`, `Inspector.summary(for node: Node, kind: NodeKind) -> String`, `Inspector.describe(_ action: ActionInvocation, catalog: Catalog) -> String`.
  - `FlowIssue.node: UUID?` and `FlowIssue.message: String`.

- [ ] **Step 1: Write the failing tests**

```swift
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
        #expect(time.map(\.label) == ["From", "To"])
        #expect(time.allSatisfy { $0.control == .number(0...23) && $0.required })

        let risk = Inspector.fields(for: try #require(catalog["cond.risk"]))
        #expect(risk.first?.control == .picker(["low", "medium", "high"]))

        let words = Inspector.fields(for: try #require(catalog["cond.keyword"]))
        #expect(words.first?.control == .tags)

        let state = Inspector.fields(for: try #require(catalog[KindID.state]))
        #expect(state.map(\.control) == [.text, .duration])
        #expect(state.map(\.required) == [true, false])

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
        #expect(Inspector.summary(for: time, kind: try #require(catalog["cond.time"])) == "From: 22 · To: 7")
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
            (.duplicatePort(node: n, port: "yes"), "“yes” leads to more than one block", n),
            (.edgeIntoAny(node: n), "Nothing can lead into Any state", n),
            (.danglingEdge(from: n, to: m), "A connection points at a missing block", nil),
        ]
        for (issue, message, node) in cases {
            #expect(issue.message == message)
            #expect(issue.node == node)
        }
    }
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `cd MacHost && swift test --filter PresentationTests 2>&1 | tail -10`
Expected: compile errors for `Palette`, `Inspector`, `Tint`.

- [ ] **Step 3: Implement `Presentation.swift`**

```swift
import Foundation

/// The color family of a block. The UI maps each to a color; `risky` marks blocks that can act
/// without asking.
public enum Tint: Equatable, Sendable { case trigger, condition, state, action, risky }

extension NodeKind {
    public var tint: Tint {
        if risk == .risky { return .risky }
        switch category {
        case .trigger: return .trigger
        case .condition: return .condition
        case .state: return .state
        case .action: return .action
        }
    }
}

public struct PaletteSection: Equatable, Sendable {
    public let category: Category
    public let title: String
    public let kinds: [NodeKind]
}

public enum Palette {
    /// What the user can add to a flow of `scope`. The trigger is not listed: it is made with the
    /// flow and a flow has exactly one. Safe kinds come before risky ones.
    public static func sections(for scope: Flow.Scope, catalog: Catalog) -> [PaletteSection] {
        let order: [(Category, String)] = [(.condition, "Conditions"), (.state, "States"), (.action, "Actions")]
        return order.compactMap { category, title in
            let kinds = catalog.kinds.filter { $0.category == category && $0.scopes.contains(scope) }
            guard !kinds.isEmpty else { return nil }
            let sorted = kinds.filter { $0.risk == .safe } + kinds.filter { $0.risk == .risky }
            return PaletteSection(category: category, title: title, kinds: sorted)
        }
    }
}
```

- [ ] **Step 4: Implement `Inspector.swift`**

```swift
import Foundation

/// One editable setting of a block, derived from the kind's `ParamSpec`.
public struct InspectorField: Equatable, Sendable {
    public enum Control: Equatable, Sendable {
        case text
        case number(ClosedRange<Int>?)
        case toggle
        case picker([String])
        case tags
        case duration
    }

    public let name: String
    public let label: String
    public let control: Control
    public let required: Bool
}

/// Describes blocks for people. The same schema drives the form, the card summary and the
/// dry-run text, so a new node kind needs no UI code.
public enum Inspector {
    public static func fields(for kind: NodeKind) -> [InspectorField] {
        kind.params.map { spec in
            let control: InspectorField.Control = switch spec.type {
            case .string: .text
            case .int: .number(spec.range)
            case .bool: .toggle
            case .choice: .picker(spec.choices)
            case .list: .tags
            case .duration: .duration
            }
            return InspectorField(name: spec.name, label: label(spec.name), control: control, required: spec.required)
        }
    }

    /// "atMost" → "At most".
    public static func label(_ name: String) -> String {
        var words = ""
        for ch in name {
            if ch.isUppercase, !words.isEmpty { words += " " }
            words += ch.lowercased()
        }
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// What a freshly added block starts with, so it is usable at once where a sensible value
    /// exists. Free text and word lists have none, so the block shows "required" until filled in.
    public static func defaultValue(for spec: ParamSpec) -> Param? {
        switch spec.type {
        case .choice: spec.choices.first.map(Param.choice)
        case .bool: .bool(false)
        case .int: .int(spec.range?.lowerBound ?? 0)
        case .duration: .duration(60)
        case .string, .list: nil
        }
    }

    /// "From: 22 · To: 7": the block's settings on one line. Empty when it has none.
    public static func summary(for node: Node, kind: NodeKind) -> String {
        kind.params.compactMap { spec in
            node.params[spec.name].map { "\(label(spec.name)): \(format($0))" }
        }.joined(separator: " · ")
    }

    /// "Set urgency · Level: urgent": an action as the dry run and the enable sheet show it.
    public static func describe(_ action: ActionInvocation, catalog: Catalog) -> String {
        guard let kind = catalog[action.kind] else { return action.kind }
        let detail = summary(for: Node(kind: action.kind, params: action.params), kind: kind)
        return detail.isEmpty ? kind.title : "\(kind.title) · \(detail)"
    }

    private static func format(_ value: Param) -> String {
        switch value {
        case .string(let s), .choice(let s): s
        case .int(let i): "\(i)"
        case .bool(let b): b ? "yes" : "no"
        case .list(let l): l.joined(separator: ", ")
        case .duration(let d): d >= 60 ? "\(Int(d / 60)) min" : "\(Int(d)) s"
        }
    }
}
```

- [ ] **Step 5: Implement `IssueMessages.swift`**

```swift
import Foundation

extension FlowIssue {
    /// The block this issue is about, when it is about one.
    public var node: UUID? {
        switch self {
        case .unknownKind(let n, _), .wrongScope(let n), .unknownParam(let n, _), .badParam(let n, _),
             .missingParam(let n, _), .unknownPort(let n, _), .duplicatePort(let n, _), .edgeIntoAny(let n),
             .unreachable(let n):
            n
        case .noTrigger, .multipleTriggers, .danglingEdge, .cycle:
            nil
        }
    }

    /// Plain words for the person editing the flow.
    public var message: String {
        switch self {
        case .noTrigger: "Add a starting block"
        case .multipleTriggers: "Only one starting block is allowed"
        case .cycle: "The rule loops back on itself"
        case .unreachable: "Not connected to the start"
        case .missingParam(_, let name): "“\(Inspector.label(name))” is required"
        case .badParam(_, let name): "“\(Inspector.label(name))” has a value that isn't allowed"
        case .unknownParam(_, let name): "Unknown setting “\(Inspector.label(name))”"
        case .unknownKind: "This block isn't supported"
        case .wrongScope: "This block can't be used in this kind of rule"
        case .unknownPort(_, let port): "This block has no “\(port)” output"
        case .duplicatePort(_, let port): "“\(port)” leads to more than one block"
        case .edgeIntoAny: "Nothing can lead into Any state"
        case .danglingEdge: "A connection points at a missing block"
        }
    }
}
```

- [ ] **Step 6: Run to verify it passes**

Run: `cd MacHost && swift test --filter PresentationTests 2>&1 | tail -8`
Expected: PASS, 10 tests.

- [ ] **Step 7: Full suite, then commit**

Run: `cd MacHost && swift test 2>&1 | tail -3` — all pass.

```bash
git add MacHost/Sources/OnAirFlow/Canvas MacHost/Tests/OnAirFlowTests/PresentationTests.swift
git commit -m "Describe blocks for the editor: tint, palette, inspector fields, issue messages"
```

---

### Task 4: FlowDraft — editing operations

**Files:**
- Create: `MacHost/Sources/OnAirFlow/Editing/FlowDraft.swift`
- Test: `MacHost/Tests/OnAirFlowTests/FlowDraftTests.swift`

**Interfaces:**
- Consumes: Task 2 `CanvasGeometry`, `CanvasPoint`; Task 3 `Inspector.defaultValue(for:)`, `FlowIssue.node`; `FlowValidator`, `ValidationReport`.
- Produces `FlowDraft` (value type, `Equatable` comparing only `flow`):
  - `init(flow: Flow, catalog: Catalog = .v1)`, `static func blank(scope: Flow.Scope, name: String, catalog: Catalog = .v1) -> FlowDraft`.
  - `public private(set) var flow: Flow`, `public let catalog: Catalog`.
  - `@discardableResult mutating func addNode(_ kindID: String, at: CanvasPoint) -> UUID?`.
  - `mutating func moveNode(_ id: UUID, to: CanvasPoint)`.
  - `@discardableResult mutating func removeNode(_ id: UUID) -> Bool`.
  - `@discardableResult mutating func connect(from: UUID, port: String, to: UUID) -> Bool`.
  - `mutating func disconnect(from: UUID, port: String)`.
  - `mutating func setParam(_ node: UUID, _ name: String, _ value: Param?)`.
  - `mutating func rename(_ name: String)`.
  - `var report: ValidationReport`, `func issues(for node: UUID) -> [FlowIssue]`.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import OnAirFlow

struct FlowDraftTests {
    func blankApproval() -> FlowDraft { FlowDraft.blank(scope: .approval, name: "Quiet") }

    // MARK: creation

    @Test func blankFlowStartsWithItsScopesTrigger() {
        let approval = blankApproval()
        #expect(approval.flow.status == .draft)
        #expect(approval.flow.nodes.map(\.kind) == ["trigger.approval"])
        #expect(approval.flow.nodes.first.map { CanvasPoint(x: $0.x, y: $0.y) } == CanvasPoint(x: 40, y: 40))
        #expect(FlowDraft.blank(scope: .feed, name: "x").flow.nodes.map(\.kind) == ["trigger.notification"])
    }

    @Test func aBlankFlowHasNothingToCompleteButStillValidates() {
        #expect(blankApproval().report.isValid)
    }

    // MARK: adding

    @Test func addNodeSnapsAndSeedsRequiredDefaults() throws {
        var d = blankApproval()
        let id = try #require(d.addNode("cond.risk", at: CanvasPoint(x: 289, y: 51)))
        let node = try #require(d.flow.node(id))
        #expect((node.x, node.y) == (280, 60))
        #expect(node.params == ["atMost": .choice("low")])
    }

    @Test func requiredTextSettingsStartEmptyAndAreReported() throws {
        var d = blankApproval()
        let id = try #require(d.addNode("cond.app", at: CanvasPoint(x: 240, y: 40)))
        #expect(d.flow.node(id)?.params.isEmpty == true)
        d.connect(from: d.flow.nodes[0].id, port: "next", to: id)
        #expect(d.issues(for: id) == [.missingParam(node: id, name: "app")])
    }

    @Test func optionalSettingsAreNotSeeded() throws {
        var d = blankApproval()
        let id = try #require(d.addNode(KindID.state, at: CanvasPoint(x: 240, y: 40)))
        #expect(d.flow.node(id)?.params["after"] == nil)
    }

    @Test func addNodeRefusesUnknownKindsWrongScopeAndASecondTrigger() {
        var d = blankApproval()
        #expect(d.addNode("cond.nope", at: CanvasPoint(x: 0, y: 0)) == nil)
        #expect(d.addNode("action.mute", at: CanvasPoint(x: 0, y: 0)) == nil) // feed only
        #expect(d.addNode("trigger.approval", at: CanvasPoint(x: 0, y: 0)) == nil)
        #expect(d.flow.nodes.count == 1)
    }

    // MARK: moving and removing

    @Test func moveNodeSnaps() throws {
        var d = blankApproval()
        let id = try #require(d.addNode("action.askOnWatch", at: CanvasPoint(x: 240, y: 40)))
        d.moveNode(id, to: CanvasPoint(x: 331, y: 109))
        #expect((d.flow.node(id)?.x, d.flow.node(id)?.y) == (340, 120))
    }

    @Test func theTriggerCannotBeRemoved() {
        var d = blankApproval()
        let trigger = d.flow.nodes[0].id
        #expect(!d.removeNode(trigger))
        #expect(d.flow.nodes.count == 1)
    }

    @Test func removingABlockRemovesItsWires() throws {
        var d = blankApproval()
        let trigger = d.flow.nodes[0].id
        let risk = try #require(d.addNode("cond.risk", at: CanvasPoint(x: 240, y: 40)))
        let allow = try #require(d.addNode("action.autoAllow", at: CanvasPoint(x: 460, y: 40)))
        d.connect(from: trigger, port: "next", to: risk)
        d.connect(from: risk, port: "yes", to: allow)
        #expect(d.removeNode(risk))
        #expect(d.flow.edges.isEmpty)
        #expect(d.flow.nodes.map(\.id) == [trigger, allow])
        #expect(!d.removeNode(UUID())) // unknown id
    }

    // MARK: wiring

    @Test func connectAddsAnEdge() throws {
        var d = blankApproval()
        let trigger = d.flow.nodes[0].id
        let ask = try #require(d.addNode("action.askOnWatch", at: CanvasPoint(x: 240, y: 40)))
        #expect(d.connect(from: trigger, port: "next", to: ask))
        #expect(d.flow.edges == [Edge(from: trigger, port: "next", to: ask)])
    }

    @Test func connectingAnAlreadyWiredPortReplacesTheEdge() throws {
        var d = blankApproval()
        let trigger = d.flow.nodes[0].id
        let ask = try #require(d.addNode("action.askOnWatch", at: CanvasPoint(x: 240, y: 40)))
        let allow = try #require(d.addNode("action.autoAllow", at: CanvasPoint(x: 240, y: 120)))
        d.connect(from: trigger, port: "next", to: ask)
        #expect(d.connect(from: trigger, port: "next", to: allow))
        #expect(d.flow.edges == [Edge(from: trigger, port: "next", to: allow)])
        #expect(d.report.issues.allSatisfy { if case .duplicatePort = $0 { false } else { true } })
    }

    @Test func connectRejectsSelfUnknownPortsAndInvalidTargets() throws {
        var d = blankApproval()
        let trigger = d.flow.nodes[0].id
        let risk = try #require(d.addNode("cond.risk", at: CanvasPoint(x: 240, y: 40)))
        let any = try #require(d.addNode(KindID.any, at: CanvasPoint(x: 240, y: 120)))
        let ask = try #require(d.addNode("action.askOnWatch", at: CanvasPoint(x: 460, y: 40)))
        d.connect(from: risk, port: "yes", to: ask)
        let before = d.flow.edges

        #expect(!d.connect(from: risk, port: "yes", to: risk)) // itself
        #expect(!d.connect(from: risk, port: "maybe", to: ask)) // no such port
        #expect(!d.connect(from: ask, port: "next", to: trigger)) // into a trigger
        #expect(!d.connect(from: risk, port: "yes", to: any)) // into "any state"
        #expect(!d.connect(from: risk, port: "yes", to: UUID())) // unknown target
        #expect(!d.connect(from: UUID(), port: "next", to: ask)) // unknown source
        #expect(d.flow.edges == before) // the rejected tries did not disturb the old wire
    }

    @Test func disconnectRemovesOnlyThatPort() throws {
        var d = blankApproval()
        let risk = try #require(d.addNode("cond.risk", at: CanvasPoint(x: 240, y: 40)))
        let allow = try #require(d.addNode("action.autoAllow", at: CanvasPoint(x: 460, y: 20)))
        let ask = try #require(d.addNode("action.askOnWatch", at: CanvasPoint(x: 460, y: 100)))
        d.connect(from: risk, port: "yes", to: allow)
        d.connect(from: risk, port: "no", to: ask)
        d.disconnect(from: risk, port: "yes")
        #expect(d.flow.edges == [Edge(from: risk, port: "no", to: ask)])
    }

    // MARK: settings, name, validation

    @Test func setParamSetsAndClears() throws {
        var d = blankApproval()
        let risk = try #require(d.addNode("cond.risk", at: CanvasPoint(x: 240, y: 40)))
        d.setParam(risk, "atMost", .choice("medium"))
        #expect(d.flow.node(risk)?.params["atMost"] == .choice("medium"))
        d.setParam(risk, "atMost", nil)
        #expect(d.flow.node(risk)?.params["atMost"] == nil)
        d.setParam(UUID(), "atMost", .choice("low")) // unknown node: ignored
    }

    @Test func renameChangesTheName() {
        var d = blankApproval()
        d.rename("Quiet mornings")
        #expect(d.flow.name == "Quiet mornings")
    }

    @Test func issuesAreFoundPerBlockAndEqualityIgnoresTheCatalog() throws {
        var d = blankApproval()
        let app = try #require(d.addNode("cond.app", at: CanvasPoint(x: 240, y: 40)))
        #expect(d.issues(for: app).contains(.unreachable(node: app)))
        #expect(d.issues(for: d.flow.nodes[0].id).isEmpty)
        #expect(d == FlowDraft(flow: d.flow, catalog: Catalog([])))
    }

    @Test func aCompleteFlowValidates() throws {
        var d = blankApproval()
        let trigger = d.flow.nodes[0].id
        let risk = try #require(d.addNode("cond.risk", at: CanvasPoint(x: 240, y: 40)))
        let allow = try #require(d.addNode("action.autoAllow", at: CanvasPoint(x: 460, y: 20)))
        let ask = try #require(d.addNode("action.askOnWatch", at: CanvasPoint(x: 460, y: 100)))
        d.connect(from: trigger, port: "next", to: risk)
        d.connect(from: risk, port: "yes", to: allow)
        d.connect(from: risk, port: "no", to: ask)
        #expect(d.report.isValid)
        #expect(d.report.riskyNodes == [allow])
    }
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `cd MacHost && swift test --filter FlowDraftTests 2>&1 | tail -10`
Expected: compile error "cannot find 'FlowDraft' in scope".

- [ ] **Step 3: Implement**

```swift
import Foundation

/// A flow being edited. Every operation keeps the flow structurally sound (no dangling edges, at
/// most one edge per port, exactly one trigger), so the validator only has to report what the
/// user still has to fill in. Pure value type: the editor model owns the undo-free state.
public struct FlowDraft: Equatable, Sendable {
    public private(set) var flow: Flow
    public let catalog: Catalog

    public init(flow: Flow, catalog: Catalog = .v1) {
        self.flow = flow
        self.catalog = catalog
    }

    /// Two drafts are equal when their flows are; the catalog is configuration, not content.
    public static func == (a: FlowDraft, b: FlowDraft) -> Bool { a.flow == b.flow }

    /// A new draft holding only the starting block for `scope`.
    public static func blank(scope: Flow.Scope, name: String, catalog: Catalog = .v1) -> FlowDraft {
        var draft = FlowDraft(flow: Flow(name: name, scope: scope), catalog: catalog)
        let trigger = scope == .feed ? "trigger.notification" : "trigger.approval"
        draft.addNode(trigger, at: CanvasPoint(x: 40, y: 40))
        return draft
    }

    // MARK: blocks

    /// Adds a block of `kindID` with required settings pre-filled where a sensible value exists.
    /// Nil for an unknown kind, a kind not allowed in this scope, or a second trigger.
    @discardableResult
    public mutating func addNode(_ kindID: String, at point: CanvasPoint) -> UUID? {
        guard let kind = catalog[kindID], kind.scopes.contains(flow.scope) else { return nil }
        if kind.category == .trigger, flow.nodes.contains(where: { catalog[$0.kind]?.category == .trigger }) {
            return nil
        }
        var params: [String: Param] = [:]
        for spec in kind.params where spec.required {
            if let value = Inspector.defaultValue(for: spec) { params[spec.name] = value }
        }
        let at = CanvasGeometry.snapped(point)
        let node = Node(kind: kindID, params: params, x: at.x, y: at.y)
        flow.nodes.append(node)
        return node.id
    }

    public mutating func moveNode(_ id: UUID, to point: CanvasPoint) {
        guard let i = flow.nodes.firstIndex(where: { $0.id == id }) else { return }
        let at = CanvasGeometry.snapped(point)
        flow.nodes[i].x = at.x
        flow.nodes[i].y = at.y
    }

    /// Removes a block and every wire to or from it. The trigger stays: without it the flow could
    /// never run, and the palette has no way to add one back.
    @discardableResult
    public mutating func removeNode(_ id: UUID) -> Bool {
        guard let node = flow.node(id), catalog[node.kind]?.category != .trigger else { return false }
        flow.nodes.removeAll { $0.id == id }
        flow.edges.removeAll { $0.from == id || $0.to == id }
        return true
    }

    public mutating func setParam(_ node: UUID, _ name: String, _ value: Param?) {
        guard let i = flow.nodes.firstIndex(where: { $0.id == node }) else { return }
        flow.nodes[i].params[name] = value
    }

    public mutating func rename(_ name: String) { flow.name = name }

    // MARK: wires

    /// Wires `port` of `from` to `to`, replacing any wire already on that port. Returns false, and
    /// changes nothing, for a block to itself, a port the block does not have, or a target that
    /// takes no input (a trigger, "any state").
    @discardableResult
    public mutating func connect(from: UUID, port: String, to: UUID) -> Bool {
        guard from != to,
              let source = flow.node(from), let sourceKind = catalog[source.kind], sourceKind.ports.contains(port),
              let target = flow.node(to), let targetKind = catalog[target.kind], CanvasGeometry.acceptsInput(targetKind)
        else { return false }
        flow.edges.removeAll { $0.from == from && $0.port == port }
        flow.edges.append(Edge(from: from, port: port, to: to))
        return true
    }

    public mutating func disconnect(from: UUID, port: String) {
        flow.edges.removeAll { $0.from == from && $0.port == port }
    }

    // MARK: checking

    public var report: ValidationReport { FlowValidator.validate(flow, catalog: catalog) }

    public func issues(for node: UUID) -> [FlowIssue] {
        report.issues.filter { $0.node == node }
    }
}
```

- [ ] **Step 4: Run to verify it passes**

Run: `cd MacHost && swift test --filter FlowDraftTests 2>&1 | tail -8`
Expected: PASS, 16 tests.

- [ ] **Step 5: Full suite, then commit**

Run: `cd MacHost && swift test 2>&1 | tail -3` — all pass.

```bash
git add MacHost/Sources/OnAirFlow/Editing MacHost/Tests/OnAirFlowTests/FlowDraftTests.swift
git commit -m "Add FlowDraft: structure-preserving editing operations for the canvas"
```

---

### Task 5: FlowStore.setPriorities

**Files:**
- Modify: `MacHost/Sources/HostCore/Flows/FlowStore.swift`
- Modify: `MacHost/Tests/HostCoreTests/FlowStoreTests.swift`

**Interfaces:**
- Produces: `FlowStore.setPriorities(_ ids: [UUID]) throws` — sets `priority = index` for each known id in the given order, leaves status and every other flow alone, ignores unknown ids, persists once.

- [ ] **Step 1: Write the failing tests**

Add to `FlowStoreTests` (match the file's existing struct and helper style; each test makes `let url = flowTestURL(); defer { removeFlowTestDir(url) }` and a `FlowStore(url: url)`):

```swift
    @Test func setPrioritiesNumbersFlowsInTheGivenOrder() throws {
        let url = flowTestURL(); defer { removeFlowTestDir(url) }
        let store = FlowStore(url: url)
        let a = FlowBuilder.muteAll(name: "A", priority: 5), b = FlowBuilder.muteAll(name: "B", priority: 5)
        try store.save(a); try store.save(b)
        try store.enable(a.id, confirmingRisk: false); try store.enable(b.id, confirmingRisk: false)

        try store.setPriorities([b.id, a.id])

        #expect(store.enabled(.feed).map(\.name) == ["B", "A"])
        #expect(store.flows.first { $0.id == b.id }?.priority == 0)
        #expect(store.flows.first { $0.id == a.id }?.priority == 1)
    }

    @Test func setPrioritiesKeepsStatusIgnoresUnknownIdsAndTouchesOnlyListedFlows() throws {
        let url = flowTestURL(); defer { removeFlowTestDir(url) }
        let store = FlowStore(url: url)
        let a = FlowBuilder.muteAll(name: "A"), other = FlowBuilder.quietApprovals(name: "Other", priority: 9)
        try store.save(a); try store.save(other)
        try store.enable(a.id, confirmingRisk: false)

        try store.setPriorities([UUID(), a.id])

        #expect(store.flows.first { $0.id == a.id }?.status == .enabled)
        #expect(store.flows.first { $0.id == a.id }?.priority == 1)
        #expect(store.flows.first { $0.id == other.id }?.priority == 9)
    }

    @Test func setPrioritiesSurvivesAReload() throws {
        let url = flowTestURL(); defer { removeFlowTestDir(url) }
        let store = FlowStore(url: url)
        let a = FlowBuilder.muteAll(name: "A"), b = FlowBuilder.muteAll(name: "B")
        try store.save(a); try store.save(b)
        try store.setPriorities([b.id, a.id])

        let reloaded = FlowStore(url: url)
        #expect(reloaded.flows.first { $0.id == b.id }?.priority == 0)
        #expect(reloaded.flows.first { $0.id == a.id }?.priority == 1)
    }
```

- [ ] **Step 2: Run to verify it fails**

Run: `cd MacHost && swift test --filter FlowStoreTests 2>&1 | tail -8`
Expected: compile error "value of type 'FlowStore' has no member 'setPriorities'".

- [ ] **Step 3: Implement**

In `FlowStore.swift`, after `disable(_:)`:

```swift
    /// Numbers the flows `0…n-1` in the order given: the first runs first. Unknown ids are skipped,
    /// other flows and every status stay as they are. One write.
    public func setPriorities(_ ids: [UUID]) throws {
        var next = flows
        for (priority, id) in ids.enumerated() {
            if let i = next.firstIndex(where: { $0.id == id }) { next[i].priority = priority }
        }
        try persist(next)
    }
```

- [ ] **Step 4: Run to verify it passes**

Run: `cd MacHost && swift test --filter FlowStoreTests 2>&1 | tail -5`
Expected: PASS.

- [ ] **Step 5: Full suite, then commit**

Run: `cd MacHost && swift test 2>&1 | tail -3` — all pass.

```bash
git add MacHost/Sources/HostCore/Flows/FlowStore.swift MacHost/Tests/HostCoreTests/FlowStoreTests.swift
git commit -m "Add FlowStore.setPriorities for reordering rules"
```

---

### Task 6: Dry run

**Files:**
- Create: `MacHost/Sources/HostCore/Flows/DryRun.swift`
- Modify: `MacHost/Sources/HostCore/Feed/FeedEngine.swift` (add `recentSamples(limit:)` next to `items`/`ingest`)
- Test: `MacHost/Tests/HostCoreTests/DryRunTests.swift`
- Modify: `MacHost/Tests/HostCoreTests/FeedFlowTests.swift` (one test)

**Interfaces:**
- Consumes: `Engine`, `FlowEvent`, `TraceStep`, `FlowValidator`, `Inspector.describe`, `FlowIssue.message`, `RankedItem`, `FeedFlowStage.flowEvent(for:)`.
- Produces:
  - `DryRunSample(id: String, label: String, event: FlowEvent)` (public init, `Identifiable`).
  - `DryRunSample.feed(_ item: RankedItem)` (internal) and `DryRunSample.approvalWhatIfs(app: String?, catalog: Catalog) -> [DryRunSample]` (public static).
  - `DryRunRow(id, label, matched, trace: [TraceStep], actions: [String], movesTo: String?, visited: Set<UUID>)`.
  - `DryRunResult(rows: [DryRunRow], problem: String?, matchedCount: Int)`.
  - `DryRun.run(_ flow: Flow, samples: [DryRunSample], catalog: Catalog = .v1) -> DryRunResult`.
  - `FeedEngine.recentSamples(limit: Int = 25) -> [DryRunSample]`.

- [ ] **Step 1: Write the failing tests**

`DryRunTests.swift`:

```swift
import Foundation
import OnAirFlow
import Testing
@testable import HostCore

struct DryRunTests {
    func mail(_ title: String = "Hi", urgency: String = "normal") -> DryRunSample {
        DryRunSample(id: title, label: "Mail · \(title)",
                     event: FlowEvent(scope: .feed, source: "macApp", app: "Mail", urgency: urgency, text: title))
    }

    func muteMail() -> Flow {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.app", ["app": .string("Mail")])
        let m = b.add("action.mute")
        b.link(t, to: c); b.link(c, "yes", to: m)
        return b.flow(scope: .feed, name: "Mute mail")
    }

    @Test func rowsShowWhatTheFlowWouldDoAndWhichBlocksItVisited() {
        let flow = muteMail()
        let other = DryRunSample(id: "x", label: "Slack · Hey",
                                 event: FlowEvent(scope: .feed, source: "macApp", app: "Slack", text: "Hey"))
        let result = DryRun.run(flow, samples: [mail(), other])

        #expect(result.problem == nil)
        #expect(result.matchedCount == 1)
        let hit = result.rows[0], miss = result.rows[1]
        #expect(hit.matched)
        #expect(hit.actions == ["Mute"])
        #expect(hit.visited == Set(flow.nodes.map(\.id)))
        #expect(!miss.matched)
        #expect(miss.actions.isEmpty)
        #expect(miss.visited == Set(flow.nodes.prefix(2).map(\.id))) // trigger and the condition, not the action
    }

    @Test func aRunPerformsNothingAndKeepsNoState() {
        // Same flow, same sample, twice: identical, because dry run is a pure replay.
        let flow = muteMail()
        #expect(DryRun.run(flow, samples: [mail()]) == DryRun.run(flow, samples: [mail()]))
    }

    @Test func aFlowThatEndsInAStateReportsTheStateName() {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let s = b.add(KindID.state, ["name": .string("Waiting")])
        b.link(t, to: s)
        let result = DryRun.run(b.flow(scope: .feed), samples: [mail()])
        #expect(result.rows[0].matched)
        #expect(result.rows[0].movesTo == "Waiting")
        #expect(result.rows[0].actions.isEmpty)
    }

    @Test func actionsReadWithTheirSettings() {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let a = b.add("action.setUrgency", ["level": .choice("urgent")])
        b.link(t, to: a)
        let result = DryRun.run(b.flow(scope: .feed), samples: [mail()])
        #expect(result.rows[0].actions == ["Set urgency · Level: urgent"])
    }

    @Test func aFlowOfTheOtherScopeMatchesNothing() {
        let approvalSample = DryRunSample(id: "a", label: "a", event: FlowEvent(scope: .approval, source: "macApp"))
        let result = DryRun.run(muteMail(), samples: [approvalSample])
        #expect(result.rows[0].matched == false)
        #expect(result.rows[0].trace.isEmpty)
    }

    @Test func anInvalidFlowDoesNotRunAndSaysWhy() {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.app") // "app" missing
        b.link(t, to: c)
        let result = DryRun.run(b.flow(scope: .feed), samples: [mail()])
        #expect(result.rows.isEmpty)
        #expect(result.matchedCount == 0)
        #expect(result.problem == "Fix the highlighted blocks first")
    }

    @Test func noSamplesIsAProblemNotAZeroResult() {
        let result = DryRun.run(muteMail(), samples: [])
        #expect(result.rows.isEmpty)
        #expect(result.problem == "Nothing to try yet: no recent notifications")
    }

    @Test func approvalWhatIfsCoverEveryRiskLevelAndCarryTheAppName() {
        let samples = DryRunSample.approvalWhatIfs(app: "Terminal", catalog: .v1)
        #expect(samples.map(\.event.risk) == ["low", "medium", "high"])
        #expect(samples.allSatisfy { $0.event.scope == .approval && $0.event.app == "Terminal" && $0.event.source == "macApp" })
        #expect(samples.map(\.label) == ["Low risk · Terminal", "Medium risk · Terminal", "High risk · Terminal"])
        #expect(DryRunSample.approvalWhatIfs(app: nil, catalog: .v1).map(\.label) == ["Low risk", "Medium risk", "High risk"])
    }

    @Test func approvalFlowRunsAgainstWhatIfs() {
        let flow = FlowBuilder.quietApprovals()
        let result = DryRun.run(flow, samples: DryRunSample.approvalWhatIfs(app: nil, catalog: .v1))
        #expect(result.rows.map(\.actions) == [["Auto-allow"], ["Ask on watch"], ["Ask on watch"]])
        #expect(result.matchedCount == 3)
    }
}
```

`DryRunResult`/`DryRunRow` need `Equatable` for the determinism test: declare them `Equatable`.

Add to `FeedFlowTests`:

```swift
    @Test func recentSamplesAreTheCurrentItemsNewestFirstAndLimited() async throws {
        let (e, url) = try engine(flows: [])
        defer { removeFlowTestDir(url) }
        await e.ingest([mail("a"), mail("b"), mail("c")])

        let all = e.recentSamples()
        #expect(all.count == 3)
        #expect(all.allSatisfy { $0.event.scope == .feed && $0.event.app == "Mail" })
        #expect(all[0].label == "Mail · Hi")
        #expect(e.recentSamples(limit: 2).count == 2)
        #expect(Set(all.map(\.id)) == ["a", "b", "c"])
    }
```

- [ ] **Step 2: Run to verify it fails**

Run: `cd MacHost && swift test --filter "DryRunTests|FeedFlowTests" 2>&1 | tail -10`
Expected: compile errors for `DryRun`, `DryRunSample`, `recentSamples`.

- [ ] **Step 3: Implement `DryRun.swift`**

```swift
import Foundation
import OnAirFlow

/// One event to replay through a flow, with a label for the result row.
public struct DryRunSample: Identifiable {
    public let id: String
    public let label: String
    public let event: FlowEvent

    public init(id: String, label: String, event: FlowEvent) {
        self.id = id; self.label = label; self.event = event
    }

    /// A current feed item, labelled "App · Title". The label is shown on screen only.
    static func feed(_ item: RankedItem) -> DryRunSample {
        let e = item.event
        return DryRunSample(id: e.id, label: "\(e.appName ?? e.source.rawValue) · \(e.title)",
                            event: FeedFlowStage.flowEvent(for: item))
    }

    /// Past approvals record no risk level, so an approval flow is tried against one made-up
    /// request per risk level (optionally from `app`).
    public static func approvalWhatIfs(app: String?, catalog: Catalog) -> [DryRunSample] {
        let levels = catalog["cond.risk"]?.params.first?.choices ?? []
        return levels.map { level in
            DryRunSample(id: "risk:\(level)", label: "\(level.capitalized) risk" + (app.map { " · \($0)" } ?? ""),
                         event: FlowEvent(scope: .approval, source: "macApp", app: app, risk: level))
        }
    }
}

public struct DryRunRow: Identifiable, Equatable {
    public let id: String
    public let label: String
    /// The flow decided something for this event.
    public let matched: Bool
    public let trace: [TraceStep]
    /// What the flow would do, in words. Nothing is done.
    public let actions: [String]
    /// The name of the state the item would move into, when the flow ends in one.
    public let movesTo: String?
    /// The blocks the run passed through, for highlighting on the canvas.
    public let visited: Set<UUID>
}

public struct DryRunResult: Equatable {
    public let rows: [DryRunRow]
    /// Why nothing ran, when nothing did.
    public let problem: String?
    public let matchedCount: Int
}

public enum DryRun {
    /// Replays `samples` through `flow` with the real engine and no stored state. Performs no
    /// action and reads nothing from disk.
    public static func run(_ flow: Flow, samples: [DryRunSample], catalog: Catalog = .v1) -> DryRunResult {
        guard FlowValidator.validate(flow, catalog: catalog).isValid else {
            return DryRunResult(rows: [], problem: "Fix the highlighted blocks first", matchedCount: 0)
        }
        guard !samples.isEmpty else {
            return DryRunResult(rows: [], problem: "Nothing to try yet: no recent notifications", matchedCount: 0)
        }
        let engine = Engine(catalog: catalog)
        let rows = samples.map { sample -> DryRunRow in
            let outcome = engine.run(flow, event: sample.event, state: nil)
            return DryRunRow(id: sample.id, label: sample.label, matched: outcome.matched, trace: outcome.trace,
                             actions: outcome.actions.map { Inspector.describe($0, catalog: catalog) },
                             movesTo: outcome.newState.flatMap { flow.node($0)?.string("name") },
                             visited: Set(outcome.trace.map(\.node)))
        }
        return DryRunResult(rows: rows, problem: nil, matchedCount: rows.filter(\.matched).count)
    }
}
```

The test `noSamplesIsAProblem...` expects "Nothing to try yet: no recent notifications"; for approvals the what-ifs are never empty, so the wording is only seen for feed rules.

- [ ] **Step 4: Implement `FeedEngine.recentSamples`**

In `FeedEngine.swift`, next to `ingest`, add:

```swift
    /// The current items as dry-run input for the rule editor. In-memory only. These items are
    /// already post-rule: items an enabled rule muted are gone and pinned ones carry the pinned
    /// bucket. Approval prompts are left out; approval rules have their own what-if samples.
    public func recentSamples(limit: Int = 25) -> [DryRunSample] {
        ranked.lazy.filter { !$0.event.id.hasPrefix("prompt:") }.prefix(limit).map(DryRunSample.feed)
    }
```

(`.lazy…prefix(limit).map` returns a lazy sequence; the return type forces an `Array`: write `Array(ranked.lazy.filter { … }.prefix(limit).map(DryRunSample.feed))`.)

- [ ] **Step 5: Run to verify it passes**

Run: `cd MacHost && swift test --filter "DryRunTests|FeedFlowTests" 2>&1 | tail -8`
Expected: PASS.

- [ ] **Step 6: Full suite, then commit**

Run: `cd MacHost && swift test 2>&1 | tail -3` — all pass.

```bash
git add MacHost/Sources/HostCore/Flows/DryRun.swift MacHost/Sources/HostCore/Feed/FeedEngine.swift MacHost/Tests/HostCoreTests/DryRunTests.swift MacHost/Tests/HostCoreTests/FeedFlowTests.swift
git commit -m "Add dry run: replay in-memory events through a flow without acting"
```

---

### Task 7: FlowListModel

**Files:**
- Create: `MacHost/Sources/HostCore/Flows/FlowListModel.swift`
- Test: `MacHost/Tests/HostCoreTests/FlowListModelTests.swift`

**Interfaces:**
- Consumes: `FlowStore` (`flows`, `enabled(_:)`, `save`, `delete`, `enable`, `disable`, `setPriorities`, `loadProblem`, `EnableError`), `FlowValidator`, `Inspector`, `FlowDraft.blank`, `FlowIssue.message`.
- Produces `@MainActor @Observable FlowListModel`:
  - `init(store: FlowStore, catalog: Catalog = .v1)`.
  - `struct Row: Identifiable, Equatable { id: UUID, name: String, scope: Flow.Scope, status: Flow.Status, summary: String, hasRiskyBlocks: Bool, problems: [String] }`.
  - `func enabled(_ scope: Flow.Scope) -> [Row]`, `var drafts: [Row]`, `var isEmpty: Bool`, `var loadProblem: String?`.
  - `struct RiskSummary: Equatable { flowName: String, lines: [String] }`.
  - `enum EnableResult: Equatable { case enabled, needsConfirmation(RiskSummary), invalid([String]), failed(String) }`.
  - `func enable(_ id: UUID, confirmingRisk: Bool) -> EnableResult`.
  - `func disable(_ id: UUID) -> String?`, `func delete(_ id: UUID) -> String?` (error text or nil).
  - `func makeNew(scope: Flow.Scope) -> Flow` (not saved).
  - `func canMove(_ id: UUID, up: Bool) -> Bool`, `func move(_ id: UUID, up: Bool) -> String?`.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import OnAirFlow
import Testing
@testable import HostCore

@MainActor
struct FlowListModelTests {
    func make() -> (FlowListModel, FlowStore, URL) {
        let url = flowTestURL()
        let store = FlowStore(url: url)
        return (FlowListModel(store: store), store, url)
    }

    @Test func emptyStoreIsEmpty() {
        let (list, _, url) = make(); defer { removeFlowTestDir(url) }
        #expect(list.isEmpty)
        #expect(list.drafts.isEmpty)
        #expect(list.enabled(.feed).isEmpty)
    }

    @Test func rowsSplitIntoEnabledByScopeAndDrafts() throws {
        let (list, store, url) = make(); defer { removeFlowTestDir(url) }
        let mute = FlowBuilder.muteAll(name: "Mute"), quiet = FlowBuilder.quietApprovals(name: "Quiet")
        let draft = FlowBuilder.muteAll(name: "Zzz draft")
        for f in [mute, quiet, draft] { try store.save(f) }
        try store.enable(mute.id, confirmingRisk: false)
        try store.enable(quiet.id, confirmingRisk: true)

        #expect(list.enabled(.feed).map(\.name) == ["Mute"])
        #expect(list.enabled(.approval).map(\.name) == ["Quiet"])
        #expect(list.drafts.map(\.name) == ["Zzz draft"])
        #expect(!list.isEmpty)
    }

    @Test func rowsSummarizeActionsAndFlagRiskAndProblems() throws {
        let (list, store, url) = make(); defer { removeFlowTestDir(url) }
        let quiet = FlowBuilder.quietApprovals(name: "Quiet")
        try store.save(quiet)
        var broken = FlowBuilder()
        let t = broken.add("trigger.notification")
        let c = broken.add("cond.app") // missing "app"
        broken.link(t, to: c)
        let bad = broken.flow(scope: .feed, name: "Broken")
        try store.save(bad)

        let rows = list.drafts
        let quietRow = try #require(rows.first { $0.name == "Quiet" })
        #expect(quietRow.summary == "Auto-allow, Ask on watch")
        #expect(quietRow.hasRiskyBlocks)
        #expect(quietRow.problems.isEmpty)
        let badRow = try #require(rows.first { $0.name == "Broken" })
        #expect(badRow.summary == "No actions yet")
        #expect(badRow.problems == ["“App” is required"])
        #expect(!badRow.hasRiskyBlocks)
    }

    @Test func enablingARiskyRuleNeedsConfirmationAndStaysADraftUntilThen() throws {
        let (list, store, url) = make(); defer { removeFlowTestDir(url) }
        let quiet = FlowBuilder.quietApprovals(name: "Quiet")
        try store.save(quiet)

        let first = list.enable(quiet.id, confirmingRisk: false)
        #expect(first == .needsConfirmation(FlowListModel.RiskSummary(
            flowName: "Quiet", lines: ["Auto-allow — acts without asking you"])))
        #expect(store.enabled(.approval).isEmpty)

        #expect(list.enable(quiet.id, confirmingRisk: true) == .enabled)
        #expect(store.enabled(.approval).count == 1)
    }

    @Test func enablingASafeRuleNeedsNoConfirmation() throws {
        let (list, store, url) = make(); defer { removeFlowTestDir(url) }
        let mute = FlowBuilder.muteAll()
        try store.save(mute)
        #expect(list.enable(mute.id, confirmingRisk: false) == .enabled)
    }

    @Test func enablingAnInvalidRuleListsWhatIsWrong() throws {
        let (list, store, url) = make(); defer { removeFlowTestDir(url) }
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.app")
        b.link(t, to: c)
        let bad = b.flow(scope: .feed)
        try store.save(bad)
        #expect(list.enable(bad.id, confirmingRisk: true) == .invalid(["“App” is required"]))
    }

    @Test func enablingAMissingRuleFailsPlainly() {
        let (list, _, url) = make(); defer { removeFlowTestDir(url) }
        #expect(list.enable(UUID(), confirmingRisk: false) == .failed("That rule no longer exists"))
    }

    @Test func disableAndDeleteReportNilOnSuccess() throws {
        let (list, store, url) = make(); defer { removeFlowTestDir(url) }
        let mute = FlowBuilder.muteAll()
        try store.save(mute); try store.enable(mute.id, confirmingRisk: false)
        #expect(list.disable(mute.id) == nil)
        #expect(store.enabled(.feed).isEmpty)
        #expect(list.delete(mute.id) == nil)
        #expect(store.flows.isEmpty)
        #expect(list.disable(UUID()) == "That rule no longer exists")
    }

    @Test func makeNewIsNotSavedAndSortsLast() throws {
        let (list, store, url) = make(); defer { removeFlowTestDir(url) }
        let a = FlowBuilder.muteAll(name: "A", priority: 3)
        try store.save(a); try store.enable(a.id, confirmingRisk: false)

        let new = list.makeNew(scope: .feed)
        #expect(new.status == .draft)
        #expect(new.scope == .feed)
        #expect(new.priority == 4)
        #expect(new.nodes.map(\.kind) == ["trigger.notification"])
        #expect(store.flows.count == 1) // not saved
        #expect(list.makeNew(scope: .approval).priority == 0)
    }

    @Test func reorderingSwapsNeighboursInOneScopeOnly() throws {
        let (list, store, url) = make(); defer { removeFlowTestDir(url) }
        let a = FlowBuilder.muteAll(name: "A", priority: 0), b = FlowBuilder.muteAll(name: "B", priority: 1)
        let c = FlowBuilder.muteAll(name: "C", priority: 2)
        let approval = FlowBuilder.quietApprovals(name: "Q", priority: 7)
        for f in [a, b, c, approval] { try store.save(f) }
        for f in [a, b, c] { try store.enable(f.id, confirmingRisk: false) }
        try store.enable(approval.id, confirmingRisk: true)

        #expect(list.move(c.id, up: true) == nil)
        #expect(list.enabled(.feed).map(\.name) == ["A", "C", "B"])
        #expect(store.flows.first { $0.id == approval.id }?.priority == 7) // other scope untouched
    }

    @Test func reorderingAtTheEndsIsANoOp() throws {
        let (list, store, url) = make(); defer { removeFlowTestDir(url) }
        let a = FlowBuilder.muteAll(name: "A", priority: 0), b = FlowBuilder.muteAll(name: "B", priority: 1)
        for f in [a, b] { try store.save(f); try store.enable(f.id, confirmingRisk: false) }

        #expect(!list.canMove(a.id, up: true))
        #expect(!list.canMove(b.id, up: false))
        #expect(list.canMove(a.id, up: false))
        #expect(list.move(a.id, up: true) == nil)
        #expect(list.enabled(.feed).map(\.name) == ["A", "B"])
        #expect(!list.canMove(UUID(), up: true))
    }
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `cd MacHost && swift test --filter FlowListModelTests 2>&1 | tail -8`
Expected: compile error "cannot find 'FlowListModel' in scope".

- [ ] **Step 3: Implement**

```swift
import Foundation
import Observation
import OnAirFlow

/// What the Rules list shows and the actions it offers. The store stays the only writer.
@MainActor @Observable
public final class FlowListModel {
    public struct Row: Identifiable, Equatable {
        public let id: UUID
        public let name: String
        public let scope: Flow.Scope
        public let status: Flow.Status
        /// The actions the rule can take, e.g. "Mute, Pin".
        public let summary: String
        public let hasRiskyBlocks: Bool
        /// Why the rule cannot be enabled yet, in plain words.
        public let problems: [String]
    }

    /// What the enable sheet shows before a rule that can act on its own is switched on.
    public struct RiskSummary: Equatable {
        public let flowName: String
        public let lines: [String]
    }

    public enum EnableResult: Equatable {
        case enabled
        case needsConfirmation(RiskSummary)
        case invalid([String])
        case failed(String)
    }

    @ObservationIgnored private let store: FlowStore
    @ObservationIgnored private let catalog: Catalog

    public init(store: FlowStore, catalog: Catalog = .v1) {
        self.store = store
        self.catalog = catalog
    }

    public var isEmpty: Bool { store.flows.isEmpty }
    public var loadProblem: String? { store.loadProblem }

    public func enabled(_ scope: Flow.Scope) -> [Row] { store.enabled(scope).map(row) }

    public var drafts: [Row] {
        store.flows.filter { $0.status == .draft }.sorted { $0.name < $1.name }.map(row)
    }

    // MARK: actions

    /// Enables `id`. A rule with blocks that act without asking comes back as `needsConfirmation`
    /// until the caller passes `confirmingRisk: true`, which only the confirm button does.
    public func enable(_ id: UUID, confirmingRisk: Bool) -> EnableResult {
        do {
            try store.enable(id, confirmingRisk: confirmingRisk)
            return .enabled
        } catch FlowStore.EnableError.invalid(let issues) {
            return .invalid(issues.map(\.message))
        } catch FlowStore.EnableError.needsConfirmation(let risky) {
            guard let flow = store.flows.first(where: { $0.id == id }) else { return .failed(Self.gone) }
            let lines = risky.compactMap { flow.node($0) }.compactMap { catalog[$0.kind] }
                .map { "\($0.title) — acts without asking you" }
            return .needsConfirmation(RiskSummary(flowName: flow.name, lines: lines))
        } catch FlowStore.EnableError.unknown {
            return .failed(Self.gone)
        } catch {
            return .failed("Couldn't save the rule")
        }
    }

    /// Returns an error message, or nil on success.
    public func disable(_ id: UUID) -> String? { attempt { try store.disable(id) } }

    public func delete(_ id: UUID) -> String? {
        guard store.flows.contains(where: { $0.id == id }) else { return Self.gone }
        return attempt { try store.delete(id) }
    }

    /// A new draft with only its starting block, ordered after the scope's enabled rules.
    /// Not saved: it exists only in the editor until the user saves it.
    public func makeNew(scope: Flow.Scope) -> Flow {
        var flow = FlowDraft.blank(scope: scope, name: "New rule", catalog: catalog).flow
        flow.priority = (store.enabled(scope).map(\.priority).max() ?? -1) + 1
        return flow
    }

    // MARK: order

    public func canMove(_ id: UUID, up: Bool) -> Bool { neighbour(of: id, up: up) != nil }

    /// Swaps `id` with the enabled rule above or below it in its scope. Returns an error message,
    /// or nil on success and when there is nothing to swap with.
    public func move(_ id: UUID, up: Bool) -> String? {
        guard let flow = store.flows.first(where: { $0.id == id }), let other = neighbour(of: id, up: up) else { return nil }
        var ids = store.enabled(flow.scope).map(\.id)
        guard let i = ids.firstIndex(of: id), let j = ids.firstIndex(of: other) else { return nil }
        ids.swapAt(i, j)
        return attempt { try store.setPriorities(ids) }
    }

    // MARK: private

    private static let gone = "That rule no longer exists"

    private func neighbour(of id: UUID, up: Bool) -> UUID? {
        guard let flow = store.flows.first(where: { $0.id == id }), flow.status == .enabled else { return nil }
        let ids = store.enabled(flow.scope).map(\.id)
        guard let i = ids.firstIndex(of: id) else { return nil }
        let j = up ? i - 1 : i + 1
        return ids.indices.contains(j) ? ids[j] : nil
    }

    private func attempt(_ work: () throws -> Void) -> String? {
        do { try work(); return nil } catch FlowStore.EnableError.unknown { return Self.gone } catch { return "Couldn't save the rule" }
    }

    private func row(_ flow: Flow) -> Row {
        let report = FlowValidator.validate(flow, catalog: catalog)
        var seen = Set<String>()
        let actions = flow.nodes.compactMap { catalog[$0.kind] }
            .filter { $0.category == .action && seen.insert($0.id).inserted }.map(\.title)
        return Row(id: flow.id, name: flow.name, scope: flow.scope, status: flow.status,
                   summary: actions.isEmpty ? "No actions yet" : actions.joined(separator: ", "),
                   hasRiskyBlocks: !report.riskyNodes.isEmpty, problems: report.issues.map(\.message))
    }
}
```

Note on `summary`: it lists distinct action titles in node order, which for `quietApprovals` is "Auto-allow, Ask on watch" (nodes are added trigger, condition, autoAllow, askOnWatch).

- [ ] **Step 4: Run to verify it passes**

Run: `cd MacHost && swift test --filter FlowListModelTests 2>&1 | tail -8`
Expected: PASS, 11 tests.

- [ ] **Step 5: Full suite, then commit**

Run: `cd MacHost && swift test 2>&1 | tail -3` — all pass.

```bash
git add MacHost/Sources/HostCore/Flows/FlowListModel.swift MacHost/Tests/HostCoreTests/FlowListModelTests.swift
git commit -m "Add FlowListModel: rows, enable with confirmation, reorder, new rule"
```

---

### Task 8: FlowEditorModel

**Files:**
- Create: `MacHost/Sources/HostCore/Flows/FlowEditorModel.swift`
- Test: `MacHost/Tests/HostCoreTests/FlowEditorModelTests.swift`

**Interfaces:**
- Consumes: `FlowDraft`, `CanvasGeometry`, `CanvasPoint`, `DryRun`, `DryRunSample`, `DryRunResult`, `FlowStore.save`, `Param`.
- Produces `@MainActor @Observable FlowEditorModel`:
  - `init(flow: Flow, store: FlowStore, feedSamples: @escaping () -> [DryRunSample], catalog: Catalog = .v1)`.
  - Read state: `draft: FlowDraft`, `selection: UUID?` (settable), `pending: PendingConnection?` (`from: UUID`, `port: String`, `tip: CanvasPoint`), `isDirty`, `willDisableOnSave`, `returnedToDraft`, `saveError: String?`, `dryRun: DryRunResult?`, `selectedSample: String?` (settable), `whatIfApp: String` (settable), `var highlight: Set<UUID>`, `var flow: Flow`.
  - Operations: `@discardableResult addNode(_ kindID: String) -> UUID?`, `moveNode(_ id: UUID, to: CanvasPoint)`, `@discardableResult removeSelected() -> Bool`, `beginConnection(from: UUID, port: String, at: CanvasPoint)`, `dragConnection(to: CanvasPoint)`, `@discardableResult endConnection(at: CanvasPoint) -> Bool`, `disconnect(from: UUID, port: String)`, `setParam(_ node: UUID, _ name: String, _ value: Param?)`, `rename(_ name: String)`, `@discardableResult save() -> Bool`, `runDryRun()`, `issues(for: UUID) -> [FlowIssue]`.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import OnAirFlow
import Testing
@testable import HostCore

@MainActor
struct FlowEditorModelTests {
    func make(_ flow: Flow? = nil, samples: [DryRunSample] = []) -> (FlowEditorModel, FlowStore, URL) {
        let url = flowTestURL()
        let store = FlowStore(url: url)
        let model = FlowEditorModel(flow: flow ?? FlowDraft.blank(scope: .approval, name: "New rule").flow,
                                    store: store, feedSamples: { samples })
        return (model, store, url)
    }

    // MARK: editing

    @Test func addNodeSelectsItAndMarksTheEditorDirty() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        #expect(!m.isDirty)
        let id = try #require(m.addNode("cond.risk"))
        #expect(m.selection == id)
        #expect(m.isDirty)
        #expect(m.flow.nodes.count == 2)
    }

    @Test func newBlocksLandRightOfTheLastOne() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let a = try #require(m.addNode("cond.risk"))
        let b = try #require(m.addNode("action.askOnWatch"))
        let ax = try #require(m.flow.node(a)?.x), bx = try #require(m.flow.node(b)?.x)
        #expect(bx > ax + CanvasGeometry.nodeWidth)
    }

    @Test func removeSelectedRemovesTheBlockAndClearsSelection() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let id = try #require(m.addNode("cond.risk"))
        #expect(m.removeSelected())
        #expect(m.flow.node(id) == nil)
        #expect(m.selection == nil)
    }

    @Test func theStartingBlockCannotBeRemoved() {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        m.selection = m.flow.nodes[0].id
        #expect(!m.removeSelected())
        #expect(m.flow.nodes.count == 1)
        #expect(m.selection == m.flow.nodes[0].id)
    }

    @Test func movingABlockMarksDirtyButKeepsTheDryRun() throws {
        let (m, _, url) = make(FlowBuilder.quietApprovals()); defer { removeFlowTestDir(url) }
        m.runDryRun()
        #expect(m.dryRun != nil)
        m.moveNode(m.flow.nodes[1].id, to: CanvasPoint(x: 500, y: 300))
        #expect(m.isDirty)
        #expect(m.dryRun != nil) // position does not change what the rule does
    }

    @Test func changingWhatARuleDoesClearsTheDryRun() throws {
        let (m, _, url) = make(FlowBuilder.quietApprovals()); defer { removeFlowTestDir(url) }
        m.runDryRun()
        m.setParam(m.flow.nodes[1].id, "atMost", .choice("medium"))
        #expect(m.dryRun == nil)
        #expect(m.selectedSample == nil)
    }

    // MARK: wiring

    @Test func draggingFromAPortToABlockMakesAWire() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let trigger = m.flow.nodes[0].id
        let ask = try #require(m.addNode("action.askOnWatch"))
        let target = try #require(m.flow.node(ask))

        m.beginConnection(from: trigger, port: "next", at: CanvasPoint(x: 216, y: 70))
        #expect(m.pending == FlowEditorModel.PendingConnection(from: trigger, port: "next", tip: CanvasPoint(x: 216, y: 70)))
        m.dragConnection(to: CanvasPoint(x: target.x + 10, y: target.y + 10))
        #expect(m.pending?.tip == CanvasPoint(x: target.x + 10, y: target.y + 10))
        #expect(m.endConnection(at: CanvasPoint(x: target.x + 10, y: target.y + 10)))
        #expect(m.pending == nil)
        #expect(m.flow.edges == [Edge(from: trigger, port: "next", to: ask)])
    }

    @Test func droppingOnNothingLeavesTheOldWireAlone() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let trigger = m.flow.nodes[0].id
        let ask = try #require(m.addNode("action.askOnWatch"))
        let target = try #require(m.flow.node(ask))
        m.beginConnection(from: trigger, port: "next", at: CanvasPoint(x: 216, y: 70))
        m.endConnection(at: CanvasPoint(x: target.x + 1, y: target.y + 1))
        let wired = m.flow.edges

        m.beginConnection(from: trigger, port: "next", at: CanvasPoint(x: 216, y: 70))
        #expect(!m.endConnection(at: CanvasPoint(x: 2000, y: 2000)))
        #expect(m.pending == nil)
        #expect(m.flow.edges == wired)
    }

    @Test func droppingOnTheStartBlockIsRefused() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let ask = try #require(m.addNode("action.askOnWatch"))
        m.beginConnection(from: ask, port: "next", at: CanvasPoint(x: 0, y: 0))
        let trigger = m.flow.nodes[0]
        #expect(!m.endConnection(at: CanvasPoint(x: trigger.x + 5, y: trigger.y + 5)))
        #expect(m.flow.edges.isEmpty)
    }

    @Test func endConnectionWithoutABeginDoesNothing() {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        #expect(!m.endConnection(at: CanvasPoint(x: 10, y: 10)))
        #expect(!m.isDirty)
    }

    @Test func disconnectRemovesTheWire() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let ask = try #require(m.addNode("action.askOnWatch"))
        let trigger = m.flow.nodes[0].id
        m.beginConnection(from: trigger, port: "next", at: CanvasPoint(x: 0, y: 0))
        m.endConnection(at: CanvasPoint(x: (m.flow.node(ask)?.x ?? 0) + 5, y: (m.flow.node(ask)?.y ?? 0) + 5))
        m.disconnect(from: trigger, port: "next")
        #expect(m.flow.edges.isEmpty)
    }

    // MARK: saving

    @Test func savingWritesADraftToTheStoreAndClearsDirty() throws {
        let (m, store, url) = make(); defer { removeFlowTestDir(url) }
        m.rename("Mine")
        #expect(m.save())
        #expect(!m.isDirty)
        #expect(m.saveError == nil)
        #expect(store.flows.map(\.name) == ["Mine"])
        #expect(store.flows.first?.status == .draft)
        #expect(!m.returnedToDraft) // it was a draft already
    }

    @Test func aSavedDraftThatIsIncompleteIsStillSaved() throws {
        let (m, store, url) = make(); defer { removeFlowTestDir(url) }
        m.addNode("cond.app") // unconnected, "app" missing
        #expect(m.save())
        #expect(store.flows.count == 1)
    }

    @Test func editingAnEnabledRuleWarnsThenReturnsItToDraftOnSave() throws {
        let (_, store, url) = make(); defer { removeFlowTestDir(url) }
        let flow = FlowBuilder.muteAll(name: "Mute")
        try store.save(flow); try store.enable(flow.id, confirmingRisk: false)
        let enabled = try #require(store.flows.first)
        let m = FlowEditorModel(flow: enabled, store: store, feedSamples: { [] })

        #expect(m.willDisableOnSave)
        m.rename("Mute everything")
        #expect(m.save())
        #expect(m.returnedToDraft)
        #expect(!m.willDisableOnSave)
        #expect(store.flows.first?.status == .draft)
        #expect(store.enabled(.feed).isEmpty)
    }

    @Test func aFailedSaveKeepsTheEditsAndSaysSo() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "wc-flows-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // A corrupt file blocks saving (see FlowStore.load), so the store refuses every write.
        let file = dir.appending(path: "flows.json")
        try Data("not json".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) }
        let store = FlowStore(url: file)
        let m = FlowEditorModel(flow: FlowDraft.blank(scope: .feed, name: "x").flow, store: store, feedSamples: { [] })
        m.rename("y")

        #expect(!m.save())
        #expect(m.saveError == "Couldn't save the rule")
        #expect(m.isDirty)
        #expect(m.flow.name == "y")
    }

    // MARK: dry run

    @Test func approvalDryRunUsesWhatIfsAndTheAppName() throws {
        let (m, _, url) = make(FlowBuilder.quietApprovals()); defer { removeFlowTestDir(url) }
        m.runDryRun()
        #expect(m.dryRun?.rows.map(\.label) == ["Low risk", "Medium risk", "High risk"])
        m.whatIfApp = "  Terminal "
        m.runDryRun()
        #expect(m.dryRun?.rows.first?.label == "Low risk · Terminal")
    }

    @Test func feedDryRunUsesTheFeedSamples() throws {
        let sample = DryRunSample(id: "m1", label: "Mail · Hi",
                                  event: FlowEvent(scope: .feed, source: "macApp", app: "Mail", text: "Hi"))
        let (m, _, url) = make(FlowBuilder.muteAll(), samples: [sample]); defer { removeFlowTestDir(url) }
        m.runDryRun()
        #expect(m.dryRun?.rows.map(\.label) == ["Mail · Hi"])
        #expect(m.dryRun?.matchedCount == 1)
    }

    @Test func dryRunSelectsTheFirstMatchAndHighlightsItsBlocks() throws {
        let (m, _, url) = make(FlowBuilder.quietApprovals()); defer { removeFlowTestDir(url) }
        m.runDryRun()
        #expect(m.selectedSample == "risk:low")
        #expect(m.highlight == Set(m.flow.nodes.prefix(3).map(\.id))) // trigger, condition, auto-allow
        m.selectedSample = "risk:high"
        #expect(m.highlight == Set([m.flow.nodes[0].id, m.flow.nodes[1].id, m.flow.nodes[3].id])) // ... ask on watch
    }

    @Test func dryRunOnABrokenRuleHighlightsNothing() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let app = try #require(m.addNode("cond.app")) // unconnected and missing "app"
        _ = app
        m.runDryRun()
        #expect(m.dryRun?.problem == "Fix the highlighted blocks first")
        #expect(m.highlight.isEmpty)
    }

    @Test func issuesAreReportedPerBlock() throws {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        let app = try #require(m.addNode("cond.app"))
        #expect(m.issues(for: app).contains(.missingParam(node: app, name: "app")))
    }
}
```

`PendingConnection` must be `Equatable`.

Notes for the test of the failed save: `PrivateFile.write` into a `0o000` directory fails, and `FlowStore.load` on an unreadable directory takes the `saveBlocked` path; either way `save` must throw. If the sandbox the tests run in cannot enforce POSIX permissions (running as root), replace this setup with a `FlowStore` whose file is a corrupt file whose quarantine fails — but first try the permissions version.

- [ ] **Step 2: Run to verify it fails**

Run: `cd MacHost && swift test --filter FlowEditorModelTests 2>&1 | tail -8`
Expected: compile error "cannot find 'FlowEditorModel' in scope".

- [ ] **Step 3: Implement**

```swift
import Foundation
import Observation
import OnAirFlow

/// The state behind one open rule in the editor. Edits go to a `FlowDraft`; only `save` touches
/// the store, and the store always keeps a draft.
@MainActor @Observable
public final class FlowEditorModel {
    /// A wire being dragged: from an output port to wherever the pointer is.
    public struct PendingConnection: Equatable {
        public let from: UUID
        public let port: String
        public var tip: CanvasPoint
    }

    public private(set) var draft: FlowDraft
    public var selection: UUID?
    public private(set) var pending: PendingConnection?
    public private(set) var isDirty = false
    /// The rule was on when opened; saving will turn it off until it is enabled again.
    public private(set) var willDisableOnSave: Bool
    /// The last save turned an enabled rule off.
    public private(set) var returnedToDraft = false
    public private(set) var saveError: String?
    public private(set) var dryRun: DryRunResult?
    /// Which dry-run row is highlighted on the canvas.
    public var selectedSample: String?
    /// Optional app name for approval what-ifs.
    public var whatIfApp = ""

    @ObservationIgnored private let store: FlowStore
    @ObservationIgnored private let feedSamples: () -> [DryRunSample]

    public init(flow: Flow, store: FlowStore, feedSamples: @escaping () -> [DryRunSample], catalog: Catalog = .v1) {
        self.draft = FlowDraft(flow: flow, catalog: catalog)
        self.store = store
        self.feedSamples = feedSamples
        self.willDisableOnSave = flow.status == .enabled
    }

    public var flow: Flow { draft.flow }

    /// The blocks the selected dry-run row passed through.
    public var highlight: Set<UUID> {
        dryRun?.rows.first { $0.id == selectedSample }?.visited ?? []
    }

    public func issues(for node: UUID) -> [FlowIssue] { draft.issues(for: node) }

    // MARK: blocks

    @discardableResult
    public func addNode(_ kindID: String) -> UUID? {
        guard let id = draft.addNode(kindID, at: CanvasGeometry.freeSpot(in: draft.flow)) else { return nil }
        selection = id
        edited()
        return id
    }

    /// Position only: it does not change what the rule does, so a dry run stays valid.
    public func moveNode(_ id: UUID, to point: CanvasPoint) {
        draft.moveNode(id, to: point)
        isDirty = true
    }

    @discardableResult
    public func removeSelected() -> Bool {
        guard let id = selection, draft.removeNode(id) else { return false }
        selection = nil
        edited()
        return true
    }

    public func setParam(_ node: UUID, _ name: String, _ value: Param?) {
        draft.setParam(node, name, value)
        edited()
    }

    public func rename(_ name: String) {
        draft.rename(name)
        isDirty = true
        saveError = nil
    }

    // MARK: wires

    public func beginConnection(from node: UUID, port: String, at point: CanvasPoint) {
        pending = PendingConnection(from: node, port: port, tip: point)
    }

    public func dragConnection(to point: CanvasPoint) {
        pending?.tip = point
    }

    /// Finishes the drag. True when a wire was made; dropping anywhere else changes nothing.
    @discardableResult
    public func endConnection(at point: CanvasPoint) -> Bool {
        guard let wire = pending else { return false }
        pending = nil
        guard let target = CanvasGeometry.inputNode(at: point, in: draft.flow, catalog: draft.catalog, excluding: wire.from),
              draft.connect(from: wire.from, port: wire.port, to: target)
        else { return false }
        edited()
        return true
    }

    public func disconnect(from node: UUID, port: String) {
        draft.disconnect(from: node, port: port)
        edited()
    }

    // MARK: save and dry run

    /// Stores the rule as a draft. Incomplete rules save fine; they just cannot be enabled.
    @discardableResult
    public func save() -> Bool {
        do {
            try store.save(draft.flow)
            isDirty = false
            saveError = nil
            if willDisableOnSave { returnedToDraft = true; willDisableOnSave = false }
            return true
        } catch {
            saveError = "Couldn't save the rule"
            return false
        }
    }

    public func runDryRun() {
        let app = whatIfApp.trimmingCharacters(in: .whitespacesAndNewlines)
        let samples = draft.flow.scope == .feed
            ? feedSamples()
            : DryRunSample.approvalWhatIfs(app: app.isEmpty ? nil : app, catalog: draft.catalog)
        let result = DryRun.run(draft.flow, samples: samples, catalog: draft.catalog)
        dryRun = result
        selectedSample = result.rows.first { $0.matched }?.id ?? result.rows.first?.id
    }

    /// Something that changes what the rule does: an old dry run no longer describes it.
    private func edited() {
        isDirty = true
        dryRun = nil
        selectedSample = nil
        saveError = nil
    }
}
```

- [ ] **Step 4: Run to verify it passes**

Run: `cd MacHost && swift test --filter FlowEditorModelTests 2>&1 | tail -8`
Expected: PASS, 20 tests. (If `aFailedSaveKeepsTheEditsAndSaysSo` cannot fail because the tests run as root, apply the fallback in the note above and keep the assertion.)

- [ ] **Step 5: Full suite, then commit**

Run: `cd MacHost && swift test 2>&1 | tail -3` — all pass (≈490 tests).

```bash
git add MacHost/Sources/HostCore/Flows/FlowEditorModel.swift MacHost/Tests/HostCoreTests/FlowEditorModelTests.swift
git commit -m "Add FlowEditorModel: selection, wiring, save-as-draft and dry run"
```

---

### Task 9: The SwiftUI views

No unit tests: the views only draw the models above and forward gestures. Task 10 builds and checks them by hand.

**Files:**
- Modify: `Apps/project.yml` (link `OnAirFlow` into `OnAirMac`)
- Create: `MacHost/Sources/OnAirHost/Rules/RuleTint.swift`
- Create: `MacHost/Sources/OnAirHost/Rules/RulesView.swift`
- Create: `MacHost/Sources/OnAirHost/Rules/FlowEditorView.swift`
- Create: `MacHost/Sources/OnAirHost/Rules/FlowCanvasView.swift`
- Create: `MacHost/Sources/OnAirHost/Rules/InspectorView.swift`
- Create: `MacHost/Sources/OnAirHost/Rules/DryRunPanel.swift`
- Modify: `MacHost/Sources/OnAirHost/MainWindow.swift` (replace the placeholder)

**Interfaces:**
- Consumes: everything from Tasks 2–8; `Host.flowStore`, `Host.feed.recentSamples()`; the existing `GlassCard(padding:radius:)`, `EmptyGlass(title:symbol:message:)`, `SectionTitle(_:)` and `.skyGlass(in:)` helpers.
- Produces: `RulesView(host:)`.

- [ ] **Step 1: Link `OnAirFlow` into the Mac app**

In `Apps/project.yml`, under `OnAirMac.dependencies`, after the `HostCore` entry add:

```yaml
      - package: MacHost
        product: OnAirFlow
```

- [ ] **Step 2: `RuleTint.swift`**

```swift
import OnAirFlow
import SwiftUI

extension Tint {
    var color: Color {
        switch self {
        case .trigger: Color(red: 0.12, green: 0.2, blue: 0.31)
        case .condition: Color(red: 0.93, green: 0.62, blue: 0.13)
        case .state: Color(red: 0.24, green: 0.5, blue: 0.92)
        case .action: Color(red: 0.2, green: 0.7, blue: 0.45)
        case .risky: Color(red: 0.86, green: 0.27, blue: 0.27)
        }
    }
}
```

- [ ] **Step 3: `RulesView.swift`**

```swift
import HostCore
import OnAirFlow
import SwiftUI

/// The Rules pane: the list of rules, or the editor for one.
struct RulesView: View {
    let host: Host
    @State private var list: FlowListModel
    @State private var editor: FlowEditorModel?
    @State private var confirming: (id: UUID, summary: FlowListModel.RiskSummary)?
    @State private var message: String?

    init(host: Host) {
        self.host = host
        _list = State(initialValue: FlowListModel(store: host.flowStore))
    }

    var body: some View {
        if let editor {
            FlowEditorView(model: editor, onClose: { self.editor = nil })
        } else {
            listBody
        }
    }

    private var listBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if let problem = list.loadProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                }
                if let message {
                    Label(message, systemImage: "exclamationmark.circle.fill").font(.caption).foregroundStyle(.red)
                }
                if list.isEmpty {
                    EmptyGlass(title: "No rules yet", symbol: "point.3.connected.trianglepath.dotted",
                               message: "Draw how OnAir treats notifications and approvals. Nothing runs until you turn it on.")
                        .frame(minHeight: 280)
                } else {
                    section("On · Approvals", rows: list.enabled(.approval))
                    section("On · Notifications", rows: list.enabled(.feed))
                    section("Drafts", rows: list.drafts)
                }
            }
            .padding(18)
        }
        .sheet(isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
            if let confirming {
                EnableConfirmSheet(summary: confirming.summary,
                                   onConfirm: { enable(confirming.id, confirmingRisk: true); self.confirming = nil },
                                   onCancel: { self.confirming = nil })
            }
        }
    }

    private var header: some View {
        HStack {
            Text("Rules").font(.system(.largeTitle, design: .rounded, weight: .bold))
            Spacer()
            Menu {
                Button("Approvals rule") { open(list.makeNew(scope: .approval)) }
                Button("Notifications rule") { open(list.makeNew(scope: .feed)) }
            } label: {
                Label("New rule", systemImage: "plus")
            }
            .buttonStyle(.glass)
            .menuIndicator(.hidden)
        }
    }

    @ViewBuilder
    private func section(_ title: String, rows: [FlowListModel.Row]) -> some View {
        if !rows.isEmpty {
            SectionTitle(title)
            ForEach(rows) { row in ruleRow(row) }
        }
    }

    private func ruleRow(_ row: FlowListModel.Row) -> some View {
        GlassCard(padding: 12, radius: 22) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(row.name).font(.system(.body, design: .rounded, weight: .semibold))
                        if row.hasRiskyBlocks {
                            Image(systemName: "exclamationmark.shield.fill").foregroundStyle(Tint.risky.color)
                                .help("Can act without asking you")
                        }
                    }
                    Text(row.summary).font(.caption).foregroundStyle(.secondary)
                    if row.status == .draft, let problem = row.problems.first {
                        Text(problem).font(.caption).foregroundStyle(.orange)
                    }
                }
                Spacer()
                if row.status == .enabled {
                    Button { message = list.move(row.id, up: true) } label: { Image(systemName: "chevron.up") }
                        .disabled(!list.canMove(row.id, up: true))
                    Button { message = list.move(row.id, up: false) } label: { Image(systemName: "chevron.down") }
                        .disabled(!list.canMove(row.id, up: false))
                }
                Toggle("On", isOn: Binding(
                    get: { row.status == .enabled },
                    set: { on in on ? enable(row.id, confirmingRisk: false) : (message = list.disable(row.id)) }))
                    .toggleStyle(.switch).labelsHidden()
                Button("Edit") { edit(row.id) }.buttonStyle(.glass)
                Menu {
                    Button("Delete", role: .destructive) { message = list.delete(row.id) }
                } label: { Image(systemName: "ellipsis") }
                    .menuIndicator(.hidden)
            }
            .buttonStyle(.borderless)
        }
    }

    private func enable(_ id: UUID, confirmingRisk: Bool) {
        switch list.enable(id, confirmingRisk: confirmingRisk) {
        case .enabled: message = nil
        case .needsConfirmation(let summary): confirming = (id, summary)
        case .invalid(let lines): message = lines.joined(separator: ". ")
        case .failed(let text): message = text
        }
    }

    private func edit(_ id: UUID) {
        guard let flow = host.flowStore.flows.first(where: { $0.id == id }) else { return }
        open(flow)
    }

    private func open(_ flow: Flow) {
        message = nil
        editor = FlowEditorModel(flow: flow, store: host.flowStore, feedSamples: { host.feed.recentSamples() })
    }
}

/// The only place a rule that can act on its own is switched on: the user reads what it can do
/// and presses the button on the Mac.
struct EnableConfirmSheet: View {
    let summary: FlowListModel.RiskSummary
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Turn on “\(summary.flowName)”?", systemImage: "exclamationmark.shield.fill")
                .font(.system(.title3, design: .rounded, weight: .semibold))
                .foregroundStyle(Tint.risky.color)
            Text("This rule will act without asking you first:")
            VStack(alignment: .leading, spacing: 6) {
                ForEach(summary.lines, id: \.self) { line in Label(line, systemImage: "bolt.fill") }
            }
            .font(.system(.body, design: .rounded, weight: .medium))
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Turn on", action: onConfirm).buttonStyle(.borderedProminent).tint(Tint.risky.color)
            }
        }
        .padding(22)
        .frame(width: 420)
    }
}
```

`Host.flowStore` is non-optional (`let flowStore = FlowStore(url: Host.flowsFile)`).

- [ ] **Step 4: `FlowEditorView.swift`**

```swift
import HostCore
import OnAirFlow
import SwiftUI

/// Toolbar, palette, canvas, inspector and dry-run panel for one rule.
struct FlowEditorView: View {
    @Bindable var model: FlowEditorModel
    let onClose: () -> Void
    @State private var confirmDiscard = false

    var body: some View {
        VStack(spacing: 10) {
            toolbar
            if model.willDisableOnSave {
                Label("Saving turns this rule off until you turn it on again.", systemImage: "info.circle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
            if model.returnedToDraft {
                Label("Saved. This rule is off until you turn it on.", systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = model.saveError {
                Label(error, systemImage: "exclamationmark.circle.fill").font(.caption).foregroundStyle(.red)
            }
            HStack(alignment: .top, spacing: 10) {
                palette.frame(width: 190)
                FlowCanvasView(model: model).skyGlass(in: .rect(cornerRadius: 22))
                InspectorView(model: model).frame(width: 250)
            }
            DryRunPanel(model: model)
        }
        .padding(14)
        .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard) {
            Button("Discard", role: .destructive, action: onClose)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button {
                if model.isDirty { confirmDiscard = true } else { onClose() }
            } label: { Label("Rules", systemImage: "chevron.left") }
                .buttonStyle(.glass)
            TextField("Rule name", text: Binding(get: { model.flow.name }, set: { model.rename($0) }))
                .textFieldStyle(.plain)
                .font(.system(.title3, design: .rounded, weight: .semibold))
            Text(model.flow.scope == .approval ? "Approvals" : "Notifications")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Dry run") { model.runDryRun() }.buttonStyle(.glass)
            Button("Save") { if model.save() { onClose() } }
                .buttonStyle(.glass).keyboardShortcut("s", modifiers: .command)
        }
    }

    private var palette: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Palette.sections(for: model.flow.scope, catalog: model.draft.catalog), id: \.title) { section in
                    SectionTitle(section.title)
                    ForEach(section.kinds, id: \.id) { kind in
                        Button { model.addNode(kind.id) } label: {
                            HStack {
                                Circle().fill(kind.tint.color).frame(width: 10, height: 10)
                                Text(kind.title).font(.system(.callout, design: .rounded, weight: .medium))
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .skyGlass(in: .rect(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(12)
        }
        .skyGlass(in: .rect(cornerRadius: 22))
    }
}
```

Closing after a successful save returns to the list (the list then shows the saved rule as a draft).

- [ ] **Step 5: `FlowCanvasView.swift`**

```swift
import HostCore
import OnAirFlow
import SwiftUI

/// The scrollable drawing area. Block positions are canvas points; the named "canvas" space is
/// shared by every gesture so a wire dragged from a port lands where the pointer is.
struct FlowCanvasView: View {
    @Bindable var model: FlowEditorModel
    private static let space = "canvas"

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                grid
                ForEach(model.flow.edges, id: \.self) { edge in edgeShape(edge) }
                pendingShape
                ForEach(model.flow.nodes) { node in
                    NodeCardView(model: model, node: node, space: Self.space)
                }
            }
            .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
            .coordinateSpace(name: Self.space)
            .contentShape(Rectangle())
            .onTapGesture { model.selection = nil }
        }
        .focusable()
        .onDeleteCommand { model.removeSelected() }
    }

    private var canvasSize: CGSize {
        let right = model.flow.nodes.map(\.x).max() ?? 0, bottom = model.flow.nodes.map(\.y).max() ?? 0
        return CGSize(width: max(1200, right + CanvasGeometry.nodeWidth + 400), height: max(800, bottom + 400))
    }

    private var grid: some View {
        Canvas { context, size in
            var x = 0.0
            while x < size.width {
                var y = 0.0
                while y < size.height {
                    context.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)), with: .color(.white.opacity(0.25)))
                    y += CanvasGeometry.grid * 2
                }
                x += CanvasGeometry.grid * 2
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func edgeShape(_ edge: Edge) -> some View {
        if let from = model.flow.node(edge.from), let to = model.flow.node(edge.to),
           let kind = model.draft.catalog[from.kind],
           let start = CanvasGeometry.outputAnchor(of: from, port: edge.port, kind: kind) {
            let curve = CanvasGeometry.curve(from: start, to: CanvasGeometry.inputAnchor(of: to))
            let lit = model.highlight.contains(from.id) && model.highlight.contains(to.id)
            WireShape(curve: curve)
                .stroke(lit ? Color.accentColor : Color.white.opacity(0.7), style: StrokeStyle(lineWidth: lit ? 3 : 2, lineCap: .round))
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var pendingShape: some View {
        if let wire = model.pending, let from = model.flow.node(wire.from), let kind = model.draft.catalog[from.kind],
           let start = CanvasGeometry.outputAnchor(of: from, port: wire.port, kind: kind) {
            WireShape(curve: CanvasGeometry.curve(from: start, to: wire.tip))
                .stroke(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [6, 5]))
                .allowsHitTesting(false)
        }
    }
}

extension Edge: Hashable {}

struct WireShape: Shape {
    let curve: CanvasCurve
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: curve.start.x, y: curve.start.y))
        path.addCurve(to: CGPoint(x: curve.end.x, y: curve.end.y),
                      control1: CGPoint(x: curve.control1.x, y: curve.control1.y),
                      control2: CGPoint(x: curve.control2.x, y: curve.control2.y))
        return path
    }
}

/// One block: title and settings summary, an input dot on the left and an output port per exit.
struct NodeCardView: View {
    @Bindable var model: FlowEditorModel
    let node: Node
    let space: String
    @State private var dragStart: CGPoint?

    var body: some View {
        let kind = model.draft.catalog[node.kind]
        let tint = kind?.tint ?? .action
        let selected = model.selection == node.id
        let lit = model.highlight.contains(node.id)
        let problems = model.issues(for: node.id)

        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 2) {
                Text(kind?.title ?? node.kind)
                    .font(.system(.callout, design: .rounded, weight: .semibold)).foregroundStyle(.white)
                let summary = kind.map { Inspector.summary(for: node, kind: $0) } ?? ""
                Text(summary.isEmpty ? " " : summary).font(.caption2).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
            }
            .padding(.horizontal, 12)
            .frame(width: CanvasGeometry.nodeWidth, height: CanvasGeometry.nodeHeight, alignment: .leading)
            .background(tint.color.opacity(0.85), in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14)
                .strokeBorder(selected ? Color.white : (lit ? Color.accentColor : Color.white.opacity(0.35)), lineWidth: selected || lit ? 3 : 1))
            .overlay(alignment: .topTrailing) {
                if !problems.isEmpty {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.yellow).padding(5)
                        .help(problems.map(\.message).joined(separator: "\n"))
                }
            }
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .named(space))
                    .onChanged { value in
                        let start = dragStart ?? CGPoint(x: node.x, y: node.y)
                        dragStart = start
                        model.selection = node.id
                        model.moveNode(node.id, to: CanvasPoint(x: start.x + value.translation.width, y: start.y + value.translation.height))
                    }
                    .onEnded { _ in dragStart = nil })
            .onTapGesture { model.selection = node.id }

            if let kind {
                if CanvasGeometry.acceptsInput(kind) {
                    Circle().fill(.white).frame(width: 10, height: 10)
                        .offset(x: -5, y: CanvasGeometry.nodeHeight / 2 - 5)
                }
                ForEach(kind.ports, id: \.self) { port in
                    if let at = CanvasGeometry.outputAnchor(of: node, port: port, kind: kind) {
                        portHandle(port: port, kind: kind, at: at)
                    }
                }
            }
        }
        .offset(x: node.x, y: node.y)
    }

    /// Ports sit just outside the right edge and carry their own drag, so dragging a port draws a
    /// wire while dragging the card body moves the block.
    private func portHandle(port: String, kind: NodeKind, at: CanvasPoint) -> some View {
        HStack(spacing: 4) {
            if kind.ports.count > 1 {
                Text(port).font(.system(size: 9, weight: .semibold, design: .rounded)).foregroundStyle(.white)
            }
            Circle().fill(.white).overlay(Circle().strokeBorder(kind.tint.color, lineWidth: 2)).frame(width: 14, height: 14)
        }
        .padding(4)
        .contentShape(Rectangle())
        .offset(x: CanvasGeometry.nodeWidth - (kind.ports.count > 1 ? 30 : 11) , y: at.y - node.y - 11)
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(space))
                .onChanged { value in
                    if model.pending == nil {
                        model.beginConnection(from: node.id, port: port, at: CanvasPoint(x: value.location.x, y: value.location.y))
                    }
                    model.dragConnection(to: CanvasPoint(x: value.location.x, y: value.location.y))
                }
                .onEnded { value in
                    model.endConnection(at: CanvasPoint(x: value.location.x, y: value.location.y))
                })
    }
}
```

Layout note: the port handle is drawn so its dot centres on the anchor `CanvasGeometry.outputAnchor` returns (right edge, spread vertically). If the label shifts the dot off the anchor in the manual check, drop the port label from the handle and show it in `.help(port)` instead; the anchor is what wires attach to.

- [ ] **Step 6: `InspectorView.swift`**

```swift
import HostCore
import OnAirFlow
import SwiftUI

/// The settings form for the selected block, generated from its kind's schema.
struct InspectorView: View {
    @Bindable var model: FlowEditorModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let node = model.selection.flatMap({ model.flow.node($0) }), let kind = model.draft.catalog[node.kind] {
                    Label(kind.title, systemImage: "circle.fill")
                        .font(.system(.headline, design: .rounded)).foregroundStyle(kind.tint.color)
                    if kind.risk == .risky {
                        Label("Acts without asking you", systemImage: "exclamationmark.shield.fill")
                            .font(.caption).foregroundStyle(Tint.risky.color)
                    }
                    ForEach(Inspector.fields(for: kind), id: \.name) { field in
                        fieldRow(node, field, kind)
                    }
                    let problems = model.issues(for: node.id)
                    ForEach(Array(problems.enumerated()), id: \.offset) { _, issue in
                        Label(issue.message, systemImage: "exclamationmark.circle.fill").font(.caption).foregroundStyle(.red)
                    }
                    wires(node, kind)
                    if kind.category != .trigger {
                        Button("Delete block", role: .destructive) { model.removeSelected() }.buttonStyle(.glass)
                    }
                } else {
                    Text("Select a block to edit it.").foregroundStyle(.secondary)
                    Text("Drag from a block's dot to another block to connect them.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .skyGlass(in: .rect(cornerRadius: 22))
    }

    @ViewBuilder
    private func fieldRow(_ node: Node, _ field: InspectorField, _ kind: NodeKind) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(field.label + (field.required ? "" : " (optional)")).font(.caption).foregroundStyle(.secondary)
            switch field.control {
            case .text:
                TextField(field.label, text: Binding(
                    get: { node.string(field.name) ?? "" },
                    set: { model.setParam(node.id, field.name, $0.isEmpty ? nil : .string($0)) }))
                    .textFieldStyle(.roundedBorder)
            case .number(let range):
                Stepper(value: Binding(
                    get: { node.int(field.name) ?? range?.lowerBound ?? 0 },
                    set: { model.setParam(node.id, field.name, .int($0)) }),
                        in: range ?? Int.min...Int.max) {
                    Text("\(node.int(field.name) ?? range?.lowerBound ?? 0)")
                }
            case .toggle:
                Toggle(field.label, isOn: Binding(
                    get: { if case .bool(true)? = node.params[field.name] { true } else { false } },
                    set: { model.setParam(node.id, field.name, .bool($0)) })).labelsHidden()
            case .picker(let choices):
                Picker(field.label, selection: Binding(
                    get: { node.choice(field.name) ?? choices.first ?? "" },
                    set: { model.setParam(node.id, field.name, .choice($0)) })) {
                    ForEach(choices, id: \.self) { Text($0.capitalized).tag($0) }
                }
                .labelsHidden()
            case .tags:
                TextField("word, word, …", text: Binding(
                    get: { (node.list(field.name) ?? []).joined(separator: ", ") },
                    set: { text in
                        let words = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        model.setParam(node.id, field.name, words.isEmpty ? nil : .list(words))
                    }))
                    .textFieldStyle(.roundedBorder)
            case .duration:
                durationRow(node, field)
            }
        }
    }

    /// Minutes in the UI, seconds in the flow. An optional duration has a switch to turn it on.
    @ViewBuilder
    private func durationRow(_ node: Node, _ field: InspectorField) -> some View {
        let seconds = node.duration(field.name)
        if !field.required {
            Toggle("Use timeout", isOn: Binding(
                get: { seconds != nil },
                set: { model.setParam(node.id, field.name, $0 ? .duration(300) : nil) }))
        }
        if let seconds {
            Stepper(value: Binding(
                get: { max(1, Int((seconds / 60).rounded())) },
                set: { model.setParam(node.id, field.name, .duration(Double($0) * 60)) }), in: 1...1440) {
                Text("\(max(1, Int((seconds / 60).rounded()))) min")
            }
        }
    }

    @ViewBuilder
    private func wires(_ node: Node, _ kind: NodeKind) -> some View {
        let wired = kind.ports.filter { model.flow.edge(from: node.id, port: $0) != nil }
        if !wired.isEmpty {
            SectionTitle("Connections")
            ForEach(wired, id: \.self) { port in
                Button("Disconnect “\(port)”") { model.disconnect(from: node.id, port: port) }.buttonStyle(.glass)
            }
        }
    }
}
```

- [ ] **Step 7: `DryRunPanel.swift`**

```swift
import HostCore
import OnAirFlow
import SwiftUI

/// Dry-run results below the canvas. Selecting a row lights up the blocks the run passed through.
struct DryRunPanel: View {
    @Bindable var model: FlowEditorModel

    var body: some View {
        if let result = model.dryRun {
            GlassCard(padding: 12, radius: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(result.problem ?? "\(result.matchedCount) of \(result.rows.count) would match")
                            .font(.system(.callout, design: .rounded, weight: .semibold))
                        Spacer()
                        if model.flow.scope == .approval {
                            TextField("App name (optional)", text: $model.whatIfApp)
                                .textFieldStyle(.roundedBorder).frame(width: 180)
                                .onSubmit { model.runDryRun() }
                        }
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(result.rows) { row in
                                Button { model.selectedSample = row.id } label: {
                                    HStack {
                                        Image(systemName: row.matched ? "checkmark.circle.fill" : "minus.circle")
                                            .foregroundStyle(row.matched ? Color.green : Color.secondary)
                                        Text(row.label).lineLimit(1)
                                        Spacer()
                                        Text(outcome(row)).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    .padding(.vertical, 3).padding(.horizontal, 6)
                                    .background(model.selectedSample == row.id ? Color.accentColor.opacity(0.18) : .clear,
                                                in: .rect(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 120)
                    Text(footnote).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func outcome(_ row: DryRunRow) -> String {
        if let state = row.movesTo { return "Moves to state “\(state)”" }
        return row.actions.isEmpty ? "No change" : row.actions.joined(separator: ", ")
    }

    private var footnote: String {
        model.flow.scope == .feed
            ? "Tried on the notifications OnAir holds now. Items an enabled rule already muted are not shown. Nothing is done."
            : "Tried on made-up requests at each risk level. Nothing is done."
    }
}
```

- [ ] **Step 8: Replace the placeholder in `MainWindow.swift`**

Change `case .rules: Text("Rules")` to:

```swift
        case .rules: RulesView(host: host)
```

- [ ] **Step 9: Commit (build is Task 10)**

```bash
git add Apps/project.yml MacHost/Sources/OnAirHost
git commit -m "Add the Rules list and canvas editor views"
```

---

### Task 10: Build and manual checks

**Files:** none new; fixes found here go in the file they belong to.

- [ ] **Step 1: Generate the project and build**

Run:

```bash
cd Apps && xcodegen generate && xcodebuild -project OnAir.xcodeproj -scheme OnAirMac -destination 'platform=macOS' build 2>&1 | tail -15
```

Expected: `** BUILD SUCCEEDED **`. Fix compile errors in the Task 9 views (typical: a helper's exact signature, `Edge: Hashable` already declared elsewhere, `@Bindable` on a `@State`-owned model). `Apps/OnAir.xcodeproj` is git-ignored, so generation is required after adding files.

- [ ] **Step 2: Full package tests**

Run: `cd MacHost && swift test 2>&1 | tail -4`
Expected: all pass. Baseline was 421 tests in 57 suites; this plan adds about 70 tests in 7 new suites.

- [ ] **Step 3: Run the app and walk the checklist**

Launch the Mac app (`./run-host.sh` if present at the repo root, otherwise run the `OnAirMac` scheme from Xcode) and check each item. Tick them in this plan as they pass.

- [ ] Sidebar shows "Rules" between Activity and Preferences; empty state reads "No rules yet".
- [ ] New rule ▸ Approvals rule opens the editor with one dark-blue "Approval requested" block; the palette has Conditions, States and Actions, risky actions last and red.
- [ ] Clicking palette entries adds blocks to the right of the last one; blocks snap to the grid and drag smoothly; positions persist after Save and reopen.
- [ ] Dragging from a block's port to another block draws a wire; dropping on empty canvas or on the start block does nothing; dragging a wired port to a new block replaces the wire.
- [ ] A new "App is" block shows a yellow warning and "“App” is required" until the name is typed; "Not connected to the start" shows until it is wired.
- [ ] Inspector: stepper for "Time window" hours, picker for "Risk is at most", comma-separated words for "Text has a word", minutes plus "Use timeout" for State; "Disconnect" buttons remove wires; "Delete block" and the Delete key remove a block and its wires; the start block cannot be deleted.
- [ ] Dry run on an approval rule lists Low/Medium/High risk rows; selecting a row lights its path (accent outline and wire); typing an app name and pressing Return re-runs it. Editing a setting clears the results; moving a block does not.
- [ ] Dry run on a feed rule uses the live Activity items; with no items it says "Nothing to try yet…"; with an incomplete rule it says "Fix the highlighted blocks first".
- [ ] Save returns to the list with the rule under Drafts. Turning on a rule with Auto-allow shows the red confirm sheet listing "Auto-allow — acts without asking you"; Cancel leaves it off; "Turn on" enables it; a rule with only safe blocks turns on without the sheet.
- [ ] Editing an enabled rule shows "Saving turns this rule off until you turn it on again."; after Save it appears under Drafts.
- [ ] Two enabled rules in one scope reorder with the arrows; the first has no up arrow, the last no down arrow.
- [ ] Delete from the ⋯ menu removes the rule. Quit and relaunch: rules and order persist. Appearance matches the other panes (glass cards, rounded fonts) in light and dark.

- [ ] **Step 4: Commit any fixes**

```bash
git add -A MacHost Apps/project.yml
git commit -m "Fix issues found building and trying the rules editor"
```

(Skip if there were none.)

---

## Self-review

**Spec coverage** (spec "Canvas UI", "Dry run", "Enable", "Testing → UI"):

| Spec requirement | Task |
|---|---|
| "Rules" item in the sidebar; list with enabled in priority order, then drafts | 1, 7, 9 |
| "New flow" | 7 (`makeNew`), 9 |
| "Create with AI" | Deferred to plan 3 (Ruling R6) |
| Glass palette, color-coded categories | 3 (`Tint`, `Palette`), 9 (`RuleTint`) |
| Canvas where nodes drag and ports connect by dragging | 2, 4, 8, 9 |
| Inspector generated from the selected node's params schema | 3 (`Inspector.fields`), 9 |
| An "any" badge marks the all-states transition | The "Any state" block has its own title and the state tint; no extra badge (the block is itself the marker) |
| Dry run replays recent in-memory events, highlights the trace, performs no actions | 6, 8, 9 |
| Enable: a flow with risky nodes shows what it can do, requires a confirm on the Mac | 7, 9 (`EnableConfirmSheet`) |
| Editing an enabled flow returns it to draft | 8 (`willDisableOnSave`, `returnedToDraft`), 9 |
| Validator errors shown on the offending nodes | 3 (`FlowIssue.node`/`message`), 4, 9 |
| "UI: view-model tests for connect, delete, enable-with-confirm and edit-returns-to-draft" | 4, 7, 8 |
| Only the Mac UI can create, edit or enable | No new protocol surface is added; Global Constraints |

Spec says "ports connect by dragging" and "nodes drag": covered. "Device role" condition and the other deferred kinds are plan-1 deferrals, not UI work.

**Placeholder scan:** no TBD/TODO. Two conditional notes are explicit fallbacks with a stated action (the port-label layout in Task 9 and the root-permission fallback in Task 8), not open work.

**Type consistency:** `CanvasPoint`/`CanvasGeometry` (Task 2) are used unchanged in Tasks 4, 8, 9. `FlowDraft` methods `addNode/moveNode/removeNode/connect/disconnect/setParam/rename/report/issues(for:)` (Task 4) match their uses in `FlowEditorModel` (Task 8) and the views. `Inspector.defaultValue/fields/label/summary/describe` (Task 3) match Tasks 4, 6, 7, 9. `DryRunSample.approvalWhatIfs(app:catalog:)` and `DryRun.run(_:samples:catalog:)` (Task 6) match Task 8. `FlowListModel` API (Task 7) matches `RulesView`. `FlowEditorModel` API (Task 8) matches the views, including `beginConnection(from:port:at:)`.

**Review Focus coverage:** items 1–4 in Task 4 tests (`theTriggerCannotBeRemoved`, `connectRejects…`, `connectingAnAlreadyWiredPortReplacesTheEdge`, `removingABlockRemovesItsWires`), 2 also in Task 8; 5 in Task 6; 6 in Task 8; 7 in Task 7; 8 in Tasks 5 and 7.
