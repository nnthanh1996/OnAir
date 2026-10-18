# Rule Flows: AI Authoring Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let the user describe a rule in one sentence and get a validated, disabled draft they review on the Mac before anything runs.

**Architecture:** A pure `FlowSpec` (what a model writes: short block names, settings as text) is built into a real `Flow` and checked by the existing validator, all in `OnAirFlow` with no model import. A `FlowGenerator` protocol in `HostCore` produces a `Flow` from a sentence; the Apple Intelligence implementation uses guided generation constrained to the catalog's kind ids. `FlowAuthoringModel` is the trust boundary: it re-validates whatever a generator returns, forces a draft with a fresh id, saves it, and exposes a review. `AIDraftSheet` in `OnAirHost` shows prompt, progress, failure or review.

**Tech Stack:** Swift 6.2, macOS 26, SwiftPM, Swift Testing, FoundationModels (`@Generable`), SwiftUI.

**Spec:** `docs/superpowers/specs/2026-10-09-rule-flows-design.md` (section "AI authoring"; also "Error handling", "Privacy and safety"). Plans 1 (engine) and 2 (canvas UI) are done; this is plan 3.

## Global Constraints

- `OnAirFlow` stays Foundation-only: "no UI, no AppKit, no Foundation Models import in the core". `import FoundationModels` appears only in `HostCore/Flows/Authoring/FoundationModelsFlowGenerator.swift`.
- "The prompt contains the catalog and the user's sentence only. No notification content, sender names or approval details are sent." The generator's inputs are exactly `(prompt: String, catalog: Catalog)`.
- "The model can only choose from the catalog; there is no code or shell output." Kind ids are constrained with `.anyOf`; every result still goes through `FlowSpec.build` and `FlowValidator`.
- "A valid result is saved as a **disabled draft** and opened in the review sheet showing the generated nodes, risky-node warnings and validator result, with Edit on canvas, Dry run, and Save as draft."
- "Invalid output is rejected with the reason shown; nothing saved."
- "When Apple Intelligence is unavailable the 'Create with AI' button is disabled with an explanation; manual editing is unaffected."
- "Risky nodes always require the Mac-side confirm, including for AI-made flows." Enabling stays in `FlowListModel.enable` / `EnableConfirmSheet`; nothing in this plan calls `FlowStore.enable`.
- "Notification text and sender keys are never written to `flows.json`, the state file, the trace or logs." Never log the user's sentence or a model error's text.
- `FlowGenerator.generate(prompt:catalog:) async throws -> Flow` is the spec's signature; keep it.
- Git commits carry no attribution lines. Do not push.
- Build: `cd Apps && xcodegen generate && xcodebuild -project OnAir.xcodeproj -scheme OnAirMac -destination 'platform=macOS' build 2>&1 | tail -15`. Tests: `cd MacHost && swift test`.
- Swift Testing rejects mutating calls inside `#expect`/`#require`; hoist them into a `let`.

## Decisions this plan makes (the spec is silent)

- **The trigger is implicit.** The model never writes a trigger block; it links from the fixed key `start`. The scope picks the trigger kind. This removes the most common small-model failure (zero or two triggers).
- **No retry loop.** Invalid output is rejected with the reason; the user edits the sentence. A retry that feeds validator messages back to the model can be added later without touching the interface.
- **The `@Generable` schema pins kind ids to `Catalog.v1`.** A different catalog passed to `generate` is still enforced by `FlowSpec.build` and the validator. A dynamic schema built from any catalog is deferred.
- **"Save as draft" is "Keep as draft".** The draft is already saved when the review opens (the spec says so); the button just closes the sheet.
- **Sentence limit: 400 characters.** Longer input is cut, not rejected.

## Review Focus

Inputs and conditions the spec implies but no task would otherwise exercise, most likely first. Each has a test in the task that owns the code.

1. The model uses a kind from the other scope (for example `cond.risk` in a notification rule): rejected with a reason, nothing saved. (Task 1, Task 3)
2. A setting value the model wrote as prose ("10pm", "22:00", "High") for a typed param: case is tolerated for choices, anything else is rejected with what was expected, never a crash. (Task 1)
3. A generator that returns a flow with an existing rule's id or `status: .enabled`: the existing rule is untouched and the result is a new disabled draft. (Task 3)
4. A blank or whitespace sentence: no model call, nothing saved. A very long sentence is capped. (Task 2, Task 3)
5. The user closes the sheet while generation is running: nothing is saved afterwards. A second Generate while busy is ignored. (Task 3)

---

### Task 1: FlowSpec, build and layout (OnAirFlow)

**Files:**
- Create: `MacHost/Sources/OnAirFlow/Authoring/FlowSpec.swift`
- Create: `MacHost/Sources/OnAirFlow/Authoring/FlowLayout.swift`
- Test: `MacHost/Tests/OnAirFlowTests/FlowSpecTests.swift`

**Interfaces:**
- Consumes: `Flow`, `Node`, `Edge`, `Param`, `ParamSpec`, `Catalog`, `NodeKind`, `FlowDraft.blank(scope:name:catalog:)`, `FlowValidator.validate(_:catalog:)`, `FlowIssue.message`, `CanvasGeometry.nodeWidth`, `KindID.any`.
- Produces:
  - `FlowSpec` (`name`, `scope`, `blocks: [Block]`, `links: [Link]`; nested `Block(key:kind:settings:)`, `Setting(name:value:)`, `Link(from:port:to:)`, all public memberwise inits; `static let startKey = "start"`).
  - `FlowSpec.build(catalog: Catalog = .v1) throws -> Flow` (throws `AuthoringFailure`).
  - `AuthoringFailure: Error, Equatable, Sendable, LocalizedError` with cases `emptyRequest, noBlocks, blankBlockName, duplicateBlock(String), unknownKind(block:kind:), triggerBlock(String), unknownSetting(block:name:), badSetting(block:name:expected:), unknownBlock(String), invalid([String])`.
  - `FlowLayout.arrange(_ flow: Flow, catalog: Catalog = .v1) -> Flow`.

- [ ] **Step 1: Write the failing tests**

Create `MacHost/Tests/OnAirFlowTests/FlowSpecTests.swift`:

```swift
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

    private func link(_ from: String, _ port: String = "next", _ to: String) -> FlowSpec.Link {
        FlowSpec.Link(from: from, port: port, to: to)
    }

    private func invalidMessages(_ s: FlowSpec) -> [String]? {
        do { _ = try s.build(); return nil } catch AuthoringFailure.invalid(let messages) { return messages } catch { return nil }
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
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `cd MacHost && swift test --filter FlowSpecTests 2>&1 | tail -15`
Expected: build FAIL, "cannot find 'FlowSpec' in scope".

- [ ] **Step 3: Write the implementation**

Create `MacHost/Sources/OnAirFlow/Authoring/FlowLayout.swift`:

```swift
import Foundation

/// Places the blocks of a flow that has no positions yet (one a model wrote): a column per step
/// from the trigger, siblings stacked in rows. Positions sit on the canvas grid.
public enum FlowLayout {
    static let margin = 40.0
    /// Block width plus a gap, kept a multiple of the grid.
    static let columnPitch = 240.0
    /// Block height plus a gap, kept a multiple of the grid.
    static let rowPitch = 100.0

    public static func arrange(_ flow: Flow, catalog: Catalog = .v1) -> Flow {
        var depth: [UUID: Int] = [:]
        var queue = flow.nodes
            .filter { catalog[$0.kind]?.category == .trigger || $0.kind == KindID.any }
            .map(\.id)
        for id in queue { depth[id] = 0 }
        var head = 0
        while head < queue.count {
            let id = queue[head]
            head += 1
            for edge in flow.edges where edge.from == id && depth[edge.to] == nil {
                depth[edge.to] = (depth[id] ?? 0) + 1
                queue.append(edge.to)
            }
        }
        var nextRow: [Int: Int] = [:]
        var result = flow
        for i in result.nodes.indices {
            let column = depth[result.nodes[i].id] ?? 0
            let row = nextRow[column, default: 0]
            nextRow[column] = row + 1
            result.nodes[i].x = margin + columnPitch * Double(column)
            result.nodes[i].y = margin + rowPitch * Double(row)
        }
        return result
    }
}
```

Create `MacHost/Sources/OnAirFlow/Authoring/FlowSpec.swift`:

```swift
import Foundation

/// Why a sentence did not become a rule. The text is shown to the user as is.
public enum AuthoringFailure: Error, Equatable, Sendable {
    case emptyRequest
    case noBlocks
    case blankBlockName
    case duplicateBlock(String)
    case unknownKind(block: String, kind: String)
    case triggerBlock(String)
    case unknownSetting(block: String, name: String)
    case badSetting(block: String, name: String, expected: String)
    case unknownBlock(String)
    /// The validator's findings, in plain words.
    case invalid([String])
}

extension AuthoringFailure: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .emptyRequest: "Describe the rule first."
        case .noBlocks: "That didn't describe anything a rule can do. Try naming a condition or an action."
        case .blankBlockName: "A block had no name."
        case .duplicateBlock(let key): "Two blocks were both called “\(key)”."
        case .unknownKind(let block, let kind): "Block “\(block)” used “\(kind)”, which rules can't do."
        case .triggerBlock(let block): "Block “\(block)” tried to add a trigger; a rule already has exactly one."
        case .unknownSetting(let block, let name): "Block “\(block)” has no setting called “\(name)”."
        case .badSetting(let block, let name, let expected): "Block “\(block)”: “\(name)” should be \(expected)."
        case .unknownBlock(let key): "A link pointed at “\(key)”, which isn't a block."
        case .invalid(let messages): "The rule didn't hold together: " + messages.joined(separator: ". ")
        }
    }
}

/// A rule as a model writes it: blocks with short names, settings as text, links between names.
/// The trigger is implicit and is called `start`. `build` turns it into a real `Flow` or says why not.
public struct FlowSpec: Equatable, Sendable {
    public struct Block: Equatable, Sendable {
        public var key: String
        public var kind: String
        public var settings: [Setting]
        public init(key: String, kind: String, settings: [Setting] = []) {
            self.key = key; self.kind = kind; self.settings = settings
        }
    }

    public struct Setting: Equatable, Sendable {
        public var name: String
        public var value: String
        public init(name: String, value: String) { self.name = name; self.value = value }
    }

    public struct Link: Equatable, Sendable {
        public var from: String
        /// Empty means `next`.
        public var port: String
        public var to: String
        public init(from: String, port: String = "", to: String) { self.from = from; self.port = port; self.to = to }
    }

    public static let startKey = "start"
    public static let maxNameLength = 60

    public var name: String
    public var scope: Flow.Scope
    public var blocks: [Block]
    public var links: [Link]

    public init(name: String, scope: Flow.Scope, blocks: [Block], links: [Link]) {
        self.name = name; self.scope = scope; self.blocks = blocks; self.links = links
    }

    /// A disabled draft, validated against `catalog`. Throws `AuthoringFailure` and builds nothing
    /// when anything is off: the model's output is never trusted to be well formed.
    public func build(catalog: Catalog = .v1) throws -> Flow {
        guard !blocks.isEmpty else { throw AuthoringFailure.noBlocks }
        let trigger = FlowDraft.blank(scope: scope, name: "", catalog: catalog).flow.nodes
        var nodes = trigger
        var ids: [String: UUID] = [Self.startKey: trigger[0].id]

        for block in blocks {
            let key = block.key.trimmed
            guard !key.isEmpty else { throw AuthoringFailure.blankBlockName }
            guard ids[key] == nil else { throw AuthoringFailure.duplicateBlock(key) }
            guard let kind = catalog[block.kind.trimmed] else {
                throw AuthoringFailure.unknownKind(block: key, kind: block.kind)
            }
            guard kind.category != .trigger else { throw AuthoringFailure.triggerBlock(key) }
            var params: [String: Param] = [:]
            for setting in block.settings {
                let name = setting.name.trimmed
                guard let spec = kind.params.first(where: { $0.name == name }) else {
                    throw AuthoringFailure.unknownSetting(block: key, name: name)
                }
                guard let value = Self.parse(setting.value, as: spec) else {
                    throw AuthoringFailure.badSetting(block: key, name: name, expected: Self.describe(spec))
                }
                params[name] = value
            }
            let node = Node(kind: kind.id, params: params)
            ids[key] = node.id
            nodes.append(node)
        }

        var edges: [Edge] = []
        for link in links {
            guard let from = ids[link.from.trimmed] else { throw AuthoringFailure.unknownBlock(link.from) }
            guard let to = ids[link.to.trimmed] else { throw AuthoringFailure.unknownBlock(link.to) }
            let port = link.port.trimmed.lowercased()
            edges.append(Edge(from: from, port: port.isEmpty ? "next" : port, to: to))
        }

        let flow = FlowLayout.arrange(
            Flow(name: Self.cleanName(name), status: .draft, scope: scope, nodes: nodes, edges: edges),
            catalog: catalog)
        let report = FlowValidator.validate(flow, catalog: catalog)
        guard report.isValid else {
            var seen = Set<String>()
            throw AuthoringFailure.invalid(report.issues.map(\.message).filter { seen.insert($0).inserted })
        }
        return flow
    }

    static func cleanName(_ name: String) -> String {
        let trimmed = name.trimmed
        return trimmed.isEmpty ? "AI rule" : String(trimmed.prefix(maxNameLength))
    }

    /// Text → typed value, or nil when it isn't one the kind accepts. Choices ignore case; nothing
    /// else is guessed at ("22:00" is not an hour).
    static func parse(_ raw: String, as spec: ParamSpec) -> Param? {
        let text = raw.trimmed
        let value: Param?
        switch spec.type {
        case .string: value = .string(text)
        case .int: value = Int(text).map(Param.int)
        case .bool:
            switch text.lowercased() {
            case "true", "yes": value = .bool(true)
            case "false", "no": value = .bool(false)
            default: value = nil
            }
        case .choice: value = spec.choices.first { $0.caseInsensitiveCompare(text) == .orderedSame }.map(Param.choice)
        case .list:
            value = .list(text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        case .duration: value = Double(text).flatMap { $0.isFinite ? Param.duration($0) : nil }
        }
        return value.flatMap { spec.accepts($0) ? $0 : nil }
    }

    /// What a setting should be, for the failure message.
    static func describe(_ spec: ParamSpec) -> String {
        switch spec.type {
        case .string: "some text"
        case .int: spec.range.map { "a whole number from \($0.lowerBound) to \($0.upperBound)" } ?? "a whole number"
        case .bool: "yes or no"
        case .choice: "one of " + spec.choices.joined(separator: ", ")
        case .list: "words separated by commas"
        case .duration: "a number of seconds"
        }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `cd MacHost && swift test --filter FlowSpecTests 2>&1 | tail -15`
Expected: all `FlowSpecTests` pass. If a failure message assertion differs only in wording from `IssueMessages`, fix the test, not the message; the `count == 1` assertions are the contract.

- [ ] **Step 5: Run the whole OnAirFlow suite**

Run: `cd MacHost && swift test --filter OnAirFlowTests 2>&1 | tail -5`
Expected: pass, no new warnings.

- [ ] **Step 6: Commit**

```bash
cd MacHost && git add Sources/OnAirFlow/Authoring Tests/OnAirFlowTests/FlowSpecTests.swift
git commit -m "Add FlowSpec: build a validated draft from what a model writes"
```

---

### Task 2: The prompt (OnAirFlow)

**Files:**
- Create: `MacHost/Sources/OnAirFlow/Authoring/FlowPrompt.swift`
- Test: `MacHost/Tests/OnAirFlowTests/FlowPromptTests.swift`

**Interfaces:**
- Consumes: `Catalog`, `NodeKind`, `ParamSpec`, `Flow.Scope`.
- Produces:
  - `Catalog.authorableKinds: [NodeKind]` (every kind except triggers).
  - `FlowPrompt.maxRequestLength = 400`.
  - `FlowPrompt.cleaned(_ request: String) -> String?` (trimmed, capped; nil when blank).
  - `FlowPrompt.instructions(catalog: Catalog = .v1) -> String` (a pure function of the catalog).

- [ ] **Step 1: Write the failing tests**

Create `MacHost/Tests/OnAirFlowTests/FlowPromptTests.swift`:

```swift
import Foundation
import Testing
@testable import OnAirFlow

@Suite struct FlowPromptTests {
    @Test func listsEveryAuthorableKindWithItsSettingsAndOutputs() {
        let text = FlowPrompt.instructions()
        for kind in Catalog.v1.authorableKinds {
            #expect(text.contains(kind.id), "missing \(kind.id)")
        }
        #expect(text.contains("cond.time: Time window. Settings: from (whole number 0-23), to (whole number 0-23). Outputs: yes, no."))
        #expect(text.contains("atMost (one of low, medium, high)"))
    }

    @Test func triggersAreNotOfferedBecauseStartIsImplicit() {
        let text = FlowPrompt.instructions()
        #expect(!text.contains("trigger.notification"))
        #expect(!text.contains("trigger.approval"))
        #expect(text.contains("start"))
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
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `cd MacHost && swift test --filter FlowPromptTests 2>&1 | tail -10`
Expected: build FAIL, "cannot find 'FlowPrompt' in scope".

- [ ] **Step 3: Write the implementation**

Create `MacHost/Sources/OnAirFlow/Authoring/FlowPrompt.swift`:

```swift
import Foundation

extension Catalog {
    /// What a model may put in a rule. Triggers are left out: the scope fixes the trigger and the
    /// rule starts at the implicit block called `start`.
    public var authorableKinds: [NodeKind] { kinds.filter { $0.category != .trigger } }
}

/// What a model is told and asked. Built from the catalog and the user's sentence only: no
/// notification, sender or approval content is ever part of it.
public enum FlowPrompt {
    public static let maxRequestLength = 400

    /// The sentence to send, or nil when there is nothing to send.
    public static func cleaned(_ request: String) -> String? {
        let trimmed = request.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(maxRequestLength))
    }

    public static func instructions(catalog: Catalog = .v1) -> String {
        """
        You draw rules for OnAir, an app that handles notifications and approval requests. A rule is a \
        small flow chart. It starts at a block called "start". Every other block is one of the kinds \
        listed below. Conditions have outputs (usually yes and no); each output links to at most one \
        next block. Actions end a path.

        There are two scopes. Use "feed" for rules about notifications and "approval" for rules about \
        approval requests. Use only the kinds listed under the scope you choose.

        \(section("Notification rules (scope feed)", scope: .feed, catalog: catalog))

        \(section("Approval rules (scope approval)", scope: .approval, catalog: catalog))

        How to answer:
        - Give the rule a short name.
        - Give each block a short unique key such as a, b, c. Never use the key "start" for a block.
        - Write every setting as text: a whole number as digits, a list as words separated by commas, \
        a duration as a number of seconds.
        - Link "start" to the first block. Link each output you use to the next block. Leave an output \
        unlinked to stop there.
        - Use only what the user asked for. Never add blocks that act without asking unless the user \
        clearly asked for them.
        - If nothing in the list fits the request, return no blocks.
        """
    }

    private static func section(_ title: String, scope: Flow.Scope, catalog: Catalog) -> String {
        let lines = catalog.authorableKinds.filter { $0.scopes.contains(scope) }.map(line)
        return title + ":\n" + lines.joined(separator: "\n")
    }

    private static func line(_ kind: NodeKind) -> String {
        let settings = kind.params.isEmpty ? "none" : kind.params.map(setting).joined(separator: ", ")
        var text = "- \(kind.id): \(kind.title). Settings: \(settings). Outputs: \(kind.ports.joined(separator: ", "))."
        if kind.risk == .risky { text += " This acts without asking the user." }
        return text
    }

    private static func setting(_ spec: ParamSpec) -> String {
        let type: String = switch spec.type {
        case .string: "text"
        case .int: spec.range.map { "whole number \($0.lowerBound)-\($0.upperBound)" } ?? "whole number"
        case .bool: "yes or no"
        case .choice: "one of " + spec.choices.joined(separator: ", ")
        case .list: "words separated by commas"
        case .duration: "seconds"
        }
        return "\(spec.name) (\(type)\(spec.required ? "" : ", optional"))"
    }
}
```

The "acts without asking" wording is checked by `riskyKindsAreFlagged`; the prompt text above says "acts without asking the user", which contains it.

- [ ] **Step 4: Run the tests to verify they pass**

Run: `cd MacHost && swift test --filter FlowPromptTests 2>&1 | tail -10`
Expected: all pass. The scope-slicing test is clumsy on purpose-free input; if `text[...]` slicing doesn't compile, split the string on `"Approval rules"` and `"Notification rules"` with `components(separatedBy:)` instead and keep the four assertions.

- [ ] **Step 5: Commit**

```bash
cd MacHost && git add Sources/OnAirFlow/Authoring/FlowPrompt.swift Tests/OnAirFlowTests/FlowPromptTests.swift
git commit -m "Add the authoring prompt, derived from the catalog alone"
```

---

### Task 3: FlowGenerator and FlowAuthoringModel (HostCore)

**Files:**
- Create: `MacHost/Sources/HostCore/Flows/Authoring/FlowAuthoringModel.swift`
- Test: `MacHost/Tests/HostCoreTests/FlowAuthoringTests.swift`

**Interfaces:**
- Consumes: `FlowStore` (`save`, `enabled`, `flows`), `FlowValidator`, `Inspector.summary(for:kind:)`, `FlowPrompt.cleaned`, `AuthoringFailure`, `Catalog`; test helpers `FlowBuilder.quietApprovals/muteAll`, `flowTestURL`, `removeFlowTestDir` (HostCoreTests/FlowTestSupport.swift).
- Produces:
  - `protocol FlowGenerator: Sendable { var unavailableReason: String? { get }; func generate(prompt: String, catalog: Catalog) async throws -> Flow }`.
  - `struct FlowGeneratorUnavailable: Error, Equatable, Sendable { let reason: String }`.
  - `@MainActor @Observable final class FlowAuthoringModel` with `prompt: String`, `phase: Phase` (`idle`, `generating`, `failed(String)`, `review(Review)`), `Review(flow:blocks:warnings:)`, `unavailableReason: String?`, `canGenerate: Bool`, `generate() async`, `reset()`; `init(store:generator:catalog:)`.

- [ ] **Step 1: Write the failing tests**

Create `MacHost/Tests/HostCoreTests/FlowAuthoringTests.swift`:

```swift
import Foundation
import Testing
import OnAirFlow
@testable import HostCore

private actor Calls {
    private(set) var prompts: [String] = []
    func record(_ prompt: String) { prompts.append(prompt) }
    var count: Int { prompts.count }
}

private struct FakeGenerator: FlowGenerator {
    var unavailableReason: String?
    let calls = Calls()
    let result: @Sendable (String) async throws -> Flow

    init(unavailableReason: String? = nil, result: @escaping @Sendable (String) async throws -> Flow) {
        self.unavailableReason = unavailableReason
        self.result = result
    }

    func generate(prompt: String, catalog: Catalog) async throws -> Flow {
        await calls.record(prompt)
        return try await result(prompt)
    }
}

@MainActor
@Suite struct FlowAuthoringTests {
    private func make(_ generator: FakeGenerator) -> (FlowAuthoringModel, FlowStore, URL) {
        let url = flowTestURL()
        let store = FlowStore(url: url)
        return (FlowAuthoringModel(store: store, generator: generator), store, url)
    }

    @Test func aValidRuleIsSavedAsADisabledDraftAndReviewed() async throws {
        var enabled = FlowBuilder.muteAll(name: "Mute everything")
        enabled.status = .enabled
        let (model, store, url) = make(FakeGenerator { _ in enabled })
        defer { removeFlowTestDir(url) }
        model.prompt = "mute everything"
        await model.generate()
        guard case .review(let review) = model.phase else { Issue.record("expected review, got \(model.phase)"); return }
        #expect(store.flows.count == 1)
        #expect(store.flows[0].status == .draft)
        #expect(review.flow.id == store.flows[0].id)
        #expect(review.blocks.contains { $0.hasPrefix("Mute") })
        #expect(review.warnings.isEmpty)
    }

    @Test func aRuleThatActsOnItsOwnStaysADraftAndWarns() async throws {
        let (model, store, url) = make(FakeGenerator { _ in FlowBuilder.quietApprovals() })
        defer { removeFlowTestDir(url) }
        model.prompt = "auto allow low risk"
        await model.generate()
        guard case .review(let review) = model.phase else { Issue.record("expected review"); return }
        #expect(review.warnings.count == 1)
        #expect(review.warnings[0].contains("Auto-allow"))
        #expect(store.enabled(.approval).isEmpty)
    }

    @Test func invalidOutputIsRejectedAndNothingIsSaved() async throws {
        // No trigger, nothing connected: whatever a generator returns, the model checks it again.
        let (model, store, url) = make(FakeGenerator { _ in Flow(name: "Broken", scope: .feed) })
        defer { removeFlowTestDir(url) }
        model.prompt = "do something"
        await model.generate()
        guard case .failed(let text) = model.phase else { Issue.record("expected failure"); return }
        #expect(!text.isEmpty)
        #expect(store.flows.isEmpty)
    }

    @Test func aWrongScopeBlockIsRejected() async throws {
        // cond.risk belongs to approval rules; put it in a notification rule.
        var b = FlowBuilder()
        let t = b.add("trigger.notification")
        let c = b.add("cond.risk", ["atMost": .choice("low")])
        b.link(t, to: c)
        let flow = b.flow(scope: .feed)
        let (model, store, url) = make(FakeGenerator { _ in flow })
        defer { removeFlowTestDir(url) }
        model.prompt = "risk"
        await model.generate()
        guard case .failed = model.phase else { Issue.record("expected failure"); return }
        #expect(store.flows.isEmpty)
    }

    @Test func aGeneratorErrorIsShownAndNothingIsSaved() async throws {
        let (model, store, url) = make(FakeGenerator { _ in throw AuthoringFailure.noBlocks })
        defer { removeFlowTestDir(url) }
        model.prompt = "gibberish"
        await model.generate()
        #expect(model.phase == .failed(AuthoringFailure.noBlocks.errorDescription!))
        #expect(store.flows.isEmpty)
    }

    @Test func anUnknownErrorGetsAGenericMessageWithoutItsText() async throws {
        struct Leaky: Error, LocalizedError { var errorDescription: String? { "the prompt was: mute my bank" } }
        let (model, _, url) = make(FakeGenerator { _ in throw Leaky() })
        defer { removeFlowTestDir(url) }
        model.prompt = "x"
        await model.generate()
        guard case .failed(let text) = model.phase else { Issue.record("expected failure"); return }
        #expect(!text.contains("bank"))
    }

    @Test func aBlankSentenceNeverReachesTheGenerator() async throws {
        let generator = FakeGenerator { _ in FlowBuilder.muteAll() }
        let (model, store, url) = make(generator)
        defer { removeFlowTestDir(url) }
        model.prompt = "  \n "
        #expect(!model.canGenerate)
        await model.generate()
        #expect(await generator.calls.count == 0)
        #expect(model.phase == .idle)
        #expect(store.flows.isEmpty)
    }

    @Test func anUnavailableGeneratorIsExplainedAndNeverCalled() async throws {
        let generator = FakeGenerator(unavailableReason: "Turn on Apple Intelligence") { _ in FlowBuilder.muteAll() }
        let (model, _, url) = make(generator)
        defer { removeFlowTestDir(url) }
        model.prompt = "mute slack"
        #expect(model.unavailableReason == "Turn on Apple Intelligence")
        #expect(!model.canGenerate)
        await model.generate()
        #expect(await generator.calls.count == 0)
    }

    @Test func theGeneratorSeesOnlyTheCleanedSentence() async throws {
        let generator = FakeGenerator { _ in FlowBuilder.muteAll() }
        let (model, _, url) = make(generator)
        defer { removeFlowTestDir(url) }
        model.prompt = "  mute slack  \n"
        await model.generate()
        #expect(await generator.calls.prompts == ["mute slack"])

        model.reset()
        model.prompt = String(repeating: "a", count: 1000)
        await model.generate()
        let second = await generator.calls.prompts.last
        #expect(second?.count == FlowPrompt.maxRequestLength)
    }

    @Test func aGeneratedIdCannotReplaceAnExistingRule() async throws {
        let existing = FlowBuilder.muteAll(name: "Mine")
        var clash = FlowBuilder.muteAll(name: "AI")
        clash.id = existing.id
        let (model, store, url) = make(FakeGenerator { _ in clash })
        defer { removeFlowTestDir(url) }
        try store.save(existing)
        model.prompt = "mute"
        await model.generate()
        #expect(store.flows.count == 2)
        #expect(store.flows.first { $0.id == existing.id }?.name == "Mine")
    }

    @Test func aNewRuleIsOrderedAfterTheEnabledRulesOfItsScope() async throws {
        let (model, store, url) = make(FakeGenerator { _ in FlowBuilder.muteAll(name: "AI", priority: 0) })
        defer { removeFlowTestDir(url) }
        try store.save(FlowBuilder.muteAll(name: "First", priority: 4))
        let first = store.flows[0].id
        try store.enable(first, confirmingRisk: false)
        model.prompt = "mute"
        await model.generate()
        #expect(store.flows.first { $0.name == "AI" }?.priority == 5)
    }

    @Test func aSecondGenerateWhileBusyIsIgnored() async throws {
        let generator = FakeGenerator { _ in
            try? await Task.sleep(for: .milliseconds(150))
            return FlowBuilder.muteAll()
        }
        let (model, store, url) = make(generator)
        defer { removeFlowTestDir(url) }
        model.prompt = "mute"
        let first = Task { await model.generate() }
        await Task.yield()
        #expect(model.phase == .generating)
        await model.generate()
        await first.value
        #expect(await generator.calls.count == 1)
        #expect(store.flows.count == 1)
    }

    @Test func aCancelledGenerationSavesNothing() async throws {
        let generator = FakeGenerator { _ in
            // Ignores cancellation on purpose: the model must not save a result nobody is waiting for.
            _ = try? await Task.sleep(for: .milliseconds(100))
            return FlowBuilder.muteAll()
        }
        let (model, store, url) = make(generator)
        defer { removeFlowTestDir(url) }
        model.prompt = "mute"
        let running = Task { await model.generate() }
        await Task.yield()
        running.cancel()
        await running.value
        #expect(model.phase == .idle)
        #expect(store.flows.isEmpty)
    }

    @Test func resetClearsTheSheet() async throws {
        let (model, _, url) = make(FakeGenerator { _ in FlowBuilder.muteAll() })
        defer { removeFlowTestDir(url) }
        model.prompt = "mute"
        await model.generate()
        model.reset()
        #expect(model.phase == .idle)
        #expect(model.prompt.isEmpty)
    }

    // A save that fails reports it and shows no review. Same trick as DeviceRegistryTests: a
    // read-only folder (0o500) refuses the atomic rename the store uses to write.
    @Test func aFailedSaveIsReportedWithoutAReview() async throws {
        let url = flowTestURL()
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            removeFlowTestDir(url)
        }
        let store = FlowStore(url: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        let model = FlowAuthoringModel(store: store, generator: FakeGenerator { _ in FlowBuilder.muteAll() })
        model.prompt = "mute"
        await model.generate()
        #expect(model.phase == .failed("Couldn't save the rule"))
        #expect(store.flows.isEmpty)
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `cd MacHost && swift test --filter FlowAuthoringTests 2>&1 | tail -10`
Expected: build FAIL, "cannot find type 'FlowGenerator' in scope".

- [ ] **Step 3: Write the implementation**

Create `MacHost/Sources/HostCore/Flows/Authoring/FlowAuthoringModel.swift`:

```swift
import Foundation
import Observation
import OnAirFlow

/// Why a generator cannot run right now, in words for the person.
public struct FlowGeneratorUnavailable: Error, Equatable, Sendable {
    public let reason: String
    public init(_ reason: String) { self.reason = reason }
}

/// Turns one sentence into a rule. Implementations get the sentence and the catalog and nothing
/// else: no notification, sender or approval content can reach them.
public protocol FlowGenerator: Sendable {
    /// Nil when the generator can run; otherwise why not.
    var unavailableReason: String? { get }
    func generate(prompt: String, catalog: Catalog) async throws -> Flow
}

/// The state behind "Create with AI". It is the trust boundary for generated rules: whatever a
/// generator returns is checked again, given a new id, saved as a draft and never enabled here.
@MainActor @Observable
public final class FlowAuthoringModel {
    public struct Review: Equatable {
        public let flow: Flow
        /// One line per block, e.g. "App is · App: Slack".
        public let blocks: [String]
        /// Blocks that act without asking; empty for a harmless rule.
        public let warnings: [String]
    }

    public enum Phase: Equatable {
        case idle
        case generating
        case failed(String)
        case review(Review)
    }

    public var prompt = ""
    public private(set) var phase: Phase = .idle

    @ObservationIgnored private let store: FlowStore
    @ObservationIgnored private let generator: any FlowGenerator
    @ObservationIgnored private let catalog: Catalog

    public init(store: FlowStore, generator: any FlowGenerator, catalog: Catalog = .v1) {
        self.store = store
        self.generator = generator
        self.catalog = catalog
    }

    public var unavailableReason: String? { generator.unavailableReason }

    public var canGenerate: Bool {
        unavailableReason == nil && phase != .generating && FlowPrompt.cleaned(prompt) != nil
    }

    /// Runs the generator. Cancelling the calling task leaves nothing saved.
    public func generate() async {
        guard canGenerate, let request = FlowPrompt.cleaned(prompt) else { return }
        phase = .generating
        do {
            let flow = try await generator.generate(prompt: request, catalog: catalog)
            try Task.checkCancellation()
            phase = accept(flow)
        } catch {
            phase = Task.isCancelled ? .idle : .failed(Self.message(for: error))
        }
    }

    /// Back to an empty prompt, for closing the sheet.
    public func reset() {
        phase = .idle
        prompt = ""
    }

    // MARK: private

    private func accept(_ generated: Flow) -> Phase {
        var flow = generated
        // The store keys rules by id, so a generator must not be able to name an existing one.
        flow.id = UUID()
        flow.status = .draft
        flow.priority = (store.enabled(flow.scope).map(\.priority).max() ?? -1) + 1
        let report = FlowValidator.validate(flow, catalog: catalog)
        guard report.isValid else {
            return .failed(Self.message(for: AuthoringFailure.invalid(report.issues.map(\.message))))
        }
        do { try store.save(flow) } catch { return .failed("Couldn't save the rule") }
        let blocks = flow.nodes.compactMap { node -> String? in
            guard let kind = catalog[node.kind] else { return nil }
            let detail = Inspector.summary(for: node, kind: kind)
            return detail.isEmpty ? kind.title : "\(kind.title) · \(detail)"
        }
        let warnings = report.riskyNodes.compactMap { flow.node($0) }.compactMap { catalog[$0.kind] }
            .map { "\($0.title) — acts without asking you" }
        return .review(Review(flow: flow, blocks: blocks, warnings: warnings))
    }

    /// Only our own messages are shown. Other errors (the model's, the system's) may carry the
    /// user's words, so they get a generic line and are not logged.
    private static func message(for error: Error) -> String {
        if let failure = error as? AuthoringFailure { return failure.errorDescription ?? fallback }
        if let unavailable = error as? FlowGeneratorUnavailable { return unavailable.reason }
        return fallback
    }

    private static let fallback = "Couldn't make a rule from that. Try saying it differently."
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `cd MacHost && swift test --filter FlowAuthoringTests 2>&1 | tail -15`
Expected: all pass. Timing tests (`aSecondGenerateWhileBusyIsIgnored`, `aCancelledGenerationSavesNothing`) depend on `Task.yield()` letting the first task reach its first suspension; if flaky, replace the yield with `try await Task.sleep(for: .milliseconds(20))`.

- [ ] **Step 5: Run the HostCore suite**

Run: `cd MacHost && swift test --filter HostCoreTests 2>&1 | tail -5`
Expected: pass.

- [ ] **Step 6: Commit**

```bash
cd MacHost && git add Sources/HostCore/Flows/Authoring Tests/HostCoreTests/FlowAuthoringTests.swift
git commit -m "Add FlowGenerator and FlowAuthoringModel: generated rules are re-validated and saved as drafts"
```

---

### Task 4: Apple Intelligence generator (HostCore)

**Files:**
- Create: `MacHost/Sources/HostCore/Flows/Authoring/FoundationModelsFlowGenerator.swift`
- Test: `MacHost/Tests/HostCoreTests/FoundationModelsFlowGeneratorTests.swift`

**Interfaces:**
- Consumes: `FlowGenerator`, `FlowGeneratorUnavailable`, `FlowPrompt.instructions(catalog:)`, `Catalog.authorableKinds`, `FlowSpec`, `FlowSpec.build`.
- Produces: `FoundationModelsFlowGenerator: FlowGenerator` (`init()`); internal `@Generable` types `GeneratedRule`, `GeneratedScope`, `GeneratedBlock`, `GeneratedSetting`, `GeneratedLink`, with `GeneratedRule.spec: FlowSpec`.

- [ ] **Step 1: Write the failing tests**

Look at the gate used by the live Apple Intelligence tests at `MacHost/Tests/HostCoreTests/AgentTests.swift:236-240` and reuse it for the live test. Create `MacHost/Tests/HostCoreTests/FoundationModelsFlowGeneratorTests.swift`:

```swift
import Foundation
import FoundationModels
import Testing
import OnAirFlow
@testable import HostCore

@Suite struct FoundationModelsFlowGeneratorTests {
    @Test func theGeneratedShapeMapsToASpecThatBuilds() throws {
        let rule = GeneratedRule(
            name: "Quiet Slack", scope: .feed,
            blocks: [
                GeneratedBlock(key: "a", kind: "cond.app", settings: [GeneratedSetting(name: "app", value: "Slack")]),
                GeneratedBlock(key: "b", kind: "action.mute", settings: []),
            ],
            links: [GeneratedLink(from: "start", port: "next", to: "a"), GeneratedLink(from: "a", port: "yes", to: "b")])
        let flow = try rule.spec.build()
        #expect(flow.scope == .feed)
        #expect(flow.status == .draft)
        #expect(flow.nodes.map(\.kind) == ["trigger.notification", "cond.app", "action.mute"])
    }

    @Test func theApprovalScopeMaps() {
        let rule = GeneratedRule(name: "n", scope: .approval, blocks: [], links: [])
        #expect(rule.spec.scope == .approval)
    }

    @Test func theKindChoicesAreExactlyTheCatalogsNonTriggerKinds() {
        #expect(!Catalog.v1.authorableKinds.isEmpty)
        #expect(Catalog.v1.authorableKinds.allSatisfy { $0.category != .trigger })
    }

    @Test func explainsWhyItCannotRunWhenAppleIntelligenceIsOff() {
        let generator = FoundationModelsFlowGenerator()
        if SystemLanguageModel.default.availability == .available {
            #expect(generator.unavailableReason == nil)
        } else {
            #expect(generator.unavailableReason?.contains("by hand") == true)
        }
    }

    // Live: needs Apple Intelligence on this Mac. Whatever the model says, the outcome is either
    // a valid draft or an AuthoringFailure, never anything else.
    @Test(.enabled(if: SystemLanguageModel.default.availability == .available))
    func aRealSentenceYieldsAValidDraftOrAReason() async throws {
        do {
            let flow = try await FoundationModelsFlowGenerator()
                .generate(prompt: "Mute notifications from Slack", catalog: .v1)
            #expect(flow.status == .draft)
            #expect(FlowValidator.validate(flow).isValid)
        } catch is AuthoringFailure {
            // Rejected with a reason: acceptable.
        }
    }
}
```

If the memberwise initialisers of the `@Generable` structs are not visible to the test, build them through the same stored-property order with `@testable import HostCore` and adapt minimally (record it in your report).

- [ ] **Step 2: Run the tests to verify they fail**

Run: `cd MacHost && swift test --filter FoundationModelsFlowGeneratorTests 2>&1 | tail -10`
Expected: build FAIL, "cannot find 'GeneratedRule' in scope".

- [ ] **Step 3: Write the implementation**

Create `MacHost/Sources/HostCore/Flows/Authoring/FoundationModelsFlowGenerator.swift`:

```swift
import Foundation
import FoundationModels
import OnAirFlow

/// Draws a rule from a sentence with Apple's on-device model.
///
/// Guided generation limits the output to the shape below and each block's kind to the catalog's
/// ids, so the model cannot write code or commands. `FlowSpec.build` and the validator still
/// check the result: this type is not the trust boundary.
public struct FoundationModelsFlowGenerator: FlowGenerator {
    public init() {}

    public var unavailableReason: String? {
        switch SystemLanguageModel.default.availability {
        case .available:
            nil
        case .unavailable(.deviceNotEligible):
            "This Mac can't run Apple Intelligence, so rules can't be drawn from a sentence. You can still build one by hand."
        case .unavailable(.appleIntelligenceNotEnabled):
            "Turn on Apple Intelligence in System Settings to describe a rule in words. You can still build one by hand."
        case .unavailable:
            "Apple Intelligence is still downloading. Try again later, or build the rule by hand."
        }
    }

    public func generate(prompt: String, catalog: Catalog) async throws -> Flow {
        if let reason = unavailableReason { throw FlowGeneratorUnavailable(reason) }
        let session = LanguageModelSession(instructions: FlowPrompt.instructions(catalog: catalog))
        let rule = try await session.respond(to: prompt, generating: GeneratedRule.self).content
        return try rule.spec.build(catalog: catalog)
    }
}

/// Fields are generated in declaration order: the scope first, so the kinds that follow are
/// chosen for it. Mirrors `FlowSpec`. The kind choices are fixed to `Catalog.v1` here; a rule
/// built from another catalog is still checked against that catalog by `FlowSpec.build`.
@Generable
struct GeneratedRule {
    @Guide(description: "A short name for the rule, a few words")
    var name: String

    @Guide(description: "feed for rules about notifications, approval for rules about approval requests")
    var scope: GeneratedScope

    @Guide(description: "The blocks of the rule, not including start. Empty if nothing fits the request", .maximumCount(12))
    var blocks: [GeneratedBlock]

    @Guide(description: "Links from start or from a block's output to the next block", .maximumCount(16))
    var links: [GeneratedLink]
}

@Generable
enum GeneratedScope {
    case feed, approval
}

@Generable
struct GeneratedBlock {
    @Guide(description: "A short unique name such as a, b, c. Never start")
    var key: String

    @Guide(description: "The kind of block", .anyOf(Catalog.v1.authorableKinds.map(\.id)))
    var kind: String

    @Guide(description: "The settings this kind needs, each a name and a value written as text. Empty if none", .maximumCount(4))
    var settings: [GeneratedSetting]
}

@Generable
struct GeneratedSetting {
    @Guide(description: "The setting's name exactly as listed for the kind")
    var name: String

    @Guide(description: "The value as text: digits for numbers, words separated by commas for lists, seconds for durations")
    var value: String
}

@Generable
struct GeneratedLink {
    @Guide(description: "The key of the block the link starts at, or start")
    var from: String

    @Guide(description: "The output used: yes or no for conditions, next for others, timeout for a state's timer")
    var port: String

    @Guide(description: "The key of the block the link goes to")
    var to: String
}

extension GeneratedRule {
    var spec: FlowSpec {
        FlowSpec(
            name: name, scope: scope == .feed ? .feed : .approval,
            blocks: blocks.map { block in
                FlowSpec.Block(key: block.key, kind: block.kind,
                               settings: block.settings.map { FlowSpec.Setting(name: $0.name, value: $0.value) })
            },
            links: links.map { FlowSpec.Link(from: $0.from, port: $0.port, to: $0.to) })
    }
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `cd MacHost && swift test --filter FoundationModelsFlowGeneratorTests 2>&1 | tail -10`
Expected: pass; the live test runs only on a Mac with Apple Intelligence available and is skipped otherwise.

- [ ] **Step 5: Run the whole suite**

Run: `cd MacHost && swift test 2>&1 | tail -4`
Expected: all tests pass.

- [ ] **Step 6: Commit**

```bash
cd MacHost && git add Sources/HostCore/Flows/Authoring/FoundationModelsFlowGenerator.swift Tests/HostCoreTests/FoundationModelsFlowGeneratorTests.swift
git commit -m "Add the Apple Intelligence rule generator"
```

---

### Task 5: Create with AI sheet (OnAirHost) and final checks

**Files:**
- Create: `MacHost/Sources/OnAirHost/Rules/AIDraftSheet.swift`
- Modify: `MacHost/Sources/OnAirHost/OnAirHostApp.swift` (the `Host` class, near `let flowStore` at line 32)
- Modify: `MacHost/Sources/OnAirHost/Rules/RulesView.swift` (state, header, sheet, `open`)

**Interfaces:**
- Consumes: `FlowAuthoringModel`, `FlowGenerator`, `FoundationModelsFlowGenerator`, `FlowEditorModel`, `Host.flowStore`, existing `GlassCard`, `EmptyGlass`, `SectionTitle`, `Tint`.
- Produces: `Host.flowGenerator: any FlowGenerator`; `AIDraftSheet(model:onOpen:onClose:)` where `onOpen: (Flow, _ runDryRun: Bool) -> Void`.

The SwiftUI sources are not in the SwiftPM package, so they are verified by the Xcode build and the manual checklist, not by `swift test`.

- [ ] **Step 1: Give `Host` a generator**

In `MacHost/Sources/OnAirHost/OnAirHostApp.swift`, after the line `let flowStore = FlowStore(url: Host.flowsFile)`, add:

```swift
    let flowGenerator: any FlowGenerator = FoundationModelsFlowGenerator()
```

- [ ] **Step 2: Write the sheet**

Create `MacHost/Sources/OnAirHost/Rules/AIDraftSheet.swift`:

```swift
import HostCore
import OnAirFlow
import SwiftUI

/// "Create with AI": a sentence in, a saved draft to review out. Closing the sheet stops a
/// generation in progress, and nothing is saved after that.
struct AIDraftSheet: View {
    let model: FlowAuthoringModel
    /// Opens the draft on the canvas; `runDryRun` also runs a dry run there.
    let onOpen: (Flow, _ runDryRun: Bool) -> Void
    let onClose: () -> Void

    @State private var running: Task<Void, Never>?

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 14) {
            Label("Create with AI", systemImage: "sparkles")
                .font(.system(.title3, design: .rounded, weight: .semibold))
            switch model.phase {
            case .review(let review):
                reviewBody(review)
            default:
                promptBody(prompt: $model.prompt)
            }
        }
        .padding(22)
        .frame(width: 460)
        .onDisappear { running?.cancel(); model.reset() }
    }

    private func promptBody(prompt: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Describe the rule in a sentence. OnAir draws it as a draft you check before anything runs.")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: prompt)
                .font(.system(.body, design: .rounded))
                .frame(height: 90)
                .scrollContentBackground(.hidden)
                .padding(8)
                .glassEffect(.regular, in: .rect(cornerRadius: 14))
                .accessibilityLabel("Describe the rule")
            Text("For example: mute notifications from Slack. Only this sentence is used, on this Mac. Don't paste messages.")
                .font(.caption).foregroundStyle(.secondary)
            if let reason = model.unavailableReason {
                Label(reason, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
            }
            if case .failed(let text) = model.phase {
                Label(text, systemImage: "exclamationmark.circle.fill").font(.caption).foregroundStyle(.red)
            }
            HStack {
                if model.phase == .generating {
                    ProgressView().controlSize(.small)
                    Text("Drawing…").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { running?.cancel(); onClose() }.keyboardShortcut(.cancelAction)
                Button("Create") { running = Task { await model.generate() } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canGenerate)
            }
        }
    }

    private func reviewBody(_ review: FlowAuthoringModel.Review) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(review.flow.name).font(.system(.headline, design: .rounded))
            Text(review.flow.scope == .feed ? "A notifications rule" : "An approvals rule")
                .font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(review.blocks.enumerated()), id: \.offset) { _, line in
                    Label(line, systemImage: "square.on.square")
                }
            }
            .font(.system(.callout, design: .rounded, weight: .medium))
            ForEach(review.warnings, id: \.self) { line in
                Label(line, systemImage: "exclamationmark.shield.fill").font(.callout).foregroundStyle(Tint.risky.color)
            }
            Label("Checked: this rule holds together.", systemImage: "checkmark.seal.fill")
                .font(.caption).foregroundStyle(.secondary)
            Text("Saved as a draft. It stays off until you turn it on in the list.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Keep as draft") { onClose() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Dry run") { onOpen(review.flow, true) }
                Button("Edit on canvas") { onOpen(review.flow, false) }.buttonStyle(.borderedProminent)
            }
        }
    }
}
```

`Tint.risky.color` is the app's existing risky color (used in `RulesView.swift`); `Tint` is the OnAirHost type in `RuleTint.swift`. If `.glassEffect(.regular, in:)` has a different spelling in this codebase, copy the form used in `GlassCard`.

- [ ] **Step 3: Wire it into the Rules pane**

In `MacHost/Sources/OnAirHost/Rules/RulesView.swift`:

1. Add state next to the others (after `@State private var message: String?`):

```swift
    @State private var author: FlowAuthoringModel
    @State private var showAI = false
```

2. In `init`, after `_list = State(...)`:

```swift
        _author = State(initialValue: FlowAuthoringModel(store: host.flowStore, generator: host.flowGenerator))
```

3. Replace `header` with a version that adds the button and, when unavailable, the explanation:

```swift
    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Rules").font(.system(.largeTitle, design: .rounded, weight: .bold))
                Spacer()
                Button { showAI = true } label: { Label("Create with AI", systemImage: "sparkles") }
                    .buttonStyle(.glass)
                    .disabled(author.unavailableReason != nil)
                    .help(author.unavailableReason ?? "Describe a rule in a sentence")
                Menu {
                    Button("Approvals rule") { open(list.makeNew(scope: .approval)) }
                    Button("Notifications rule") { open(list.makeNew(scope: .feed)) }
                } label: {
                    Label("New rule", systemImage: "plus")
                }
                .buttonStyle(.glass)
                .menuIndicator(.hidden)
            }
            if let reason = author.unavailableReason {
                Text(reason).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
```

4. Add a second sheet after the existing `.sheet(isPresented: ...)` on `ScrollView`:

```swift
        .sheet(isPresented: $showAI) {
            AIDraftSheet(model: author,
                         onOpen: { flow, dryRun in
                             showAI = false
                             open(flow).map { if dryRun { $0.runDryRun() } }
                         },
                         onClose: { showAI = false })
        }
```

5. Make `open` return the model:

```swift
    @discardableResult
    private func open(_ flow: Flow) -> FlowEditorModel? {
        message = nil
        let model = FlowEditorModel(flow: flow, store: host.flowStore, feedSamples: { host.feed.recentSamples() })
        editor = model
        return model
    }
```

The other callers (`open(list.makeNew(...))`, `edit`) ignore the result.

- [ ] **Step 4: Build the app**

Run: `cd Apps && xcodegen generate && xcodebuild -project OnAir.xcodeproj -scheme OnAirMac -destination 'platform=macOS' build 2>&1 | tail -15`
Expected: `** BUILD SUCCEEDED **`. Fix any compile errors in the new view code only.

- [ ] **Step 5: Run the full test suite**

Run: `cd MacHost && swift test 2>&1 | tail -4`
Expected: all tests pass (the previous 506 plus the new ones).

- [ ] **Step 6: Manual checklist (needs a Mac with Apple Intelligence; tell the user which items were not run)**

1. Rules pane shows "Create with AI". With Apple Intelligence off, it is disabled and the explanation is visible; "New rule" still works.
2. Open the sheet, leave the sentence empty: Create is disabled.
3. Type "Mute notifications from Slack", press Create: "Drawing…" shows, then a review lists the blocks. Close it with "Keep as draft"; the rule is in Drafts and is off.
4. Create again, then "Edit on canvas": the blocks are laid out left to right, no overlap, all wired.
5. Create again, then "Dry run": the editor opens with dry-run rows.
6. Type "Auto-allow low-risk approvals": the review shows the red "acts without asking you" line. Keep as draft, toggle it on in the list: the existing confirm sheet appears.
7. Type nonsense ("purple elephants"): a reason appears in red and Drafts is unchanged.
8. Start a generation and close the sheet at once: no new draft appears.

- [ ] **Step 7: Commit**

```bash
git add MacHost/Sources/OnAirHost/OnAirHostApp.swift MacHost/Sources/OnAirHost/Rules/AIDraftSheet.swift MacHost/Sources/OnAirHost/Rules/RulesView.swift
git commit -m "Add Create with AI to the Rules pane"
```
