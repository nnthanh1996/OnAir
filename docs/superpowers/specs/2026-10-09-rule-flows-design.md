# OnAir rule flows: design

Date: 2026-10-09
Status: draft, awaiting review

## Purpose

You configure how the Mac host treats notifications and approvals by drawing a flow on a canvas, in the style of a Jira workflow: nodes for triggers, conditions, states and actions, joined by arrows. You can also describe a flow in words and have Apple Intelligence draw it for you. Nothing runs until you review it and enable it on the Mac.

Design mockups are in Brilliant, canvas "OnAir — Flight UI redesign": "Rules · Editor", "Rules · List", "Rules · AI draft" and "Rules · Framework".

### Decisions already made

- **One engine, two uses.** The same engine runs stateless pipelines (event → conditions → actions) and stateful flows (an item moves between states, as in a Jira workflow, including an "any state" transition).
- **v1 scope.** Notification feed rules, approval rules, and Mac actions. Device and presence events are not in v1.
- **Data-driven node graph.** A flow is Codable JSON built from a registry of typed node kinds. One pure engine runs it. The canvas and the AI edit the same JSON. New capabilities arrive as new node kinds, with no change to the engine or the editor.
- **Trust model: draft, preview, then you enable.** New and AI-made flows are always drafts. A flow with risky nodes is enabled only after an explicit confirm on the Mac itself, never from the watch.
- **Fail closed.** If no flow matches, or anything errors, existing behavior applies: approvals ask on the watch, feed items go through the ranking model.

### Non-goals (v1)

- Device, presence, calendar or time-based triggers.
- Arbitrary code, shell commands or scripting in nodes.
- A local-LLM backend for authoring (the generator sits behind a protocol so one can be added).
- Editing flows from the watch or iPhone.
- Sharing or importing flows between Macs.

## Architecture

New SwiftPM library `OnAirFlow` inside `MacHost` (no UI, no AppKit, no Foundation Models import in the core). It depends on nothing in `HostCore`; `HostCore` depends on it. The canvas lives in `OnAirHost`.

```
Flow JSON ──▶ Validator ──▶ Engine ──▶ Capability protocols ──▶ FeedEngine / SessionRouter / Mac actions
   ▲                                                  
Canvas UI ──┘      AI authoring ──▶ Validator ──▶ disabled draft
```

### Model

```swift
struct Flow: Codable, Identifiable {
    var id: UUID
    var name: String
    var status: Status            // .draft | .enabled
    var scope: Scope              // .feed | .approval
    var priority: Int             // lower runs first
    var nodes: [Node]
    var edges: [Edge]
    var schemaVersion: Int
}
struct Node: Codable, Identifiable {
    var id: UUID
    var kind: String              // registry key, e.g. "cond.risk"
    var params: [String: Param]   // typed values, validated against the kind's schema
    var position: CGPointCodable  // canvas only; the engine ignores it
}
struct Edge: Codable { var from: UUID; var port: String; var to: UUID }
```

- `Param` is a closed enum: `string`, `int`, `bool`, `enum(String)`, `stringList`, `duration`. No nested or free-form values.
- State nodes carry `name` and an optional `after` duration for timed transitions. An edge out of a state node may carry a guard (a condition kind plus params). An edge whose source is the special node `any` applies from every state (the "All" badge in the Jira diagram).
- Unknown `kind`, unknown param or wrong param type makes the flow invalid, not crash. Unknown `schemaVersion` is kept on disk untouched and the flow is shown as unsupported.

### Registry

A `NodeKind` declares: `id`, `category` (`trigger | condition | state | action`), `scopes` it may appear in, a params schema (name, type, allowed values, default), output ports (for example `yes`/`no`, or a single `next`), and a `risk` level (`safe | risky`). The schema drives three things from one source: the inspector form, the validator, and the AI's JSON schema.

v1 kinds:

| Category | Kinds |
|---|---|
| Trigger | `trigger.notification`, `trigger.approval` |
| Condition | app or sender, urgency, risk level, time window, device role, keyword (evaluated on the Mac only) |
| State | `state` (named, optional timeout), `any` |
| Action (safe) | set urgency, pin, mute, route to watch or iPhone, ask on watch |
| Action (risky) | auto-allow, auto-deny, Mac action (from the existing action allowlist) |

Registering a kind is one value in one file; the engine, validator and inspector pick it up unchanged.

### Engine

`Engine.run(flow, event, state) -> Outcome` is a pure function.

- `event` is a small value: scope, plus the fields conditions read (app, sender hash, urgency, risk, time, device role). Notification text is passed only to the keyword condition and is never stored or logged.
- `state` is the item's current state node (nil for stateless runs).
- `Outcome` holds the actions to perform, the new state, and a trace (the nodes visited and which ports were taken) used by dry run.
- Execution walks from the trigger along edges, evaluating conditions to pick ports. A run is bounded by a step limit as a second guard against loops.
- Side effects go only through capability protocols: `FeedControl`, `ApprovalControl`, `MacActions`. The engine never touches them directly; the caller applies the `Outcome` through them. Tests use fakes.

### Validator

Runs on save, on enable, and on AI output. It rejects:

- unknown kinds, params or ports; a required param missing;
- nodes unreachable from the trigger;
- cycles in stateless flows (stateful flows may loop between states);
- a node whose kind is not allowed in the flow's scope;
- an edge whose port the source kind does not declare.

It also returns a list of risky nodes, which the enable step uses.

### Integration (fail closed)

- **Feed.** In `FeedEngine`, enabled feed flows run before the ranking model, in priority order. The first flow that produces actions wins; its actions are applied and the model result is combined as the existing code does for pinned or muted items. No match: unchanged ranking.
- **Approvals.** In the approval path (`SessionRouter` / `PromptHub`), enabled approval flows run in priority order. First match wins. No match: ask on the watch, as today.
- **Errors.** Any validation or engine error is logged to `ProblemLog` (kind and flow id only) and the system behaves as if no flow matched.
- **Risk interplay.** `RolePolicy` and the existing risk rules still apply after a flow: a flow cannot auto-allow something whose risk the policy forbids auto-approving; it falls through to asking.

### Persistence

- `flows.json` in the host's data directory, written through `PrivateFile` (mode 0600), same pattern as `devices.json`.
- A corrupt file starts the host with no flows and is moved aside with `PrivateFile.quarantine`, as for `devices.json`.
- Per-item state (stateful flows) lives in a separate 0600 file keyed by a hash of the item id. It stores the flow id, state node id and entry time. It never stores notification text or sender keys.
- Items that leave the feed or finish a flow are removed from state; entries older than a fixed age are purged on load.

### Canvas UI (`OnAirHost`)

Matches "Rules · Editor" and "Rules · List".

- A "Rules" item in the sidebar opens the list: enabled flows in priority order, then drafts, with "New flow" and "Create with AI".
- Editor: glass palette (categories color-coded: trigger dark blue, condition amber, state blue, action green, risky red), a canvas where nodes drag and ports connect by dragging, and an inspector generated from the selected node's params schema. An "any" badge marks the all-states transition.
- **Dry run.** Replays recent in-memory events (not read from the notification database) through the flow and highlights the trace on the canvas. It performs no actions.
- **Enable.** A flow with risky nodes shows what it can do and requires a confirm button on the Mac. The enable control exists only in the Mac UI; no protocol message from the watch or iPhone can enable or edit a flow.
- Editing an enabled flow returns it to draft until re-enabled.

### AI authoring

Matches "Rules · AI draft".

- `FlowGenerator` protocol: `generate(prompt: String, catalog: Catalog) async throws -> Flow`. v1 implementation uses Foundation Models with guided generation constrained to the registry catalog (kinds, params, ports). The model can only choose from the catalog; there is no code or shell output.
- The prompt contains the catalog and the user's sentence only. No notification content, sender names or approval details are sent.
- The result goes through the same validator. Invalid output is rejected with the reason shown; the user can edit the prompt.
- A valid result is saved as a **disabled draft** and opened in the review sheet showing the generated nodes, risky-node warnings and validator result, with Edit on canvas, Dry run, and Save as draft.
- When Apple Intelligence is unavailable the "Create with AI" button is disabled with an explanation; manual editing is unaffected.

## Error handling

| Case | Behavior |
|---|---|
| `flows.json` corrupt | Host starts with no flows; file moved aside; message in the menu-bar problem log |
| Flow fails validation | Cannot be enabled; errors shown on the offending nodes |
| Engine error or step limit hit | Treated as no match for that event; logged without content |
| AI output invalid | Rejected with reason; nothing saved |
| Apple Intelligence unavailable | AI button disabled; manual path unchanged |
| Flow edited while enabled | Becomes draft; previously enabled behavior stops until re-enabled |

## Privacy and safety

- Notification text and sender keys are never written to `flows.json`, the state file, the trace or logs. Traces store node ids and ports only.
- Dry run uses events already held in memory; it never reads the system notification database.
- Only the Mac UI can create, edit or enable flows.
- Risky nodes always require the Mac-side confirm, including for AI-made flows.

## Testing

- **Engine:** table tests per node kind; ports taken for yes/no; state transitions including timed and "any"; step limit; determinism (same input, same outcome).
- **Validator:** one test per rejection rule above, plus a valid complex flow.
- **Registry:** every kind's schema round-trips through the inspector description and the AI catalog.
- **Persistence:** round-trip; corrupt file quarantined; unknown `schemaVersion` preserved; state file never contains text (assert on the encoded bytes).
- **Integration:** fakes for `FeedControl`, `ApprovalControl`, `MacActions`. Feed flow runs before ranking; no match falls through; approval flow auto-allows a low-risk item; `RolePolicy` can veto; engine error falls through to ask on watch.
- **AI:** generator tested with a fake `FlowGenerator`: valid draft lands disabled; invalid output rejected; prompt string contains no event data.
- **UI:** view-model tests for connect, delete, enable-with-confirm and edit-returns-to-draft; the canvas itself is checked manually.
- Tests never read the real notification database or open System Settings.

## Delivery

Three plans, in order; each produces working, testable software.

1. **Engine, registry, persistence and integration.** `OnAirFlow` library, `flows.json`, state file, `FeedEngine` and `SessionRouter` hooks. Flows can be authored as JSON and run.
2. **Canvas UI.** List, editor, inspector, dry run, enable confirm.
3. **AI authoring.** `FlowGenerator`, Foundation Models implementation, review sheet.

## Open questions

None blocking. Later: a local-LLM generator, device and presence triggers, flow import/export.
