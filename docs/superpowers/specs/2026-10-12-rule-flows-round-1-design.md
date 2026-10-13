# OnAir rule flows: round 1 (working states, new conditions)

Date: 2026-10-12
Status: draft, awaiting review
Builds on: `2026-10-09-rule-flows-design.md`, `2026-10-12-link-based-editor-design.md`

## Purpose

A State is only a named waypoint today and does nothing, and the rule vocabulary is small. Round 1 makes states useful and adds the conditions that real approval and notification rules need:

- **Working states:** a State can hold notifications and release one digest, or run one behavior when an item arrives (mute, remember my answer, remind later, escalate).
- **New conditions:** Repeated, Command contains, Answered before.

Design: Brilliant canvas "OnAir — Flight UI redesign", frame "Rules · Round 1 (links + new kinds)". Where this spec differs from the mock, the spec wins (see Rulings).

Out of scope (later rounds): Project/folder, Mac state, Watch state, Weekday conditions; Digest as a standalone action; haptic/sound, quick replies, Run Shortcut; triggers "No answer in N minutes" and "Mac event"; a separate "Release" condition for holds.

## Finding that shapes the work

`Engine.advance` (the state timer, "Time passed") exists but **nothing in the host calls it**. A state's timer never fires at runtime today. Hold, remind and escalate all need timers, so this round adds the scheduler (below). It also makes the existing "Time passed" links work.

## Decision: the stored flow stays JSON, new fields are optional

A flow is still nodes and edges. Everything new is either a new catalog kind or an optional state parameter, so old flows open and run unchanged. A build that does not know a new kind fails validation and skips the flow (existing fail-closed rule).

## Catalog changes (`OnAirFlow/CatalogV1.swift`)

### State: one `behavior`

`KindID.state` gains optional params. They are mutually exclusive by construction: one `behavior` choice.

| Param | Type | Meaning |
|---|---|---|
| `behavior` | choice `none` (default), `hold`, `mute`, `remember`, `remindLater`, `escalate` | What happens when an item arrives |
| `delay` | duration, 1 min…24 h | Window for `remember`, wait for `remindLater` and `escalate` |
| `escalateTo` | choice `watch` (default), `iphone` | Where `escalate` repeats the alert |

Existing params stay: `name`, `after` (the timer; `timeout` port).

Scopes: `hold` and `mute` are feed only; `remember`, `remindLater`, `escalate` are approval only.

Behaviors:

- **hold:** the item is kept off the feed. When `after` passes, the state releases **one digest item** ("5 notifications from Mail, Slack") and then follows its `timeout` link if it has one, else the flow ends for those items. `after` is required.
- **mute:** the item is dropped, as the Mute action does today.
- **remember:** when you answer a prompt that entered this state, the host remembers your answer for `delay` (see Answer memory).
- **remindLater:** if the prompt is still unanswered after `delay`, it is shown on the watch again.
- **escalate:** if the prompt is still unanswered after `delay`, the alert is repeated on the watch (`watch`) or sent to the iPhone (`iphone`).

### New conditions (ports `yes`, `no`)

| Kind | Scope | Params | Matches when |
|---|---|---|---|
| `cond.repeated` | both | `count` int 2…20, `within` duration 1 min…24 h, `by` choice `app` / `sender` | this event and the earlier ones with the same app (or sender) inside `within` number at least `count` |
| `cond.command` | approval | `words` list | the command text contains any word (case-insensitive) |
| `cond.answered` | approval | `within` duration 1 min…120 min, `answer` choice `allow` / `deny` / `any` | a remembered answer of that kind exists for this app and command, younger than `within` |

`cond.answered` does not answer anything itself. A link after it carries the existing Auto-allow or Auto-deny action, so the risky-action confirm and the high-risk rule still apply.

`by sender` never matches approval events (they have no sender).

## Engine (`OnAirFlow`, still pure)

The engine gets read-only history, supplied by the caller:

```swift
public protocol FlowHistory: Sendable {
    /// Earlier events with the same key inside `window`, not counting the current one.
    func repeats(by: String, event: FlowEvent, within: TimeInterval) -> Int
    /// The remembered answer ("allow" / "deny") for this event inside `window`, if any.
    func answer(for event: FlowEvent, within: TimeInterval) -> String?
}
```

- `run(_:event:state:history:)` gains `history`, default empty (so every existing call and test compiles unchanged and behaves the same).
- `cond.repeated`: `history.repeats(...) + 1 >= count`.
- `cond.command`: matches on `event.command`, never on `title + body`. `FlowEvent` gains `command: String?`, set only for approvals, never stored, traced or logged (like `text`).
- `cond.answered`: `history.answer(...)` equals the param (any matches both).
- A state's `behavior` is **not** run by the engine. The engine only reports the state entered, as today. The host applies the behavior (below), which keeps the engine free of I/O and clocks.
- Validator: `hold` requires `after`; `remember`, `remindLater`, `escalate` require `delay`; behavior scope as listed above; ranges as listed above. Everything else is unchanged.

## Host (`HostCore`)

### History stores

- **RepeatCounter:** in memory only. A ring of (key hash, date) per app/sender, trimmed to 24 h. The key is `SHA256(salt + value)`; no names are kept. The host records each event **after** `decide`. A restart clears it (a count restarts at 1; documented, acceptable).
- **AnswerMemory:** persisted like `FlowStateStore` (owner-only file, salted-hash keys, entries expire). Key: `SHA256(salt + app + normalized command)`; value: `allow` or `deny`, and the expiry. It never stores the command. Only **your own watch answers** are recorded, never an auto-answer. A **high-risk** prompt's answer is never remembered.

`FlowHistory` is implemented over both stores in `HostCore`.

### FlowTimers (new, `@MainActor`)

One scheduler, no per-item `Timer`. It keeps the next due date over `FlowStateStore` entries (each already has `since`), and wakes once:

- state has `after` and `since + after` passed: `engine.advance(...)`, then apply the outcome (this is the missing caller);
- state behavior `remindLater` / `escalate`: if the prompt is still pending at `since + delay`, run the behavior once, then mark the entry done;
- the clock is injected, so tests do not sleep.

It re-arms when an entry is set or cleared and on wake from sleep.

### Applying behaviors

`FlowRunner.decide` already stores the state an item entered. After that, a small `StateBehavior` step (feed side in `FeedFlowStage`, approval side in `ApprovalFlowGate`) applies it:

- **hold:** `HeldItems` (in memory) takes the item; the feed does not show it. On release, one digest `RankedItem` is emitted with counts and app names only, no titles or bodies. Held items are released at once, as a digest, on app quit, when the flow is disabled or edited, or when the state is deleted, so a notification is never lost to a state change. A crash loses held items (stated, acceptable).
- **mute:** as `action.mute`.
- **remember:** the prompt is flagged; its answer is recorded in AnswerMemory when you answer on the watch.
- **remindLater / escalate:** `PromptHub` gets `realert(id)`, which re-delivers a pending prompt on the watch (same path the watch uses to resync) with a stronger haptic for `escalate`. `iphone` needs push to be configured; until it is, the option is disabled in the editor (see Editor) and, if a flow carries it anyway, the host repeats on the watch and logs it. It never silently drops the alert.
- A prompt that is answered, expired or closed clears its entry, so no reminder fires for it.

### Trust and safety

- Nothing in this round answers a prompt by itself. Only Auto-allow / Auto-deny do, as before, and they keep the risky confirm and the never-auto-allow-high-risk rule.
- `cond.answered` can only reuse an answer **you gave** and only inside a window you set (max 2 h).
- New params are validated by `FlowSpec.build` and re-validated by `FlowAuthoringModel.accept`; `FlowStore.save` still forces draft; only the Mac UI enables flows. AI authoring may emit the new kinds and params (the generator schema and prompt list them) but cannot enable anything.
- No new data leaves the Mac. Digest and counters hold no message text.

## Editor (glass UI)

All new surfaces use the existing sky-glass language (`skyGlass`, `.glass`), not opaque fills.

- **State cards on the canvas:** glass, tinted by category; a one-line summary of the behavior ("Hold 15 min, then one summary", "Escalate after 5 min"). A small **glass capsule badge** at the top right: `HOLD`, `MUTE`, `REMEMBER`, `REMIND`, `ESCALATE`. The selected state gets the accent ring and soft glow already used for selection.
- **Inspector for a state** (right panel, `skyGlass`, shown when a state is selected): name; **"When an item arrives"** as a glass menu (Nothing, Hold and summarize, Mute, Remember my answer, Remind later, Escalate) showing only behaviors valid for the flow's scope; fields for the chosen behavior (timer, delay, "Send to": Watch / iPhone, with iPhone disabled and captioned "Needs push setup" until push is configured); a one-line explanation under the control. The Delete button stays red glass.
- **Picker popover:** glass material. Conditions list gains Repeated, Command contains (approval flows only) and Answered before (approval only), each with a glass `NEW` capsule for one release. Choosing one shows its fields in the same popover: Repeated ("3 times in 10 min by app/sender"), Command contains (a word list field), Answered before ("within 10 min", answer allow/deny/any).
- **Link chips** show the rule in glass pills ("IF Repeated · 3 in 10 min", "IF Command contains 'rm'", "IF Answered before · 10 min").
- **Dry run:** a hold state shows "Held; digest in 15 min" in the trace; remind/escalate show "Would remind after 5 min". Dry run never starts a timer.
- Accessibility: every glass control keeps a text label and a contrast-safe foreground; behaviors are not conveyed by color alone (the capsule has text).

### Rulings (differences from the mock)

1. **One `behavior` instead of separate Hold and On enter menus.** The two cannot be combined, so one control removes invalid states.
2. **"Auto-answered" is not a special state.** The reuse happens through `Answered before` → Auto-allow/Auto-deny on the link, so the risky confirm applies.
3. **Remember / Remind / Escalate live on the state**, not as link actions (they need a timer, and a state already has one).
4. **Hold releases only on its timer.** A separate "Release" condition is a later round.
5. **iPhone escalation is listed but disabled until push is set up.** Push setup (APNs key) is parked and is not done in this round.
6. **"Command" is the approval's body, else its title.** `Prompt` has no separate command field; the hook that creates the prompt puts the command in the body. If a dedicated field appears later, `FlowEvent.command` takes it without a flow change.

## Testing

- **Catalog and validator:** new kinds and params present; ranges; `hold` without `after` rejected; `remember` without `delay` rejected; feed-only and approval-only behaviors rejected in the wrong scope; old flows still valid.
- **Engine:** Repeated at the boundary (count 3: matches on the third); Command contains hits the command and not the title; Answered before with allow, deny, any, expired and absent; empty history behaves as before; the existing table tests pass unchanged.
- **Stores:** RepeatCounter windows and trim; AnswerMemory expiry, no raw command on disk, high-risk answer not remembered, auto-answers not remembered.
- **FlowTimers** (injected clock): the state timer now fires `advance`; remind fires once and only while pending; an answered prompt cancels it; wake from sleep catches up.
- **Behaviors:** hold collects and releases one digest with counts only; release on quit, edit, disable and state delete; mute drops; escalate to `iphone` falls back to the watch with a log line.
- **Authoring:** `FlowSpec` accepts and rejects the new params; the AI prompt lists them.
- **Editor model:** setting a behavior, picker fields for the new conditions, dry-run trace text.
- **UI (manual, running app):** glass look of cards, badges, inspector and picker in light and dark; the behavior menu hides invalid options; a hold digest appears after its timer; a reminder returns to the watch.

## Delivery

One plan, four tasks in order:

1. Catalog, validator, `FlowHistory`, engine conditions and `FlowEvent.command`, with tests.
2. History stores (RepeatCounter, AnswerMemory) and `FlowTimers`, with tests.
3. Behaviors: hold and digest, mute, remember, remind, escalate, `PromptHub.realert`, with tests.
4. Editor: state inspector, picker fields, glass styling, dry-run text, authoring schema and prompt, then the manual check.
