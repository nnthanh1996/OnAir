# Rule flows, round 3: Mac state and Watch state conditions

Status: draft for review. Follows `2026-10-13-rule-flows-round-2-design.md` (merged).

## Goal

Let a rule react to where the user is: "when my Mac is locked or idle, send the approval to the watch", "when the watch is away, keep notifications in the feed". Two new conditions, **Mac is** and **Watch is**. No new triggers, actions or timers.

Out of scope: Project/folder (approvals carry no working directory; needs hook, CLI and prompt changes, so its own round), Focus status (permission prompt, unreliable API), "watch is worn", any new action or trigger.

## Behavior

| Kind | Scope | Params | Ports |
|---|---|---|---|
| `cond.mac` "Mac is" | both | `state`: choice `active` / `idle` / `locked` (required); `minutes`: int 1…120, default 5, optional | `yes`, `no` |
| `cond.watch` "Watch is" | both | `state`: choice `connected` / `away` (required) | `yes`, `no` |

`cond.mac`:

- `locked`: the login session reports the screen is locked.
- `idle`: not locked, and no keyboard or mouse input for at least `minutes`. A screensaver or sleeping display without a lock counts here (the session is not locked).
- `active`: not locked, and input within the last `minutes`.
- `minutes` is ignored for `locked`. An absent `minutes` means 5.

`cond.watch`:

- `connected`: at least one paired device with the watch role is online right now (any transport).
- `away`: none is.

Unknown state fails closed: if the host could not read the value (`nil` on the event), both conditions take `no`, whatever `state` is chosen. So "Mac is idle" never matches on a guess, and neither does "Watch is away".

### Back-compatibility

- Two new catalog kinds, no changed kinds. Old flows are untouched. `Catalog.newKindIDs` lists the two new ids (they carry the NEW capsule for one release).
- A build that does not know the kinds fails validation and skips the flow (existing rule).

## Layers

- **Event** (`Engine.swift`, `FlowEvent`): two optional fields, `mac: MacPresence?` and `watchConnected: Bool?`. `MacPresence` is a public enum in `OnAirFlow`: `.locked`, `.active(idleSeconds: Double)` (unlocked; seconds since the last input). The engine decides idle vs active from `minutes`. Defaults `nil`, so every existing call and test compiles and behaves as before. `FlowEvent` stays plain values; neither field is stored, traced or logged.
- **Catalog** (`CatalogV1.swift`): the two kinds above, with the existing choice and int param types.
- **Validator**: standard param validation covers the choices and the 1…120 range. No cross-param rule is needed.
- **Engine** (`Engine.swift`): `cond.mac`: `nil` -> no; `locked` -> `mac == .locked`; `active` -> `.active(s)` with `s < minutes*60`; `idle` -> `.active(s)` with `s >= minutes*60` (a locked Mac is neither active nor idle). `cond.watch`: `nil` -> no; `connected` -> `watchConnected == true`; `away` -> `== false`. Pure; no clock, no I/O.
- **Presentation** (`Presentation.swift`, `Inspector.summary`): captions "Mac locked", "Mac idle 5 min", "Mac active in last 5 min", "Watch connected", "Watch away". Link chips read "IF Mac locked" etc.
- **Authoring** (`FlowSpec.swift`, `FlowPrompt.swift`): both kinds buildable from authored settings (`state`, `minutes`); the prompt lists them. Bad values reuse `AuthoringFailure.badSetting`. AI authoring still cannot enable a flow.
- **Host** (`HostCore`):
  - `MacPresenceReader` (new, small): reads `CGSessionCopyCurrentDictionary()["CGSSessionScreenIsLocked"]` for the lock, and `CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any input)` for idle. Returns `nil` if the session dictionary is unavailable. The probe sits behind a protocol so tests inject a fake.
  - `FlowRunner.decide` and `FlowRunner.advance` fill `mac` and `watchConnected` on a local copy of the event, through an injected `presence` closure. The original event goes to `onEntered` and the repeat counter, so presence is never stored. Watch state comes from the router's connected map (`router.isConnected`) over devices with the watch role; if no router is wired, it is `nil`.
  - No caching: the state is read fresh at each decision (once per `decide`, and again when a timeout calls `advance`).
- **Dry run** (`DryRun.swift`, `DryRunPanel`): the sample event takes optional pretend values. `FlowEditorModel` gets `pretendMac: PretendMac?` (`.locked`, `.idle`, `.active`; mapped to an `idleSeconds` value that falls on the matching side of any `minutes`) and `pretendWatch: Bool?`, shown only when the flow has the matching condition, each with a "Use real" reset like the date picker. They are not edits (`isDirty` unchanged) and changing them re-runs the dry run. With nothing pretended the sample carries `nil`, so the rows read "unknown, takes No"; the footnote says so. (This is a deliberate difference from the real host, which fills real values.)
- **Editor** (glass, same style as the Time window form): the picker lists both kinds with the NEW capsule. `MacStateForm`: three glass segmented choices and a minutes stepper (hidden for Locked). `WatchStateForm`: two glass segmented choices. Caption line under each restates the rule in words.

## Edge cases and tests

Pinned by tests (OnAirFlowTests, HostCoreTests):

1. `cond.mac` locked / idle / active against `.locked`, `.active(0)`, `.active(299)`, `.active(300)`, `.active(301)` at 5 min; the 300 s boundary is idle.
2. `nil` mac takes `no` for every `state`. `locked` Mac is neither idle nor active.
3. `minutes` absent means 5; out-of-range (0, 121) and unknown `state` are `badParam`; missing `state` is `missingParam`.
4. `cond.watch` connected / away against true, false, nil (nil takes `no` for both).
5. Existing flows and events (no new fields) behave exactly as before.
6. Captions: each state, with and without minutes.
7. FlowSpec: `state: "idle", minutes: 10` builds; unknown state and `minutes: 500` throw `badSetting`; the prompt text lists both kinds.
8. `MacPresenceReader` with a fake probe: locked, active seconds, probe unavailable -> `nil`.
9. Stage/gate: events carry the injected mac and watch values; no router -> `watchConnected == nil`.
10. Dry run: pretending Locked flips a Locked rule to yes; nothing pretended takes `no`; pretend values are not edits and do not change the stored rule.

## Review focus

- Unknown (`nil`) must never match, including "Watch is away" and "Mac is idle".
- Boundary: exactly `minutes*60` seconds counts as idle, not active.
- The new `FlowEvent` fields must not leak into traces, logs or stored state.
- Old flows and the existing engine table tests must pass unchanged.
- A locked Mac must not match `idle` or `active`.

## Delivery

One plan, four tasks in order: (1) core: event fields, catalog, engine; (2) captions and authoring; (3) host: `MacPresenceReader` and the stage/gate wiring; (4) editor: forms, picker entries and dry-run pretend rows.
