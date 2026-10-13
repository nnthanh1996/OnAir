# OnAir and Siri: design

Date: 2026-10-04
Status: draft, awaiting review

## Purpose

Every OnAir app (watch, iPhone, Mac) works with Siri. You speak, Siri hands the words to OnAir, the Mac works out what you meant, and the apps do it: answer a question, report status, run an action on the Mac, or change something in the app itself.

Today only the watch has a Siri action (`AskMacIntent`). It sends the text to the Mac and says "Sent to your Mac". The Mac's answer never comes back to Siri.

### Decisions already made

- **Scope:** all four kinds of request:
  - ask about waiting questions;
  - hear status and activity;
  - ask the Mac to do things;
  - control the apps (switch theme, reconnect the watch, mark a feed item).
- **Safety is by risk:**
  - Low- and medium-risk actions are read back and confirmed by voice ("Approve?").
  - High-risk ones can't be approved by voice. Siri sends you to the watch (or to the Mac's Approvals pane).
  - A locked iPhone or Mac must be unlocked first.
- **One free-text action per app ("Ask OnAir").** The Mac interprets everything with the planner the user chose (Apple Intelligence or a local model).
- **OpenClaw is not a voice brain.** The "OpenClaw agent" choice is removed from the brain setting. The OpenClaw approvals bridge, where OpenClaw's exec approvals become Prompts, is unchanged.
- **App controls skip the "Approve?" step.** Switching theme, reconnecting the watch and marking a feed item are instant, reversible app settings.

### Non-goals

- Conversations that span several Siri requests. Each request stands alone.
- Answering questions from the iPhone. Questions still show only on the watch and the Mac.
- A "deny is always allowed" rule. Options carry no meaning OnAir can rely on, so a high-risk question is answered on the watch whatever the option.
- Changing the theme from the Mac. The Mac's sky is fixed (Cloudy).
- Live Activities, widgets or custom Siri vocabulary.
- Changing the 60-second expiry of agent Prompts.

## 1. Architecture

```
 "Hey Siri, ask OnAir …"
        │
 ┌──────┴───────┬──────────────┬──────────────┐
 Watch intent   iPhone intent  Mac intent      one thin "Ask OnAir" per app
 │  VoiceTurn   │  VoiceTurn   │ (in process, no network)
 └── .ask(id, text) over the existing session ──┐
                                                ▼
                                      VoiceDesk (HostCore)
                                      planner names actions; code resolves them
                         ┌──────────────┬───────────────┬──────────────┐
                      Question        Mac action      App control
                   (real state)     (Prompt in hub)   (directive)
                         └──── .answer(askId, VoiceReply) ─┘
                                        ▼
                    intent speaks · asks "Approve?" · applies directive
```

| Unit | Where | Does | Depends on |
|---|---|---|---|
| `AskOnAirIntent` | each app | Takes the request text, runs one voice turn, turns the reply into Siri dialog, applies directives | `VoiceTurn` (watch, iPhone) or `VoiceDesk` (Mac) |
| `VoiceTurn` | OnAirKit | The client side of one request: connect, send `.ask`, wait for `.answer`, send `.confirm`, wait for the final `.answer`, with time budgets | injected `send` and `connected` functions |
| `VoiceReply`, `DeviceDirective`, new messages | OnAirKit `Models.swift` | Wire types | — |
| `VoiceDesk` | HostCore | The one entry point on the Mac for a spoken request, from the router or the Mac intent. Plans, resolves arguments, applies the risk gate, posts Prompts, keeps per-ask bookkeeping | backend, `PromptHub`, `FeedEngine`, `AgentActivity`, `ActionRunner` |
| `VoiceSpeech` | HostCore | Pure functions that write the spoken sentences from real state | — |
| `VoiceMatch` | HostCore | Pure functions that match spoken words to an option, a feed item | — |

`VoiceDesk` replaces `Agent` (`Agent.swift` goes away). Voice has to reply between posting the Prompt and its answer, and `Agent.handle` waits for the answer before it returns. `VoiceDesk` keeps `Agent`'s rules:
- the approval title is built from the validated steps, not the model's wording;
- the Approve and Deny options are unchanged;
- `ActionRunner` runs the steps.

## 2. Protocol

New and changed messages in `Message` (OnAirKit):

| Message | Direction | Change |
|---|---|---|
| `.ask(id:text:)` | client → Mac | Now accepted from **watch and phone** sessions |
| `.confirm(askId: UUID, approve: Bool)` | client → Mac | **New.** Voice answer to a confirm reply |
| `.answer(askId: UUID, reply: VoiceReply)` | Mac → client | **New.** Sent only to the session that asked. Arrives once (question, control, refusal) or twice (confirm reply, then the outcome) |
| `.thinking(askId:)` | Mac → client | Unchanged |
| `.result(ok:message:)` | Mac → client | No longer sent for asks. Still echoes a `.choose` |

```swift
public struct VoiceReply: Codable, Sendable, Equatable {
    public enum Next: Codable, Sendable, Equatable {
        case done                              // speak `speech`, finish
        case confirm                           // speak `speech`, ask "Approve?", send .confirm
        case approveOnWatch(promptId: UUID?)   // high risk; the id goes to watches only
        case directive(DeviceDirective)        // the device does it and writes the words
    }
    public let speech: String                  // empty for .directive
    public let next: Next
}

public enum DeviceDirective: Codable, Sendable, Equatable {
    case setTheme(name: String)
    case reconnectWatch
}
```

**Router rules (`SessionRouter`):**
- `.ask`: watch or phone role, 1…500 characters, sends `.thinking` and passes the request to `VoiceDesk.ask(text, from: session)`.
- `.confirm`: watch or phone role, and the `askId` must belong to this device (`VoiceDesk` checks the caller's key, not the connection, so a link replaced during "Approve?" still counts). An unknown, expired or other device's `askId` gets `.answer(askId, "That request expired.")`, which the device can match, so it never assumes approval.
- `.choose`: still watch only. The phone never sees prompt IDs, and `VoiceDesk` answers a phone's voice answer with "Answer that on your watch." without touching the question.

**When no intent is waiting** (the in-app ask path, or an answer that arrives late):
- The watch shows `speech` as today's banner. A confirm reply is skipped, because its question is already on screen as a Prompt.
- The iPhone drops the answer.

## 3. Actions and voice safety

The model names one kind of action and repeats the words that matter. **Code matches those words against real state**, so feed titles, option labels and other private content never go into the model's prompt.

| `ActionID` | Kind | Argument (the user's words) | Siri |
|---|---|---|---|
| `readPending` | question | — | "2 questions waiting. First, from Claude Code: Run tests? Allow or Deny." / "Nothing is waiting." |
| `readStatus` | question | — | Activity ("Your Mac is working in Claude Code" / "Your Mac is idle"), then how many questions are waiting |
| `readFeed` | question | — | Up to 3 urgent or high items, newest first, then a count of the rest / "Nothing important in your feed." |
| `markImportant`, `markNotImportant` | control (Mac) | words from the item's title or app | Done: "Marked *Xcode build failed* important" |
| `setTheme` | control (directive) | theme name | The device switches and says so |
| `reconnectWatch` | control (directive) | — | The iPhone reconnects the watch link |
| `musicPlayPause`, `openApp` | Mac action, low | as today | Read back, "Approve?" |
| `runShortcut` | Mac action, medium | as today | Read back, "Approve?" |
| `answerPrompt` | answer, **the question's own risk** | option words ("allow", "the first one") | Low/medium: "Claude Code asks *Run tests?* Answer **Allow**?" · High: approve on the watch · None waiting: "Nothing is waiting." |

**Validation (`ProposalValidator`, extended):**
- `ActionSpec` gets a `kind`.
- A plan holds one kind only; a mixed plan fails with "Ask one thing at a time".
- Questions, controls and answers have exactly one step. Mac actions keep their limit of 3.
- Arguments follow the existing name rule (1–64 characters of letters, digits, spaces and a little punctuation) and are required where the table lists one.
- The model can still raise risk but not lower it.

**Resolution in code (`VoiceMatch`):**
- **Normalising:** lowercased, accents and punctuation removed, split into words.
- **Option for `answerPrompt`** (against the front Prompt, the one the watch shows first), first rule that applies:
  1. an exact label match;
  2. one label containing the words, or the words containing a label;
  3. an ordinal ("first", "second", "1");
  4. yes-words (yes, approve, allow, OK) → the option whose id or label is approve/allow, and no-words (no, deny, reject) → deny/reject.
  - Zero or several matches: Siri lists the options ("Allow once, Allow always or Deny?").
- **Feed item:** every spoken word appears in the item's title or app name.
  - Exactly one item: use it.
  - Several: "I found 3 items about Xcode. Say more of the title."
  - None: "I couldn't find that in your feed."
- **Theme name:** resolved on the device against its own library. Case-insensitive, then a unique partial match. Otherwise "I couldn't find a theme called …".

**Confirming by voice:**
- A Mac action or a low/medium `answerPrompt` posts a Prompt (or uses the existing one). The Prompt also shows on the watch and the Mac, and the first answer wins, as `PromptHub` does today.
- `.confirm(approve: true)` answers the Prompt with its approve option (or the matched option for `answerPrompt`). `approve: false` answers deny; for a Prompt without a deny option, it leaves the Prompt waiting.
- Siri giving up leaves the Prompt waiting until it expires.
- **The risk gate is on the Mac.** `VoiceDesk` never returns `.confirm` for a high-risk plan or question, and refuses a `.confirm` for one. Changing the intent can't get around it.

**High risk:**
- **Watch:** "That one's risky. Approve it on your watch." The intent opens the watch app with that question in front.
- **iPhone:** "That one's risky. Approve it on your watch."
- **Mac:** "That one's risky. Approve it in OnAir." The intent brings the main window forward on Approvals.

**Where controls apply:**
- `setTheme` works on the watch and the iPhone. The watch uses its picker's existing path: `themes.choose` → `phoneLink.sendChosenTheme`.
- `reconnectWatch` works on the iPhone (`WatchBridge.reconnect()`).
- Asked on the Mac, or `reconnectWatch` asked on the watch, `VoiceDesk` returns `.done` with "Do that from your iPhone" or "Your watch is already connected".

**Nothing fits** (no steps, a `PlanError`, or the model refuses): Siri lists what it can do, using words written in code: "I can tell you what's waiting or what happened, answer a question, play or pause music, open an app, run a shortcut or change your theme."

## 4. The intents

Each app has `AskOnAirIntent` and an `AppShortcutsProvider` with today's phrases ("Ask OnAir", "Tell OnAir", "Hey OnAir", …).

- **Parameter:** `request: String`, with `requestValueDialog: "What should OnAir do?"`. The intent trims it to 500 characters.
- **Unlocking:**
  - iPhone and Mac: `authenticationPolicy = .requiresAuthentication`.
  - Watch: default, since a watch on the wrist is unlocked.
- **Watch** (`Apps/Watch/AskOnAirIntent.swift`, replaces `AskMacIntent.swift`): `VoiceTurn` over `WatchModel`'s session. Directives go to `themes.choose`. `approveOnWatch` puts the question first and opens the app in the foreground (App Intents' foreground continuation in the 26 SDKs).
- **iPhone** (`Apps/Phone/AskOnAirIntent.swift`): `VoiceTurn` over `PhoneModel`'s session. Directives go to `ThemeLibrary.select` (which also sends the theme to the watch) and `WatchBridge.reconnect()`.
- **Mac** (`MacHost/Sources/OnAirHost/AskOnAirIntent.swift`): calls `VoiceDesk.ask(text, from: .local)` and `VoiceDesk.confirm(askId:approve:)` directly, with the same `VoiceReply`. `approveOnWatch` opens Approvals.

The dialog for a confirm reply uses `requestChoice` with two options, "Yes" and "No", and `speech` as the question. `requestConfirmation` can't tell "no" from Siri giving up, so it isn't used. "Yes" approves and "No" denies. When Siri gives up (dismissed, or no answer), the intent ends the turn locally (`VoiceTurn.abandon()`) and sends nothing, so the question stays waiting on the watch and in OnAir until it expires.

## 5. Errors and timing

Siri won't wait long, so each phase has a budget and always ends with a sentence.

| Phase | Budget | When it fails, Siri says |
|---|---|---|
| Connect | 4 s (was 8 s) | Not paired: "OnAir isn't paired with a Mac yet. Pair it from the iPhone app." · Can't connect: "I couldn't reach your Mac. Check it's awake and OnAir is running." |
| First `.answer` | 8 s | "Your Mac is still thinking. The answer will show in OnAir." |
| "Approve?" | the Prompt's 60 s | No: "Cancelled." · Answered elsewhere: "That was already answered." · Expired: "That request expired." |
| Final `.answer` | 8 s | The Mac answers within its own budget, a second shorter, with "Approved. Your Mac is still running it." If no reply reaches the device: "Your Mac didn't answer. Check OnAir to see if it went through." If the confirm can't be sent: "I couldn't reach your Mac. Answer it on your watch." |
| Directive | local | Written by the device: "Switched to Paper." / "I couldn't find a theme called …" |

Further rules:
- **Connection lost after approving.** The Mac still runs the action if it got the "yes", but the device can't know that, so Siri says "Your Mac didn't answer. Check OnAir to see if it went through." Only a reply from the Mac may say "Approved".
- **Mac-side failures are spoken as they are.** The planner's errors (`FoundationModelsBackend.Unavailable`, `LocalLLMBackend.Failure`) already carry human sentences.
- **Bookkeeping.** `VoiceDesk` keeps `askId → (session, promptId?)`. An entry is cleared on its final answer, or when its Prompt closes or expires.
- **The Mac intent has no network phases.** It uses the 8-second budgets for planning and running.
- **Budgets are constants in one place.** Manual testing sets their final values.

## 6. Building the Mac app with Xcode

Siri finds an app's intents through `Metadata.appintents`. Xcode's App Intents build step writes that file, and `swift build` does not (checked with a throwaway SwiftPM spike). So:

- **`MacHost/Package.swift`:** `HostCore` becomes a library product. The `OnAirHost` executable product and target are removed, along with the linker flags that embed its Info.plist (the Xcode target uses a normal bundle Info.plist). The `onair` CLI and `HostCoreTests` stay in SwiftPM.
- **`Apps/project.yml`:** a new macOS target, `OnAirMac`:
  - sources: `../MacHost/Sources/OnAirHost`
  - depends on the `MacHost` package's `HostCore` and on `OnAirKit`
  - `PRODUCT_NAME: OnAir`, bundle id `com.alannguyen.onair.host` (unchanged)
  - Info.plist and icon from `MacHost/Support`
  - deployment target macOS 26
- **`run-host.sh`:** builds with `xcodebuild -scheme OnAirMac` with code signing off, then signs, installs and opens the app exactly as today. Keeping the same bundle id and signing identity keeps the privacy permissions and Keychain access macOS has already granted.

## 7. Removing OpenClaw from voice

- `AgentSettings.Kind` loses `.openClaw`. A saved `"openClaw"` falls back to `.appleIntelligence`.
- `Brain` collapses to the planner backend. The `openClaw.ask` route in `OnAirHostApp` and the brain picker's "OpenClaw agent" row go away.
- `OpenClawGateway.ask` goes away if nothing else uses it. The gateway, its settings section and the approvals bridge stay.

## 8. Testing

**Always run (`swift test`):**

| Suite | Covers |
|---|---|
| `VoiceDeskTests` (new, HostCore) | Each question answered from fake hub, feed and activity state, checking exact sentences · controls return directives or mark the feed · confirm reply for low/medium, `approveOnWatch` for high · `.confirm` for a high-risk ask refused · mixed-kind plans refused · planner errors spoken as they are · bookkeeping cleared on final answer and on expiry · voice and watch answering the same Prompt (first wins) |
| `VoiceMatchTests` (new, HostCore) | Option and feed matching: exact, partial, ordinal, yes/no words, ambiguous, none |
| `AgentTests` (extended) | New `ActionID`s, kinds, argument rules, risk floors, one kind per plan |
| `RoleRoutingTests` (extended) | Phone may `.ask` · `.confirm` only for its own `askId` · phone still can't `.choose` · `.answer` goes only to the asking session |
| `AgentSettings` tests | No OpenClaw choice; a saved `"openClaw"` loads as Apple Intelligence |
| `VoiceTurnTests` (new, OnAirKit) | Not paired · connect timeout · answer timeout · confirm yes/no · already answered or expired · connection lost after approving · late answer goes to the no-intent handler |
| OnAirKit coding tests | `.answer`, `.confirm`, `VoiceReply`, `DeviceDirective` round trips |

The planner is stubbed through the existing `propose:` injection, and budgets are shortened in tests.

**Opt-in, `ONAIR_MODEL_EVAL=1` (real on-device model):**
- `ModelEvalTests` adds phrases for each new action, such as "what's waiting", "anything important today", "switch to Paper", "mark the Xcode build important" and "allow it". It also adds hostile and impossible requests.
- `VoiceRoundTripTests` runs over real TLS with faked execution: ask → confirm → run, and the high-risk path.

**Build check:** `xcodebuild` the watch, iPhone and Mac targets, then a script checks that each built `.app` contains `Metadata.appintents`.

**Manual Siri checklist:** `docs/superpowers/plans/2026-10-04-siri-manual-checklist.md`.
- **Format:** one row per phrase and device, with the expected spoken reply and app state.
- **Cases covered:**
  - each action
  - locked iPhone
  - Mac asleep
  - Apple Intelligence off
  - a high-risk question
  - an ambiguous option or feed item
  - voice and a watch tap racing on one question
- **Where to run it:** real devices for Siri. The Shortcuts app runs the same intent without voice, including in the Simulator.

## Risks to check during planning

- **Siri's time limit for an intent isn't documented.** The budgets in section 5 are a starting point.
- **Foreground continuation on watchOS 26** needs confirming. If it's missing, the watch says "Open OnAir to approve it" and puts the question first for the next launch.
- **The small on-device model has to choose among 11 actions instead of 3.** `ModelEvalTests` measures this; the instructions and `@Guide` descriptions may need tuning.
- **`LocalLLMBackend`'s JSON schema** must list the new action IDs.
