# Rule Flows: Engine, Registry, Persistence and Integration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add the `OnAirFlow` library (flow model, node registry, validator, pure engine) and wire enabled flows into the feed pipeline and the approval path, with private on-disk persistence.

**Architecture:** `OnAirFlow` is a Foundation-only SwiftPM target with no dependency on `HostCore`. A `Flow` is Codable JSON (nodes and edges); a registry of `NodeKind`s describes what each node may do; a pure `Engine` walks the graph and returns the actions to take. `HostCore` owns persistence (`FlowStore`, `FlowStateStore`), a `FlowRunner` that picks the first matching enabled flow, and two integration points: a feed stage in `FeedEngine.ingest` and an interceptor in `PromptHub.post`. Everything fails closed: no match or any error means today's behavior.

**Tech Stack:** Swift 6.2, SwiftPM (`MacHost/Package.swift`), Swift Testing, CryptoKit (state-file key hashing).

**Spec:** `docs/superpowers/specs/2026-10-09-rule-flows-design.md`. Design mockups: Brilliant canvas "OnAir — Flight UI redesign", frames "Rules · …".

## Global Constraints

- All commands run from the mac-app worktree: `/Users/alannguyen/Documents/Alan's Project/watchClaw/.claude/worktrees/mac-app`. Package commands run in `MacHost/`. Branch: `refactor/architecture-pass` (or a child branch of it if the controller says so).
- Swift 6.2, macOS 26. Tests use Swift Testing (`import Testing`, `@Test`, `#expect`). Types touching UI-observed state are `@MainActor`.
- Notification text and sender keys are never written to `flows.json`, the state file, a trace, or a log. Logs carry flow ids and counts only.
- Tests never read the real notification database (use `URL(filePath: "/nonexistent")` as the existing tests do) and never open System Settings.
- Never run `MacHost/run-host.sh` or relaunch the real Mac host app. Never `git add` anything under `Apps/OnAir.xcodeproj` (untracked, generated).
- Do not edit `Shared/OnAirKit/Sources/OnAirKit/Sky+SwiftUI.swift`, `Apps/Watch/PromptScreen.swift`, or theme/weather visual files.
- Invariants that stay byte-identical: UserDefaults keys `pairedMac` and `pendingUnpair`, Keychain service `onair.device.key`, Codable shapes of `Message`, `Frame`, `PairedMac`, `devices.json`, `feedback.json`.
- No bare `git stash`. No attribution lines in commit messages.
- Files `flows.json` and `flow-state.json` live in `URL.applicationSupportDirectory.appending(path: "OnAir/")` and are written only through `PrivateFile.write` (0600 file, 0700 folder).
- Flows are saved only as drafts. Only `FlowStore.enable` can make a flow enabled, and a flow with risky nodes needs `confirmingRisk: true`.

## Rulings (differences from the spec, made while planning)

| Spec says | This plan does | Why |
|---|---|---|
| Edges may carry a guard | Guards are ordinary condition nodes between states | The graph already expresses it; one less concept |
| `Flow.schemaVersion` | Version lives in the file header (`flows.json`) | One version to check; a newer file is quarantined whole |
| Actions: route to watch/iPhone, Mac action; condition: device role | Not in this plan | No routing mechanism exists for feed items or approvals today, Mac actions need the confirm UX of plan 2, and the device role isn't known at either integration point. They arrive as new registry kinds later with no engine change |
| Timed state transitions run automatically | The engine implements `advance(...)` and it is tested, but nothing calls it yet | A timer service belongs with the editor (plan 2) where a user can build a timed flow |
| `RolePolicy` may veto auto-allow | A small rule in `ApprovalFlowGate`: `high`-risk prompts are never auto-allowed | `RolePolicy` is about message senders, not risk; the existing rule is "high risk needs hold-to-confirm on the watch" |

User-visible effect of this plan alone: none. Flows can be written to `flows.json` as drafts, but enabling needs the Mac UI of plan 2. Behavior is proven by tests.

## Review Focus

Inputs the spec implies but the task tests would not otherwise exercise. Each has a test in the named task.

1. A flow from a newer OnAir with an unknown node kind or param type must be invalid and ignored, never crash the host or the engine (Tasks 1, 3, 5).
2. A `high`-risk approval with an auto-allow flow must still ask the watch (Task 8).
3. A CLI-style prompt whose option ids are `"1"`, `"2"` (no allow/deny ids) with an auto-allow flow must still ask the watch (Task 8).
4. A feed flow that mutes everything must not drop pending approvals from the feed (Task 7).
5. A time window that crosses midnight (22 to 7) must match at 23:00 and 03:00 and not at 12:00 (Task 4).
6. The state file must not contain the raw item id (Task 6).

## File Structure

| File | Responsibility |
|---|---|
| `MacHost/Package.swift` | Add `OnAirFlow` target, product and `OnAirFlowTests`; `HostCore` depends on `OnAirFlow` |
| `MacHost/Sources/OnAirFlow/Param.swift` | `Param`, `ParamType`, custom Codable |
| `MacHost/Sources/OnAirFlow/Flow.swift` | `Flow`, `Node`, `Edge`, param accessors |
| `MacHost/Sources/OnAirFlow/Registry.swift` | `Category`, `NodeRisk`, `ParamSpec`, `NodeKind`, `Catalog`, `KindID` |
| `MacHost/Sources/OnAirFlow/CatalogV1.swift` | `Catalog.v1`: the shipped node kinds |
| `MacHost/Sources/OnAirFlow/Validator.swift` | `FlowIssue`, `ValidationReport`, `FlowValidator` |
| `MacHost/Sources/OnAirFlow/Engine.swift` | `FlowEvent`, `ActionInvocation`, `Outcome`, `Engine` |
| `MacHost/Sources/HostCore/Flows/FlowStore.swift` | `flows.json` persistence, enable/disable rules |
| `MacHost/Sources/HostCore/Flows/FlowStateStore.swift` | Per-item state file keyed by salted hash |
| `MacHost/Sources/HostCore/Flows/FlowRunner.swift` | Picks the first matching enabled flow, records state |
| `MacHost/Sources/HostCore/Flows/FeedFlowStage.swift` | Feed event mapping and feed action application |
| `MacHost/Sources/HostCore/Flows/ApprovalFlowGate.swift` | Approval event mapping, decision to an `Option` |
| `MacHost/Sources/HostCore/Feed/FeedEngine.swift` | Run feed flows in `ingest` before the model |
| `MacHost/Sources/HostCore/PromptHub.swift` | `interceptor` hook in `post` |
| `MacHost/Sources/OnAirHost/OnAirHostApp.swift` | Create store and runner, connect them |
| `MacHost/Tests/OnAirFlowTests/*` | Engine-side tests and a `FlowBuilder` helper |
| `MacHost/Tests/HostCoreTests/Flow*Tests.swift` | Store, state, runner, feed and approval integration tests |

---

### Task 1: OnAirFlow target and the flow model

**Files:**
- Modify: `MacHost/Package.swift`
- Create: `MacHost/Sources/OnAirFlow/Param.swift`, `MacHost/Sources/OnAirFlow/Flow.swift`
- Create: `MacHost/Tests/OnAirFlowTests/FlowBuilder.swift`, `MacHost/Tests/OnAirFlowTests/FlowModelTests.swift`

**Interfaces:**
- Consumes: nothing.
- Produces: `Param` (`.string/.int/.bool/.choice/.list/.duration`), `ParamType`, `Flow`, `Flow.Status`, `Flow.Scope`, `Node`, `Edge`, `Flow.node(_:)`, `Flow.edge(from:port:)`, `Node.string/int/choice/list/duration(_:)`, and the test helper `FlowBuilder`.

- [ ] **Step 1: Add the target to Package.swift**

In `products` add `.library(name: "OnAirFlow", targets: ["OnAirFlow"]),`. In `targets`, before `HostCore`, add:

```swift
        // Flow model, node registry, validator and the pure engine. Foundation only, no UI.
        .target(name: "OnAirFlow"),
```

Change HostCore's dependencies to `["OnAirKit", "OnAirFlow", .product(name: "X509", package: "swift-certificates")]` and add after `HostCoreTests`:

```swift
        .testTarget(name: "OnAirFlowTests", dependencies: ["OnAirFlow"]),
```

Also add `"OnAirFlow"` to `HostCoreTests` dependencies (`["HostCore", "OnAirKit", "OnAirFlow"]`).

- [ ] **Step 2: Write the failing test**

Create `MacHost/Tests/OnAirFlowTests/FlowModelTests.swift`:

```swift
import Foundation
import Testing
@testable import OnAirFlow

struct FlowModelTests {
    @Test func flowRoundTripsThroughJSON() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.risk", ["atMost": .choice("low")])
        b.link(t, to: c)
        let flow = b.flow(scope: .approval, name: "Quiet")
        let data = try JSONEncoder().encode(flow)
        let back = try JSONDecoder().decode(Flow.self, from: data)
        #expect(back == flow)
    }

    @Test func everyParamTypeRoundTrips() throws {
        let params: [Param] = [.string("a"), .int(3), .bool(true), .choice("low"), .list(["x", "y"]), .duration(120)]
        for p in params {
            let back = try JSONDecoder().decode(Param.self, from: JSONEncoder().encode(p))
            #expect(back == p)
        }
    }

    @Test func unknownParamTypeFailsToDecodeInsteadOfCrashing() {
        let json = Data(#"{"type":"hologram","value":1}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(Param.self, from: json) }
    }

    @Test func accessorsReturnOnlyTheMatchingType() {
        let n = Node(id: UUID(), kind: "k", params: ["a": .string("s"), "b": .int(2), "c": .choice("low"),
                                                      "d": .list(["z"]), "e": .duration(5)], x: 0, y: 0)
        #expect(n.string("a") == "s")
        #expect(n.int("b") == 2)
        #expect(n.choice("c") == "low")
        #expect(n.list("d") == ["z"])
        #expect(n.duration("e") == 5)
        #expect(n.string("b") == nil)
        #expect(n.int("missing") == nil)
    }

    @Test func lookupFindsNodesAndEdgesByPort() {
        var b = FlowBuilder()
        let a = b.add("cond.risk"), y = b.add("action.autoAllow"), n = b.add("action.askOnWatch")
        b.link(a, "yes", to: y)
        b.link(a, "no", n)
        let flow = b.flow(scope: .approval)
        #expect(flow.node(a)?.kind == "cond.risk")
        #expect(flow.edge(from: a, port: "yes")?.to == y)
        #expect(flow.edge(from: a, port: "no")?.to == n)
        #expect(flow.edge(from: a, port: "maybe") == nil)
    }
}
```

Create `MacHost/Tests/OnAirFlowTests/FlowBuilder.swift`:

```swift
import Foundation
@testable import OnAirFlow

/// Builds small flows for tests.
struct FlowBuilder {
    var nodes: [Node] = []
    var edges: [Edge] = []

    @discardableResult
    mutating func add(_ kind: String, _ params: [String: Param] = [:]) -> UUID {
        let node = Node(id: UUID(), kind: kind, params: params, x: 0, y: 0)
        nodes.append(node)
        return node.id
    }

    mutating func link(_ from: UUID, _ port: String = "next", to: UUID) {
        edges.append(Edge(from: from, port: port, to: to))
    }

    func flow(scope: Flow.Scope, name: String = "Test", status: Flow.Status = .draft, priority: Int = 0) -> Flow {
        Flow(id: UUID(), name: name, status: status, scope: scope, priority: priority, nodes: nodes, edges: edges)
    }
}
```

- [ ] **Step 3: Run it to see it fail**

Run: `cd MacHost && swift test --filter OnAirFlowTests`
Expected: FAIL to build ("cannot find 'Flow' in scope").

- [ ] **Step 4: Implement**

Create `MacHost/Sources/OnAirFlow/Param.swift`:

```swift
import Foundation

public enum ParamType: String, Codable, Sendable, CaseIterable {
    case string, int, bool, choice, list, duration
}

/// A node parameter. A closed set of plain values, so a flow is always data: no nesting, no code.
public enum Param: Equatable, Sendable {
    case string(String)
    case int(Int)
    case bool(Bool)
    /// One of the values the node kind allows.
    case choice(String)
    case list([String])
    /// Seconds.
    case duration(Double)

    public var type: ParamType {
        switch self {
        case .string: .string
        case .int: .int
        case .bool: .bool
        case .choice: .choice
        case .list: .list
        case .duration: .duration
        }
    }
}

extension Param: Codable {
    private enum CodingKeys: String, CodingKey { case type, value }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "string": self = .string(try c.decode(String.self, forKey: .value))
        case "int": self = .int(try c.decode(Int.self, forKey: .value))
        case "bool": self = .bool(try c.decode(Bool.self, forKey: .value))
        case "choice": self = .choice(try c.decode(String.self, forKey: .value))
        case "list": self = .list(try c.decode([String].self, forKey: .value))
        case "duration": self = .duration(try c.decode(Double.self, forKey: .value))
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown param type \(type)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type.rawValue, forKey: .type)
        switch self {
        case .string(let v), .choice(let v): try c.encode(v, forKey: .value)
        case .int(let v): try c.encode(v, forKey: .value)
        case .bool(let v): try c.encode(v, forKey: .value)
        case .list(let v): try c.encode(v, forKey: .value)
        case .duration(let v): try c.encode(v, forKey: .value)
        }
    }
}
```

Create `MacHost/Sources/OnAirFlow/Flow.swift`:

```swift
import Foundation

/// A rule flow: nodes joined by edges. Pure data; the registry says what each node may do.
public struct Flow: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable { case draft, enabled }
    /// What the flow reacts to. A flow only ever sees events of its own scope.
    public enum Scope: String, Codable, Sendable { case feed, approval }

    public var id: UUID
    public var name: String
    public var status: Status
    public var scope: Scope
    /// Lower runs first.
    public var priority: Int
    public var nodes: [Node]
    public var edges: [Edge]

    public init(id: UUID = UUID(), name: String, status: Status = .draft, scope: Scope, priority: Int = 0,
                nodes: [Node] = [], edges: [Edge] = []) {
        self.id = id; self.name = name; self.status = status; self.scope = scope
        self.priority = priority; self.nodes = nodes; self.edges = edges
    }

    public func node(_ id: UUID) -> Node? { nodes.first { $0.id == id } }

    /// The edge leaving `node` through `port`. A port has at most one edge (the validator checks).
    public func edge(from node: UUID, port: String) -> Edge? {
        edges.first { $0.from == node && $0.port == port }
    }
}

public struct Node: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// Registry key, e.g. `cond.risk`.
    public var kind: String
    public var params: [String: Param]
    /// Canvas position. The engine ignores it.
    public var x: Double
    public var y: Double

    public init(id: UUID = UUID(), kind: String, params: [String: Param] = [:], x: Double = 0, y: Double = 0) {
        self.id = id; self.kind = kind; self.params = params; self.x = x; self.y = y
    }
}

public struct Edge: Codable, Equatable, Sendable {
    public var from: UUID
    /// Output port of `from`, e.g. `yes`, `no`, `next`, `timeout`.
    public var port: String
    public var to: UUID

    public init(from: UUID, port: String = "next", to: UUID) {
        self.from = from; self.port = port; self.to = to
    }
}

extension Node {
    public func string(_ name: String) -> String? { if case .string(let v)? = params[name] { v } else { nil } }
    public func int(_ name: String) -> Int? { if case .int(let v)? = params[name] { v } else { nil } }
    public func choice(_ name: String) -> String? { if case .choice(let v)? = params[name] { v } else { nil } }
    public func list(_ name: String) -> [String]? { if case .list(let v)? = params[name] { v } else { nil } }
    public func duration(_ name: String) -> Double? { if case .duration(let v)? = params[name] { v } else { nil } }
}
```

- [ ] **Step 5: Run the tests**

Run: `cd MacHost && swift test --filter OnAirFlowTests`
Expected: PASS (5 tests). Also run `swift build` to confirm `HostCore` still builds with the new dependency.

- [ ] **Step 6: Commit**

```bash
git add MacHost/Package.swift MacHost/Sources/OnAirFlow MacHost/Tests/OnAirFlowTests
git commit -m "Add the OnAirFlow target with the flow model"
```

---

### Task 2: Node registry and the v1 catalog

**Files:**
- Create: `MacHost/Sources/OnAirFlow/Registry.swift`, `MacHost/Sources/OnAirFlow/CatalogV1.swift`
- Test: `MacHost/Tests/OnAirFlowTests/CatalogTests.swift`

**Interfaces:**
- Consumes: `Flow.Scope`, `Param`, `ParamType` (Task 1).
- Produces: `Category` (`trigger/condition/state/action`), `NodeRisk` (`safe/risky`), `ParamSpec(_:_:choices:required:range:)` with `accepts(_:)`, `NodeKind(id:title:category:scopes:params:ports:risk:)`, `Catalog` (`init(_:)`, `subscript(_ id: String) -> NodeKind?`, `kinds`, `Catalog.v1`), `KindID.state` = `"state.named"`, `KindID.any` = `"state.any"`.

- [ ] **Step 1: Write the failing test**

```swift
import Foundation
import Testing
@testable import OnAirFlow

struct CatalogTests {
    @Test func v1HasTheExpectedKinds() {
        let ids = Set(Catalog.v1.kinds.map(\.id))
        #expect(ids == [
            "trigger.notification", "trigger.approval",
            "cond.app", "cond.source", "cond.sender", "cond.urgency", "cond.risk", "cond.time", "cond.keyword",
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
```

- [ ] **Step 2: Run to see it fail**

Run: `cd MacHost && swift test --filter CatalogTests`
Expected: build FAIL (`Catalog` not found).

- [ ] **Step 3: Implement**

`Registry.swift`:

```swift
import Foundation

public enum Category: String, Codable, Sendable { case trigger, condition, state, action }

/// Risky kinds can act without asking the user (auto-allow, auto-deny). A flow containing one is
/// enabled only after an explicit confirm on the Mac.
public enum NodeRisk: String, Codable, Sendable { case safe, risky }

public enum KindID {
    public static let state = "state.named"
    public static let any = "state.any"
}

public struct ParamSpec: Sendable, Equatable {
    public var name: String
    public var type: ParamType
    /// For `.choice`: the allowed values.
    public var choices: [String]
    public var required: Bool
    /// For `.int`.
    public var range: ClosedRange<Int>?

    public init(_ name: String, _ type: ParamType, choices: [String] = [], required: Bool = true,
                range: ClosedRange<Int>? = nil) {
        self.name = name; self.type = type; self.choices = choices; self.required = required; self.range = range
    }

    public func accepts(_ value: Param) -> Bool {
        switch (type, value) {
        case (.string, .string(let s)): !s.isEmpty
        case (.int, .int(let i)): range?.contains(i) ?? true
        case (.bool, .bool): true
        case (.choice, .choice(let c)): choices.contains(c)
        case (.list, .list(let l)): !l.isEmpty
        case (.duration, .duration(let d)): d > 0
        default: false
        }
    }
}

public struct NodeKind: Sendable, Equatable {
    public var id: String
    public var title: String
    public var category: Category
    public var scopes: Set<Flow.Scope>
    public var params: [ParamSpec]
    /// Output ports, in display order.
    public var ports: [String]
    public var risk: NodeRisk

    public init(id: String, title: String, category: Category, scopes: Set<Flow.Scope>,
                params: [ParamSpec] = [], ports: [String], risk: NodeRisk = .safe) {
        self.id = id; self.title = title; self.category = category; self.scopes = scopes
        self.params = params; self.ports = ports; self.risk = risk
    }
}

/// The set of node kinds a flow may use. The editor's palette, the validator and the AI's schema
/// are all derived from one `Catalog`.
public struct Catalog: Sendable {
    public let kinds: [NodeKind]
    private let byID: [String: NodeKind]

    public init(_ kinds: [NodeKind]) {
        self.kinds = kinds
        self.byID = Dictionary(uniqueKeysWithValues: kinds.map { ($0.id, $0) })
    }

    public subscript(_ id: String) -> NodeKind? { byID[id] }
}
```

`CatalogV1.swift`:

```swift
import Foundation

extension Catalog {
    static let urgencyLevels = ["urgent", "high", "normal", "low"]
    static let riskLevels = ["low", "medium", "high"]
    static let sources = ["macApp", "terminal", "claudeCode", "otherAgent"]
    private static let yesNo = ["yes", "no"]
    private static let both: Set<Flow.Scope> = [.feed, .approval]

    /// The node kinds that ship with OnAir. New capabilities are new entries here.
    public static let v1 = Catalog([
        NodeKind(id: "trigger.notification", title: "Notification arrived", category: .trigger,
                 scopes: [.feed], ports: ["next"]),
        NodeKind(id: "trigger.approval", title: "Approval requested", category: .trigger,
                 scopes: [.approval], ports: ["next"]),

        NodeKind(id: "cond.app", title: "App is", category: .condition, scopes: both,
                 params: [ParamSpec("app", .string)], ports: yesNo),
        NodeKind(id: "cond.source", title: "Source is", category: .condition, scopes: both,
                 params: [ParamSpec("source", .choice, choices: sources)], ports: yesNo),
        NodeKind(id: "cond.sender", title: "Sender contains", category: .condition, scopes: [.feed],
                 params: [ParamSpec("sender", .string)], ports: yesNo),
        NodeKind(id: "cond.urgency", title: "Urgency is at least", category: .condition, scopes: [.feed],
                 params: [ParamSpec("atLeast", .choice, choices: urgencyLevels)], ports: yesNo),
        NodeKind(id: "cond.risk", title: "Risk is at most", category: .condition, scopes: [.approval],
                 params: [ParamSpec("atMost", .choice, choices: riskLevels)], ports: yesNo),
        NodeKind(id: "cond.time", title: "Time window", category: .condition, scopes: both,
                 params: [ParamSpec("from", .int, range: 0...23), ParamSpec("to", .int, range: 0...23)],
                 ports: yesNo),
        NodeKind(id: "cond.keyword", title: "Text has a word", category: .condition, scopes: both,
                 params: [ParamSpec("words", .list)], ports: yesNo),

        NodeKind(id: KindID.state, title: "State", category: .state, scopes: both,
                 params: [ParamSpec("name", .string), ParamSpec("after", .duration, required: false)],
                 ports: ["next", "timeout"]),
        NodeKind(id: KindID.any, title: "Any state", category: .state, scopes: both, ports: ["next"]),

        NodeKind(id: "action.setUrgency", title: "Set urgency", category: .action, scopes: [.feed],
                 params: [ParamSpec("level", .choice, choices: urgencyLevels)], ports: ["next"]),
        NodeKind(id: "action.pin", title: "Pin", category: .action, scopes: [.feed], ports: ["next"]),
        NodeKind(id: "action.mute", title: "Mute", category: .action, scopes: [.feed], ports: ["next"]),
        NodeKind(id: "action.autoAllow", title: "Auto-allow", category: .action, scopes: [.approval],
                 ports: ["next"], risk: .risky),
        NodeKind(id: "action.autoDeny", title: "Auto-deny", category: .action, scopes: [.approval],
                 ports: ["next"], risk: .risky),
        NodeKind(id: "action.askOnWatch", title: "Ask on watch", category: .action, scopes: [.approval],
                 ports: ["next"]),
    ])
}
```

- [ ] **Step 4: Run the tests**

Run: `cd MacHost && swift test --filter CatalogTests`
Expected: PASS (6 tests).

- [ ] **Step 5: Commit**

```bash
git add MacHost/Sources/OnAirFlow MacHost/Tests/OnAirFlowTests
git commit -m "Add the node registry and the v1 catalog"
```

---

### Task 3: Validator

**Files:**
- Create: `MacHost/Sources/OnAirFlow/Validator.swift`
- Test: `MacHost/Tests/OnAirFlowTests/ValidatorTests.swift`

**Interfaces:**
- Consumes: `Flow`, `Catalog`, `KindID` (Tasks 1–2).
- Produces: `FlowIssue` (`Equatable, Sendable`), `ValidationReport { issues: [FlowIssue]; riskyNodes: [UUID]; isValid: Bool }`, `FlowValidator.validate(_ flow: Flow, catalog: Catalog = .v1) -> ValidationReport`.

`FlowIssue` cases (exact): `unknownKind(node:kind:)`, `wrongScope(node:)`, `unknownParam(node:name:)`, `badParam(node:name:)`, `missingParam(node:name:)`, `noTrigger`, `multipleTriggers`, `danglingEdge(from:to:)`, `unknownPort(node:port:)`, `duplicatePort(node:port:)`, `edgeIntoAny(node:)`, `unreachable(node:)`, `cycle`. Node arguments are `UUID`, `kind`/`name`/`port` are `String`.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import OnAirFlow

struct ValidatorTests {
    /// trigger → risk low? yes → auto-allow, no → ask on watch.
    func quietApprovals() -> (Flow, [String: UUID]) {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.risk", ["atMost": .choice("low")])
        let a = b.add("action.autoAllow")
        let k = b.add("action.askOnWatch")
        b.link(t, to: c); b.link(c, "yes", to: a); b.link(c, "no", to: k)
        return (b.flow(scope: .approval), ["t": t, "c": c, "a": a, "k": k])
    }

    @Test func aGoodFlowIsValidAndListsItsRiskyNodes() {
        let (flow, ids) = quietApprovals()
        let report = FlowValidator.validate(flow)
        #expect(report.isValid)
        #expect(report.issues.isEmpty)
        #expect(report.riskyNodes == [ids["a"]!])
    }

    @Test func unknownKindIsInvalidNotACrash() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let h = b.add("hologram.beam")
        b.link(t, to: h)
        let report = FlowValidator.validate(b.flow(scope: .approval))
        #expect(report.issues.contains(.unknownKind(node: h, kind: "hologram.beam")))
        #expect(!report.isValid)
    }

    @Test func paramProblemsAreReportedPerNode() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.risk", ["atMost": .choice("extreme"), "bogus": .bool(true)])
        let w = b.add("cond.time", ["from": .int(3)])
        b.link(t, to: c); b.link(c, "yes", to: w)
        let issues = FlowValidator.validate(b.flow(scope: .approval)).issues
        #expect(issues.contains(.badParam(node: c, name: "atMost")))
        #expect(issues.contains(.unknownParam(node: c, name: "bogus")))
        #expect(issues.contains(.missingParam(node: w, name: "to")))
    }

    @Test func nodeOutsideTheFlowsScopeIsRejected() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let m = b.add("action.mute") // feed only
        b.link(t, to: m)
        #expect(FlowValidator.validate(b.flow(scope: .approval)).issues.contains(.wrongScope(node: m)))
    }

    @Test func needsExactlyOneTrigger() {
        var none = FlowBuilder()
        none.add("action.askOnWatch")
        #expect(FlowValidator.validate(none.flow(scope: .approval)).issues.contains(.noTrigger))
        var two = FlowBuilder()
        two.add("trigger.approval"); two.add("trigger.approval")
        #expect(FlowValidator.validate(two.flow(scope: .approval)).issues.contains(.multipleTriggers))
    }

    @Test func edgeProblems() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.risk", ["atMost": .choice("low")])
        let a = b.add("action.autoAllow")
        let k = b.add("action.askOnWatch")
        b.link(t, to: c)
        b.link(c, "yes", to: a)
        b.link(c, "yes", to: k)            // second edge on the same port
        b.link(c, "maybe", to: k)          // not a port of cond.risk
        let ghost = UUID()
        b.link(a, to: ghost)               // target does not exist
        let issues = FlowValidator.validate(b.flow(scope: .approval)).issues
        #expect(issues.contains(.duplicatePort(node: c, port: "yes")))
        #expect(issues.contains(.unknownPort(node: c, port: "maybe")))
        #expect(issues.contains(.danglingEdge(from: a, to: ghost)))
    }

    @Test func unreachableNodesAreReported() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let k = b.add("action.askOnWatch")
        let lonely = b.add("action.autoDeny")
        b.link(t, to: k)
        #expect(FlowValidator.validate(b.flow(scope: .approval)).issues.contains(.unreachable(node: lonely)))
    }

    @Test func aCycleWithoutAStateIsRejected() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c1 = b.add("cond.risk", ["atMost": .choice("low")])
        let c2 = b.add("cond.time", ["from": .int(1), "to": .int(2)])
        b.link(t, to: c1); b.link(c1, "yes", to: c2); b.link(c2, "yes", to: c1)
        #expect(FlowValidator.validate(b.flow(scope: .approval)).issues.contains(.cycle))
    }

    @Test func aLoopThroughAStateIsAllowed() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let s1 = b.add(KindID.state, ["name": .string("Asked"), "after": .duration(120)])
        let s2 = b.add(KindID.state, ["name": .string("Escalated")])
        b.link(t, to: s1)
        b.link(s1, "timeout", to: s2)
        b.link(s2, "next", to: s1)
        let report = FlowValidator.validate(b.flow(scope: .approval))
        #expect(!report.issues.contains(.cycle))
        #expect(report.isValid)
    }

    @Test func anyIsARootAndNothingMayPointAtIt() {
        var ok = FlowBuilder()
        let t = ok.add("trigger.approval")
        let s = ok.add(KindID.state, ["name": .string("Asked")])
        let any = ok.add(KindID.any)
        let expired = ok.add(KindID.state, ["name": .string("Expired")])
        ok.link(t, to: s); ok.link(any, to: expired)
        #expect(FlowValidator.validate(ok.flow(scope: .approval)).isValid)

        var bad = ok
        bad.link(s, "next", to: any)
        #expect(FlowValidator.validate(bad.flow(scope: .approval)).issues.contains(.edgeIntoAny(node: any)))
    }
}
```

- [ ] **Step 2: Run to see it fail**

Run: `cd MacHost && swift test --filter ValidatorTests`
Expected: build FAIL (`FlowValidator` not found).

- [ ] **Step 3: Implement `Validator.swift`**

```swift
import Foundation

public enum FlowIssue: Equatable, Sendable {
    case unknownKind(node: UUID, kind: String)
    case wrongScope(node: UUID)
    case unknownParam(node: UUID, name: String)
    case badParam(node: UUID, name: String)
    case missingParam(node: UUID, name: String)
    case noTrigger
    case multipleTriggers
    case danglingEdge(from: UUID, to: UUID)
    case unknownPort(node: UUID, port: String)
    case duplicatePort(node: UUID, port: String)
    case edgeIntoAny(node: UUID)
    case unreachable(node: UUID)
    case cycle
}

public struct ValidationReport: Equatable, Sendable {
    public var issues: [FlowIssue]
    /// Nodes whose kind can act without asking (auto-allow, auto-deny).
    public var riskyNodes: [UUID]
    public var isValid: Bool { issues.isEmpty }
}

public enum FlowValidator {
    public static func validate(_ flow: Flow, catalog: Catalog = .v1) -> ValidationReport {
        var issues: [FlowIssue] = []
        var risky: [UUID] = []

        for node in flow.nodes {
            guard let kind = catalog[node.kind] else {
                issues.append(.unknownKind(node: node.id, kind: node.kind))
                continue
            }
            if !kind.scopes.contains(flow.scope) { issues.append(.wrongScope(node: node.id)) }
            if kind.risk == .risky { risky.append(node.id) }
            for name in node.params.keys.sorted() {
                guard let spec = kind.params.first(where: { $0.name == name }) else {
                    issues.append(.unknownParam(node: node.id, name: name))
                    continue
                }
                if !spec.accepts(node.params[name]!) { issues.append(.badParam(node: node.id, name: name)) }
            }
            for spec in kind.params where spec.required && node.params[spec.name] == nil {
                issues.append(.missingParam(node: node.id, name: spec.name))
            }
        }

        let triggers = flow.nodes.filter { catalog[$0.kind]?.category == .trigger }
        if triggers.isEmpty { issues.append(.noTrigger) }
        if triggers.count > 1 { issues.append(.multipleTriggers) }

        var used = Set<String>()
        for edge in flow.edges {
            guard let from = flow.node(edge.from), flow.node(edge.to) != nil else {
                issues.append(.danglingEdge(from: edge.from, to: edge.to))
                continue
            }
            if let kind = catalog[from.kind], !kind.ports.contains(edge.port) {
                issues.append(.unknownPort(node: from.id, port: edge.port))
            }
            if !used.insert("\(edge.from)|\(edge.port)").inserted {
                issues.append(.duplicatePort(node: from.id, port: edge.port))
            }
            if flow.node(edge.to)?.kind == KindID.any { issues.append(.edgeIntoAny(node: edge.to)) }
        }

        // Roots: the trigger, and every "any" node (it starts a transition from whatever state).
        var queue = flow.nodes.filter { catalog[$0.kind]?.category == .trigger || $0.kind == KindID.any }.map(\.id)
        var seen = Set<UUID>()
        while let id = queue.popLast() {
            guard seen.insert(id).inserted else { continue }
            queue.append(contentsOf: flow.edges.filter { $0.from == id }.map(\.to))
        }
        for node in flow.nodes where !seen.contains(node.id) { issues.append(.unreachable(node: node.id)) }

        if hasCycle(flow, catalog: catalog) { issues.append(.cycle) }
        return ValidationReport(issues: issues, riskyNodes: risky)
    }

    /// A walk stops when it enters a state, so only a cycle that never passes through a state can
    /// run forever. Edges out of state nodes are therefore left out of the check.
    private static func hasCycle(_ flow: Flow, catalog: Catalog) -> Bool {
        let resting = Set(flow.nodes.filter { catalog[$0.kind]?.category == .state }.map(\.id))
        var next: [UUID: [UUID]] = [:]
        for edge in flow.edges where !resting.contains(edge.from) { next[edge.from, default: []].append(edge.to) }
        var visiting = Set<UUID>(), done = Set<UUID>()
        func visit(_ id: UUID) -> Bool {
            if done.contains(id) { return false }
            if !visiting.insert(id).inserted { return true }
            for target in next[id] ?? [] where visit(target) { return true }
            visiting.remove(id)
            done.insert(id)
            return false
        }
        return flow.nodes.contains { visit($0.id) }
    }
}
```

- [ ] **Step 4: Run the tests**

Run: `cd MacHost && swift test --filter ValidatorTests`
Expected: PASS (10 tests).

- [ ] **Step 5: Commit**

```bash
git add MacHost/Sources/OnAirFlow MacHost/Tests/OnAirFlowTests
git commit -m "Add the flow validator"
```

---

### Task 4: Engine

**Files:**
- Create: `MacHost/Sources/OnAirFlow/Engine.swift`
- Test: `MacHost/Tests/OnAirFlowTests/EngineTests.swift`

**Interfaces:**
- Consumes: `Flow`, `Node` accessors, `Catalog`, `KindID` (Tasks 1–2).
- Produces:
  - `FlowEvent(scope:source:app:bundleID:sender:urgency:risk:text:date:)` — all `String?` except `scope: Flow.Scope`, `source: String`, `text: String`, `date: Date`; `urgency` is one of `urgent|high|normal|low`, `risk` one of `low|medium|high`, `source` one of `macApp|terminal|claudeCode|otherAgent`. Every parameter after `scope`/`source` has a default (`nil`, `""`, `Date()`) so tests set only what they need.
  - `ActionInvocation { kind: String; params: [String: Param] }`.
  - `TraceStep { node: UUID; port: String? }`.
  - `Outcome { actions; newState: UUID?; trace; matched: Bool }` where `matched` is `!actions.isEmpty || newState != nil`.
  - `Engine(catalog: Catalog = .v1, calendar: Calendar = .current)`, `run(_ flow:, event:, state: UUID?) -> Outcome`, `advance(_ flow:, state: UUID, elapsed: TimeInterval, event: FlowEvent) -> Outcome`, `Engine.stepLimit = 64`.

Semantics (the tests below pin them): a run only happens when `event.scope == flow.scope`. With no state it starts at the trigger. With a state node id it starts at that state's `next` port, then at each `state.any` node's `next` port, stopping at the first start that matches. It follows one edge per port. A condition picks `yes` or `no`; a missing edge ends the run. An action is recorded and the walk continues via `next`. Entering a state records it as `newState` and ends the run. The walk also ends after `stepLimit` steps. `advance` follows the state's `timeout` port when its `after` seconds have elapsed.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import OnAirFlow

struct EngineTests {
    let engine = Engine(calendar: {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }())

    func at(hour: Int) -> Date {
        Date(timeIntervalSince1970: TimeInterval(hour * 3600)) // 1970-01-01 in UTC
    }

    /// risk at most low? yes → auto-allow, no → ask on watch.
    func quiet() -> Flow {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.risk", ["atMost": .choice("low")])
        let a = b.add("action.autoAllow")
        let k = b.add("action.askOnWatch")
        b.link(t, to: c); b.link(c, "yes", to: a); b.link(c, "no", to: k)
        return b.flow(scope: .approval)
    }

    func approval(risk: String) -> FlowEvent { FlowEvent(scope: .approval, source: "claudeCode", risk: risk) }

    @Test func conditionPicksThePort() {
        let low = engine.run(quiet(), event: approval(risk: "low"), state: nil)
        #expect(low.actions.map(\.kind) == ["action.autoAllow"])
        #expect(low.matched)
        let high = engine.run(quiet(), event: approval(risk: "high"), state: nil)
        #expect(high.actions.map(\.kind) == ["action.askOnWatch"])
    }

    @Test func traceListsTheNodesAndPortsTaken() {
        let flow = quiet()
        let out = engine.run(flow, event: approval(risk: "low"), state: nil)
        #expect(out.trace.map(\.port) == ["next", "yes", "next"])
        #expect(out.trace.map(\.node) == [flow.nodes[0].id, flow.nodes[1].id, flow.nodes[2].id])
    }

    @Test func aFlowOnlySeesItsOwnScope() {
        let out = engine.run(quiet(), event: FlowEvent(scope: .feed, source: "macApp", risk: "low"), state: nil)
        #expect(!out.matched)
        #expect(out.trace.isEmpty)
    }

    @Test func aMissingEdgeEndsTheRunWithoutAMatch() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.risk", ["atMost": .choice("low")])
        let a = b.add("action.autoAllow")
        b.link(t, to: c); b.link(c, "yes", to: a)  // no "no" edge
        let out = engine.run(b.flow(scope: .approval), event: approval(risk: "high"), state: nil)
        #expect(!out.matched)
    }

    @Test func actionsChainAndKeepTheirParams() {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let u = b.add("action.setUrgency", ["level": .choice("high")])
        let p = b.add("action.pin")
        b.link(t, to: u); b.link(u, to: p)
        let out = engine.run(b.flow(scope: .feed), event: FlowEvent(scope: .feed, source: "macApp"), state: nil)
        #expect(out.actions == [ActionInvocation(kind: "action.setUrgency", params: ["level": .choice("high")]),
                                ActionInvocation(kind: "action.pin", params: [:])])
    }

    @Test func eachConditionKind() {
        func yes(_ kind: String, _ params: [String: Param], _ event: FlowEvent) -> Bool {
            var b = FlowBuilder()
            let t = b.add("trigger.notification")
            let c = b.add(kind, params)
            let a = b.add("action.pin")
            b.link(t, to: c); b.link(c, "yes", to: a)
            return engine.run(b.flow(scope: .feed), event: event, state: nil).matched
        }
        let e = FlowEvent(scope: .feed, source: "claudeCode", app: "Mail", bundleID: "com.apple.mail",
                          sender: "Mom <mom@example.com>", urgency: "high", text: "Dinner is READY", date: at(hour: 12))
        #expect(yes("cond.app", ["app": .string("mail")], e))
        #expect(yes("cond.app", ["app": .string("com.apple.mail")], e))
        #expect(!yes("cond.app", ["app": .string("Slack")], e))
        #expect(yes("cond.source", ["source": .choice("claudeCode")], e))
        #expect(!yes("cond.source", ["source": .choice("terminal")], e))
        #expect(yes("cond.sender", ["sender": .string("mom")], e))
        #expect(!yes("cond.sender", ["sender": .string("dad")], e))
        #expect(yes("cond.urgency", ["atLeast": .choice("normal")], e))
        #expect(yes("cond.urgency", ["atLeast": .choice("high")], e))
        #expect(!yes("cond.urgency", ["atLeast": .choice("urgent")], e))
        #expect(yes("cond.keyword", ["words": .list(["ready", "late"])], e))
        #expect(!yes("cond.keyword", ["words": .list(["late"])], e))
        // A missing field never matches.
        let bare = FlowEvent(scope: .feed, source: "macApp")
        #expect(!yes("cond.sender", ["sender": .string("mom")], bare))
        #expect(!yes("cond.urgency", ["atLeast": .choice("low")], bare))
    }

    @Test func timeWindowCrossesMidnight() {
        func inWindow(from: Int, to: Int, hour: Int) -> Bool {
            var b = FlowBuilder()
            let t = b.add("trigger.notification")
            let c = b.add("cond.time", ["from": .int(from), "to": .int(to)])
            let a = b.add("action.mute")
            b.link(t, to: c); b.link(c, "yes", to: a)
            return engine.run(b.flow(scope: .feed), event: FlowEvent(scope: .feed, source: "macApp", date: at(hour: hour)), state: nil).matched
        }
        #expect(inWindow(from: 22, to: 7, hour: 23))
        #expect(inWindow(from: 22, to: 7, hour: 3))
        #expect(!inWindow(from: 22, to: 7, hour: 12))
        #expect(!inWindow(from: 22, to: 7, hour: 7))   // the end hour is excluded
        #expect(inWindow(from: 9, to: 17, hour: 9))
        #expect(!inWindow(from: 9, to: 17, hour: 17))
        #expect(!inWindow(from: 5, to: 5, hour: 5))    // an empty window never matches
    }

    /// trigger → ask on watch → Asked; Asked --timeout(120s)--> Escalated; any → Expired.
    func staged() -> (Flow, asked: UUID, escalated: UUID, expired: UUID) {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let ask = b.add("action.askOnWatch")
        let asked = b.add(KindID.state, ["name": .string("Asked"), "after": .duration(120)])
        let notify = b.add("action.askOnWatch")
        let escalated = b.add(KindID.state, ["name": .string("Escalated")])
        let any = b.add(KindID.any)
        let cond = b.add("cond.risk", ["atMost": .choice("low")])
        let expired = b.add(KindID.state, ["name": .string("Expired")])
        b.link(t, to: ask); b.link(ask, to: asked)
        b.link(asked, "timeout", to: notify); b.link(notify, to: escalated)
        b.link(any, to: cond); b.link(cond, "yes", to: expired)
        return (b.flow(scope: .approval), asked, escalated, expired)
    }

    @Test func enteringAStateEndsTheRunAndRecordsIt() {
        let (flow, asked, _, _) = staged()
        let out = engine.run(flow, event: approval(risk: "high"), state: nil)
        #expect(out.newState == asked)
        #expect(out.actions.map(\.kind) == ["action.askOnWatch"])
    }

    @Test func advanceFollowsTimeoutOnlyOnceTheTimeHasPassed() {
        let (flow, asked, escalated, _) = staged()
        let early = engine.advance(flow, state: asked, elapsed: 119, event: approval(risk: "high"))
        #expect(!early.matched)
        let late = engine.advance(flow, state: asked, elapsed: 120, event: approval(risk: "high"))
        #expect(late.newState == escalated)
        #expect(late.actions.map(\.kind) == ["action.askOnWatch"])
    }

    @Test func advanceWithoutATimeoutDoesNothing() {
        let (flow, _, escalated, _) = staged()
        #expect(!engine.advance(flow, state: escalated, elapsed: 9999, event: approval(risk: "high")).matched)
    }

    @Test func anyTransitionAppliesFromEveryState() {
        let (flow, asked, _, expired) = staged()
        // "Asked" has no `next` edge, so the any-transition decides.
        let out = engine.run(flow, event: approval(risk: "low"), state: asked)
        #expect(out.newState == expired)
        #expect(!engine.run(flow, event: approval(risk: "high"), state: asked).matched)
    }

    @Test func aStateTheFlowNoLongerHasStartsOver() {
        let (flow, asked, _, _) = staged()
        let out = engine.run(flow, event: approval(risk: "high"), state: UUID())
        #expect(out.newState == asked)
    }

    @Test func aLoopTheValidatorWouldRejectStillStops() {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c1 = b.add("cond.time", ["from": .int(0), "to": .int(23)])
        let c2 = b.add("cond.time", ["from": .int(0), "to": .int(23)])
        b.link(t, to: c1); b.link(c1, "yes", to: c2); b.link(c2, "yes", to: c1)
        let out = engine.run(b.flow(scope: .feed), event: FlowEvent(scope: .feed, source: "macApp", date: at(hour: 5)), state: nil)
        #expect(!out.matched)
        #expect(out.trace.count <= Engine.stepLimit + 1)
    }

    @Test func unknownKindsEndTheRunInsteadOfCrashing() {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let h = b.add("hologram.beam")
        b.link(t, to: h)
        #expect(!engine.run(b.flow(scope: .approval), event: approval(risk: "low"), state: nil).matched)
    }
}
```

- [ ] **Step 2: Run to see it fail**

Run: `cd MacHost && swift test --filter EngineTests`
Expected: build FAIL (`Engine` not found).

- [ ] **Step 3: Implement `Engine.swift`**

```swift
import Foundation

/// What a flow reacts to. Plain values only. `text` is read by the keyword condition and nowhere
/// else; it is never stored, traced or logged.
public struct FlowEvent: Sendable, Equatable {
    public var scope: Flow.Scope
    /// `macApp`, `terminal`, `claudeCode` or `otherAgent`.
    public var source: String
    /// Display name, e.g. "Mail".
    public var app: String?
    public var bundleID: String?
    public var sender: String?
    /// `urgent`, `high`, `normal` or `low` (feed events).
    public var urgency: String?
    /// `low`, `medium` or `high` (approval events).
    public var risk: String?
    public var text: String
    public var date: Date

    public init(scope: Flow.Scope, source: String, app: String? = nil, bundleID: String? = nil,
                sender: String? = nil, urgency: String? = nil, risk: String? = nil,
                text: String = "", date: Date = Date()) {
        self.scope = scope; self.source = source; self.app = app; self.bundleID = bundleID
        self.sender = sender; self.urgency = urgency; self.risk = risk; self.text = text; self.date = date
    }
}

public struct ActionInvocation: Sendable, Equatable {
    public var kind: String
    public var params: [String: Param]
    public init(kind: String, params: [String: Param] = [:]) { self.kind = kind; self.params = params }
}

/// One node visited and the port taken out of it (nil for a state the run stopped in).
public struct TraceStep: Sendable, Equatable {
    public var node: UUID
    public var port: String?
    public init(node: UUID, port: String?) { self.node = node; self.port = port }
}

public struct Outcome: Sendable, Equatable {
    public var actions: [ActionInvocation] = []
    public var newState: UUID?
    public var trace: [TraceStep] = []
    /// The flow decided something: it produced an action or moved the item into a state.
    public var matched: Bool { !actions.isEmpty || newState != nil }
    public init() {}
}

/// Walks a flow. Pure: no I/O, no clock, no logging. The caller applies the `Outcome`.
public struct Engine: Sendable {
    /// A second guard against loops, next to the validator's cycle rule.
    public static let stepLimit = 64

    private let catalog: Catalog
    private let calendar: Calendar

    public init(catalog: Catalog = .v1, calendar: Calendar = .current) {
        self.catalog = catalog
        self.calendar = calendar
    }

    /// Runs `flow` for `event`. `state` is the state node the item is resting in, if any.
    public func run(_ flow: Flow, event: FlowEvent, state: UUID?) -> Outcome {
        var out = Outcome()
        guard event.scope == flow.scope else { return out }
        if let state, let node = flow.node(state), catalog[node.kind]?.category == .state {
            let starts = [state] + flow.nodes.filter { $0.kind == KindID.any }.map(\.id)
            for start in starts {
                walk(flow, from: start, port: "next", event: event, into: &out)
                if out.matched { break }
            }
        } else if let trigger = flow.nodes.first(where: { catalog[$0.kind]?.category == .trigger }) {
            out.trace.append(TraceStep(node: trigger.id, port: "next"))
            walk(flow, from: trigger.id, port: "next", event: event, into: &out)
        }
        return out
    }

    /// Follows the `timeout` port of `state` once its `after` seconds have passed.
    public func advance(_ flow: Flow, state: UUID, elapsed: TimeInterval, event: FlowEvent) -> Outcome {
        var out = Outcome()
        guard event.scope == flow.scope, let node = flow.node(state), node.kind == KindID.state,
              let after = node.duration("after"), elapsed >= after
        else { return out }
        walk(flow, from: state, port: "timeout", event: event, into: &out)
        return out
    }

    private func walk(_ flow: Flow, from start: UUID, port startPort: String, event: FlowEvent, into out: inout Outcome) {
        var current = start
        var port = startPort
        for _ in 0..<Self.stepLimit {
            guard let edge = flow.edge(from: current, port: port),
                  let node = flow.node(edge.to),
                  let kind = catalog[node.kind]
            else { return }
            switch kind.category {
            case .trigger:
                port = "next"
                out.trace.append(TraceStep(node: node.id, port: port))
            case .condition:
                port = matches(node, event) ? "yes" : "no"
                out.trace.append(TraceStep(node: node.id, port: port))
            case .action:
                out.actions.append(ActionInvocation(kind: node.kind, params: node.params))
                port = "next"
                out.trace.append(TraceStep(node: node.id, port: port))
            case .state:
                out.newState = node.id
                out.trace.append(TraceStep(node: node.id, port: nil))
                return
            }
            current = node.id
        }
    }

    private func matches(_ node: Node, _ event: FlowEvent) -> Bool {
        switch node.kind {
        case "cond.app":
            guard let want = node.string("app")?.lowercased() else { return false }
            return [event.app, event.bundleID].contains { $0?.lowercased() == want }
        case "cond.source":
            return event.source == node.choice("source")
        case "cond.sender":
            guard let want = node.string("sender")?.lowercased(), let sender = event.sender?.lowercased() else { return false }
            return sender.contains(want)
        case "cond.urgency":
            guard let level = node.choice("atLeast"), let want = Catalog.urgencyLevels.firstIndex(of: level),
                  let have = event.urgency.flatMap(Catalog.urgencyLevels.firstIndex(of:)) else { return false }
            return have <= want // the list runs urgent → low
        case "cond.risk":
            guard let level = node.choice("atMost"), let limit = Catalog.riskLevels.firstIndex(of: level),
                  let have = event.risk.flatMap(Catalog.riskLevels.firstIndex(of:)) else { return false }
            return have <= limit
        case "cond.time":
            guard let from = node.int("from"), let to = node.int("to"), from != to else { return false }
            let hour = calendar.component(.hour, from: event.date)
            return from < to ? (from <= hour && hour < to) : (hour >= from || hour < to)
        case "cond.keyword":
            guard let words = node.list("words") else { return false }
            let text = event.text.lowercased()
            return words.contains { !$0.isEmpty && text.contains($0.lowercased()) }
        default:
            return false
        }
    }
}
```

- [ ] **Step 4: Run the tests**

Run: `cd MacHost && swift test --filter OnAirFlowTests`
Expected: all OnAirFlow tests PASS (Tasks 1–4).

- [ ] **Step 5: Commit**

```bash
git add MacHost/Sources/OnAirFlow MacHost/Tests/OnAirFlowTests
git commit -m "Add the pure flow engine"
```

---

### Task 5: FlowStore (flows.json)

**Files:**
- Create: `MacHost/Sources/HostCore/Flows/FlowStore.swift`
- Test: `MacHost/Tests/HostCoreTests/FlowStoreTests.swift`, `MacHost/Tests/HostCoreTests/FlowTestSupport.swift`

**Interfaces:**
- Consumes: `Flow`, `FlowValidator`, `ValidationReport`, `FlowIssue`, `Catalog` (OnAirFlow); `PrivateFile.write`, `PrivateFile.quarantine` (HostCore).
- Produces: `@MainActor @Observable public final class FlowStore` with `init(url: URL, catalog: Catalog = .v1)`, `flows: [Flow]`, `loadProblem: String?`, `enabled(_ scope: Flow.Scope) -> [Flow]`, `save(_ flow: Flow) throws`, `delete(_ id: UUID) throws`, `enable(_ id: UUID, confirmingRisk: Bool) throws`, `disable(_ id: UUID) throws`, `FlowStore.EnableError` (`unknown`, `invalid([FlowIssue])`, `needsConfirmation(risky: [UUID])`), `FlowStore.supportedVersion = 1`. Also the test helper `FlowBuilder` (copy for HostCoreTests).

- [ ] **Step 1: Test helper and failing tests**

`MacHost/Tests/HostCoreTests/FlowTestSupport.swift` — the same `FlowBuilder` as in Task 1 but with `import OnAirFlow` instead of `@testable import OnAirFlow`, and add:

```swift
import Foundation
import OnAirFlow

/// A scratch folder for one test.
func flowTestURL(_ name: String = "flows.json") -> URL {
    FileManager.default.temporaryDirectory.appending(path: "wc-flows-\(UUID().uuidString)/\(name)")
}

extension FlowBuilder {
    /// trigger.approval → cond.risk(atMost low): yes → auto-allow, no → ask on watch.
    static func quietApprovals(name: String = "Quiet", priority: Int = 0) -> Flow {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.risk", ["atMost": .choice("low")])
        let a = b.add("action.autoAllow")
        let k = b.add("action.askOnWatch")
        b.link(t, to: c); b.link(c, "yes", to: a); b.link(c, "no", to: k)
        return b.flow(scope: .approval, name: name, priority: priority)
    }

    /// trigger.notification → mute.
    static func muteAll(name: String = "Mute", priority: Int = 0) -> Flow {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let m = b.add("action.mute")
        b.link(t, to: m)
        return b.flow(scope: .feed, name: name, priority: priority)
    }
}
```

`FlowBuilder` there must have `public`-free internal members; since it lives in the test target it needs only `import OnAirFlow` and the public inits of `Node`/`Edge`/`Flow` (all public in Task 1).

`FlowStoreTests.swift`:

```swift
import Foundation
import OnAirFlow
import Testing
@testable import HostCore

@MainActor
struct FlowStoreTests {
    @Test func missingFileMeansNoFlows() {
        let store = FlowStore(url: flowTestURL())
        #expect(store.flows.isEmpty)
        #expect(store.loadProblem == nil)
    }

    @Test func savedFlowsSurviveARestartAsDrafts() throws {
        let url = flowTestURL()
        let store = FlowStore(url: url)
        var flow = FlowBuilder.quietApprovals()
        flow.status = .enabled // a caller may not smuggle one in
        try store.save(flow)
        #expect(store.flows.first?.status == .draft)
        let again = FlowStore(url: url)
        #expect(again.flows.count == 1)
        #expect(again.flows.first?.id == flow.id)
        #expect(again.flows.first?.nodes == flow.nodes)
    }

    @Test func theFileIsPrivate() throws {
        let url = flowTestURL()
        try FlowStore(url: url).save(FlowBuilder.muteAll())
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)
    }

    @Test func enablingChecksValidityAndRiskConfirmation() throws {
        let store = FlowStore(url: flowTestURL())
        let quiet = FlowBuilder.quietApprovals()
        try store.save(quiet)
        #expect(throws: FlowStore.EnableError.needsConfirmation(risky: [quiet.nodes[2].id])) {
            try store.enable(quiet.id, confirmingRisk: false)
        }
        #expect(store.flows.first?.status == .draft)
        try store.enable(quiet.id, confirmingRisk: true)
        #expect(store.flows.first?.status == .enabled)

        var broken = FlowBuilder()
        broken.add("hologram.beam")
        let bad = broken.flow(scope: .approval, name: "Broken")
        try store.save(bad)
        #expect(throws: FlowStore.EnableError.self) { try store.enable(bad.id, confirmingRisk: true) }
        #expect(throws: FlowStore.EnableError.unknown) { try store.enable(UUID(), confirmingRisk: true) }
    }

    @Test func aSafeFlowEnablesWithoutConfirmation() throws {
        let store = FlowStore(url: flowTestURL())
        let mute = FlowBuilder.muteAll()
        try store.save(mute)
        try store.enable(mute.id, confirmingRisk: false)
        #expect(store.enabled(.feed).map(\.id) == [mute.id])
    }

    @Test func editingAnEnabledFlowReturnsItToDraft() throws {
        let store = FlowStore(url: flowTestURL())
        var mute = FlowBuilder.muteAll()
        try store.save(mute)
        try store.enable(mute.id, confirmingRisk: false)
        mute.name = "Renamed"
        try store.save(mute)
        #expect(store.flows.first?.status == .draft)
        #expect(store.enabled(.feed).isEmpty)
    }

    @Test func enabledFlowsComeBackInPriorityOrderPerScope() throws {
        let store = FlowStore(url: flowTestURL())
        let late = FlowBuilder.muteAll(name: "B", priority: 5)
        let early = FlowBuilder.muteAll(name: "A", priority: 1)
        let approval = FlowBuilder.quietApprovals()
        for f in [late, early, approval] { try store.save(f) }
        try store.enable(late.id, confirmingRisk: false)
        try store.enable(early.id, confirmingRisk: false)
        try store.enable(approval.id, confirmingRisk: true)
        #expect(store.enabled(.feed).map(\.name) == ["A", "B"])
        #expect(store.enabled(.approval).map(\.id) == [approval.id])
        try store.disable(early.id)
        #expect(store.enabled(.feed).map(\.name) == ["B"])
    }

    @Test func deleteRemovesTheFlowFromDisk() throws {
        let url = flowTestURL()
        let store = FlowStore(url: url)
        let f = FlowBuilder.muteAll()
        try store.save(f)
        try store.delete(f.id)
        #expect(FlowStore(url: url).flows.isEmpty)
    }

    @Test func aCorruptFileIsSetAsideAndTheHostStartsEmpty() throws {
        let url = flowTestURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: url)
        let store = FlowStore(url: url)
        #expect(store.flows.isEmpty)
        #expect(store.loadProblem != nil)
        #expect(FileManager.default.fileExists(atPath: url.path + ".corrupt"))
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func aFileFromANewerOnAirIsKeptNotOverwritten() throws {
        let url = flowTestURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"schemaVersion":99,"flows":[{"future":true}]}"#.utf8).write(to: url)
        let store = FlowStore(url: url)
        #expect(store.flows.isEmpty)
        #expect(store.loadProblem != nil)
        #expect(FileManager.default.fileExists(atPath: url.path + ".unsupported"))
    }

    @Test func aFileWithAnUnknownNodeKindStillLoadsAndCannotBeEnabled() throws {
        let url = flowTestURL()
        let store = FlowStore(url: url)
        var b = FlowBuilder()
        b.add("trigger.approval"); b.add("future.kind")
        let f = b.flow(scope: .approval)
        try store.save(f)
        let again = FlowStore(url: url)
        #expect(again.flows.count == 1)
        #expect(throws: FlowStore.EnableError.self) { try again.enable(f.id, confirmingRisk: true) }
    }
}
```

- [ ] **Step 2: Run to see it fail**

Run: `cd MacHost && swift test --filter FlowStoreTests`
Expected: build FAIL (`FlowStore` not found).

- [ ] **Step 3: Implement `FlowStore.swift`**

```swift
import Foundation
import Observation
import OnAirFlow

/// The user's flows, kept in `flows.json` (owner-only, written through `PrivateFile`).
///
/// Only `enable` can make a flow enabled, and only after the validator passes and, for flows with
/// risky nodes, an explicit confirmation. `save` always stores a draft, so editing an enabled
/// flow switches it off until it is enabled again.
@MainActor @Observable
public final class FlowStore {
    public static let supportedVersion = 1

    public enum EnableError: Error, Equatable {
        case unknown
        case invalid([FlowIssue])
        /// The flow can act without asking; the caller must confirm and retry.
        case needsConfirmation(risky: [UUID])
    }

    public private(set) var flows: [Flow] = []
    /// Why the file could not be read, for the menu bar problem list.
    public private(set) var loadProblem: String?

    @ObservationIgnored private let url: URL
    @ObservationIgnored private let catalog: Catalog

    private struct FileShape: Codable {
        var schemaVersion: Int
        var flows: [Flow]
    }
    private struct VersionOnly: Decodable { var schemaVersion: Int }

    public init(url: URL, catalog: Catalog = .v1) {
        self.url = url
        self.catalog = catalog
        load()
    }

    /// Enabled flows of `scope`, first to run first (priority, then name).
    public func enabled(_ scope: Flow.Scope) -> [Flow] {
        flows.filter { $0.status == .enabled && $0.scope == scope }
            .sorted { ($0.priority, $0.name) < ($1.priority, $1.name) }
    }

    /// Inserts or replaces `flow` as a draft.
    public func save(_ flow: Flow) throws {
        var draft = flow
        draft.status = .draft
        var next = flows
        if let i = next.firstIndex(where: { $0.id == flow.id }) { next[i] = draft } else { next.append(draft) }
        try persist(next)
    }

    public func delete(_ id: UUID) throws {
        try persist(flows.filter { $0.id != id })
    }

    public func enable(_ id: UUID, confirmingRisk: Bool) throws {
        guard let i = flows.firstIndex(where: { $0.id == id }) else { throw EnableError.unknown }
        let report = FlowValidator.validate(flows[i], catalog: catalog)
        guard report.isValid else { throw EnableError.invalid(report.issues) }
        if !report.riskyNodes.isEmpty, !confirmingRisk { throw EnableError.needsConfirmation(risky: report.riskyNodes) }
        var next = flows
        next[i].status = .enabled
        try persist(next)
    }

    public func disable(_ id: UUID) throws {
        guard let i = flows.firstIndex(where: { $0.id == id }) else { throw EnableError.unknown }
        var next = flows
        next[i].status = .draft
        try persist(next)
    }

    private func persist(_ next: [Flow]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(FileShape(schemaVersion: Self.supportedVersion, flows: next))
        try PrivateFile.write(data, to: url)
        flows = next
    }

    private func load() {
        guard let data = try? Data(contentsOf: url) else { return }
        if let header = try? JSONDecoder().decode(VersionOnly.self, from: data), header.schemaVersion > Self.supportedVersion {
            PrivateFile.quarantine(url, suffix: ".unsupported")
            loadProblem = "Rules were saved by a newer OnAir and were set aside"
            return
        }
        guard let file = try? JSONDecoder().decode(FileShape.self, from: data) else {
            PrivateFile.quarantine(url, suffix: ".corrupt")
            loadProblem = "Rules could not be read and were set aside"
            return
        }
        flows = file.flows
    }
}
```

- [ ] **Step 4: Run the tests**

Run: `cd MacHost && swift test --filter FlowStoreTests`
Expected: PASS (10 tests).

- [ ] **Step 5: Commit**

```bash
git add MacHost/Sources/HostCore/Flows MacHost/Tests/HostCoreTests
git commit -m "Persist flows privately with draft-only saves and guarded enabling"
```

---

### Task 6: FlowStateStore

**Files:**
- Create: `MacHost/Sources/HostCore/Flows/FlowStateStore.swift`
- Test: `MacHost/Tests/HostCoreTests/FlowStateStoreTests.swift`

**Interfaces:**
- Consumes: `PrivateFile.write`.
- Produces: `@MainActor public final class FlowStateStore` with `init(url: URL, maxAge: TimeInterval = 7 * 24 * 3600, now: @escaping @Sendable () -> Date = { .now })`, `entry(for itemID: String) -> Entry?`, `set(flow: UUID, node: UUID, for itemID: String)`, `clear(_ itemID: String)`, and `Entry { flow: UUID; node: UUID; since: Date }` (`Codable, Equatable, Sendable`).

Keys are `SHA256(salt + itemID)` in hex, with a random salt stored in the file, so the file holds no item id.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
@testable import HostCore

@MainActor
struct FlowStateStoreTests {
    @Test func setsAndReadsAnEntryAcrossARestart() {
        let url = flowTestURL("flow-state.json")
        let (flow, node) = (UUID(), UUID())
        FlowStateStore(url: url).set(flow: flow, node: node, for: "prompt:ABC")
        let again = FlowStateStore(url: url)
        #expect(again.entry(for: "prompt:ABC")?.flow == flow)
        #expect(again.entry(for: "prompt:ABC")?.node == node)
        #expect(again.entry(for: "prompt:OTHER") == nil)
    }

    @Test func clearRemovesTheEntry() {
        let store = FlowStateStore(url: flowTestURL("flow-state.json"))
        store.set(flow: UUID(), node: UUID(), for: "x")
        store.clear("x")
        #expect(store.entry(for: "x") == nil)
    }

    @Test func theFileNeverContainsTheItemID() throws {
        let url = flowTestURL("flow-state.json")
        FlowStateStore(url: url).set(flow: UUID(), node: UUID(), for: "prompt:SECRET-ITEM-ID-123")
        let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        #expect(!text.contains("SECRET-ITEM-ID-123"))
        #expect(!text.contains("prompt:"))
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)
    }

    @Test func oldEntriesArePurgedOnLoad() {
        let url = flowTestURL("flow-state.json")
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let writer = FlowStateStore(url: url, maxAge: 100, now: { t0 })
        writer.set(flow: UUID(), node: UUID(), for: "old")
        let reader = FlowStateStore(url: url, maxAge: 100, now: { t0.addingTimeInterval(101) })
        #expect(reader.entry(for: "old") == nil)
        let fresh = FlowStateStore(url: url, maxAge: 100, now: { t0.addingTimeInterval(50) })
        #expect(fresh.entry(for: "old") != nil)
    }

    @Test func aDamagedFileStartsEmpty() throws {
        let url = flowTestURL("flow-state.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("garbage".utf8).write(to: url)
        let store = FlowStateStore(url: url)
        #expect(store.entry(for: "x") == nil)
        store.set(flow: UUID(), node: UUID(), for: "x")
        #expect(store.entry(for: "x") != nil)
    }
}
```

- [ ] **Step 2: Run to see it fail**

Run: `cd MacHost && swift test --filter FlowStateStoreTests`
Expected: build FAIL.

- [ ] **Step 3: Implement**

```swift
import CryptoKit
import Foundation

/// Where each item currently rests in a stateful flow. The file is owner-only and holds no item
/// ids, text or sender keys: entries are keyed by a salted hash of the id, and old ones expire.
@MainActor
public final class FlowStateStore {
    public struct Entry: Codable, Equatable, Sendable {
        public var flow: UUID
        public var node: UUID
        public var since: Date
    }

    private struct FileShape: Codable {
        var salt: String
        var entries: [String: Entry]
    }

    private let url: URL
    private let now: @Sendable () -> Date
    private var salt: String
    private var entries: [String: Entry]

    public init(url: URL, maxAge: TimeInterval = 7 * 24 * 3600, now: @escaping @Sendable () -> Date = { .now }) {
        self.url = url
        self.now = now
        if let data = try? Data(contentsOf: url), let file = try? JSONDecoder().decode(FileShape.self, from: data) {
            salt = file.salt
            let cutoff = now().addingTimeInterval(-maxAge)
            entries = file.entries.filter { $0.value.since >= cutoff }
        } else {
            salt = UUID().uuidString
            entries = [:]
        }
    }

    public func entry(for itemID: String) -> Entry? { entries[key(itemID)] }

    public func set(flow: UUID, node: UUID, for itemID: String) {
        entries[key(itemID)] = Entry(flow: flow, node: node, since: now())
        save()
    }

    public func clear(_ itemID: String) {
        guard entries.removeValue(forKey: key(itemID)) != nil else { return }
        save()
    }

    private func key(_ itemID: String) -> String {
        SHA256.hash(data: Data((salt + itemID).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Losing state on a write failure only means an item starts its flow over.
    private func save() {
        guard let data = try? JSONEncoder().encode(FileShape(salt: salt, entries: entries)) else { return }
        try? PrivateFile.write(data, to: url)
    }
}
```

- [ ] **Step 4: Run the tests**

Run: `cd MacHost && swift test --filter FlowStateStoreTests`
Expected: PASS (5 tests).

- [ ] **Step 5: Commit**

```bash
git add MacHost/Sources/HostCore/Flows MacHost/Tests/HostCoreTests
git commit -m "Keep per-item flow state in a private file keyed by salted hash"
```

---

### Task 7: FlowRunner and the feed stage

**Files:**
- Create: `MacHost/Sources/HostCore/Flows/FlowRunner.swift`, `MacHost/Sources/HostCore/Flows/FeedFlowStage.swift`
- Modify: `MacHost/Sources/HostCore/Feed/FeedEngine.swift` (add `flowRunner`, change `ingest`)
- Test: `MacHost/Tests/HostCoreTests/FlowRunnerTests.swift`, `MacHost/Tests/HostCoreTests/FeedFlowTests.swift`

**Interfaces:**
- Consumes: `FlowStore.enabled`, `FlowStateStore`, `Engine`, `FlowValidator`, `FlowEvent`, `Outcome`, `ActionInvocation` (earlier tasks); `RankedItem`, `ActivityEvent`, `Bucket` (existing).
- Produces:
  - `@MainActor public final class FlowRunner` with `init(store: FlowStore, states: FlowStateStore, engine: Engine = Engine())` and `decide(_ event: FlowEvent, itemID: String) -> Decision?` where `Decision { flow: Flow; outcome: Outcome }` (`Sendable`). It validates each enabled flow before running it, skips invalid ones, records a new state in `states` for the item, and returns the first flow whose outcome matched.
  - `enum FeedFlowStage` (internal) with `static func flowEvent(for item: RankedItem) -> FlowEvent` and `static func apply(_ actions: [ActionInvocation], to item: RankedItem, flowName: String) -> RankedItem?` (nil = muted).
  - `FeedEngine.flowRunner: FlowRunner?` (public, `@ObservationIgnored`).

Feed actions: `action.mute` drops the item; `action.pin` sets bucket `urgent`, score `100`, why `"Pinned by rule"`; `action.setUrgency` sets the bucket from `level` and why `"Rule: <flow name>"`. Approval events (`kind == .approval`) are never touched by feed flows. Items a flow decided skip the learner bias and the ranking model.

- [ ] **Step 1: Write the failing tests**

`FlowRunnerTests.swift`:

```swift
import Foundation
import OnAirFlow
import Testing
@testable import HostCore

@MainActor
struct FlowRunnerTests {
    func runner(_ flows: [Flow], confirm: Bool = true) throws -> FlowRunner {
        let store = FlowStore(url: flowTestURL())
        for f in flows { try store.save(f); try store.enable(f.id, confirmingRisk: confirm) }
        return FlowRunner(store: store, states: FlowStateStore(url: flowTestURL("flow-state.json")))
    }
    let lowApproval = FlowEvent(scope: .approval, source: "claudeCode", risk: "low")

    @Test func firstMatchingFlowWinsInPriorityOrder() throws {
        let allow = FlowBuilder.quietApprovals(name: "Allow", priority: 2)
        var deny = FlowBuilder()
        let t = deny.add("trigger.approval"), d = deny.add("action.autoDeny")
        deny.link(t, to: d)
        let denyFlow = deny.flow(scope: .approval, name: "Deny", priority: 1)
        let r = try runner([allow, denyFlow])
        #expect(r.decide(lowApproval, itemID: "i")?.flow.name == "Deny")
    }

    @Test func aFlowThatDoesNotMatchFallsThroughToTheNext() throws {
        var noMatch = FlowBuilder()
        let t = noMatch.add("trigger.approval")
        let c = noMatch.add("cond.risk", ["atMost": .choice("low")])
        let a = noMatch.add("action.autoDeny")
        noMatch.link(t, to: c); noMatch.link(c, "yes", to: a) // medium risk: no "no" edge
        let first = noMatch.flow(scope: .approval, name: "First", priority: 1)
        let second = FlowBuilder.quietApprovals(name: "Second", priority: 2)
        let r = try runner([first, second])
        let d = r.decide(FlowEvent(scope: .approval, source: "claudeCode", risk: "medium"), itemID: "i")
        #expect(d?.flow.name == "Second")
        #expect(d?.outcome.actions.map(\.kind) == ["action.askOnWatch"])
    }

    @Test func noEnabledFlowsMeansNoDecision() throws {
        let r = try runner([])
        #expect(r.decide(lowApproval, itemID: "i") == nil)
    }

    @Test func draftsNeverRun() throws {
        let store = FlowStore(url: flowTestURL())
        try store.save(FlowBuilder.quietApprovals())
        let r = FlowRunner(store: store, states: FlowStateStore(url: flowTestURL("s.json")))
        #expect(r.decide(lowApproval, itemID: "i") == nil)
    }

    @Test func anInvalidEnabledFlowIsSkipped() throws {
        // A flow enabled by an older build can contain a kind this build no longer has.
        let url = flowTestURL()
        let store = FlowStore(url: url)
        try store.save(FlowBuilder.quietApprovals())
        try store.enable(store.flows[0].id, confirmingRisk: true)
        let text = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "action.autoAllow", with: "action.teleport")
        try Data(text.utf8).write(to: url)
        let r = FlowRunner(store: FlowStore(url: url), states: FlowStateStore(url: flowTestURL("s.json")))
        #expect(r.decide(lowApproval, itemID: "i") == nil)
    }

    @Test func enteringAStateIsRecordedForTheItem() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let s = b.add(KindID.state, ["name": .string("Asked")])
        b.link(t, to: s)
        let flow = b.flow(scope: .approval)
        let r = try runner([flow], confirm: false)
        let d = r.decide(lowApproval, itemID: "item-1")
        #expect(d?.outcome.newState == s)
        #expect(r.states.entry(for: "item-1")?.node == s)
    }
}
```

Add `public let states: FlowStateStore` to `FlowRunner` (test reads it) — the signature above already implies it.

`FeedFlowTests.swift`:

```swift
import Foundation
import OnAirFlow
import OnAirKit
import Testing
@testable import HostCore

@MainActor
struct FeedFlowTests {
    func engine(flows: [Flow]) throws -> FeedEngine {
        let s = FeedSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        s.smartRankingEnabled = false
        let l = Learner(file: FileManager.default.temporaryDirectory.appending(path: "learner-\(UUID().uuidString)/feedback.json"))
        let reader = NotificationReader(directory: URL(filePath: "/nonexistent"), tempRoot: URL(filePath: "/nonexistent/tmp"))
        let e = FeedEngine(settings: s, reader: reader, learner: l, model: nil, publish: { _ in },
                           pollInterval: .seconds(3600), now: { .now }, publishInterval: .seconds(3600),
                           appName: { _ in nil })
        let store = FlowStore(url: flowTestURL())
        for f in flows { try store.save(f); try store.enable(f.id, confirmingRisk: true) }
        e.flowRunner = FlowRunner(store: store, states: FlowStateStore(url: flowTestURL("s.json")))
        return e
    }

    func mail(_ id: String, kind: ActivityEvent.Kind = .notification, body: String = "") -> ActivityEvent {
        ActivityEvent(id: id, source: .macApp, kind: kind, bundleID: "com.apple.mail", appName: "Mail", sender: nil,
                      title: "Hi", body: body, date: .now, grouped: 1)
    }

    func flow(_ kind: String, _ params: [String: Param] = [:], whenApp app: String? = nil) -> Flow {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        if let app {
            let c = b.add("cond.app", ["app": .string(app)])
            b.link(t, to: c)
            let a = b.add(kind, params)
            b.link(c, "yes", to: a)
            return b.flow(scope: .feed)
        }
        let a = b.add(kind, params)
        b.link(t, to: a)
        return b.flow(scope: .feed)
    }

    @Test func noFlowsLeavesTheFeedUnchanged() async throws {
        let e = try engine(flows: [])
        await e.ingest([mail("a")])
        #expect(e.items.map(\.id) == ["a"])
    }

    @Test func muteDropsTheItem() async throws {
        let e = try engine(flows: [flow("action.mute", whenApp: "Mail")])
        await e.ingest([mail("a")])
        #expect(e.items.isEmpty)
    }

    @Test func pinMakesItUrgentAndSetUrgencySetsTheBucket() async throws {
        let pinned = try engine(flows: [flow("action.pin")])
        await pinned.ingest([mail("a")])
        #expect(pinned.items.first?.bucket == .urgent)
        #expect(pinned.items.first?.why == "Pinned by rule")

        let low = try engine(flows: [flow("action.setUrgency", ["level": .choice("low")])])
        await low.ingest([mail("a", body: "urgent outage")])
        #expect(low.items.first?.bucket == .low)
    }

    @Test func aFlowThatDoesNotMatchLeavesNormalRanking() async throws {
        let e = try engine(flows: [flow("action.mute", whenApp: "Slack")])
        await e.ingest([mail("a")])
        #expect(e.items.map(\.id) == ["a"])
    }

    @Test func muteNeverDropsAnApproval() async throws {
        let e = try engine(flows: [flow("action.mute")])
        await e.ingest([mail("approval:1", kind: .approval), mail("n:1")])
        #expect(e.items.map(\.id) == ["approval:1"])
    }

    @Test func stageMapsAnItemToAFlowEventWithoutLosingTheText() {
        let item = RankedItem(event: mail("a", body: "dinner"), score: 30, bucket: .normal, summary: "", ruleHit: false, why: nil)
        let e = FeedFlowStage.flowEvent(for: item)
        #expect(e.scope == .feed)
        #expect(e.source == "macApp")
        #expect(e.bundleID == "com.apple.mail")
        #expect(e.urgency == "normal")
        #expect(e.text.contains("dinner"))
    }
}
```

(`flow(...)`: the unused `last` var for the `whenApp` branch can be removed when writing; keep the helper small.)

- [ ] **Step 2: Run to see them fail**

Run: `cd MacHost && swift test --filter "FlowRunnerTests|FeedFlowTests"`
Expected: build FAIL (`FlowRunner` not found).

- [ ] **Step 3: Implement `FlowRunner.swift`**

```swift
import Foundation
import OnAirFlow
import os

/// Picks the first enabled flow of the event's scope that decides something, and remembers any
/// state it put the item in. Anything it can't run (an invalid flow) is skipped, so a bad flow can
/// only ever mean "no match", never a wrong action.
@MainActor
public final class FlowRunner {
    public struct Decision: Sendable {
        public var flow: Flow
        public var outcome: Outcome
    }

    public let store: FlowStore
    public let states: FlowStateStore
    private let engine: Engine
    private static let log = Logger(subsystem: "com.alannguyen.onair", category: "flows")

    public init(store: FlowStore, states: FlowStateStore, engine: Engine = Engine()) {
        self.store = store
        self.states = states
        self.engine = engine
    }

    public func decide(_ event: FlowEvent, itemID: String) -> Decision? {
        for flow in store.enabled(event.scope) {
            guard FlowValidator.validate(flow).isValid else {
                Self.log.error("skipping invalid flow \(flow.id.uuidString, privacy: .public)")
                continue
            }
            let entry = states.entry(for: itemID)
            let resting = entry?.flow == flow.id ? entry?.node : nil
            let outcome = engine.run(flow, event: event, state: resting)
            guard outcome.matched else { continue }
            if let node = outcome.newState { states.set(flow: flow.id, node: node, for: itemID) }
            Self.log.debug("flow \(flow.id.uuidString, privacy: .public) matched with \(outcome.actions.count, privacy: .public) actions")
            return Decision(flow: flow, outcome: outcome)
        }
        return nil
    }
}
```

- [ ] **Step 4: Implement `FeedFlowStage.swift`**

```swift
import Foundation
import OnAirFlow
import OnAirKit

/// Maps feed items to flow events and applies a feed flow's actions. Pure.
enum FeedFlowStage {
    static func flowEvent(for item: RankedItem) -> FlowEvent {
        let e = item.event
        return FlowEvent(scope: .feed, source: e.source.rawValue, app: e.appName, bundleID: e.bundleID,
                         sender: e.sender, urgency: item.bucket.rawValue,
                         text: e.title + "\n" + e.body, date: e.date)
    }

    /// The item after `actions`, or nil when a flow muted it.
    static func apply(_ actions: [ActionInvocation], to item: RankedItem, flowName: String) -> RankedItem? {
        var item = item
        for action in actions {
            switch action.kind {
            case "action.mute":
                return nil
            case "action.pin":
                item.bucket = .urgent
                item.score = 100
                item.why = "Pinned by rule"
            case "action.setUrgency":
                if case .choice(let level)? = action.params["level"], let bucket = Bucket(rawValue: level) {
                    item.bucket = bucket
                    item.why = "Rule: \(flowName)"
                }
            default:
                break // approval actions never come out of a feed flow
            }
        }
        return item
    }
}
```

- [ ] **Step 5: Hook into `FeedEngine`**

In `FeedEngine.swift` add near the other `@ObservationIgnored` properties:

```swift
    /// Feed flows the user enabled. Nil (or no matching flow) leaves ranking untouched.
    @ObservationIgnored public var flowRunner: FlowRunner?
```

In `ingest`, replace

```swift
        var batch = Self.ordered(fresh.map(ranker.rank)).prefix(Self.memoryLimit).map { $0 }
```

with

```swift
        let (decidedByFlows, open) = applyFlows(to: fresh.map(ranker.rank))
        var batch = Self.ordered(open).prefix(Self.memoryLimit).map { $0 }
```

and, directly before the comment `// Re-check after the model's suspension point`, add:

```swift
        // Items a flow decided skip the learner and the model, and join the batch afterwards.
        batch.append(contentsOf: decidedByFlows)
```

Add the method (near `capUrgent`):

```swift
    /// Runs enabled feed flows over freshly ranked items. Returns the items a flow decided (already
    /// adjusted; muted ones are gone) and the rest, which go on to the learner and the model.
    /// Approvals are left to approval flows.
    private func applyFlows(to items: [RankedItem]) -> (decided: [RankedItem], open: [RankedItem]) {
        guard let flowRunner else { return ([], items) }
        var decided: [RankedItem] = [], open: [RankedItem] = []
        for item in items {
            guard item.event.kind != .approval,
                  let decision = flowRunner.decide(FeedFlowStage.flowEvent(for: item), itemID: item.event.id)
            else { open.append(item); continue }
            if let adjusted = FeedFlowStage.apply(decision.outcome.actions, to: item, flowName: decision.flow.name) {
                decided.append(adjusted)
            }
        }
        return (decided, open)
    }
```

Add `import OnAirFlow` at the top of `FeedEngine.swift` only if the compiler needs it (it should not: `FlowRunner` is in HostCore).

Edge to keep in mind: if every fresh item is muted, `batch` ends empty and `ingest` returns at the existing `guard !batch.isEmpty`; that is correct.

- [ ] **Step 6: Run the tests**

Run: `cd MacHost && swift test --filter "FlowRunnerTests|FeedFlowTests|FeedEngineTests"`
Expected: PASS, including every existing `FeedEngineTests` test (no flow runner set means no change).

- [ ] **Step 7: Commit**

```bash
git add MacHost/Sources/HostCore MacHost/Tests/HostCoreTests
git commit -m "Run enabled feed flows before the ranking model"
```

---

### Task 8: Approval gate and the PromptHub interceptor

**Files:**
- Create: `MacHost/Sources/HostCore/Flows/ApprovalFlowGate.swift`
- Modify: `MacHost/Sources/HostCore/PromptHub.swift`
- Test: `MacHost/Tests/HostCoreTests/ApprovalFlowTests.swift`

**Interfaces:**
- Consumes: `FlowRunner.decide`, `FlowEvent`, `FeedEngine.source(forPrompt:)` (existing, internal static), `Prompt`, `Option`, `Risk`.
- Produces: `@MainActor public struct ApprovalFlowGate { init(runner: FlowRunner); func decide(_ prompt: Prompt) -> Option? }` and `PromptHub.interceptor: (@MainActor (Prompt) -> Option?)?`.

Rules in `decide` (first decisive action of the first matching flow):
- `action.autoAllow` → the prompt's option with id `allow-once` or `approve`, only if `prompt.risk != .high`; otherwise nil (ask on the watch). Never `allow-always`.
- `action.autoDeny` → the prompt's option with id `deny`.
- `action.askOnWatch` or no decisive action or no matching option → nil.

`PromptHub.post`: if `interceptor` returns an option that is one of the prompt's options, return `.answered(option)` immediately, without adding the prompt to `pending` or emitting events.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import OnAirFlow
import OnAirKit
import Testing
@testable import HostCore

@MainActor
struct ApprovalFlowTests {
    let allow = Option(id: "allow-once", label: "Allow once")
    let always = Option(id: "allow-always", label: "Always allow")
    let deny = Option(id: "deny", label: "Deny")

    func gate(_ flows: [Flow]) throws -> ApprovalFlowGate {
        let store = FlowStore(url: flowTestURL())
        for f in flows { try store.save(f); try store.enable(f.id, confirmingRisk: true) }
        return ApprovalFlowGate(runner: FlowRunner(store: store, states: FlowStateStore(url: flowTestURL("s.json"))))
    }

    func prompt(risk: Risk, options: [Option]? = nil, source: String = "openclaw") -> Prompt {
        Prompt(source: source, title: "Run ls", options: options ?? [allow, always, deny], risk: risk,
               expiresAt: .now.addingTimeInterval(60))
    }

    @Test func lowRiskIsAutoAllowedWithTheOnceOption() throws {
        let g = try gate([FlowBuilder.quietApprovals()])
        #expect(g.decide(prompt(risk: .low)) == allow)
    }

    @Test func mediumRiskFollowsTheNoBranchAndAsks() throws {
        let g = try gate([FlowBuilder.quietApprovals()])
        #expect(g.decide(prompt(risk: .medium)) == nil)
    }

    @Test func highRiskIsNeverAutoAllowedEvenIfAFlowSaysSo() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval"), a = b.add("action.autoAllow")
        b.link(t, to: a)
        let g = try gate([b.flow(scope: .approval)])
        #expect(g.decide(prompt(risk: .high)) == nil)
        #expect(g.decide(prompt(risk: .low)) == allow)
    }

    @Test func aPromptWithoutAnAllowOptionAlwaysAsks() throws {
        // `onair ask` numbers its options "1", "2": no flow may guess which one means yes.
        let g = try gate([FlowBuilder.quietApprovals()])
        let cli = prompt(risk: .low, options: [Option(id: "1", label: "Deploy"), Option(id: "2", label: "Cancel")], source: "cli")
        #expect(g.decide(cli) == nil)
    }

    @Test func approveOptionFromTheVoiceDeskCounts() throws {
        let g = try gate([FlowBuilder.quietApprovals()])
        let approve = Option(id: "approve", label: "Approve")
        #expect(g.decide(prompt(risk: .low, options: [approve, Option(id: "deny", label: "Deny")])) == approve)
    }

    @Test func autoDenyPicksDeny() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval"), d = b.add("action.autoDeny")
        b.link(t, to: d)
        let g = try gate([b.flow(scope: .approval)])
        #expect(g.decide(prompt(risk: .high)) == deny)
    }

    @Test func conditionsSeeTheSourceAndTheTitle() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let s = b.add("cond.source", ["source": .choice("claudeCode")])
        let k = b.add("cond.keyword", ["words": .list(["rm -rf"])])
        let d = b.add("action.autoDeny")
        b.link(t, to: s); b.link(s, "yes", to: k); b.link(k, "yes", to: d)
        let g = try gate([b.flow(scope: .approval)])
        let risky = Prompt(source: "claude-code", title: "Bash: rm -rf /tmp/x", options: [allow, deny], risk: .medium,
                           expiresAt: .now.addingTimeInterval(60))
        #expect(g.decide(risky) == deny)
        let benign = Prompt(source: "claude-code", title: "Bash: ls", options: [allow, deny], risk: .medium,
                            expiresAt: .now.addingTimeInterval(60))
        #expect(g.decide(benign) == nil)
    }

    @Test func noFlowsMeansTheWatchIsAsked() throws {
        #expect(try gate([]).decide(prompt(risk: .low)) == nil)
    }

    @Test func hubAnswersAnInterceptedPromptWithoutEverPostingIt() async throws {
        let hub = PromptHub()
        let g = try gate([FlowBuilder.quietApprovals()])
        hub.interceptor = { g.decide($0) }
        let p = prompt(risk: .low)
        let outcome = await hub.post(p)
        #expect(outcome == .answered(allow))
        #expect(hub.pending.isEmpty)
    }

    @Test func hubPostsNormallyWhenTheInterceptorDeclinesOrReturnsAStrangeOption() async throws {
        let hub = PromptHub()
        hub.interceptor = { _ in Option(id: "not-an-option", label: "x") }
        let p = Prompt(source: "t", title: "t", options: [allow, deny], risk: .low, expiresAt: .now.addingTimeInterval(60))
        async let outcome = hub.post(p)
        try await Task.sleep(for: .milliseconds(50))
        #expect(hub.pending.map(\.id) == [p.id])
        hub.cancel(p.id)
        #expect(await outcome == .cancelled)
    }
}
```

`Option` must be `Equatable` (it is `Hashable`).

- [ ] **Step 2: Run to see them fail**

Run: `cd MacHost && swift test --filter ApprovalFlowTests`
Expected: build FAIL (`ApprovalFlowGate`, `interceptor` not found).

- [ ] **Step 3: Implement the gate**

```swift
import Foundation
import OnAirFlow
import OnAirKit

/// Lets an enabled approval flow answer a prompt before it reaches the watch.
///
/// Fails closed: it returns nil (ask the watch) unless a flow clearly decided and the prompt has
/// the matching option. High-risk prompts are never auto-allowed, because the watch demands a
/// hold-to-confirm for them.
@MainActor
public struct ApprovalFlowGate {
    private static let allowIDs = ["allow-once", "approve"]
    private static let denyIDs = ["deny"]

    let runner: FlowRunner

    public init(runner: FlowRunner) { self.runner = runner }

    public func decide(_ prompt: Prompt) -> Option? {
        let event = FlowEvent(
            scope: .approval, source: FeedEngine.source(forPrompt: prompt.source).rawValue,
            app: prompt.app?.name, risk: prompt.risk.rawValue,
            text: prompt.title + "\n" + (prompt.body ?? ""))
        guard let decision = runner.decide(event, itemID: "prompt:\(prompt.id.uuidString)") else { return nil }
        for action in decision.outcome.actions {
            switch action.kind {
            case "action.autoAllow":
                guard prompt.risk != .high else { return nil }
                return option(in: prompt, ids: Self.allowIDs)
            case "action.autoDeny":
                return option(in: prompt, ids: Self.denyIDs)
            case "action.askOnWatch":
                return nil
            default:
                continue
            }
        }
        return nil
    }

    private func option(in prompt: Prompt, ids: [String]) -> Option? {
        ids.lazy.compactMap { id in prompt.options.first { $0.id == id } }.first
    }
}
```

- [ ] **Step 4: Add the interceptor to `PromptHub`**

Add the property after `pending`:

```swift
    /// Lets the user's approval flows answer a prompt before anyone is asked. Returns the option
    /// to answer with, or nil to post the prompt as usual. An option that is not one of the
    /// prompt's own is ignored.
    @ObservationIgnored public var interceptor: (@MainActor (Prompt) -> Option?)?
```

At the top of `post`, before `withCheckedContinuation`:

```swift
        if let option = interceptor?(prompt), prompt.options.contains(option) {
            return .answered(option)
        }
```

- [ ] **Step 5: Run the tests**

Run: `cd MacHost && swift test --filter "ApprovalFlowTests|PromptHub|RoleRouting|HostCoreTests"`
Expected: PASS, and existing hub tests unchanged (no interceptor set).

- [ ] **Step 6: Commit**

```bash
git add MacHost/Sources/HostCore MacHost/Tests/HostCoreTests
git commit -m "Let enabled approval flows answer prompts, never high-risk allows"
```

---

### Task 9: Wire the host app and finish

**Files:**
- Modify: `MacHost/Sources/OnAirHost/OnAirHostApp.swift`
- Modify: `README.md` (one short paragraph; keep the existing style)

**Interfaces:**
- Consumes: `FlowStore`, `FlowStateStore`, `FlowRunner`, `ApprovalFlowGate`, `PromptHub.interceptor`, `FeedEngine.flowRunner`, `ProblemLog`.
- Produces: `Host.flowStore`, `Host.flowRunner`; flows load at launch; a `ProblemLog.Source.flows` line when `flows.json` was set aside.

- [ ] **Step 1: Add the problem source**

In `MacHost/Sources/HostCore/ProblemLog.swift` add `case flows` to `Source`. In `ProblemLogTests.swift` add a test that `set(.flows, "x")` shows once and `set(.flows, nil)` clears it (copy the style of the existing tests).

Run: `cd MacHost && swift test --filter ProblemLogTests` → PASS.

- [ ] **Step 2: Create and connect the objects in `Host`**

Next to `learnerFile` add:

```swift
    static let flowsFile = URL.applicationSupportDirectory.appending(path: "OnAir/flows.json")
    static let flowStateFile = URL.applicationSupportDirectory.appending(path: "OnAir/flow-state.json")
```

Add properties on `Host` (after `learner`):

```swift
    /// The user's rule flows; only enabled ones run.
    let flowStore = FlowStore(url: Host.flowsFile)
    @ObservationIgnored private(set) lazy var flowRunner = FlowRunner(
        store: flowStore, states: FlowStateStore(url: Host.flowStateFile))
```

In `init()`, before `feed.start(hub:activity:)`:

```swift
        feed.flowRunner = flowRunner
        let gate = ApprovalFlowGate(runner: flowRunner)
        hub.interceptor = { gate.decide($0) }
        problems.set(.flows, flowStore.loadProblem)
```

(`problems` is already mutated in `init` by the socket task; use the same access pattern.)

- [ ] **Step 3: Build everything**

Run: `cd MacHost && swift build && swift test 2>&1 | tail -15`
Expected: build succeeds; all tests pass (332 before this plan plus the new ones; none failing).

The `OnAirMac` target is not built by `swift build`. Build it without launching it:

```bash
cd Apps && xcodebuild -project OnAir.xcodeproj -scheme OnAirMac -destination 'platform=macOS' build 2>&1 | tail -5
```

If `OnAir.xcodeproj` is missing, run `xcodegen generate` in `Apps/` first. The package product `OnAirFlow` is only a transitive dependency of `HostCore` here, so `project.yml` needs no change. Expected: `BUILD SUCCEEDED`. Do not run or open the built app.

- [ ] **Step 4: README**

Add a short "Rule flows" paragraph under the existing Mac host section: flows live in `flows.json` (private file), drafts never run, the engine is the `OnAirFlow` library, approvals can only be auto-allowed when risk is not high. Keep it under six lines.

- [ ] **Step 5: Commit**

```bash
git add MacHost README.md
git commit -m "Connect rule flows to the host app and document them"
```

- [ ] **Step 6: Final check**

Run: `git status --short` (expected: only the pre-existing unrelated modifications, if any, and nothing under `Apps/OnAir.xcodeproj`) and `git log --oneline -9`.

---

## Self-Review

**Spec coverage**

| Spec section | Task |
|---|---|
| Model (Flow, Node, Edge, Param, closed enum, unknown kind invalid) | 1, 3 |
| Registry, v1 kinds | 2 |
| Engine (pure, ports, state, any, step limit, trace) | 4 |
| Validator rules | 3 |
| Integration: feed before model, first match wins | 7 |
| Integration: approvals, fail closed, risk veto | 8 |
| Persistence: `flows.json` 0600, quarantine, version check, state file hashed | 5, 6 |
| Draft-only saves, Mac-side enable confirmation | 5 |
| Errors logged without content, skipped | 7 |
| Not covered here (by design) | Canvas UI, dry run UI, AI authoring (plans 2 and 3); route, Mac action, device-role kinds; timer service calling `advance` — see Rulings |

**Placeholder scan:** none.

**Type consistency:** `FlowEvent` initializer labels, `Outcome.matched`, `Decision`, `FlowStore.EnableError`, `ApprovalFlowGate.decide`, `PromptHub.interceptor` and `FeedEngine.flowRunner` are used with the same names in later tasks. `Catalog.urgencyLevels/riskLevels` are internal to `OnAirFlow` and used only by the engine.

**Review Focus:** items 1–6 map to tests in Tasks 3 and 5 (unknown kind), 8 (high risk, numeric ids), 7 (mute vs approval), 4 (midnight window), 6 (state file).
