# Rule Flows Round 3: Mac State and Watch State Conditions Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add two conditions, **Mac is** (`cond.mac`: active / idle / locked) and **Watch is** (`cond.watch`: connected / away), so a rule can react to where the user is.

**Architecture:** Two new catalog kinds. `FlowEvent` gains two optional plain-value fields, `mac: MacPresence?` and `watchConnected: Bool?`; nil means "unknown" and always takes the `no` port. All meaning (matching, captions) lives in two small pure value types in `OnAirFlow`, `MacCondition` and `WatchCondition`, which the engine, presentation and editor read. The host fills the two fields in one place, `FlowRunner` (see Ruling below), from a `FlowPresence` provider backed by a `MacPresenceReader` (lock + idle behind a probe protocol) and the router's connected map.

**Tech Stack:** Swift 6.2, SwiftPM, Swift Testing, SwiftUI glass, XcodeGen. Packages `OnAirFlow` (pure Foundation), `HostCore`, `OnAirHost` (compiled by the Xcode project, not SwiftPM).

**Spec:** `docs/superpowers/specs/2026-10-13-rule-flows-round-3-design.md`

**Ruling (deviation from the spec's Host bullet):** the spec has `FeedFlowStage` and `ApprovalFlowGate` fill the two event fields. This plan fills them in `FlowRunner.decide` and `FlowRunner.advance` instead, because that is the single choke point every real event passes through (feed, approval, and timer-driven `advance`), it leaves the stage and gate unchanged, and `DryRun` (which calls the stage and the engine directly, never the runner) keeps `nil` automatically, exactly as the spec's dry-run section wants. The spec's pinned test 9 becomes "events decided by the runner carry the injected values; no provider means nil". The fill happens on a local copy: the event handed to `onEntered` and to the repeat counter stays as the caller built it, so the fields are never stored or passed on. Cost if wrong: moving the fill into stage and gate later is a small mechanical change.

## Global Constraints

- Two new kinds, no changed kinds. Old flows and events (no new fields) behave exactly as before.
- `cond.mac` "Mac is": scopes feed and approval; `state` choice `active` / `idle` / `locked` (required); `minutes` int 1…120 (optional, absent means 5); ports `yes`, `no`.
- `cond.watch` "Watch is": scopes feed and approval; `state` choice `connected` / `away` (required); ports `yes`, `no`.
- `MacPresence` is a public enum in `OnAirFlow`: `.locked` and `.active(idleSeconds: Double)`.
- Engine: nil `mac` takes `no` for every `state`; `locked` means `mac == .locked`; `active` means `.active(s)` with `s < minutes*60`; `idle` means `.active(s)` with `s >= minutes*60` (300 s at 5 min is idle); a locked Mac is neither active nor idle. Watch: `connected` means `watchConnected == true`, `away` means `== false`, nil takes `no` for both.
- The two `FlowEvent` fields default to nil and are never stored, traced or logged.
- Captions: "Mac locked", "Mac idle 5 min", "Mac active in last 5 min", "Watch connected", "Watch away". Link chips read "IF Mac locked" (no "Mac is" or other prefix).
- `Catalog.newKindIDs` gains `cond.mac` and `cond.watch` (NEW capsule for one release).
- `MacPresenceReader`: lock from `CGSessionCopyCurrentDictionary()["CGSSessionScreenIsLocked"]`; idle from `CGEventSource.secondsSinceLastEventType(.combinedSessionState, any input)`; returns nil if the session dictionary is unavailable. The probe sits behind a protocol with a fake in tests.
- Watch state: true when at least one paired device with the watch role has an authenticated session (`router.isConnected`); nil when there is no router.
- Dry run: `pretendMac: PretendMac?` (`.locked`, `.idle`, `.active`) and `pretendWatch: Bool?` on `FlowEditorModel`, each with a "Use real" reset; not edits (`isDirty` unchanged); changing them re-runs the dry run; shown only when the flow has the matching condition. With nothing pretended the sample carries nil, so the conditions take No, and the footnote says so.
- Authoring errors reuse `AuthoringFailure.badSetting`. AI authoring still cannot enable a flow.
- Commits carry no attribution lines.
- Test command: `cd /Users/alannguyen/Documents/Alan's\ Project/watchClaw/.claude/worktrees/mac-app/MacHost && swift test` (baseline: 682 tests in 75 suites, passing).
- App build (needed for Tasks 3 and 4, which touch `Sources/OnAirHost`): `cd /Users/alannguyen/Documents/Alan's\ Project/watchClaw/.claude/worktrees/mac-app/Apps && xcodegen generate && xcodebuild -project OnAir.xcodeproj -scheme OnAirMac -destination 'platform=macOS' -derivedDataPath /private/tmp/claude-501/onair-dd build`.

## Review Focus

1. Unknown (nil) never matches, including "Watch is away" and "Mac is idle". Task 1 pins every state against nil; Task 3 pins the runner with no provider.
2. Boundary: exactly `minutes*60` seconds is idle, not active (300 s at 5 min; 7200 s at 120 min). Task 1 pins both.
3. A locked Mac matches neither idle nor active. Task 1 pins it.
4. The new fields must not leak: the event passed to `onEntered` (and so to timers) stays as the caller built it. Task 3 pins it.
5. Old flows unchanged and a stored `minutes` of 0 or 121, an unknown `state`, or a missing `state` is invalid (never silently matches). Task 1 pins the validator results; the existing engine table tests must pass untouched.

---

### Task 1: Core: MacPresence, event fields, catalog, engine

**Files:**
- Create: `MacHost/Sources/OnAirFlow/Presence.swift`
- Modify: `MacHost/Sources/OnAirFlow/Engine.swift` (`FlowEvent` fields and init; `cond.mac` / `cond.watch` cases beside `cond.time`)
- Modify: `MacHost/Sources/OnAirFlow/Registry.swift` (`KindID.mac`, `KindID.watch`)
- Modify: `MacHost/Sources/OnAirFlow/CatalogV1.swift` (two kinds, `newKindIDs`)
- Modify: `MacHost/Tests/OnAirFlowTests/CatalogTests.swift:10-11` (expected id set)
- Create: `MacHost/Tests/OnAirFlowTests/PresenceConditionTests.swift`

**Interfaces:**
- Consumes: `Node.choice(_:)`, `Node.int(_:)`, `Node(kind:params:)` (test convenience init), `FlowBuilder` (`add`, `link(_:_:to:)`, `flow(scope:)`), `FlowValidator.validate(_:).issues` of type `FlowIssue` (`.badParam(node:name:)` / `.missingParam(node:name:)`), `Engine().run(_:event:state:)`.
- Produces (later tasks rely on these exact names):
  - `public enum MacPresence: Equatable, Sendable { case locked; case active(idleSeconds: Double) }`
  - `FlowEvent.mac: MacPresence?` and `FlowEvent.watchConnected: Bool?`, init gains trailing `mac: MacPresence? = nil, watchConnected: Bool? = nil` after `date`.
  - `KindID.mac == "cond.mac"`, `KindID.watch == "cond.watch"`.
  - `public struct MacCondition: Equatable, Sendable` with `public enum State: String, CaseIterable, Sendable { case active, idle, locked }`, `public static let defaultMinutes = 5`, `public let state: State`, `public let minutes: Int`, `public init?(_ node: Node)`, `public func matches(_ mac: MacPresence?) -> Bool`, `public var caption: String`.
  - `public struct WatchCondition: Equatable, Sendable` with `public enum State: String, CaseIterable, Sendable { case connected, away }`, `public let state: State`, `public init?(_ node: Node)`, `public func matches(_ connected: Bool?) -> Bool`, `public var caption: String`.

- [ ] **Step 1: Write the failing tests**

Create `MacHost/Tests/OnAirFlowTests/PresenceConditionTests.swift`:

```swift
import Foundation
import Testing
@testable import OnAirFlow

@Suite struct PresenceConditionTests {
    /// trigger → cond (yes → mute). `matched` is true only when the condition took `yes`.
    private func matches(_ kind: String, _ params: [String: Param], mac: MacPresence? = nil,
                         watch: Bool? = nil) -> Bool {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add(kind, params)
        let m = b.add("action.mute")
        b.link(t, to: c); b.link(c, "yes", to: m)
        let event = FlowEvent(scope: .feed, source: "macApp", mac: mac, watchConnected: watch)
        return Engine().run(b.flow(scope: .feed), event: event, state: nil).matched
    }

    private func mac(_ state: String, minutes: Int? = nil, _ presence: MacPresence?) -> Bool {
        var p: [String: Param] = ["state": .choice(state)]
        if let minutes { p["minutes"] = .int(minutes) }
        return matches("cond.mac", p, mac: presence)
    }

    @Test func lockedMatchesOnlyALockedMac() {
        #expect(mac("locked", .locked))
        #expect(!mac("locked", .active(idleSeconds: 0)))
        #expect(!mac("locked", .active(idleSeconds: 9_999)))
    }

    @Test func idleAndActiveSplitAtMinutesTimesSixty() {
        // default 5 minutes: 300 s is the first idle second
        for (seconds, idle) in [(0.0, false), (299.0, false), (300.0, true), (301.0, true)] {
            #expect(mac("idle", .active(idleSeconds: seconds)) == idle, "idle at \(seconds)")
            #expect(mac("active", .active(idleSeconds: seconds)) == !idle, "active at \(seconds)")
        }
        // explicit minutes, including the top of the range
        #expect(mac("idle", minutes: 10, .active(idleSeconds: 599)) == false)
        #expect(mac("idle", minutes: 10, .active(idleSeconds: 600)))
        #expect(mac("idle", minutes: 120, .active(idleSeconds: 7_200)))
        #expect(mac("active", minutes: 120, .active(idleSeconds: 7_199)))
    }

    @Test func aLockedMacIsNeitherIdleNorActive() {
        #expect(!mac("idle", .locked))
        #expect(!mac("active", .locked))
    }

    @Test func unknownMacTakesNoForEveryState() {
        for state in ["active", "idle", "locked"] { #expect(!mac(state, nil), state) }
    }

    @Test func watchConnectedAndAwayAgainstTrueFalseAndUnknown() {
        func watch(_ state: String, _ connected: Bool?) -> Bool {
            matches("cond.watch", ["state": .choice(state)], watch: connected)
        }
        #expect(watch("connected", true))
        #expect(!watch("connected", false))
        #expect(watch("away", false))
        #expect(!watch("away", true))
        #expect(!watch("connected", nil))
        #expect(!watch("away", nil))   // unknown is not "away"
    }

    @Test func eventsWithoutTheNewFieldsBehaveAsBefore() {
        let e = FlowEvent(scope: .feed, source: "macApp")
        #expect(e.mac == nil)
        #expect(e.watchConnected == nil)
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.source", ["source": .choice("macApp")])
        let m = b.add("action.mute")
        b.link(t, to: c); b.link(c, "yes", to: m)
        #expect(Engine().run(b.flow(scope: .feed), event: e, state: nil).matched)
    }

    // MARK: validation

    private func issues(_ kind: String, _ params: [String: Param]) -> ([FlowIssue], UUID) {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add(kind, params)
        let m = b.add("action.mute"), p = b.add("action.pin")
        b.link(t, to: c); b.link(c, "yes", to: m); b.link(c, "no", to: p)
        return (FlowValidator.validate(b.flow(scope: .feed)).issues, c)
    }

    @Test func minutesAbsentIsValidAndMeansFive() throws {
        let (found, _) = issues("cond.mac", ["state": .choice("idle")])
        #expect(found.isEmpty)
        let node = Node(kind: "cond.mac", params: ["state": .choice("idle")])
        #expect(try #require(MacCondition(node)).minutes == 5)
    }

    @Test func badMinutesBadStateAndMissingStateAreInvalid() {
        let (low, c1) = issues("cond.mac", ["state": .choice("idle"), "minutes": .int(0)])
        #expect(low.contains(.badParam(node: c1, name: "minutes")))
        let (high, c2) = issues("cond.mac", ["state": .choice("idle"), "minutes": .int(121)])
        #expect(high.contains(.badParam(node: c2, name: "minutes")))
        let (unknown, c3) = issues("cond.mac", ["state": .choice("asleep")])
        #expect(unknown.contains(.badParam(node: c3, name: "state")))
        let (missing, c4) = issues("cond.mac", [:])
        #expect(missing.contains(.missingParam(node: c4, name: "state")))
        let (watch, c5) = issues("cond.watch", ["state": .choice("idle")])
        #expect(watch.contains(.badParam(node: c5, name: "state")))
    }

    @Test func invalidConditionNodesNeverMatch() {
        #expect(MacCondition(Node(kind: "cond.mac", params: ["state": .choice("idle"), "minutes": .int(0)])) == nil)
        #expect(MacCondition(Node(kind: "cond.mac", params: [:])) == nil)
        #expect(WatchCondition(Node(kind: "cond.watch", params: ["state": .choice("nope")])) == nil)
    }
}
```

In `CatalogTests.swift`, change line 11 to `"cond.repeated", "cond.command", "cond.answered", "cond.mac", "cond.watch",` so the expected id set includes both new kinds.

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd /Users/alannguyen/Documents/Alan\'s\ Project/watchClaw/.claude/worktrees/mac-app/MacHost && swift test --filter PresenceConditionTests`
Expected: FAIL to compile ("cannot find 'MacCondition'", "extra argument 'mac' in call").

- [ ] **Step 3: Write minimal implementation**

Create `MacHost/Sources/OnAirFlow/Presence.swift`:

```swift
import Foundation

/// What the Mac's login session is doing, as the host read it when an event arrived.
public enum MacPresence: Equatable, Sendable {
    case locked
    /// Unlocked; seconds since the last keyboard or mouse input.
    case active(idleSeconds: Double)
}

/// What a Mac is block means. Engine, captions and the editor all read it, so the rules live here once.
public struct MacCondition: Equatable, Sendable {
    public enum State: String, CaseIterable, Sendable { case active, idle, locked }
    public static let defaultMinutes = 5
    public static let minutesRange = 1...120

    public let state: State
    public let minutes: Int

    /// Nil when the settings are not valid: a missing or unknown state, or minutes outside 1…120.
    public init?(_ node: Node) {
        guard let raw = node.choice("state"), let state = State(rawValue: raw) else { return nil }
        let minutes = node.int("minutes") ?? Self.defaultMinutes
        guard Self.minutesRange.contains(minutes) else { return nil }
        self.state = state
        self.minutes = minutes
    }

    /// Unknown (nil) never matches. A locked Mac is neither idle nor active.
    public func matches(_ mac: MacPresence?) -> Bool {
        guard let mac else { return false }
        switch (state, mac) {
        case (.locked, .locked): return true
        case (.active, .active(let seconds)): return seconds < Double(minutes * 60)
        case (.idle, .active(let seconds)): return seconds >= Double(minutes * 60)
        default: return false
        }
    }

    public var caption: String {
        switch state {
        case .locked: "Mac locked"
        case .idle: "Mac idle \(minutes) min"
        case .active: "Mac active in last \(minutes) min"
        }
    }
}

/// What a Watch is block means.
public struct WatchCondition: Equatable, Sendable {
    public enum State: String, CaseIterable, Sendable { case connected, away }

    public let state: State

    public init?(_ node: Node) {
        guard let raw = node.choice("state"), let state = State(rawValue: raw) else { return nil }
        self.state = state
    }

    /// Unknown (nil) never matches, so "away" is never guessed.
    public func matches(_ connected: Bool?) -> Bool {
        guard let connected else { return false }
        return state == .connected ? connected : !connected
    }

    public var caption: String { state == .connected ? "Watch connected" : "Watch away" }
}
```

In `Engine.swift`, add to `FlowEvent` after `public var date: Date`:

```swift
    /// What the Mac was doing when the event arrived. Nil = not read (the Mac is block takes No).
    public var mac: MacPresence?
    /// Whether a paired watch was online. Nil = not read (the Watch is block takes No).
    public var watchConnected: Bool?
```

and change the init to:

```swift
    public init(scope: Flow.Scope, source: String, app: String? = nil, bundleID: String? = nil,
                sender: String? = nil, urgency: String? = nil, risk: String? = nil,
                text: String = "", command: String? = nil, date: Date = Date(),
                mac: MacPresence? = nil, watchConnected: Bool? = nil) {
        self.scope = scope; self.source = source; self.app = app; self.bundleID = bundleID
        self.sender = sender; self.urgency = urgency; self.risk = risk; self.text = text; self.command = command; self.date = date
        self.mac = mac; self.watchConnected = watchConnected
    }
```

In the `matches` switch, directly after the `cond.time` case add:

```swift
        case KindID.mac:
            return MacCondition(node)?.matches(event.mac) ?? false
        case KindID.watch:
            return WatchCondition(node)?.matches(event.watchConnected) ?? false
```

In `Registry.swift` `KindID`, add:

```swift
    public static let mac = "cond.mac"
    public static let watch = "cond.watch"
```

In `CatalogV1.swift` change `newKindIDs` to `["cond.repeated", "cond.command", "cond.answered", "cond.mac", "cond.watch"]` (update the doc comment to "Conditions added in rounds 1 and 3"), and add after the `cond.answered` kind:

```swift
        NodeKind(id: "cond.mac", title: "Mac is", category: .condition, scopes: both,
                 params: [ParamSpec("state", .choice, choices: MacCondition.State.allCases.map(\.rawValue)),
                          ParamSpec("minutes", .int, required: false, range: MacCondition.minutesRange)],
                 ports: yesNo),
        NodeKind(id: "cond.watch", title: "Watch is", category: .condition, scopes: both,
                 params: [ParamSpec("state", .choice, choices: WatchCondition.State.allCases.map(\.rawValue))],
                 ports: yesNo),
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd /Users/alannguyen/Documents/Alan\'s\ Project/watchClaw/.claude/worktrees/mac-app/MacHost && swift test --filter "PresenceConditionTests|CatalogTests"`
Expected: PASS. Then run the full `swift test`; expected: all tests pass (the existing `FlowPromptTests` loop over authorable kinds passes because the prompt lists kinds automatically).

- [ ] **Step 5: Commit**

```bash
git add MacHost/Sources/OnAirFlow MacHost/Tests/OnAirFlowTests
git commit -m "Add Mac is and Watch is conditions to the flow engine"
```

---

### Task 2: Captions and authoring

**Files:**
- Modify: `MacHost/Sources/OnAirFlow/Canvas/Inspector.swift:61` (`summary`)
- Modify: `MacHost/Sources/OnAirFlow/Canvas/Presentation.swift:65-67` (`LinkCaption.special`)
- Modify: `MacHost/Sources/OnAirFlow/Authoring/FlowPrompt.swift` (one paragraph)
- Modify: `MacHost/Tests/OnAirFlowTests/PresentationTests.swift`, `FlowSpecTests.swift`, `FlowPromptTests.swift`

**Interfaces:**
- Consumes: `MacCondition(_:)`, `WatchCondition(_:)`, `.caption`, `KindID.mac`, `KindID.watch` (Task 1).
- Produces: `Inspector.summary(for:kind:)` returns the caption for the two kinds; `LinkCaption.text` returns `"IF Mac locked"` etc.; the authoring prompt names both kinds and describes them. `FlowSpec` needs no code change (generic choice/int parsing), only tests.

- [ ] **Step 1: Write the failing tests**

Add to `PresentationTests.swift`:

```swift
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
```

Add to `FlowSpecTests.swift`:

```swift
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
```

Add to `FlowPromptTests.swift` inside `listsEveryAuthorableKindWithItsSettingsAndOutputs` (after the `cond.time` line):

```swift
        #expect(text.contains("- cond.mac: Mac is. Settings: state (one of active, idle, locked), minutes (whole number 1-120, optional). Outputs: yes, no."))
        #expect(text.contains("- cond.watch: Watch is. Settings: state (one of connected, away). Outputs: yes, no."))
        #expect(text.contains("Mac is checks whether the Mac is locked"))
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd /Users/alannguyen/Documents/Alan\'s\ Project/watchClaw/.claude/worktrees/mac-app/MacHost && swift test --filter "PresentationTests|FlowSpecTests|FlowPromptTests"`
Expected: FAIL (captions read "State: Idle · Minutes: 5"; chip reads the generic text; prompt paragraph missing). The FlowSpec tests may already pass, since authoring is generic; that is expected.

- [ ] **Step 3: Write minimal implementation**

In `Inspector.swift` `summary`, directly after the `cond.time` line add:

```swift
        if kind.id == KindID.mac, let mac = MacCondition(node) { return mac.caption }
        if kind.id == KindID.watch, let watch = WatchCondition(node) { return watch.caption }
```

In `Presentation.swift` `special`, after the `KindID.time` case add:

```swift
        case KindID.mac:
            return MacCondition(rule)?.caption
        case KindID.watch:
            return WatchCondition(rule)?.caption
```

In `FlowPrompt.swift`, after the Time window paragraph (and its blank line) add:

```
        Mac is checks whether the Mac is locked, idle or active. idle means no keyboard or mouse input \
        for at least minutes (1-120, default 5); active means input within the last minutes; a locked \
        Mac is neither idle nor active. Watch is checks whether a paired watch is online right now. If \
        OnAir could not tell, both take the no output.

```

(Keep the file's existing multi-line string indentation and trailing-backslash style exactly as the Time window paragraph above it.)

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd /Users/alannguyen/Documents/Alan\'s\ Project/watchClaw/.claude/worktrees/mac-app/MacHost && swift test --filter "PresentationTests|FlowSpecTests|FlowPromptTests"`
Expected: PASS. If a FlowPrompt or FlowSpec line fails only because the generated wording differs from the strings above, read the actual output, confirm it reads correctly, and fix the expected string in the test (not the generator).

- [ ] **Step 5: Commit**

```bash
git add MacHost/Sources/OnAirFlow MacHost/Tests/OnAirFlowTests
git commit -m "Caption and author the Mac is and Watch is conditions"
```

---

### Task 3: Host: MacPresenceReader, FlowPresence, runner and app wiring

**Files:**
- Create: `MacHost/Sources/HostCore/Flows/MacPresenceReader.swift`
- Create: `MacHost/Sources/HostCore/Flows/FlowPresence.swift`
- Modify: `MacHost/Sources/HostCore/Flows/FlowRunner.swift` (`presence` provider, local fill in `decide` and `advance`)
- Modify: `MacHost/Sources/OnAirHost/OnAirHostApp.swift` (assign `flowRunner.presence` in `init`, next to `flowRunner.counter`, ~line 106)
- Create: `MacHost/Tests/HostCoreTests/FlowPresenceTests.swift`

**Interfaces:**
- Consumes: `MacPresence`, `KindID.mac` (Task 1); `Device` (`keyId`, `role: DeviceRole`; `DeviceRole.watch` from `OnAirKit`); `FlowRunner.decide/advance`, `FlowRunner.onEntered`; HostCoreTests helpers `runner(_:)`-style setup from `FlowRunnerTests` (re-declared locally below), `FlowBuilder`, `flowTestURL()`, `removeFlowTestDir(_:)`.
- Produces:
  - `public protocol MacPresenceProbe: Sendable { func isScreenLocked() -> Bool?; func idleSeconds() -> Double }`
  - `public struct SystemMacPresenceProbe: MacPresenceProbe` (CoreGraphics implementation)
  - `public struct MacPresenceReader: Sendable { public init(probe: any MacPresenceProbe = SystemMacPresenceProbe()); public func read() -> MacPresence? }`
  - `public struct FlowPresence: Equatable, Sendable { public var mac: MacPresence?; public var watchConnected: Bool?; public init(mac: MacPresence? = nil, watchConnected: Bool? = nil); public static func watchOnline(devices: [Device], isConnected: (String) -> Bool) -> Bool }`
  - `FlowRunner.presence: (@MainActor () -> FlowPresence)?`

- [ ] **Step 1: Write the failing tests**

Create `MacHost/Tests/HostCoreTests/FlowPresenceTests.swift`:

```swift
import Foundation
import OnAirFlow
import OnAirKit
import Testing
@testable import HostCore

struct FakeProbe: MacPresenceProbe {
    var locked: Bool?
    var idle: Double = 0
    func isScreenLocked() -> Bool? { locked }
    func idleSeconds() -> Double { idle }
}

struct MacPresenceReaderTests {
    @Test func lockedSessionReadsAsLocked() {
        #expect(MacPresenceReader(probe: FakeProbe(locked: true, idle: 900)).read() == .locked)
    }

    @Test func unlockedSessionCarriesTheIdleSeconds() {
        #expect(MacPresenceReader(probe: FakeProbe(locked: false, idle: 42.5)).read() == .active(idleSeconds: 42.5))
    }

    @Test func anUnavailableSessionIsUnknownNotActive() {
        #expect(MacPresenceReader(probe: FakeProbe(locked: nil, idle: 0)).read() == nil)
    }

    @Test func theSystemProbeAnswersWithoutCrashing() {
        // Real CoreGraphics: the values depend on the machine, only the shape is pinned.
        let probe = SystemMacPresenceProbe()
        #expect(probe.idleSeconds() >= 0)
        _ = probe.isScreenLocked()
    }
}

struct WatchOnlineTests {
    private func device(_ id: String, _ role: DeviceRole) -> Device {
        Device(keyId: id, name: id, publicKey: Data(), apnsToken: nil, pairedAt: .now, role: role)
    }

    @Test func onlyAConnectedWatchCounts() {
        let devices = [device("w", .watch), device("p", .phone)]
        #expect(FlowPresence.watchOnline(devices: devices, isConnected: { $0 == "w" }))
        #expect(!FlowPresence.watchOnline(devices: devices, isConnected: { $0 == "p" }))   // a phone is not a watch
        #expect(!FlowPresence.watchOnline(devices: devices, isConnected: { _ in false }))
        #expect(!FlowPresence.watchOnline(devices: [], isConnected: { _ in true }))
    }
}

@MainActor
struct FlowRunnerPresenceTests {
    private func runner(_ flows: [Flow]) throws -> (FlowRunner, URL) {
        let url = flowTestURL()
        let store = FlowStore(url: url)
        for f in flows { try store.save(f); try store.enable(f.id, confirmingRisk: true) }
        let states = FlowStateStore(url: url.deletingLastPathComponent().appending(path: "flow-state.json"))
        return (FlowRunner(store: store, states: states), url)
    }

    /// Locked Mac → deny; anything else (including unknown) → ask on the watch.
    private func lockedDenies() -> Flow {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.mac", ["state": .choice("locked")])
        let d = b.add("action.autoDeny"), k = b.add("action.askOnWatch")
        b.link(t, to: c); b.link(c, "yes", to: d); b.link(c, "no", to: k)
        return b.flow(scope: .approval, name: "Locked denies")
    }

    private let event = FlowEvent(scope: .approval, source: "terminal", risk: "low")

    @Test func decideFillsTheEventFromThePresenceProvider() throws {
        let (r, url) = try runner([lockedDenies()]); defer { removeFlowTestDir(url) }
        r.presence = { FlowPresence(mac: .locked, watchConnected: false) }
        #expect(r.decide(event, itemID: "i")?.outcome.actions.map(\.kind) == ["action.autoDeny"])
    }

    @Test func withoutAProviderTheStateIsUnknownAndTakesNo() throws {
        let (r, url) = try runner([lockedDenies()]); defer { removeFlowTestDir(url) }
        #expect(r.presence == nil)
        #expect(r.decide(event, itemID: "i")?.outcome.actions.map(\.kind) == ["action.askOnWatch"])
        r.presence = { FlowPresence(mac: nil, watchConnected: nil) }
        #expect(r.decide(event, itemID: "j")?.outcome.actions.map(\.kind) == ["action.askOnWatch"])
    }

    @Test func aValueTheCallerAlreadySetIsNotOverwritten() throws {
        let (r, url) = try runner([lockedDenies()]); defer { removeFlowTestDir(url) }
        r.presence = { FlowPresence(mac: .locked) }
        var e = event
        e.mac = .active(idleSeconds: 0)
        #expect(r.decide(e, itemID: "i")?.outcome.actions.map(\.kind) == ["action.askOnWatch"])
    }

    @Test func theFilledValuesNeverReachOnEntered() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let c = b.add("cond.mac", ["state": .choice("locked")])
        let s = b.add(KindID.state, ["name": .string("Away")])
        b.link(t, to: c); b.link(c, "yes", to: s)
        let (r, url) = try runner([b.flow(scope: .approval)]); defer { removeFlowTestDir(url) }
        r.presence = { FlowPresence(mac: .locked, watchConnected: true) }
        var seen: [FlowEvent] = []
        r.onEntered = { _, _, e in seen.append(e) }
        #expect(r.decide(event, itemID: "i")?.enteredState != nil)
        #expect(seen.count == 1)
        #expect(seen[0].mac == nil)
        #expect(seen[0].watchConnected == nil)
    }

    @Test func advanceReadsThePresenceAtTimeoutToo() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.approval")
        let s = b.add(KindID.state, ["name": .string("Waiting"), "after": .duration(60)])
        let c = b.add("cond.watch", ["state": .choice("away")])
        let d = b.add("action.autoDeny")
        b.link(t, to: s); b.link(s, "timeout", to: c); b.link(c, "yes", to: d)
        let flow = b.flow(scope: .approval)
        let (r, url) = try runner([flow]); defer { removeFlowTestDir(url) }
        r.states.set(flow: flow.id, node: s, for: "p1")
        r.presence = { FlowPresence(watchConnected: false) }
        #expect(r.advance(itemID: "p1", event: event, elapsed: 61)?.outcome.actions.map(\.kind) == ["action.autoDeny"])
        r.states.set(flow: flow.id, node: s, for: "p2")
        r.presence = { FlowPresence(watchConnected: true) }
        #expect(r.advance(itemID: "p2", event: event, elapsed: 61) == nil)
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd /Users/alannguyen/Documents/Alan\'s\ Project/watchClaw/.claude/worktrees/mac-app/MacHost && swift test --filter "MacPresenceReaderTests|WatchOnlineTests|FlowRunnerPresenceTests"`
Expected: FAIL to compile ("cannot find type 'MacPresenceProbe'", "'FlowPresence'", no member 'presence').

- [ ] **Step 3: Write minimal implementation**

Create `MacHost/Sources/HostCore/Flows/MacPresenceReader.swift`:

```swift
import CoreGraphics
import Foundation
import OnAirFlow

/// How the Mac's login session is read. A protocol so tests can say "locked" or "idle for 9 min".
public protocol MacPresenceProbe: Sendable {
    /// Nil when the session can't be read at all.
    func isScreenLocked() -> Bool?
    /// Seconds since the last keyboard or mouse input.
    func idleSeconds() -> Double
}

/// The real thing: CoreGraphics session state.
public struct SystemMacPresenceProbe: MacPresenceProbe {
    public init() {}

    public func isScreenLocked() -> Bool? {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return nil }
        return (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    public func idleSeconds() -> Double {
        // ~0 is kCGAnyInputEventType: the latest of any keyboard, mouse or tablet event.
        guard let anyInput = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }
}

/// Reads the Mac's presence once, when asked. Unknown stays nil so a rule never acts on a guess.
public struct MacPresenceReader: Sendable {
    private let probe: any MacPresenceProbe

    public init(probe: any MacPresenceProbe = SystemMacPresenceProbe()) { self.probe = probe }

    public func read() -> MacPresence? {
        guard let locked = probe.isScreenLocked() else { return nil }
        return locked ? .locked : .active(idleSeconds: probe.idleSeconds())
    }
}
```

Create `MacHost/Sources/HostCore/Flows/FlowPresence.swift`:

```swift
import Foundation
import OnAirFlow
import OnAirKit

/// What the Mac and the watch are doing right now, read once per decision. Nil = unknown.
public struct FlowPresence: Equatable, Sendable {
    public var mac: MacPresence?
    public var watchConnected: Bool?

    public init(mac: MacPresence? = nil, watchConnected: Bool? = nil) {
        self.mac = mac; self.watchConnected = watchConnected
    }

    /// True when at least one paired watch has a live session. Phones don't count.
    public static func watchOnline(devices: [Device], isConnected: (String) -> Bool) -> Bool {
        devices.contains { $0.role == .watch && isConnected($0.keyId) }
    }
}
```

In `FlowRunner.swift`, add after the `onEntered` property:

```swift
    /// Reads what the Mac and the watch are doing, once per decision. Unset = unknown, so the
    /// Mac is / Watch is conditions take No.
    public var presence: (@MainActor () -> FlowPresence)?
```

and a private helper:

```swift
    /// A copy of `event` with the presence fields filled in for the engine. The original is what
    /// timers and the repeat counter see, so the fields are never stored.
    private func informed(_ event: FlowEvent) -> FlowEvent {
        guard let presence else { return event }
        let now = presence()
        var copy = event
        if copy.mac == nil { copy.mac = now.mac }
        if copy.watchConnected == nil { copy.watchConnected = now.watchConnected }
        return copy
    }
```

In `decide`, add `let informedEvent = informed(event)` as the first line after the `defer`, and change the engine call to `engine.run(flow, event: informedEvent, state: resting, history: history)` (leave `onEntered?(decision, itemID, event)` and `counter?.record(event)` on the original `event`). In `advance`, add `let informedEvent = informed(event)` after the `guard let entry` line and use it in `engine.advance(flow, state: entry.node, elapsed: elapsed, event: informedEvent, history: history)` (leave `onEntered?(decision, itemID, event)` on the original).

In `OnAirHostApp.swift` `init()`, directly after `flowRunner.counter = repeatCounter`, add:

```swift
        let macReader = MacPresenceReader()
        flowRunner.presence = { [weak self] in
            guard let self else { return FlowPresence() }
            let watch = self.router.map { router in
                FlowPresence.watchOnline(devices: self.registry.devices, isConnected: router.isConnected)
            }
            return FlowPresence(mac: macReader.read(), watchConnected: watch)
        }
```

(`router` is the existing `var router: SessionRouter? { services?.router }` at ~line 76; `registry` is the existing `let registry = DeviceRegistry()`. If `OnAirHostApp` is not a class or `self` capture does not compile, mirror how the neighbouring closures capture `hub`/`stateBehaviors`; keep behavior identical.)

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd /Users/alannguyen/Documents/Alan\'s\ Project/watchClaw/.claude/worktrees/mac-app/MacHost && swift test`
Expected: PASS (full suite). Then run the app build (see Global Constraints) and expect `** BUILD SUCCEEDED **` with no new warnings.

- [ ] **Step 5: Commit**

```bash
git add MacHost/Sources/HostCore MacHost/Sources/OnAirHost/OnAirHostApp.swift MacHost/Tests/HostCoreTests
git commit -m "Read the Mac and watch state for each flow decision"
```

---

### Task 4: Editor: dry-run pretend values, forms, picker

**Files:**
- Modify: `MacHost/Sources/HostCore/Flows/DryRun.swift` (`PretendMac`, `pretending`, `DryRun.run` parameters)
- Modify: `MacHost/Sources/HostCore/Flows/FlowEditorModel.swift` (`pretendMac`, `pretendWatch`, `hasMacCondition`, `hasWatchCondition`, pass to `DryRun.run`)
- Create: `MacHost/Sources/OnAirHost/Rules/StateChoiceRow.swift`
- Create: `MacHost/Sources/OnAirHost/Rules/MacStateForm.swift`
- Create: `MacHost/Sources/OnAirHost/Rules/WatchStateForm.swift`
- Modify: `MacHost/Sources/OnAirHost/Rules/NodeFieldsForm.swift` (two branches)
- Modify: `MacHost/Sources/OnAirHost/Rules/DryRunPanel.swift` (two pretend rows, footnote)
- Modify: `MacHost/Tests/HostCoreTests/DryRunTests.swift`, `FlowEditorModelTests.swift`

**Interfaces:**
- Consumes: `MacCondition`, `WatchCondition`, `MacPresence`, `KindID.mac/.watch` (Task 1); `FlowEvent.mac/.watchConnected`; `FlowEditorModel.setParam(_:_:_:)`, `runDryRun()`; the glass chip style from `TimeWindowForm`.
- Produces:
  - `public enum PretendMac: String, CaseIterable, Sendable { case locked, idle, active; public var presence: MacPresence }` (`.idle` → `.active(idleSeconds: 7_200)`, which is idle for any `minutes` up to 120; `.active` → `.active(idleSeconds: 0)`).
  - `DryRun.run(_:samples:catalog:pretendNow:pretendMac:pretendWatch:)` with the two new parameters defaulting to nil.
  - `FlowEditorModel.pretendMac: PretendMac?`, `pretendWatch: Bool?`, `hasMacCondition: Bool`, `hasWatchCondition: Bool`.

- [ ] **Step 1: Write the failing tests**

Add to `DryRunTests.swift` (inside the suite struct):

```swift
    private func lockedMutesMail() -> Flow {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.mac", ["state": .choice("locked")])
        let m = b.add("action.mute")
        b.link(t, to: c); b.link(c, "yes", to: m)
        return b.flow(scope: .feed, name: "Locked mutes")
    }

    @Test func nothingPretendedTakesNoAndPretendingLockedFlipsIt() {
        let flow = lockedMutesMail()
        #expect(DryRun.run(flow, samples: [mail()]).rows[0].matched == false)
        #expect(DryRun.run(flow, samples: [mail()], pretendMac: .locked).rows[0].matched)
        #expect(DryRun.run(flow, samples: [mail()], pretendMac: .idle).rows[0].matched == false)
    }

    @Test func pretendIdleIsIdleAtEveryMinutesSetting() {
        for minutes in [1, 5, 120] {
            var b = FlowBuilder()
            let t = b.add("trigger.notification")
            let c = b.add("cond.mac", ["state": .choice("idle"), "minutes": .int(minutes)])
            let m = b.add("action.mute")
            b.link(t, to: c); b.link(c, "yes", to: m)
            #expect(DryRun.run(b.flow(scope: .feed), samples: [mail()], pretendMac: .idle).rows[0].matched, "\(minutes)")
            #expect(!DryRun.run(b.flow(scope: .feed), samples: [mail()], pretendMac: .active).rows[0].matched, "\(minutes)")
        }
    }

    @Test func pretendWatchDrivesTheWatchCondition() {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.watch", ["state": .choice("away")])
        let m = b.add("action.mute")
        b.link(t, to: c); b.link(c, "yes", to: m)
        let flow = b.flow(scope: .feed)
        #expect(!DryRun.run(flow, samples: [mail()]).rows[0].matched)               // unknown is not away
        #expect(DryRun.run(flow, samples: [mail()], pretendWatch: false).rows[0].matched)
        #expect(!DryRun.run(flow, samples: [mail()], pretendWatch: true).rows[0].matched)
    }
```

Add to `FlowEditorModelTests.swift` (inside the suite struct, after the `pretendDate` test):

```swift
    @Test func pretendingMacAndWatchIsNotAnEditAndReRunsTheDryRun() throws {
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.mac", ["state": .choice("locked")])
        let w = b.add("cond.watch", ["state": .choice("away")])
        let a = b.add("action.mute")
        b.link(t, to: c); b.link(c, "yes", to: w); b.link(w, "yes", to: a)
        let sample = DryRunSample(id: "x", label: "Mail · Hi",
                                  event: FlowEvent(scope: .feed, source: "macApp", app: "Mail", text: "Hi"))
        let (m, _, url) = make(b.flow(scope: .feed, name: "Away and locked"), samples: [sample]); defer { removeFlowTestDir(url) }
        #expect(m.hasMacCondition)
        #expect(m.hasWatchCondition)
        m.runDryRun()
        #expect(m.dryRun?.rows[0].matched == false)      // nothing pretended: unknown takes No
        m.pretendMac = .locked; m.pretendWatch = false
        m.runDryRun()
        #expect(m.dryRun?.rows[0].matched == true)
        m.pretendMac = nil
        m.runDryRun()
        #expect(m.dryRun?.rows[0].matched == false)
        #expect(!m.isDirty)
        #expect(m.flow.node(c)?.params == ["state": .choice("locked")])   // the rule itself is unchanged
    }

    @Test func flowsWithoutThePresenceConditionsHideTheirPretendRows() {
        let (m, _, url) = make(); defer { removeFlowTestDir(url) }
        #expect(!m.hasMacCondition)
        #expect(!m.hasWatchCondition)
    }
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd /Users/alannguyen/Documents/Alan\'s\ Project/watchClaw/.claude/worktrees/mac-app/MacHost && swift test --filter "DryRunTests|FlowEditorModelTests"`
Expected: FAIL to compile (no `pretendMac` parameter, no `hasMacCondition`).

- [ ] **Step 3: Write minimal implementation**

In `DryRun.swift`, add below `DryRunSample`'s `moved(to:)`:

```swift
    /// The same sample with the Mac and/or watch state set, as if the host had read it. Nil leaves
    /// that field as the sample has it (unknown for a made-up or feed sample).
    func pretending(mac: MacPresence?, watch: Bool?) -> DryRunSample {
        guard mac != nil || watch != nil else { return self }
        var e = event
        if let mac { e.mac = mac }
        if let watch { e.watchConnected = watch }
        return DryRunSample(id: id, label: label, event: e)
    }
```

Add a new type in the same file:

```swift
/// A Mac state to try in a dry run. Not part of the rule.
public enum PretendMac: String, CaseIterable, Sendable {
    case locked, idle, active

    /// `.idle` is 120 minutes, which is idle for any "Mac idle N min" setting (1…120).
    public var presence: MacPresence {
        switch self {
        case .locked: .locked
        case .idle: .active(idleSeconds: 7_200)
        case .active: .active(idleSeconds: 0)
        }
    }
}
```

Change `DryRun.run`'s signature to `run(_ flow: Flow, samples: [DryRunSample], catalog: Catalog = .v1, pretendNow: Date? = nil, pretendMac: PretendMac? = nil, pretendWatch: Bool? = nil)` and its row mapping's first line to:

```swift
            let sample = (pretendNow.map(original.moved(to:)) ?? original)
                .pretending(mac: pretendMac?.presence, watch: pretendWatch)
```

In `FlowEditorModel.swift`, add after `pretendDate`:

```swift
    /// Not part of the rule: setting either is not an edit. Nil = the dry run leaves that state unknown.
    public var pretendMac: PretendMac?
    public var pretendWatch: Bool?
```

after `hasTimeWindow` add:

```swift
    public var hasMacCondition: Bool { flow.nodes.contains { $0.kind == KindID.mac } }
    public var hasWatchCondition: Bool { flow.nodes.contains { $0.kind == KindID.watch } }
```

and change the `DryRun.run` call in `runDryRun()` to pass `pretendNow: pretendDate, pretendMac: pretendMac, pretendWatch: pretendWatch`.

Create `MacHost/Sources/OnAirHost/Rules/StateChoiceRow.swift`:

```swift
import SwiftUI

/// A row of glass capsules where one is lit: the state choices of Mac is and Watch is.
struct StateChoiceRow: View {
    let options: [(id: String, label: String)]
    let selection: String?
    let onSelect: (String) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(options, id: \.id) { option in
                let on = option.id == selection
                Button { onSelect(option.id) } label: {
                    Text(option.label).font(.callout).padding(.horizontal, 12).padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .glassEffect(on ? .regular.tint(.orange.opacity(0.55)).interactive() : .regular.interactive(), in: .capsule)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}
```

Create `MacHost/Sources/OnAirHost/Rules/MacStateForm.swift`:

```swift
import HostCore
import OnAirFlow
import SwiftUI

/// Mac is: Active / Idle / Locked, plus a minutes stepper (not for Locked). A line underneath
/// restates the rule in words. Writes only through the editor model.
struct MacStateForm: View {
    @Bindable var model: FlowEditorModel
    let node: Node

    private var state: String? { node.choice("state") }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            StateChoiceRow(
                options: MacCondition.State.allCases.map { ($0.rawValue, $0.rawValue.capitalized) },
                selection: state,
                onSelect: { model.setParam(node.id, "state", .choice($0)) })
            if state != MacCondition.State.locked.rawValue {
                Stepper(value: Binding(
                    get: { node.int("minutes") ?? MacCondition.defaultMinutes },
                    set: { model.setParam(node.id, "minutes", .int($0)) }),
                        in: MacCondition.minutesRange) {
                    Text("\(node.int("minutes") ?? MacCondition.defaultMinutes) min").monospacedDigit()
                }
            }
            Text(MacCondition(node)?.caption ?? "Pick a state")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
```

Create `MacHost/Sources/OnAirHost/Rules/WatchStateForm.swift`:

```swift
import HostCore
import OnAirFlow
import SwiftUI

/// Watch is: Connected / Away, with a line underneath restating the rule in words.
struct WatchStateForm: View {
    @Bindable var model: FlowEditorModel
    let node: Node

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            StateChoiceRow(
                options: WatchCondition.State.allCases.map { ($0.rawValue, $0.rawValue.capitalized) },
                selection: node.choice("state"),
                onSelect: { model.setParam(node.id, "state", .choice($0)) })
            Text(WatchCondition(node)?.caption ?? "Pick a state")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
```

In `NodeFieldsForm.swift`, replace the `if kind.id == KindID.time { … } else { … }` with:

```swift
            if kind.id == KindID.time {
                TimeWindowForm(model: model, node: node)
            } else if kind.id == KindID.mac {
                MacStateForm(model: model, node: node)
            } else if kind.id == KindID.watch {
                WatchStateForm(model: model, node: node)
            } else {
                ForEach(Inspector.fields(for: kind), id: \.name) { fieldRow(node, $0, kind) }
            }
```

In `DryRunPanel.swift`, after `if model.hasTimeWindow { pretendRow }` add:

```swift
                    if model.hasMacCondition { pretendMacRow }
                    if model.hasWatchCondition { pretendWatchRow }
```

add these views next to `pretendRow`:

```swift
    /// Lets a Mac is rule be tried in each state. Each change re-runs the dry run.
    private var pretendMacRow: some View {
        HStack {
            Text("Pretend the Mac is").font(.caption)
            ForEach(PretendMac.allCases, id: \.self) { mac in
                Button(mac.rawValue.capitalized) { model.pretendMac = mac; model.runDryRun() }
                    .buttonStyle(.glass).tint(model.pretendMac == mac ? Color.orange : nil)
                    .accessibilityAddTraits(model.pretendMac == mac ? .isSelected : [])
            }
            if model.pretendMac != nil {
                Button("Use real") { model.pretendMac = nil; model.runDryRun() }.buttonStyle(.glass)
            }
        }
    }

    private var pretendWatchRow: some View {
        HStack {
            Text("Pretend the watch is").font(.caption)
            ForEach([true, false], id: \.self) { connected in
                Button(connected ? "Connected" : "Away") { model.pretendWatch = connected; model.runDryRun() }
                    .buttonStyle(.glass).tint(model.pretendWatch == connected ? Color.orange : nil)
                    .accessibilityAddTraits(model.pretendWatch == connected ? .isSelected : [])
            }
            if model.pretendWatch != nil {
                Button("Use real") { model.pretendWatch = nil; model.runDryRun() }.buttonStyle(.glass)
            }
        }
    }
```

and extend `footnote` by appending after the existing pretend-date clause:

```swift
            + (unknownPresence ? " Mac and watch state are unknown here, so those conditions show as not matched until you pretend a value." : "")
```

with the helper:

```swift
    private var unknownPresence: Bool {
        (model.hasMacCondition && model.pretendMac == nil) || (model.hasWatchCondition && model.pretendWatch == nil)
    }
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd /Users/alannguyen/Documents/Alan\'s\ Project/watchClaw/.claude/worktrees/mac-app/MacHost && swift test`
Expected: PASS (full suite). Then run the app build (see Global Constraints); expect `** BUILD SUCCEEDED **` with no new warnings. If `.tint(… : nil)` does not compile, use `.tint(model.pretendMac == mac ? .orange : .primary)`; behavior is the same.

- [ ] **Step 5: Commit**

```bash
git add MacHost/Sources/HostCore MacHost/Sources/OnAirHost MacHost/Tests/HostCoreTests
git commit -m "Edit Mac is and Watch is rules and try them in the dry run"
```
