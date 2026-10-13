# Rule flows round 1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make States do something (hold and digest, mute, remember my answer, remind later, escalate) and add three conditions (Repeated, Command contains, Answered before), with a glass editor.

**Architecture:** The stored flow stays JSON; everything new is a catalog kind or an optional state param, so old flows run unchanged. The pure engine only gains read-only `FlowHistory` and three conditions; the host (`HostCore`) applies state behaviors and owns the new history stores and a `FlowTimers` scheduler (the missing caller of `Engine.advance`). The editor reads the same catalog, so most UI is generated.

**Tech Stack:** Swift 6.2, macOS 26, SwiftPM, Swift Testing (`struct XTests { @Test func ... { #expect } }`; HostCore tests are `@MainActor struct`), SwiftUI glass (`skyGlass(in:)`, `.buttonStyle(.glass)`), CryptoKit, `os` (`OSAllocatedUnfairLock`).

**Spec:** `docs/superpowers/specs/2026-10-12-rule-flows-round-1-design.md` (commit ef8c2a5). Read it first; it wins over this plan.

All paths are relative to the worktree root. Source: `MacHost/Sources/<Module>/…`, tests: `MacHost/Tests/<Module>Tests/…`. Run tests from `MacHost/`. Helper spellings used in tests (`FlowBuilder`: `add(kind, params)`, `link(from, port, to:)`, `flow(scope:name:status:priority:)`; `runner(flows:)` in `FlowRunnerTests`; `flowTestURL` in `FlowTestSupport.swift`) must be copied from the existing test files named in each task; read them before writing the new tests.

## Global Constraints

- State params, all optional: `behavior` choice `none` (default), `hold`, `mute`, `remember`, `remindLater`, `escalate`; `delay` duration 1 min–24 h; `escalateTo` choice `watch` (default) or `iphone`. Existing `name` and `after` stay.
- Scope: `hold` and `mute` feed only; `remember`, `remindLater`, `escalate` approval only. Validator: `hold` requires `after`; `remember`, `remindLater`, `escalate` require `delay`.
- `cond.repeated` (both scopes): `count` int 2…20, `within` duration 1 min…24 h, `by` choice `app`/`sender`; matches when `repeats + 1 >= count`; `by sender` never matches approvals.
- `cond.command` (approval): `words` list, matches `FlowEvent.command` (never title+body); the command is never stored, traced or logged.
- `cond.answered` (approval): `within` duration 1–120 min, `answer` choice `allow`/`deny`/`any`; only checks a remembered answer, a following Auto-allow/Auto-deny does the answering.
- Engine stays pure. `FlowHistory: Sendable` with `repeats(by:event:within:) -> Int` and `answer(for:within:) -> String?`; `run(_:event:state:history:)` defaults to empty history. The engine does not run state behaviors; the host does.
- `RepeatCounter`: in memory, salted SHA256, trimmed to 24 h, host records each event after `decide`, restart clears it. `AnswerMemory`: persisted via `PrivateFile`, key `SHA256(salt + app + normalized command)`, value allow/deny + expiry, never stores the command, records only the user's own watch answers, never auto-answers and never a high-risk answer.
- `hold`: releases ONE digest item (counts and app names only) when `after` passes, then follows `timeout` if linked; releases at once on quit, flow disable or edit, or state delete. A crash loses held items (accepted).
- Nothing auto-answers except Auto-allow/Auto-deny, which keep the risky confirm and never-auto-allow-high-risk.
- `escalateTo = iphone` is disabled in the editor ("Needs push setup"); if a flow carries it, the host repeats on the watch and logs it.
- All new UI is glass (`skyGlass(in:)`, `.buttonStyle(.glass)`); every glass control keeps a text label; behaviors are never conveyed by color alone.
- No attribution lines in commits. Commit messages are plain. Never merge, never enable auto-merge.

## Rulings made while planning (spec silent)

1. Timers are not re-armed after an app restart; held and tracked items are memory-only and the stored state simply expires as today.
2. `FlowTimers` keeps the full `FlowEvent` in memory only (never persisted).
3. A hold's `timeout` outcome applies once to the digest item; its `newState` is ignored. Items of one hold group share one digest: the first member's timer releases the whole group and clears all members' states.
4. An `advance` that matches nothing still clears the item's state (the flow ended for it).
5. The escalate "stronger haptic" has no wire field this round: `escalate` re-sends the prompt like `remindLater`. The watch-side haptic is deferred. Whether the watch alerts again for a re-sent prompt with a known id is unverified; the manual check covers it.
6. Dry run uses empty history and no command, so Repeated, Command contains and Answered before show as not matched; the footnote says so.
7. Validator reuses `.wrongScope` and `.missingParam` for behavior problems, so `IssueMessages` is unchanged.

## Review Focus

Inputs the spec implies but a casual test list would miss, most likely first. Each has a pinning test in its owning task.

1. **Repeated boundary and sender-less events** — count 3 matches on the third event and not the second; `by sender` on an approval (no sender) never matches. (Task 1, `repeatedBoundary`, `repeatedBySenderNeverMatchesApprovals`)
2. **Same command, different spelling** — `Rm  -RF /tmp` and `rm -rf /tmp ` must hit the same remembered answer (case, outer and inner whitespace). (Task 2, `answerKeyNormalizesCommand`)
3. **Held notifications must never be lost** — editing, disabling or deleting the flow, or quitting, releases the digest instead of dropping items. (Task 3, `releasesOnFlowChange`, `releasesOnQuit`)
4. **Reminder for a prompt already answered, expired or closed** — no reminder fires, and a reminder fires only once. (Task 2, `remindSkipsAnsweredPrompt`, `remindFiresOnce`)
5. **Bad durations** — NaN, infinity, 0 and out-of-range seconds (e.g. 30 s, 90 000 s) are rejected for `delay`, `within`. (Task 1, `durationRangeRejectsBadValues`)

---

### Task 1: Catalog, validator, FlowHistory, engine conditions

**Files:**
- Create: `MacHost/Sources/OnAirFlow/StateBehavior.swift`
- Create: `MacHost/Sources/OnAirFlow/FlowHistory.swift`
- Modify: `MacHost/Sources/OnAirFlow/Registry.swift` (ParamSpec)
- Modify: `MacHost/Sources/OnAirFlow/CatalogV1.swift`
- Modify: `MacHost/Sources/OnAirFlow/Engine.swift`
- Modify: `MacHost/Sources/OnAirFlow/Validator.swift`
- Test: `MacHost/Tests/OnAirFlowTests/RoundOneTests.swift` (new; copy helper style from `EngineTests.swift`, `ValidatorTests.swift`, `CatalogTests.swift`)

**Interfaces:**
- Consumes: existing `Node.string/int/choice/list/duration`, `Param`, `Flow`, `Catalog`, `FlowValidator`.
- Produces:
  - `ParamSpec.init(_:_:choices:required:range:seconds:)` with `seconds: ClosedRange<TimeInterval>?` (`durationRange`).
  - `enum StateBehavior: String, CaseIterable, Sendable { case none, hold, mute, remember, remindLater, escalate }` with `var scopes: Set<Flow.Scope>` and `static func of(_ node: Node) -> StateBehavior`.
  - `protocol FlowHistory: Sendable { func repeats(by: String, event: FlowEvent, within: TimeInterval) -> Int; func answer(for event: FlowEvent, within: TimeInterval) -> String? }`, `struct NoHistory: FlowHistory`.
  - `FlowEvent.command: String?` (init param `command: String? = nil`, after `text`).
  - `Engine.run(_:event:state:history:)` and `Engine.advance(_:state:elapsed:event:history:)`, `history: any FlowHistory = NoHistory()`.
  - Kind ids `cond.repeated`, `cond.command`, `cond.answered`; `Catalog.behaviors: [String]`.

- [ ] **Step 1: Write the failing tests** in `RoundOneTests.swift`

```swift
import Foundation
import Testing
@testable import OnAirFlow

struct FakeHistory: FlowHistory {
    var repeatCount = 0
    var remembered: String?
    func repeats(by: String, event: FlowEvent, within: TimeInterval) -> Int { repeatCount }
    func answer(for event: FlowEvent, within: TimeInterval) -> String? { remembered }
}

struct RoundOneTests {
    /// trigger → condition(yes) → action(askOnWatch), approval scope.
    private func approvalFlow(_ kind: String, _ params: [String: Param]) -> Flow {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add(kind, params)
        let a = b.add("action.askOnWatch")
        b.link(t, "next", to: c)
        b.link(c, "yes", to: a)
        return b.flow(scope: .approval)
    }

    private func feedFlow(_ kind: String, _ params: [String: Param]) -> Flow {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add(kind, params)
        let a = b.add("action.pin")
        b.link(t, "next", to: c)
        b.link(c, "yes", to: a)
        return b.flow(scope: .feed)
    }

    private let repeated: [String: Param] = ["count": .int(3), "within": .duration(600), "by": .choice("app")]

    @Test func repeatedBoundary() {
        let flow = feedFlow("cond.repeated", repeated)
        let event = FlowEvent(scope: .feed, source: "macApp", app: "Mail")
        let engine = Engine()
        #expect(!engine.run(flow, event: event, state: nil, history: FakeHistory(repeatCount: 1)).matched)
        #expect(engine.run(flow, event: event, state: nil, history: FakeHistory(repeatCount: 2)).matched)
    }

    @Test func repeatedBySenderNeverMatchesApprovals() {
        var p = repeated; p["by"] = .choice("sender")
        let flow = approvalFlow("cond.repeated", p)
        let event = FlowEvent(scope: .approval, source: "macApp", app: "Mail")
        #expect(!Engine().run(flow, event: event, state: nil, history: FakeHistory(repeatCount: 9)).matched)
    }

    @Test func commandMatchesCommandNotTitle() {
        let flow = approvalFlow("cond.command", ["words": .list(["rm"])])
        let hit = FlowEvent(scope: .approval, source: "terminal", text: "ok", command: "sudo RM -rf x")
        let titleOnly = FlowEvent(scope: .approval, source: "terminal", text: "rm everything", command: "ls")
        let none = FlowEvent(scope: .approval, source: "terminal", text: "rm", command: nil)
        #expect(Engine().run(flow, event: hit, state: nil).matched)
        #expect(!Engine().run(flow, event: titleOnly, state: nil).matched)
        #expect(!Engine().run(flow, event: none, state: nil).matched)
    }

    @Test func answeredBefore() {
        let event = FlowEvent(scope: .approval, source: "terminal", command: "ls")
        func run(_ answer: String, _ remembered: String?) -> Bool {
            let flow = approvalFlow("cond.answered", ["within": .duration(600), "answer": .choice(answer)])
            return Engine().run(flow, event: event, state: nil, history: FakeHistory(remembered: remembered)).matched
        }
        #expect(run("allow", "allow"))
        #expect(!run("allow", "deny"))
        #expect(run("deny", "deny"))
        #expect(run("any", "allow"))
        #expect(run("any", "deny"))
        #expect(!run("any", nil)) // expired or absent
    }

    @Test func emptyHistoryIsDefault() {
        let flow = feedFlow("cond.repeated", repeated)
        #expect(!Engine().run(flow, event: FlowEvent(scope: .feed, source: "macApp", app: "Mail"), state: nil).matched)
    }

    @Test func durationRangeRejectsBadValues() {
        let spec = Catalog.v1["cond.repeated"]!.params.first { $0.name == "within" }!
        for bad in [Double.nan, .infinity, 0, 30, 90_000] { #expect(!spec.accepts(.duration(bad))) }
        for good in [60.0, 600, 86_400] { #expect(spec.accepts(.duration(good))) }
    }

    @Test func validatorBehaviorRules() {
        func report(_ scope: Flow.Scope, _ params: [String: Param]) -> [FlowIssue] {
            var b = FlowBuilder()
            let t = b.add(scope == .feed ? "trigger.notification" : "trigger.approval")
            let s = b.add(KindID.state, ["name": .string("S")] .merging(params) { $1 })
            b.link(t, "next", to: s)
            return FlowValidator.validate(b.flow(scope: scope)).issues
        }
        #expect(report(.feed, ["behavior": .choice("hold")]).contains { if case .missingParam(_, "after") = $0 { true } else { false } })
        #expect(report(.feed, ["behavior": .choice("hold"), "after": .duration(900)]).isEmpty)
        #expect(report(.approval, ["behavior": .choice("remember")]).contains { if case .missingParam(_, "delay") = $0 { true } else { false } })
        #expect(report(.approval, ["behavior": .choice("remember"), "delay": .duration(600)]).isEmpty)
        #expect(report(.approval, ["behavior": .choice("hold"), "after": .duration(900)]).contains { if case .wrongScope = $0 { true } else { false } })
        #expect(report(.feed, ["behavior": .choice("escalate"), "delay": .duration(300)]).contains { if case .wrongScope = $0 { true } else { false } })
        #expect(report(.feed, ["behavior": .choice("bogus")]).contains { if case .badParam = $0 { true } else { false } })
        #expect(report(.feed, [:]).isEmpty) // old flows stay valid
    }

    @Test func newKindsAreInTheCatalog() {
        #expect(Catalog.v1["cond.repeated"]?.scopes == [.feed, .approval])
        #expect(Catalog.v1["cond.command"]?.scopes == [.approval])
        #expect(Catalog.v1["cond.answered"]?.scopes == [.approval])
        #expect(Catalog.v1[KindID.state]?.params.map(\.name) == ["name", "after", "behavior", "delay", "escalateTo"])
    }
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `cd MacHost && swift test --filter RoundOneTests`
Expected: compile errors (`history:`, `command:`, `FlowHistory` not defined).

- [ ] **Step 3: Implement**

`Registry.swift`, `ParamSpec`: add the stored property, init argument and the duration rule.

```swift
    /// For `.duration`: the allowed seconds. Without one any positive finite value is allowed.
    public var durationRange: ClosedRange<TimeInterval>?

    public init(_ name: String, _ type: ParamType, choices: [String] = [], required: Bool = true,
                range: ClosedRange<Int>? = nil, seconds: ClosedRange<TimeInterval>? = nil) {
        self.name = name; self.type = type; self.choices = choices; self.required = required
        self.range = range; self.durationRange = seconds
    }
```
and replace the duration case in `accepts`:
```swift
        case (.duration, .duration(let d)): d.isFinite && d > 0 && (durationRange?.contains(d) ?? true)
```

`StateBehavior.swift`:
```swift
import Foundation

/// What a state does when an item arrives. The engine ignores it; the host applies it.
public enum StateBehavior: String, CaseIterable, Sendable {
    case none, hold, mute, remember, remindLater, escalate

    public var scopes: Set<Flow.Scope> {
        switch self {
        case .none: [.feed, .approval]
        case .hold, .mute: [.feed]
        case .remember, .remindLater, .escalate: [.approval]
        }
    }

    public static func of(_ node: Node) -> StateBehavior {
        node.choice("behavior").flatMap(StateBehavior.init(rawValue:)) ?? .none
    }
}
```

`FlowHistory.swift`:
```swift
import Foundation

/// Read-only memory of earlier events and answers, supplied by the caller so the engine stays pure.
public protocol FlowHistory: Sendable {
    /// Earlier events with the same key inside `within`, not counting the current one.
    func repeats(by: String, event: FlowEvent, within: TimeInterval) -> Int
    /// The remembered answer ("allow" / "deny") for this event inside `within`, if any.
    func answer(for event: FlowEvent, within: TimeInterval) -> String?
}

public struct NoHistory: FlowHistory {
    public init() {}
    public func repeats(by: String, event: FlowEvent, within: TimeInterval) -> Int { 0 }
    public func answer(for event: FlowEvent, within: TimeInterval) -> String? { nil }
}
```

`CatalogV1.swift`: add `static let behaviors = ["none", "hold", "mute", "remember", "remindLater", "escalate"]`, replace the state kind's params and add the three conditions (after `cond.keyword`):
```swift
        NodeKind(id: "cond.repeated", title: "Repeated", category: .condition, scopes: both,
                 params: [ParamSpec("count", .int, range: 2...20),
                          ParamSpec("within", .duration, seconds: 60...86_400),
                          ParamSpec("by", .choice, choices: ["app", "sender"])], ports: yesNo),
        NodeKind(id: "cond.command", title: "Command contains", category: .condition, scopes: [.approval],
                 params: [ParamSpec("words", .list)], ports: yesNo),
        NodeKind(id: "cond.answered", title: "Answered before", category: .condition, scopes: [.approval],
                 params: [ParamSpec("within", .duration, seconds: 60...7_200),
                          ParamSpec("answer", .choice, choices: ["allow", "deny", "any"])], ports: yesNo),
```
```swift
        NodeKind(id: KindID.state, title: "State", category: .state, scopes: both,
                 params: [ParamSpec("name", .string), ParamSpec("after", .duration, required: false),
                          ParamSpec("behavior", .choice, choices: behaviors, required: false),
                          ParamSpec("delay", .duration, required: false, seconds: 60...86_400),
                          ParamSpec("escalateTo", .choice, choices: ["watch", "iphone"], required: false)],
                 ports: ["next", "timeout"]),
```

`Engine.swift`: add `command` to `FlowEvent` (`public var command: String?`, init `text: String = "", command: String? = nil, date: Date = Date()` and assign). Thread `history`:
```swift
    public func run(_ flow: Flow, event: FlowEvent, state: UUID?, history: any FlowHistory = NoHistory()) -> Outcome
    public func advance(_ flow: Flow, state: UUID, elapsed: TimeInterval, event: FlowEvent,
                        history: any FlowHistory = NoHistory()) -> Outcome
    private func walk(_ flow: Flow, from start: UUID, port startPort: String, event: FlowEvent,
                      history: any FlowHistory, into out: inout Outcome) -> Bool
    private func matches(_ node: Node, _ event: FlowEvent, _ history: any FlowHistory) -> Bool
```
Pass `history:` at the three `walk` call sites and `matches(node, event, history)` in `walk`. Add to the `matches` switch before `default`:
```swift
        case "cond.repeated":
            guard let count = node.int("count"), let within = node.duration("within"), let by = node.choice("by") else { return false }
            if by == "sender", event.sender == nil { return false }
            return history.repeats(by: by, event: event, within: within) + 1 >= count
        case "cond.command":
            guard let words = node.list("words"), let command = event.command?.lowercased() else { return false }
            return words.contains { !$0.isEmpty && command.contains($0.lowercased()) }
        case "cond.answered":
            guard let within = node.duration("within"), let want = node.choice("answer"),
                  let have = history.answer(for: event, within: within) else { return false }
            return want == "any" || want == have
```

`Validator.swift`: inside the node loop, after the required-params loop, add `if node.kind == KindID.state { issues += behaviorIssues(node, scope: flow.scope) }` and the helper:
```swift
    private static func behaviorIssues(_ node: Node, scope: Flow.Scope) -> [FlowIssue] {
        guard let raw = node.choice("behavior"), let behavior = StateBehavior(rawValue: raw) else { return [] }
        var out: [FlowIssue] = []
        if !behavior.scopes.contains(scope) { out.append(.wrongScope(node: node.id)) }
        switch behavior {
        case .hold:
            if node.duration("after") == nil { out.append(.missingParam(node: node.id, name: "after")) }
        case .remember, .remindLater, .escalate:
            if node.duration("delay") == nil { out.append(.missingParam(node: node.id, name: "delay")) }
        case .none, .mute:
            break
        }
        return out
    }
```
(An unknown value like `bogus` is already a `.badParam` from `accepts`.)

- [ ] **Step 4: Run to verify it passes**

Run: `cd MacHost && swift test`
Expected: all tests pass (596 existing + new). If a catalog test pins the state kind's params or kind count, update that expectation to the new list.

- [ ] **Step 5: Commit**

```bash
git add MacHost/Sources/OnAirFlow MacHost/Tests/OnAirFlowTests
git commit -m "Add state behaviors and Repeated, Command, Answered conditions to the flow catalog and engine"
```

---

### Task 2: History stores, FlowTimers, runner hooks

**Files:**
- Create: `MacHost/Sources/HostCore/Flows/RepeatCounter.swift`
- Create: `MacHost/Sources/HostCore/Flows/AnswerMemory.swift`
- Create: `MacHost/Sources/HostCore/Flows/HostFlowHistory.swift`
- Create: `MacHost/Sources/HostCore/Flows/FlowTimers.swift`
- Modify: `MacHost/Sources/HostCore/Flows/FlowRunner.swift`
- Test: `MacHost/Tests/HostCoreTests/FlowHistoryTests.swift`, `MacHost/Tests/HostCoreTests/FlowTimersTests.swift` (new; helper style from `FlowRunnerTests.swift`, `FlowTestSupport.swift`)

**Interfaces:**
- Consumes (Task 1): `FlowHistory`, `NoHistory`, `StateBehavior`, `FlowEvent.command`, `Engine.run(... history:)`, `Engine.advance(... history:)`.
- Produces:
  - `RepeatCounter: Sendable` — `init(now:)`, `record(_ event: FlowEvent)`, `count(by:event:within:) -> Int`.
  - `AnswerMemory: Sendable` — `init(url: URL, maxAge: TimeInterval = 7200, now:)`, `remember(app: String?, command: String, answer: String, ttl: TimeInterval)`, `answer(app: String?, command: String, within: TimeInterval) -> String?`, `static func normalize(_ command: String) -> String`.
  - `HostFlowHistory: FlowHistory` — `init(counter: RepeatCounter, memory: AnswerMemory)`.
  - `FlowRunner.history: any FlowHistory`, `FlowRunner.counter: RepeatCounter?`, `FlowRunner.onEntered: ((Decision, String, FlowEvent) -> Void)?`, `FlowRunner.advance(itemID:event:elapsed:) -> Decision?`, `Decision.enteredState: Node?`, `Decision.behavior: StateBehavior`.
  - `FlowTimers` (`@MainActor`) — `init(runner:now:)`, `track(itemID:flow:node:event:)`, `tick()`, `var isPending: (String) -> Bool`, `var onAdvance: (String, FlowRunner.Decision?) -> Void`, `var onDue: (String, StateBehavior, Node) -> Void`.

- [ ] **Step 1: Write the failing tests**

`FlowHistoryTests.swift`:
```swift
import Foundation
import Testing
import OnAirFlow
@testable import HostCore

final class Clock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_000_000)
    func advance(_ s: TimeInterval) { now.addTimeInterval(s) }
}

@MainActor struct FlowHistoryTests {
    @Test func counterWindowAndTrim() {
        let clock = Clock()
        let counter = RepeatCounter(now: { clock.now })
        let event = FlowEvent(scope: .feed, source: "macApp", app: "Mail", sender: "Ann")
        counter.record(event); clock.advance(300); counter.record(event)
        #expect(counter.count(by: "app", event: event, within: 600) == 2)
        #expect(counter.count(by: "app", event: event, within: 200) == 1)
        #expect(counter.count(by: "sender", event: event, within: 600) == 2)
        clock.advance(25 * 3600)
        counter.record(event) // trims everything older than 24 h
        #expect(counter.count(by: "app", event: event, within: 86_400) == 1)
    }

    @Test func counterNeverMatchesMissingKey() {
        let counter = RepeatCounter()
        let approval = FlowEvent(scope: .approval, source: "terminal")
        counter.record(approval)
        #expect(counter.count(by: "sender", event: approval, within: 600) == 0)
        #expect(counter.count(by: "app", event: approval, within: 600) == 0)
    }

    @Test func answerKeyNormalizesCommand() throws {
        let url = flowTestURL("answers")
        defer { removeFlowTestDir(url) }
        let memory = AnswerMemory(url: url)
        memory.remember(app: "Terminal", command: "rm -rf /tmp/x", answer: "allow", ttl: 600)
        #expect(memory.answer(app: "Terminal", command: "  RM   -rf  /tmp/x ", within: 600) == "allow")
        #expect(memory.answer(app: "terminal", command: "rm -rf /tmp/x", within: 600) == "allow")
        #expect(memory.answer(app: "Mail", command: "rm -rf /tmp/x", within: 600) == nil)
    }

    @Test func answerExpiresAndHonoursWindow() throws {
        let url = flowTestURL("answers")
        defer { removeFlowTestDir(url) }
        let clock = Clock()
        let memory = AnswerMemory(url: url, now: { clock.now })
        memory.remember(app: "T", command: "ls", answer: "deny", ttl: 600)
        clock.advance(300)
        #expect(memory.answer(app: "T", command: "ls", within: 600) == "deny")
        #expect(memory.answer(app: "T", command: "ls", within: 200) == nil) // older than the condition's window
        clock.advance(400) // past the ttl
        #expect(memory.answer(app: "T", command: "ls", within: 7200) == nil)
    }

    @Test func noRawCommandOnDisk() throws {
        let url = flowTestURL("answers")
        defer { removeFlowTestDir(url) }
        AnswerMemory(url: url).remember(app: "SecretApp", command: "curl https://secret.example/token", answer: "allow", ttl: 600)
        let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        #expect(!text.contains("secret.example"))
        #expect(!text.contains("SecretApp"))
        // A fresh instance reads it back.
        #expect(AnswerMemory(url: url).answer(app: "SecretApp", command: "curl https://secret.example/token", within: 600) == "allow")
    }
}
```

`FlowTimersTests.swift` (read `FlowRunnerTests.runner(flows:)` first and reuse it; below assumes it returns `FlowRunner` built over a `FlowStore` that holds the given enabled flows):
```swift
import Foundation
import Testing
import OnAirFlow
@testable import HostCore

@MainActor struct FlowTimersTests {
    /// approval flow: trigger → state S (behavior given, delay/after given).
    private func stateFlow(_ params: [String: Param]) -> (Flow, UUID) {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let s = b.add(KindID.state, ["name": .string("S")].merging(params) { $1 })
        b.link(t, "next", to: s)
        return (b.flow(scope: .approval), s)
    }

    private func setup(_ params: [String: Param], _ clock: Clock) throws
        -> (FlowTimers, FlowRunner, UUID, FlowEvent, Recorder) {
        let (flow, node) = stateFlow(params)
        let runner = try runner(flows: [flow]) // from FlowRunnerTests
        let timers = FlowTimers(runner: runner, now: { clock.now })
        let rec = Recorder()
        timers.isPending = { rec.pending.contains($0) }
        timers.onAdvance = { id, _ in rec.advanced.append(id) }
        timers.onDue = { id, behavior, _ in rec.due.append((id, behavior)) }
        let event = FlowEvent(scope: .approval, source: "terminal")
        runner.states.set(flow: flow.id, node: node, for: "p1")
        timers.track(itemID: "p1", flow: flow.id, node: node, event: event)
        return (timers, runner, node, event, rec)
    }

    @MainActor final class Recorder {
        var pending: Set<String> = ["p1"]
        var advanced: [String] = []
        var due: [(String, StateBehavior)] = []
    }

    @Test func stateTimerFiresAdvance() throws {
        let clock = Clock()
        let (timers, _, _, _, rec) = try setup(["after": .duration(300)], clock)
        timers.tick(); #expect(rec.advanced.isEmpty)
        clock.advance(301); timers.tick()
        #expect(rec.advanced == ["p1"])
        timers.tick(); #expect(rec.advanced == ["p1"]) // once
    }

    @Test func remindFiresOnceWhilePending() throws {
        let clock = Clock()
        let (timers, _, _, _, rec) = try setup(["behavior": .choice("remindLater"), "delay": .duration(300)], clock)
        clock.advance(299); timers.tick(); #expect(rec.due.isEmpty)
        clock.advance(2); timers.tick(); #expect(rec.due.count == 1)
        clock.advance(600); timers.tick(); #expect(rec.due.count == 1)
    }

    @Test func remindSkipsAnsweredPrompt() throws {
        let clock = Clock()
        let (timers, runner, _, _, rec) = try setup(["behavior": .choice("escalate"), "delay": .duration(300)], clock)
        rec.pending = [] // answered / expired / closed
        clock.advance(400); timers.tick()
        #expect(rec.due.isEmpty)
        // A cleared state cancels the timer too.
        runner.states.clear("p1"); rec.pending = ["p1"]; timers.tick()
        #expect(rec.due.isEmpty)
    }

    @Test func wakeCatchesUp() throws {
        let clock = Clock()
        let (timers, _, _, _, rec) = try setup(["behavior": .choice("remindLater"), "delay": .duration(300),
                                                "after": .duration(900)], clock)
        clock.advance(5 * 3600) // the Mac slept through both deadlines
        timers.tick()
        #expect(rec.due.count == 1)
        #expect(rec.advanced == ["p1"])
    }

    @Test func runnerAdvanceFollowsTimeoutAndClearsState() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let s = b.add(KindID.state, ["name": .string("S"), "after": .duration(60)])
        let a = b.add("action.askOnWatch")
        b.link(t, "next", to: s); b.link(s, "timeout", to: a)
        let flow = b.flow(scope: .approval)
        let runner = try runner(flows: [flow])
        runner.states.set(flow: flow.id, node: s, for: "p1")
        let event = FlowEvent(scope: .approval, source: "terminal")
        let decision = runner.advance(itemID: "p1", event: event, elapsed: 61)
        #expect(decision?.outcome.actions.map(\.kind) == ["action.askOnWatch"])
        #expect(runner.states.entry(for: "p1") == nil)
        // No timeout link: nothing decided, state still cleared.
        runner.states.set(flow: flow.id, node: t, for: "p2")
        #expect(runner.advance(itemID: "p2", event: event, elapsed: 61) == nil)
        #expect(runner.states.entry(for: "p2") == nil)
    }

    @Test func runnerRecordsEventsAfterDecide() throws {
        let (flow, _) = stateFlow([:])
        let runner = try runner(flows: [flow])
        let counter = RepeatCounter()
        runner.counter = counter
        let event = FlowEvent(scope: .approval, source: "terminal", app: "T")
        #expect(counter.count(by: "app", event: event, within: 600) == 0)
        _ = runner.decide(event, itemID: "p1")
        #expect(counter.count(by: "app", event: event, within: 600) == 1)
    }
}
```
Note `Decision` is `Sendable` but not `Equatable`; compare fields as above.

- [ ] **Step 2: Run to verify it fails**

Run: `cd MacHost && swift test --filter FlowHistoryTests` and `--filter FlowTimersTests`
Expected: FAIL (types not defined).

- [ ] **Step 3: Implement**

`RepeatCounter.swift`:
```swift
import CryptoKit
import Foundation
import os

/// How often the same app or sender showed up lately. In memory only; keys are salted hashes, no
/// names are kept. Events older than 24 h are dropped on every write.
public final class RepeatCounter: Sendable {
    static let horizon: TimeInterval = 24 * 3600
    private let state = OSAllocatedUnfairLock(initialState: [String: [Date]]())
    private let salt = UUID().uuidString
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { .now }) { self.now = now }

    public func record(_ event: FlowEvent) {
        let t = now()
        let cutoff = t.addingTimeInterval(-Self.horizon)
        let keys = ["app", "sender"].compactMap { key(by: $0, event) }
        state.withLock { s in
            for k in s.keys { s[k] = s[k]?.filter { $0 >= cutoff } }
            s = s.filter { !$0.value.isEmpty }
            for k in keys { s[k, default: []].append(t) }
        }
    }

    public func count(by: String, event: FlowEvent, within: TimeInterval) -> Int {
        guard let k = key(by: by, event) else { return 0 }
        let cutoff = now().addingTimeInterval(-within)
        return state.withLock { $0[k]?.filter { $0 >= cutoff }.count ?? 0 }
    }

    private func key(by: String, _ event: FlowEvent) -> String? {
        let value = by == "sender" ? event.sender : (event.app ?? event.bundleID)
        guard let value = value?.lowercased(), !value.isEmpty else { return nil }
        return SHA256.hash(data: Data((salt + by + value).utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
```
(`FlowEvent` needs `import OnAirFlow` in each new file.)

`AnswerMemory.swift`:
```swift
import CryptoKit
import Foundation
import OnAirFlow
import os

/// Answers the user gave on the watch, kept for a while so "Answered before" can reuse them.
/// The file is owner-only and holds a salted hash of app + command, never the command itself.
public final class AnswerMemory: Sendable {
    struct Entry: Codable, Equatable { var answer: String; var at: Date; var expires: Date }
    struct FileShape: Codable { var salt: String; var entries: [String: Entry] }

    private let url: URL
    private let now: @Sendable () -> Date
    private let state: OSAllocatedUnfairLock<FileShape>

    public init(url: URL, maxAge: TimeInterval = 7200, now: @escaping @Sendable () -> Date = { .now }) {
        self.url = url
        self.now = now
        var shape = FileShape(salt: UUID().uuidString, entries: [:])
        if let data = try? Data(contentsOf: url) {
            if let file = try? JSONDecoder().decode(FileShape.self, from: data) {
                shape = file
                let t = now()
                shape.entries = file.entries.filter { $0.value.expires > t }
            } else {
                PrivateFile.quarantine(url, suffix: ".corrupt")
            }
        }
        state = OSAllocatedUnfairLock(initialState: shape)
    }

    /// "  RM   -rf x " and "rm -rf x" are the same command.
    public static func normalize(_ command: String) -> String {
        command.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    public func remember(app: String?, command: String, answer: String, ttl: TimeInterval) {
        guard answer == "allow" || answer == "deny" else { return }
        let t = now()
        state.withLock { s in
            s.entries = s.entries.filter { $0.value.expires > t }
            s.entries[Self.key(s.salt, app, command)] = Entry(answer: answer, at: t, expires: t.addingTimeInterval(ttl))
            save(s)
        }
    }

    public func answer(app: String?, command: String, within: TimeInterval) -> String? {
        let t = now()
        return state.withLock { s in
            guard let e = s.entries[Self.key(s.salt, app, command)], e.expires > t,
                  e.at >= t.addingTimeInterval(-within) else { return nil }
            return e.answer
        }
    }

    private static func key(_ salt: String, _ app: String?, _ command: String) -> String {
        let text = salt + (app ?? "").lowercased() + "|" + normalize(command)
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Losing a remembered answer only means the watch is asked again.
    private func save(_ shape: FileShape) {
        guard let data = try? JSONEncoder().encode(shape) else { return }
        try? PrivateFile.write(data, to: url)
    }
}
```
(If `PrivateFile` is not visible from `HostCore/Flows`, it is the same helper `FlowStateStore.swift` uses; import as that file does.)

`HostFlowHistory.swift`:
```swift
import Foundation
import OnAirFlow

/// The engine's read-only view over the two stores.
public struct HostFlowHistory: FlowHistory {
    let counter: RepeatCounter
    let memory: AnswerMemory

    public init(counter: RepeatCounter, memory: AnswerMemory) { self.counter = counter; self.memory = memory }

    public func repeats(by: String, event: FlowEvent, within: TimeInterval) -> Int {
        counter.count(by: by, event: event, within: within)
    }

    public func answer(for event: FlowEvent, within: TimeInterval) -> String? {
        guard let command = event.command else { return nil }
        return memory.answer(app: event.app, command: command, within: within)
    }
}
```

`FlowRunner.swift`: add
```swift
    /// What the engine may look back on (repeats, remembered answers). Empty until the host sets it.
    public var history: any FlowHistory = NoHistory()
    /// Counts every event after it was decided, so an event never counts itself.
    public var counter: RepeatCounter?
    /// Called when an item enters a state, so timers can watch it.
    public var onEntered: ((Decision, String, FlowEvent) -> Void)?
```
Extend `Decision`:
```swift
        public var enteredState: Node? { outcome.newState.flatMap { flow.node($0) } }
        public var behavior: StateBehavior { enteredState.map(StateBehavior.of) ?? .none }
```
In `decide`: first line `defer { counter?.record(event) }`; pass `history: history` to `engine.run`; after `states.set(...)` build the decision, call `onEntered?(decision, itemID, event)` when `outcome.newState != nil`, and return it (restructure the existing `return Decision(...)` into `let decision = Decision(...)`). Add:
```swift
    /// Follows the state's timeout once `elapsed` has passed. The item leaves the state either way.
    public func advance(itemID: String, event: FlowEvent, elapsed: TimeInterval) -> Decision? {
        guard let entry = states.entry(for: itemID),
              let flow = store.enabled(event.scope).first(where: { $0.id == entry.flow }),
              FlowValidator.validate(flow).isValid else { return nil }
        let outcome = engine.advance(flow, state: entry.node, elapsed: elapsed, event: event, history: history)
        states.clear(itemID)
        guard outcome.matched else { return nil }
        return Decision(flow: flow, outcome: outcome)
    }
```
(If `advance` lands in a new state, re-set it: `if let node = outcome.newState { states.set(flow: flow.id, node: node, for: itemID); onEntered?(decision, itemID, event) }` — build `decision` first.)

`FlowTimers.swift`:
```swift
import Foundation
import OnAirFlow

/// The one scheduler for state timers: a state's `after` (the "Time passed" link, which had no
/// caller before) and the `delay` of remind-later / escalate. No per-item Timer; it sleeps until
/// the next deadline. Tracked items live in memory only, so a restart drops them (ruling 1).
@MainActor
public final class FlowTimers {
    private struct Tracked {
        var flow: UUID, node: UUID, event: FlowEvent, since: Date
        var advanced = false, behaved = false
    }

    private let runner: FlowRunner
    private let now: () -> Date
    private var tracked: [String: Tracked] = [:]
    private var wake: Task<Void, Never>?

    /// True while the prompt behind `itemID` still waits for an answer.
    public var isPending: (String) -> Bool = { _ in false }
    public var onAdvance: (String, FlowRunner.Decision?) -> Void = { _, _ in }
    public var onDue: (String, StateBehavior, Node) -> Void = { _, _, _ in }

    public init(runner: FlowRunner, now: @escaping () -> Date = { .now }) {
        self.runner = runner
        self.now = now
    }

    public func track(itemID: String, flow: UUID, node: UUID, event: FlowEvent) {
        tracked[itemID] = Tracked(flow: flow, node: node, event: event, since: now())
        schedule()
    }

    /// Runs everything that is due. Safe to call at any time, e.g. on wake from sleep.
    public func tick() {
        let t = now()
        for (id, item) in tracked {
            guard let entry = runner.states.entry(for: id), entry.flow == item.flow, entry.node == item.node,
                  let flow = runner.store.flows.first(where: { $0.id == item.flow }),
                  let node = flow.node(item.node) else { tracked[id] = nil; continue }
            var item = item
            let behavior = StateBehavior.of(node)
            if !item.behaved, [.remindLater, .escalate].contains(behavior), let delay = node.duration("delay"),
               t >= item.since.addingTimeInterval(delay) {
                item.behaved = true
                tracked[id] = item
                if isPending(id) { onDue(id, behavior, node) }
            }
            if !item.advanced, let after = node.duration("after"), t >= item.since.addingTimeInterval(after) {
                item.advanced = true
                tracked[id] = nil
                onAdvance(id, runner.advance(itemID: id, event: item.event, elapsed: t.timeIntervalSince(entry.since)))
            } else if tracked[id] != nil {
                tracked[id] = item
            }
        }
        schedule()
    }

    private func schedule() {
        wake?.cancel()
        let deadlines = tracked.values.flatMap { item -> [Date] in
            guard let node = runner.store.flows.first(where: { $0.id == item.flow })?.node(item.node) else { return [] }
            var out: [Date] = []
            if !item.advanced, let after = node.duration("after") { out.append(item.since.addingTimeInterval(after)) }
            if !item.behaved, let delay = node.duration("delay") { out.append(item.since.addingTimeInterval(delay)) }
            return out
        }
        guard let next = deadlines.min() else { return }
        let wait = max(0.5, next.timeIntervalSince(now()))
        wake = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled { self?.tick() }
        }
    }
}
```
Note: `tick()` calls `schedule()`, which with an overdue-but-blocked deadline could re-arm every 0.5 s; deadlines for already-fired parts are excluded by the `advanced`/`behaved` flags, so it settles.

- [ ] **Step 4: Run to verify it passes**

Run: `cd MacHost && swift test`
Expected: all green. `Recorder`/`Clock` are `@unchecked Sendable`/`@MainActor` test helpers; if the Swift 6 concurrency checker objects to `Clock` capture, mark `Clock` `@unchecked Sendable` as above.

- [ ] **Step 5: Commit**

```bash
git add MacHost/Sources/HostCore MacHost/Tests/HostCoreTests
git commit -m "Add repeat counter, answer memory, flow timers and runner hooks"
```

---

### Task 3: Applying behaviors (hold and digest, mute, remember, remind, escalate)

**Files:**
- Create: `MacHost/Sources/HostCore/Flows/HeldItems.swift`
- Create: `MacHost/Sources/HostCore/Flows/StateBehaviors.swift`
- Modify: `MacHost/Sources/HostCore/Flows/FeedFlowStage.swift` (digest builder)
- Modify: `MacHost/Sources/HostCore/Flows/ApprovalFlowGate.swift` (`command`, shared ids)
- Modify: `MacHost/Sources/HostCore/Flows/FlowStore.swift` (`onChange`)
- Modify: `MacHost/Sources/HostCore/PromptHub.swift` (`.realert`, `realert`, `onUserAnswer`)
- Modify: `MacHost/Sources/HostCore/SessionRouter.swift` (~76-83), `MacHost/Sources/HostCore/Feed/FeedEngine.swift` (`handle`, `applyFlows`, `addDigest`)
- Modify: `MacHost/Sources/OnAirHost/OnAirHostApp.swift` (wiring)
- Test: `MacHost/Tests/HostCoreTests/StateBehaviorTests.swift` (new; style from `FeedFlowTests.engine(flows:)`, `ApprovalFlowTests`, `PromptHubTests`)

**Interfaces:**
- Consumes (Tasks 1–2): `StateBehavior`, `FlowRunner` (`decide`, `advance`, `onEntered`, `Decision.behavior/enteredState`, `states`, `store`, `history`, `counter`), `FlowTimers` (`track`, `tick`, `isPending`, `onAdvance`, `onDue`), `AnswerMemory.remember(app:command:answer:ttl:)`, `HostFlowHistory`.
- Produces:
  - `PromptHub.Event.realert(Prompt)`; `PromptHub.realert(_ id: UUID)`; `PromptHub.onUserAnswer: (@MainActor (Prompt, Option) -> Void)?`.
  - `ApprovalFlowGate.command(of: Prompt) -> String`; `ApprovalFlowGate.answerKind(of: Option) -> String?` (`"allow"`/`"deny"`/nil); `ApprovalFlowGate.allowIDs/denyIDs` internal.
  - `FlowStore.onChange: ((UUID) -> Void)?` called for every flow id whose stored value changed, was disabled or was removed.
  - `HeldItems` (`@MainActor`): `hold(_ item: RankedItem, itemID:flow:node:)`, `group(of itemID: String) -> HeldItems.Group?`, `release(group:) -> [RankedItem]`, `releaseAll(flow:) -> [RankedItem]`, `releaseEverything() -> [RankedItem]`. `Group` = `struct Group: Hashable { flow: UUID, node: UUID }`.
  - `FeedFlowStage.digest(of items: [RankedItem], date: Date) -> RankedItem`.
  - `FeedEngine.held: HeldItems`, `FeedEngine.addDigest(_ item: RankedItem)`, `FeedEngine.releaseHeld(flow: UUID?)`.
  - `StateBehaviors` (`@MainActor`): `init(runner:hub:feed:memory:)`, `func wire(timers: FlowTimers)`, `func flowChanged(_ id: UUID)`, `func quit()`.

- [ ] **Step 1: Write the failing tests**

```swift
import Foundation
import Testing
import OnAirFlow
import OnAirKit
@testable import HostCore

@MainActor struct StateBehaviorTests {
    // --- digest ---
    @Test func digestCountsOnlyAndNamesApps() {
        let items = (0..<5).map { i in
            RankedItem.testItem(id: "n\(i)", app: i < 3 ? "Mail" : "Slack", title: "SECRET subject \(i)", body: "SECRET body")
        }
        let digest = FeedFlowStage.digest(of: items, date: Date(timeIntervalSince1970: 0))
        #expect(digest.event.title == "5 notifications")
        #expect(digest.event.body == "Mail 3, Slack 2")
        #expect(!(digest.event.title + digest.event.body).contains("SECRET"))
    }

    // --- held items ---
    @Test func heldItemsReleaseByGroupFlowAndAll() {
        let held = HeldItems()
        let f = UUID(), n = UUID(), g = UUID()
        held.hold(.testItem(id: "a", app: "Mail"), itemID: "a", flow: f, node: n)
        held.hold(.testItem(id: "b", app: "Mail"), itemID: "b", flow: f, node: n)
        held.hold(.testItem(id: "c", app: "Slack"), itemID: "c", flow: g, node: n)
        #expect(held.group(of: "a") == HeldItems.Group(flow: f, node: n))
        #expect(held.release(group: .init(flow: f, node: n)).map(\.event.id).sorted() == ["a", "b"])
        #expect(held.group(of: "a") == nil)
        #expect(held.releaseAll(flow: g).map(\.event.id) == ["c"])
        #expect(held.releaseEverything().isEmpty)
    }

    // --- hub ---
    @Test func realertEmitsOnlyForPendingPrompts() async {
        let hub = PromptHub()
        let prompt = Prompt.testPrompt(expiresIn: 600)
        var seen: [PromptHub.Event] = []
        let stream = hub.events()
        let task = Task { for await e in stream { seen.append(e); if seen.count == 2 { break } } }
        let waiter = Task { await hub.post(prompt) }
        await Task.yield(); try? await Task.sleep(for: .milliseconds(50))
        hub.realert(prompt.id)
        hub.realert(UUID()) // unknown: ignored
        await task.value
        #expect(seen == [.posted(prompt), .realert(prompt)])
        hub.cancel(prompt.id); _ = await waiter.value
    }

    @Test func onUserAnswerFiresForUserNotInterceptor() async throws {
        let hub = PromptHub()
        var answered: [String] = []
        hub.onUserAnswer = { _, option in answered.append(option.id) }
        let prompt = Prompt.testPrompt(expiresIn: 600)
        let waiter = Task { await hub.post(prompt) }
        try await Task.sleep(for: .milliseconds(50))
        _ = try hub.answer(promptId: prompt.id, optionId: prompt.options[0].id)
        _ = await waiter.value
        #expect(answered == [prompt.options[0].id])

        let auto = PromptHub()
        var autoAnswered = 0
        auto.onUserAnswer = { _, _ in autoAnswered += 1 }
        auto.interceptor = { $0.options.first }
        _ = await auto.post(Prompt.testPrompt(expiresIn: 600))
        #expect(autoAnswered == 0) // auto-answers are never "the user's answer"
    }

    // --- approval gate ---
    @Test func commandIsBodyElseTitle() {
        #expect(ApprovalFlowGate.command(of: .testPrompt(title: "Run?", body: "rm -rf x")) == "rm -rf x")
        #expect(ApprovalFlowGate.command(of: .testPrompt(title: "Run ls", body: "  ")) == "Run ls")
        #expect(ApprovalFlowGate.command(of: .testPrompt(title: "Run ls", body: nil)) == "Run ls")
    }

    // --- remember / remind / escalate through StateBehaviors ---
    @Test func rememberRecordsOnlyUserWatchAnswers() throws {
        let fx = try Fixture(behavior: "remember", params: ["delay": .duration(600)], scope: .approval)
        let prompt = Prompt.testPrompt(title: "Run", body: "ls", risk: .low)
        _ = fx.gate.decide(prompt) // enters the state
        fx.behaviors.userAnswered(prompt, option: Option(id: "allow-once", label: "Allow"))
        #expect(fx.memory.answer(app: prompt.app?.name, command: "ls", within: 600) == "allow")
    }

    @Test func rememberSkipsHighRiskAndUnknownOptions() throws {
        let fx = try Fixture(behavior: "remember", params: ["delay": .duration(600)], scope: .approval)
        let high = Prompt.testPrompt(title: "Run", body: "rm x", risk: .high)
        _ = fx.gate.decide(high)
        fx.behaviors.userAnswered(high, option: Option(id: "allow-once", label: "Allow"))
        #expect(fx.memory.answer(app: high.app?.name, command: "rm x", within: 600) == nil)
        let odd = Prompt.testPrompt(title: "Run", body: "ls", risk: .low)
        _ = fx.gate.decide(odd)
        fx.behaviors.userAnswered(odd, option: Option(id: "maybe", label: "Maybe"))
        #expect(fx.memory.answer(app: odd.app?.name, command: "ls", within: 600) == nil)
    }

    @Test func remindAndEscalateRealertWithFallbackForIphone() throws {
        for (behavior, to) in [("remindLater", nil), ("escalate", "watch"), ("escalate", "iphone")] {
            var params: [String: Param] = ["delay": .duration(300)]
            if let to { params["escalateTo"] = .choice(to) }
            let fx = try Fixture(behavior: behavior, params: params, scope: .approval)
            let prompt = Prompt.testPrompt(title: "Run", body: "ls", risk: .low)
            fx.pendingIDs.insert(FeedEngine.promptItemID(prompt.id))
            _ = fx.gate.decide(prompt)
            fx.clock.advance(301); fx.timers.tick()
            #expect(fx.realerted == [prompt.id], "\(behavior)/\(to ?? "-")")
        }
    }

    @Test func muteDropsFeedItem() throws {
        let fx = try Fixture(behavior: "mute", params: [:], scope: .feed)
        let kept = fx.feed.testIngest(.testItem(id: "n1", app: "Mail"))
        #expect(kept.isEmpty)
        #expect(fx.runner.states.entry(for: "n1") == nil)
    }

    // --- hold ---
    @Test func holdKeepsItemOffFeedThenReleasesOneDigest() throws {
        let fx = try Fixture(behavior: "hold", params: ["after": .duration(900)], scope: .feed)
        _ = fx.feed.testIngest(.testItem(id: "n1", app: "Mail"))
        _ = fx.feed.testIngest(.testItem(id: "n2", app: "Slack"))
        #expect(fx.feed.testRankedIDs.isEmpty)
        fx.clock.advance(901); fx.timers.tick()
        #expect(fx.feed.testRankedIDs.count == 1) // ONE digest
        #expect(fx.feed.testRankedTitles == ["2 notifications"])
        #expect(fx.runner.states.entry(for: "n1") == nil && fx.runner.states.entry(for: "n2") == nil)
    }

    @Test func releasesOnFlowChange() throws {
        let fx = try Fixture(behavior: "hold", params: ["after": .duration(900)], scope: .feed)
        _ = fx.feed.testIngest(.testItem(id: "n1", app: "Mail"))
        try fx.runner.store.disable(fx.flow.id) // or save/delete: all go through persist
        #expect(fx.feed.testRankedTitles == ["1 notification"])
    }

    @Test func releasesOnFlowDeleteAndEdit() throws {
        for mutate in [{ (f: Fixture) in try f.runner.store.delete(f.flow.id) },
                       { (f: Fixture) in try f.runner.store.save(f.flow.renamed("Edited")) }] {
            let fx = try Fixture(behavior: "hold", params: ["after": .duration(900)], scope: .feed)
            _ = fx.feed.testIngest(.testItem(id: "n1", app: "Mail"))
            try mutate(fx)
            #expect(fx.feed.testRankedTitles == ["1 notification"])
        }
    }

    @Test func releasesOnQuit() throws {
        let fx = try Fixture(behavior: "hold", params: ["after": .duration(900)], scope: .feed)
        _ = fx.feed.testIngest(.testItem(id: "n1", app: "Mail"))
        fx.behaviors.quit()
        #expect(fx.feed.testRankedTitles == ["1 notification"])
    }
}
```
These tests use small fixtures that must be added in the same file, because the real types have heavy initializers. Build them from the existing helpers (read `FeedFlowTests.engine(flows:)`, `ApprovalFlowTests`, `PromptHubTests`, `FlowRunnerTests.runner(flows:)` first):
- `RankedItem.testItem(id:app:title:body:)`, `Prompt.testPrompt(title:body:risk:expiresIn:)` — constructors with the fields those test files already use (`RankedItem(event: ActivityEvent(...), score:, bucket:, summary:, ruleHit:, why:)`; see `Feed/Ranker.swift`, `Feed/ActivityEvent.swift` and OnAirKit `Prompt`).
- `Fixture`: builds a one-state flow (trigger → rule-less link → state `S` with `behavior` and `params`, scope `scope`), enabled in a `FlowStore`; a `FlowRunner` with `counter` and `history = HostFlowHistory`; an `AnswerMemory`; `var pendingIDs: Set<String>` and `var realerted: [UUID]` on the fixture, passed to `StateBehaviors` as its `pending:` and `realert:` closures (no hub needed there; the real hub is covered by the two hub tests above); a `FeedEngine` built as `FeedFlowTests.engine(flows:)` does, with `testIngest(_:) -> [RankedItem]` calling `ingest` synchronously via the test helper that file uses, `testRankedIDs/testRankedTitles` reading `ranked`; `clock: Clock` from Task 2; `FlowTimers(runner:now:)` wired through `behaviors.wire(timers:)`; `gate = ApprovalFlowGate(runner:)`.
- `Flow.renamed(_:)`: `var f = self; f.name = name; return f`.
Keep each helper under ~15 lines; they are plumbing, not behavior.

- [ ] **Step 2: Run to verify it fails**

Run: `cd MacHost && swift test --filter StateBehaviorTests`
Expected: FAIL (missing types and members).

- [ ] **Step 3: Implement**

`PromptHub.swift`:
```swift
    public enum Event: Equatable, Sendable {
        case posted(Prompt)
        case closed(UUID, CloseReason)
        /// A still-pending prompt shown again (remind later, escalate).
        case realert(Prompt)
    }

    /// Called with the user's own answer, before the prompt closes. Not called for answers an
    /// interceptor (a rule) gave.
    @ObservationIgnored public var onUserAnswer: (@MainActor (Prompt, Option) -> Void)?

    /// Re-delivers a pending prompt to the devices. Unknown or expired prompts are ignored.
    public func realert(_ id: UUID) {
        guard let prompt = pending.first(where: { $0.id == id }), Date.now < prompt.expiresAt else { return }
        emit(.realert(prompt))
    }
```
In `answer(promptId:optionId:now:)`, after `guard let option = …` and before `resolve(promptId, .answered(option))`: `onUserAnswer?(prompt, option)`.

`SessionRouter.swift` switch: `case .posted(let prompt), .realert(let prompt): self?.broadcast(.prompt(prompt))`. `FeedEngine.handle`: add `case .realert: break`. Build; fix any other exhaustive `PromptHub.Event` switch the compiler reports the same way (re-sending a `.prompt` frame is how the watch resyncs).

`ApprovalFlowGate.swift`: make ids internal (`static let allowIDs`, `denyIDs`), add
```swift
    /// The approval's body, else its title. Used by the command condition and the answer memory.
    static func command(of prompt: Prompt) -> String {
        let body = prompt.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return body.isEmpty ? prompt.title : body
    }

    /// "allow" / "deny" for the standard options, nil for anything else.
    static func answerKind(of option: Option) -> String? {
        if allowIDs.contains(option.id) { return "allow" }
        if denyIDs.contains(option.id) { return "deny" }
        return nil
    }
```
and pass `command: Self.command(of: prompt)` in the `FlowEvent` init (keep `text:` as is).

`FlowStore.swift`: add `public var onChange: ((UUID) -> Void)?`. In `persist(_ next:)`, after `flows = next` (the existing write-then-assign), notify:
```swift
        let old = Dictionary(uniqueKeysWithValues: flows.map { ($0.id, $0) })   // capture BEFORE assigning
        …
        flows = next
        let new = Dictionary(uniqueKeysWithValues: next.map { ($0.id, $0) })
        for (id, flow) in old where new[id] != flow { onChange?(id) }   // edited, disabled or removed
```
(A flow that is only re-prioritised also differs and triggers a harmless release.)

`FeedFlowStage.swift` add:
```swift
    /// One item standing for many held ones: counts and app names only, never titles or bodies.
    static func digest(of items: [RankedItem], date: Date) -> RankedItem {
        let counts = Dictionary(grouping: items) { $0.event.appName ?? "Other" }.mapValues(\.count)
        let body = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        let title = items.count == 1 ? "1 notification" : "\(items.count) notifications"
        let event = ActivityEvent(id: "digest:\(UUID().uuidString)", source: .macApp, kind: .notification,
                                  bundleID: nil, appName: nil, sender: nil, title: title, body: body,
                                  date: date, grouped: items.count)
        return RankedItem(event: event, score: 30, bucket: .normal, summary: body, ruleHit: false,
                          why: "Held by rule")
    }
```
(Match the `RankedItem` memberwise labels in `Ranker.swift`; the values above are the intent.)

`HeldItems.swift`:
```swift
import Foundation

/// Notifications a hold state keeps off the feed. In memory only (a crash loses them: accepted).
@MainActor
public final class HeldItems {
    public struct Group: Hashable, Sendable { public var flow: UUID; public var node: UUID
        public init(flow: UUID, node: UUID) { self.flow = flow; self.node = node } }

    private var groups: [Group: [(itemID: String, item: RankedItem)]] = [:]

    public init() {}

    func hold(_ item: RankedItem, itemID: String, flow: UUID, node: UUID) {
        groups[Group(flow: flow, node: node), default: []].append((itemID, item))
    }

    func group(of itemID: String) -> Group? {
        groups.first { $0.value.contains { $0.itemID == itemID } }?.key
    }

    func release(group: Group) -> [RankedItem] { groups.removeValue(forKey: group)?.map(\.item) ?? [] }

    func releaseAll(flow: UUID) -> [RankedItem] {
        groups.keys.filter { $0.flow == flow }.flatMap { release(group: $0) }
    }

    func releaseEverything() -> [RankedItem] { groups.keys.flatMap { release(group: $0) } }

    /// The item ids of a group, so their states can be cleared once the digest is out.
    func itemIDs(in group: Group) -> [String] { groups[group]?.map(\.itemID) ?? [] }
}
```
Test file calls `release(group:)` etc. from the same module (`@testable`), so `internal` is fine; the public `Group` is for `FeedEngine`.

`FeedEngine.swift`: add `let held = HeldItems()`; change `applyFlows` per item:
```swift
            guard item.event.kind != .approval,
                  let decision = flowRunner.decide(FeedFlowStage.flowEvent(for: item), itemID: item.event.id)
            else { open.append(item); continue }
            switch decision.behavior {
            case .mute:
                flowRunner.states.clear(item.event.id); continue
            case .hold:
                if let node = decision.outcome.newState {
                    held.hold(item, itemID: item.event.id, flow: decision.flow.id, node: node)
                }
                continue
            default: break
            }
```
and add
```swift
    /// Puts a digest (or any released item) on the feed.
    func addDigest(_ item: RankedItem) {
        ranked = Array(Self.ordered(Self.capUrgent(ranked + [item])).prefix(Self.memoryLimit))
        changed()
    }

    /// Releases held items as one digest per flow, now. Their states are cleared.
    func releaseHeld(flow: UUID?) {
        let items = flow.map(held.releaseAll(flow:)) ?? held.releaseEverything()
        guard !items.isEmpty else { return }
        for item in items { flowRunner?.states.clear(item.event.id) }
        addDigest(FeedFlowStage.digest(of: items, date: now()))
    }
```
Held items are in neither `ranked` nor `batch`, so the existing "clear states of items not kept" loop leaves their states alone.

`StateBehaviors.swift`:
```swift
import Foundation
import OnAirFlow
import OnAirKit
import os

/// Applies what a state does when an item arrives and when its timer fires. The engine only
/// reports which state an item entered; this is where that turns into effects.
@MainActor
public final class StateBehaviors {
    private let runner: FlowRunner
    private let feed: FeedEngine
    private let memory: AnswerMemory
    private let realert: (UUID) -> Void
    private let pending: (String) -> Bool
    private static let log = Logger(subsystem: "com.alannguyen.onair", category: "flows")

    public init(runner: FlowRunner, feed: FeedEngine, memory: AnswerMemory,
                pending: @escaping (String) -> Bool, realert: @escaping (UUID) -> Void) {
        self.runner = runner; self.feed = feed; self.memory = memory
        self.pending = pending; self.realert = realert
    }

    /// Hooks the timers and the runner together. Call once at start-up.
    public func wire(timers: FlowTimers) {
        runner.onEntered = { decision, itemID, event in
            guard let node = decision.enteredState else { return }
            let behavior = StateBehavior.of(node)
            if node.duration("after") != nil || [.remindLater, .escalate].contains(behavior) {
                timers.track(itemID: itemID, flow: decision.flow.id, node: node.id, event: event)
            }
        }
        timers.isPending = pending
        timers.onAdvance = { [weak self] itemID, decision in self?.advanced(itemID, decision) }
        timers.onDue = { [weak self] itemID, behavior, node in self?.due(itemID, behavior, node) }
    }

    /// A hold's timer fired: one digest for the whole group, then the timeout link's actions on it.
    private func advanced(_ itemID: String, _ decision: FlowRunner.Decision?) {
        guard let group = feed.held.group(of: itemID) else { return }
        let ids = feed.held.itemIDs(in: group)
        let items = feed.held.release(group: group)
        for id in ids { runner.states.clear(id) }
        guard !items.isEmpty else { return }
        var digest = FeedFlowStage.digest(of: items, date: Date())
        if let decision, let adjusted = FeedFlowStage.apply(decision.outcome.actions, to: digest, flowName: decision.flow.name) {
            digest = adjusted
        } else if decision != nil { return } // a rule on the timeout link muted the digest
        feed.addDigest(digest)
    }

    /// Remind later and escalate: show the still-pending prompt again.
    private func due(_ itemID: String, _ behavior: StateBehavior, _ node: Node) {
        guard let id = UUID(uuidString: String(itemID.dropFirst("prompt:".count))), itemID.hasPrefix("prompt:") else { return }
        if behavior == .escalate, node.choice("escalateTo") == "iphone" {
            Self.log.notice("escalate to iPhone needs push setup; repeating on the watch")
        }
        realert(id)
    }

    /// The user answered on the watch: remember it if the prompt rests in a Remember state.
    public func userAnswered(_ prompt: Prompt, option: Option) {
        guard prompt.risk != .high, let answer = ApprovalFlowGate.answerKind(of: option),
              let entry = runner.states.entry(for: FeedEngine.promptItemID(prompt.id)),
              let node = runner.store.enabled(.approval).first(where: { $0.id == entry.flow })?.node(entry.node),
              StateBehavior.of(node) == .remember, let ttl = node.duration("delay") else { return }
        memory.remember(app: prompt.app?.name, command: ApprovalFlowGate.command(of: prompt), answer: answer, ttl: ttl)
    }

    /// A flow was edited, disabled or deleted: nothing it held may be lost.
    public func flowChanged(_ id: UUID) { feed.releaseHeld(flow: id) }

    public func quit() { feed.releaseHeld(flow: nil) }
}
```

`OnAirHostApp.swift` wiring (read the file; `flowRunner` is a lazy `FlowRunner(store:states:)`, `init` has `feed.flowRunner = flowRunner`, `ApprovalFlowGate`, `hub.interceptor`, the `willTerminate` observer calling `feed.stop()`): add stored `answerMemory = AnswerMemory(url: Host.flowAnswersFile)` (add `flowAnswersFile` beside `Host.flowStateFile`, same directory, name `flow-answers.json`), `counter = RepeatCounter()`, then in `init` after `feed.flowRunner = flowRunner`:
```swift
        flowRunner.counter = counter
        flowRunner.history = HostFlowHistory(counter: counter, memory: answerMemory)
        let timers = FlowTimers(runner: flowRunner)
        let behaviors = StateBehaviors(
            runner: flowRunner, feed: feed, memory: answerMemory,
            pending: { [hub] id in hub.pending.contains { FeedEngine.promptItemID($0.id) == id } },
            realert: { [hub] in hub.realert($0) })
        behaviors.wire(timers: timers)
        hub.onUserAnswer = { prompt, option in behaviors.userAnswered(prompt, option: option) }
        flowStore.onChange = { behaviors.flowChanged($0) }
```
Keep `timers` and `behaviors` as stored properties on the app (not locals) so they live as long as the app. In the `willTerminate` observer call `behaviors.quit()` before `feed.stop()`. Observe `NSWorkspace.didWakeNotification` once: `NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { timers.tick() } }`.

- [ ] **Step 4: Run to verify it passes**

Run: `cd MacHost && swift test` then
```bash
cd Apps && xcodegen generate && xcodebuild -project OnAir.xcodeproj -scheme OnAirMac -destination 'platform=macOS' -derivedDataPath /private/tmp/claude-501/onair-dd build
```
Expected: tests green, build succeeds.

- [ ] **Step 5: Commit**

```bash
git add MacHost/Sources MacHost/Tests Apps
git commit -m "Apply state behaviors: hold and digest, mute, remember, remind, escalate"
```

---

### Task 4: Editor (glass), dry run, authoring, manual check

**Files:**
- Create: `MacHost/Sources/OnAirFlow/Canvas/BehaviorText.swift`
- Create: `MacHost/Sources/OnAirHost/Rules/StateInspectorView.swift`
- Modify: `MacHost/Sources/OnAirFlow/Canvas/Presentation.swift` (`LinkCaption`)
- Modify: `MacHost/Sources/HostCore/Flows/FlowEditorModel.swift` (`setBehavior`)
- Modify: `MacHost/Sources/HostCore/Flows/DryRun.swift` (`note`)
- Modify: `MacHost/Sources/OnAirHost/Rules/FlowCanvasView.swift`, `FlowEditorView.swift`, `InspectorView.swift` (only if it switches on kind), `LinkChipView.swift`, `LinkPickerView.swift`, `DryRunPanel.swift`
- Modify: `MacHost/Sources/OnAirFlow/Authoring/FlowSpec.swift` (~157-170 `describe`), `FlowPrompt.swift`, and `FoundationModelsFlowGenerator` (grep for the file; update only if it names params explicitly)
- Test: `MacHost/Tests/OnAirFlowTests/BehaviorTextTests.swift`, additions to `FlowEditorModelTests.swift`, `FlowSpecTests.swift`, `FlowPromptTests.swift`, `DryRunTests.swift`

**Interfaces:**
- Consumes: `StateBehavior`, new kinds (Task 1), `FlowEditorModel.setParam/flow/draft/selection/links`, `Inspector.format` (internal to OnAirFlow).
- Produces:
  - `BehaviorText.badge(for node: Node) -> String?` (`HOLD`, `MUTE`, `REMEMBER`, `REMIND`, `ESCALATE`), `BehaviorText.summary(for node: Node) -> String?`, `BehaviorText.note(for node: Node) -> String?` (dry-run text), `BehaviorText.title(_ b: StateBehavior) -> String`, `BehaviorText.explanation(_ b: StateBehavior) -> String`, `BehaviorText.options(for scope: Flow.Scope) -> [StateBehavior]`, `public` all.
  - `FlowEditorModel.setBehavior(_ node: UUID, _ behavior: StateBehavior)`.
  - `DryRunRow.note: String?`.
  - `Catalog.newKindIDs: Set<String>` (`cond.repeated`, `cond.command`, `cond.answered`) for the NEW capsule.

- [ ] **Step 1: Write the failing tests**

`BehaviorTextTests.swift`:
```swift
import Foundation
import Testing
@testable import OnAirFlow

struct BehaviorTextTests {
    private func state(_ params: [String: Param]) -> Node { Node(kind: KindID.state, params: params) }

    @Test func badgeAndSummary() {
        #expect(BehaviorText.badge(for: state([:])) == nil)
        let hold = state(["behavior": .choice("hold"), "after": .duration(900)])
        #expect(BehaviorText.badge(for: hold) == "HOLD")
        #expect(BehaviorText.summary(for: hold) == "Hold 15 min, then one summary")
        let esc = state(["behavior": .choice("escalate"), "delay": .duration(300)])
        #expect(BehaviorText.badge(for: esc) == "ESCALATE")
        #expect(BehaviorText.summary(for: esc) == "Escalate after 5 min")
        #expect(BehaviorText.badge(for: state(["behavior": .choice("remindLater"), "delay": .duration(300)])) == "REMIND")
        #expect(BehaviorText.badge(for: state(["behavior": .choice("remember"), "delay": .duration(600)])) == "REMEMBER")
        #expect(BehaviorText.badge(for: state(["behavior": .choice("mute")])) == "MUTE")
    }

    @Test func dryRunNotes() {
        #expect(BehaviorText.note(for: state(["behavior": .choice("hold"), "after": .duration(900)])) == "Held; digest in 15 min")
        #expect(BehaviorText.note(for: state(["behavior": .choice("remindLater"), "delay": .duration(300)])) == "Would remind after 5 min")
        #expect(BehaviorText.note(for: state(["behavior": .choice("escalate"), "delay": .duration(300)])) == "Would escalate after 5 min")
        #expect(BehaviorText.note(for: state([:])) == nil)
    }

    @Test func menuShowsOnlyValidBehaviors() {
        #expect(BehaviorText.options(for: .feed) == [.none, .hold, .mute])
        #expect(BehaviorText.options(for: .approval) == [.none, .remember, .remindLater, .escalate])
    }

    @Test func chipCaptions() {
        func caption(_ kind: String, _ params: [String: Param]) -> String {
            var b = FlowBuilder()
            let t = b.add("trigger.approval"), s = b.add(KindID.state, ["name": .string("S")])
            let l = b.add(kind, params)
            b.link(t, "next", to: l); b.link(l, "yes", to: s)
            let flow = b.flow(scope: .approval)
            let link = FlowLinks.project(flow, catalog: .v1).links[0]
            return LinkCaption.text(for: link, in: flow, catalog: .v1)
        }
        #expect(caption("cond.repeated", ["count": .int(3), "within": .duration(600), "by": .choice("app")]) == "IF Repeated · 3 in 10 min")
        #expect(caption("cond.command", ["words": .list(["rm"])]) == "IF Command contains 'rm'")
        #expect(caption("cond.answered", ["within": .duration(600), "answer": .choice("any")]) == "IF Answered before · 10 min")
    }
}
```
`FlowEditorModelTests` addition (copy the construction of the model/flow from the existing tests in that file):
```swift
    @Test func setBehaviorSeedsAndClearsParams() {
        let model = /* same helper the file already uses, feed scope, with one state node */
        let id = /* that state's id */
        model.setBehavior(id, .hold)
        #expect(model.flow.node(id)?.choice("behavior") == "hold")
        #expect(model.flow.node(id)?.duration("after") == 900)
        model.setBehavior(id, .none)
        #expect(model.flow.node(id)?.choice("behavior") == nil)
        #expect(model.flow.node(id)?.duration("delay") == nil)
        #expect(model.flow.node(id)?.duration("after") == 900) // the timer is the link's, kept
    }
    @Test func setBehaviorIgnoresOutOfScopeChoice() {
        // approval flow: .hold is rejected, nothing changes
    }
```
`DryRunTests` addition: a feed flow trigger → state `behavior hold after 900`; `DryRun.run` row `note == "Held; digest in 15 min"` and `movesTo == "S"`.
`FlowSpecTests` additions (use its `spec`, `block`, `link`, `invalidMessages` helpers): a spec with a state `behavior: hold, after: 900` in a feed flow builds; `behavior: hold` without `after` is invalid; `cond.repeated` with `within: 30` is invalid; `cond.answered` with `answer: "maybe"` is invalid. `FlowPromptTests` addition:
```swift
    @Test func promptListsRoundOneKinds() {
        let text = FlowPrompt.system(catalog: .v1, scope: .approval) // use the file's real entry point
        for needle in ["cond.repeated", "cond.command", "cond.answered", "behavior", "remindLater", "escalateTo"] {
            #expect(text.contains(needle), "\(needle)")
        }
        #expect(text.contains("60 to 86400 seconds"))
    }
```

- [ ] **Step 2: Run to verify it fails**

Run: `cd MacHost && swift test --filter BehaviorTextTests`, `--filter FlowEditorModelTests`, `--filter DryRunTests`, `--filter FlowSpecTests`, `--filter FlowPromptTests`
Expected: FAIL (missing `BehaviorText`, `setBehavior`, `note`; duration text).

- [ ] **Step 3: Implement**

`BehaviorText.swift`:
```swift
import Foundation

/// Words for a state's behavior: card badge and summary, menu, explanation, dry-run note.
public enum BehaviorText {
    public static func badge(for node: Node) -> String? {
        switch StateBehavior.of(node) {
        case .none: nil
        case .hold: "HOLD"
        case .mute: "MUTE"
        case .remember: "REMEMBER"
        case .remindLater: "REMIND"
        case .escalate: "ESCALATE"
        }
    }

    public static func summary(for node: Node) -> String? {
        switch StateBehavior.of(node) {
        case .none: nil
        case .hold: node.duration("after").map { "Hold \(Inspector.format(.duration($0))), then one summary" }
        case .mute: "Mute"
        case .remember: node.duration("delay").map { "Remember my answer \(Inspector.format(.duration($0)))" }
        case .remindLater: node.duration("delay").map { "Remind after \(Inspector.format(.duration($0)))" }
        case .escalate: node.duration("delay").map { "Escalate after \(Inspector.format(.duration($0)))" }
        }
    }

    public static func note(for node: Node) -> String? {
        switch StateBehavior.of(node) {
        case .hold: node.duration("after").map { "Held; digest in \(Inspector.format(.duration($0)))" }
        case .remindLater: node.duration("delay").map { "Would remind after \(Inspector.format(.duration($0)))" }
        case .escalate: node.duration("delay").map { "Would escalate after \(Inspector.format(.duration($0)))" }
        case .remember: node.duration("delay").map { "Would remember your answer for \(Inspector.format(.duration($0)))" }
        case .mute: "Would be muted"
        case .none: nil
        }
    }

    public static func title(_ b: StateBehavior) -> String {
        switch b {
        case .none: "Nothing"
        case .hold: "Hold and summarize"
        case .mute: "Mute"
        case .remember: "Remember my answer"
        case .remindLater: "Remind later"
        case .escalate: "Escalate"
        }
    }

    public static func explanation(_ b: StateBehavior) -> String {
        switch b {
        case .none: "The item just rests in this state."
        case .hold: "Keeps items off the feed, then shows one summary with counts only."
        case .mute: "Drops the item, like the Mute action."
        case .remember: "Remembers what you answer on the watch, so a rule can reuse it."
        case .remindLater: "Shows the request on the watch again if it is still waiting."
        case .escalate: "Repeats the alert if it is still waiting."
        }
    }

    public static func options(for scope: Flow.Scope) -> [StateBehavior] {
        StateBehavior.allCases.filter { $0.scopes.contains(scope) }
    }
}
```
`Inspector.format` for a `.duration` of 900 gives "15 min"; of 300 "5 min" (existing code). Add `public static let newKindIDs: Set<String> = ["cond.repeated", "cond.command", "cond.answered"]` to `Catalog` in `CatalogV1.swift`.

`Presentation.swift` `LinkCaption.text`: before the generic body, special-case the new kinds:
```swift
            if let special = special(rule) { return "IF \(special)" }
```
```swift
    private static func special(_ rule: Node) -> String? {
        switch rule.kind {
        case "cond.repeated":
            guard let n = rule.int("count"), let w = rule.duration("within") else { return "Repeated" }
            return "Repeated · \(n) in \(Inspector.format(.duration(w)))"
        case "cond.command":
            guard let words = rule.list("words"), !words.isEmpty else { return "Command contains" }
            return "Command contains " + words.map { "'\($0)'" }.joined(separator: ", ")
        case "cond.answered":
            guard let w = rule.duration("within") else { return "Answered before" }
            return "Answered before · \(Inspector.format(.duration(w)))"
        default: return nil
        }
    }
```
`FlowEditorModel.setBehavior`:
```swift
    /// Sets what a state does, seeds the timing it needs and removes what it no longer uses.
    /// A behavior that does not fit the flow's scope is ignored. The link's own timer (`after`)
    /// is left alone unless the behavior needs one.
    public func setBehavior(_ id: UUID, _ behavior: StateBehavior) {
        guard behavior.scopes.contains(flow.scope), let node = flow.node(id), node.kind == KindID.state else { return }
        setParam(id, "behavior", behavior == .none ? nil : .choice(behavior.rawValue))
        switch behavior {
        case .hold:
            if node.duration("after") == nil { setParam(id, "after", .duration(900)) }
            setParam(id, "delay", nil); setParam(id, "escalateTo", nil)
        case .remember, .remindLater, .escalate:
            if node.duration("delay") == nil { setParam(id, "delay", .duration(behavior == .remember ? 600 : 300)) }
            if behavior != .escalate { setParam(id, "escalateTo", nil) }
        case .none, .mute:
            setParam(id, "delay", nil); setParam(id, "escalateTo", nil)
        }
    }
```
(`setParam(_ id: UUID, _ name: String, _ value: Param?)` as `NodeFieldsForm` calls it.)

`DryRun.swift`: add `public let note: String?` to `DryRunRow`; in `run`, `note: outcome.newState.flatMap { flow.node($0) }.flatMap(BehaviorText.note(for:))`. Update any other `DryRunRow(` initializer call the compiler flags.

`DryRunPanel.swift`: `outcome(_:)` becomes
```swift
        if let state = row.movesTo { return ["Moves to state “\(state)”", row.note].compactMap { $0 }.joined(separator: " · ") }
```
and the footnote gets a sentence: `" Repeated, Command contains and Answered before need history, so they show as not matched here."`.

`FlowCanvasView.swift` `NodeCardView`: replace the opaque background (line ~179) and add the badge + summary. Replace
`.background(tint.color.opacity(0.85), in: .rect(cornerRadius: 14))` with
```swift
            .background(tint.color.opacity(0.35), in: .rect(cornerRadius: 14))
            .skyGlass(in: .rect(cornerRadius: 14))
```
change the selected ring from `Color.white` to `Color.accentColor` with `.shadow(color: .accentColor.opacity(selected ? 0.5 : 0), radius: 8)`, make the summary line `Text(BehaviorText.summary(for: node) ?? (summary.isEmpty ? " " : summary))`, and add a second overlay:
```swift
            .overlay(alignment: .topTrailing) {
                if let badge = BehaviorText.badge(for: node) {
                    Text(badge)
                        .font(.system(size: 9, weight: .bold, design: .rounded)).foregroundStyle(.primary)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .skyGlass(in: .capsule)
                        .offset(x: -6, y: -8)
                        .accessibilityLabel("Behavior: \(badge.capitalized)")
                }
            }
```
Move the existing problems icon overlay to `.topLeading` so both fit. Text on tinted glass: keep `.foregroundStyle(.white)` for title but verify contrast in both appearances during the manual check; if the glass is light in light mode, switch title and summary to `.primary`.

`FlowEditorView.swift`: show the inspector for states too:
```swift
                if let id = model.selection,
                   model.links.cards.contains(where: { $0.id == id }) || model.flow.node(id)?.kind == KindID.state {
                    Group {
                        if model.flow.node(id)?.kind == KindID.state { StateInspectorView(model: model, id: id) }
                        else { InspectorView(model: model) }
                    }
                    .frame(width: 250).transition(.move(edge: .trailing).combined(with: .opacity))
                }
```
`StateInspectorView.swift`:
```swift
import HostCore
import OnAirFlow
import SwiftUI

/// The right panel for a state: name, what happens when an item arrives, and its timing.
struct StateInspectorView: View {
    @Bindable var model: FlowEditorModel
    let id: UUID

    var body: some View {
        if let node = model.flow.node(id) {
            let behavior = StateBehavior.of(node)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("State").font(.system(.headline, design: .rounded))
                    labelled("Name") {
                        TextField("Name", text: Binding(
                            get: { node.string("name") ?? "" },
                            set: { model.setParam(id, "name", $0.isEmpty ? nil : .string($0)) }))
                            .textFieldStyle(.roundedBorder)
                    }
                    labelled("When an item arrives") {
                        Menu {
                            ForEach(BehaviorText.options(for: model.flow.scope), id: \.self) { option in
                                Button(BehaviorText.title(option)) { model.setBehavior(id, option) }
                            }
                        } label: {
                            Label(BehaviorText.title(behavior), systemImage: "chevron.up.chevron.down")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.glass)
                        Text(BehaviorText.explanation(behavior)).font(.caption).foregroundStyle(.secondary)
                    }
                    if behavior == .hold { minutes("Release after", "after", node) }
                    if [.remember, .remindLater, .escalate].contains(behavior) {
                        minutes(behavior == .remember ? "Remember for" : "Wait", "delay", node)
                    }
                    if behavior == .escalate { sendTo(node) }
                    ForEach(Array(model.issues(for: id).enumerated()), id: \.offset) { _, issue in
                        Label(issue.message, systemImage: "exclamationmark.circle.fill").font(.caption).foregroundStyle(.red)
                    }
                    Button("Delete", role: .destructive) { model.removeSelected() }.buttonStyle(.glass)
                }
                .padding(12)
            }
            .skyGlass(in: .rect(cornerRadius: 22))
        }
    }

    private func labelled<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            content()
        }
    }

    /// Minutes in the UI, seconds in the flow; 1 min…24 h.
    private func minutes(_ title: String, _ name: String, _ node: Node) -> some View {
        let value = max(1, Int(((node.duration(name) ?? 60) / 60).rounded()))
        return labelled(title) {
            Stepper(value: Binding(get: { value },
                                   set: { model.setParam(id, name, .duration(Double($0) * 60)) }), in: 1...1440) {
                Text("\(value) min")
            }
        }
    }

    private func sendTo(_ node: Node) -> some View {
        labelled("Send to") {
            Picker("Send to", selection: Binding(
                get: { node.choice("escalateTo") ?? "watch" },
                set: { model.setParam(id, "escalateTo", $0 == "watch" ? nil : .choice($0)) })) {
                Text("Watch").tag("watch")
                Text("iPhone").tag("iphone").disabled(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            Text("iPhone: Needs push setup").font(.caption).foregroundStyle(.secondary)
        }
    }
}
```
(If `removeSelected()` is not the model's delete entry point for a state, use whatever `InspectorView`'s Delete button calls.)

`LinkChipView.swift`: make the chip glass — replace the background with
```swift
                .background(tint?.opacity(0.55) ?? Color.white.opacity(0.12), in: .capsule)
                .skyGlass(in: .capsule)
```
and keep the text color `.primary` when `tint != nil` (not `.white`) so it reads on glass in both appearances; keep the dashed stroke and the selection stroke.

`LinkPickerView.swift`: wrap the popover content in glass and add the NEW capsule. In `body`, after `.padding(14).frame(width: 290)` add `.skyGlass(in: .rect(cornerRadius: 18))`. In `row(_:_:)` add after the title:
```swift
                if Catalog.newKindIDs.contains(kind.id) {
                    Text("NEW").font(.system(size: 9, weight: .bold, design: .rounded))
                        .padding(.horizontal, 6).padding(.vertical, 2).skyGlass(in: .capsule)
                }
```
Row background `.white.opacity(0.1)` stays. The fields for the chosen kind already render through `NodeFieldsForm` (generic over the catalog): `count` is a stepper 2…20, `within` is the minutes stepper, `by`/`answer` are pickers, `words` is the tags field. In `NodeFieldsForm.durationRow`, clamp the stepper range to the field's spec so `within` for `cond.answered` cannot exceed 120 min: change `in: 1...1440` to `in: 1...maxMinutes` where `maxMinutes` comes from `kind.params.first { $0.name == field.name }?.durationRange.map { Int($0.upperBound / 60) } ?? 1440` (pass `kind` into `durationRow`). The label for `by` ("By") and `answer` come from `Inspector.label`.

Authoring. `FlowSpec.swift` `describe` for `.duration`:
```swift
        case .duration:
            "a number of seconds" + (spec.durationRange.map { " from \(Int($0.lowerBound)) to \(Int($0.upperBound))" } ?? "")
```
so the prompt shows "60 to 86400 seconds"; write it as `" (\(Int(lo)) to \(Int(hi)) seconds)"` if the surrounding sentence reads better, but the substring `60 to 86400 seconds` must appear (the test pins it). `FlowPrompt.swift`: it derives kinds from the catalog; add one explanatory paragraph to its fixed text: "A State may have a behavior: hold and mute only in notification rules; remember, remindLater and escalate only in approval rules. hold needs after; remember, remindLater and escalate need delay. Repeated, Command contains and Answered before are conditions; Answered before only checks a remembered answer, follow it with Auto-allow or Auto-deny to answer." Then `grep -rn "Generable\|durationRange\|\"after\"" MacHost/Sources/OnAirFlow/Authoring` and, if `FoundationModelsFlowGenerator` lists params in a fixed schema, add `behavior`, `delay`, `escalateTo` as optional fields on the generated node the same way `after` is declared.

- [ ] **Step 4: Run to verify it passes**

Run: `cd MacHost && swift test` and the Mac app build from Task 3 Step 4.
Expected: all green and the build succeeds.

- [ ] **Step 5: Commit**

```bash
git add MacHost/Sources MacHost/Tests
git commit -m "Glass state cards, state inspector, new conditions in the picker, dry-run notes and authoring schema"
```

- [ ] **Step 6: Manual check in the running app** (build and run `OnAirMac`; report each as pass/fail)

1. Light and dark: state cards, badges, state inspector, picker popover and link chips look like glass; titles and summaries are readable; selected card has the accent ring and glow.
2. Feed rule: the "When an item arrives" menu lists only Nothing, Hold and summarize, Mute. Approval rule: only Nothing, Remember my answer, Remind later, Escalate. "Send to" shows iPhone disabled with "iPhone: Needs push setup".
3. Picker: Repeated, Command contains (approval only), Answered before (approval only) carry a NEW capsule; chips read "IF Repeated · 3 in 10 min", "IF Command contains 'rm'", "IF Answered before · 10 min".
4. Dry run on a hold rule shows "Held; digest in 15 min"; no timer starts.
5. Enable a Hold rule with a 1 min release, send two notifications: none show, then exactly one "2 notifications" item appears after the minute; editing the rule while items are held releases the digest immediately.
6. Remind later rule (1 min): leave a request unanswered on the watch, it comes back once; answer it first and nothing returns. Check whether the watch alerts again for the re-sent prompt (unverified, ruling 5) and report.
7. Remember + Answered before + Auto-allow: answer a low-risk request on the watch, send the same command again within the window, it is auto-allowed after the risky-action confirm at enable time; a high-risk request is never auto-allowed.
