# OnAir Mac app: design

Date: 2026-10-02
Status: draft, awaiting review

## Purpose

OnAir is an Apple Watch app that controls a Mac securely. Today the Mac side is `OnAirHost`, a menu-bar host with a small settings window. This spec turns it into the **OnAir Mac app**, the place where you:

- see and answer approval requests,
- see which devices are connected,
- configure everything (Preferences),
- and let the Mac collect what is happening on it, rank it by priority, and send that ranked list to the iPhone.

The iPhone and watch apps are considered finished for this work, apart from the new iPhone Activity tab described below.

### Decisions already made

- **Sources:** notifications from all Mac apps, plus terminal (`onair ask`), Claude Code and other agents. Each can be switched on or off.
- **Reader:** the macOS Notification Center database. It needs Full Disk Access and its format is undocumented.
- **iPhone:** shows a ranked list inside the app over the existing Wi‑Fi and Bluetooth link. There is no push or APNs for this feature, and no real iPhone notifications.
- **Ranking:** rules first, then Apple's on-device model adjusts and summarises. Rules alone must give a sensible order. Everything stays on the Mac.
- **Structure:** grow `OnAirHost` into the Mac app: one process, a Dock icon and a main window, with the menu-bar item kept. Closing the window keeps the app in the menu bar.
- **Theme:** Cloudy is fixed on the Mac. There is no theme choice.

### Non-goals

- Push, APNs or real iPhone notifications for the feed.
- Answering approvals from the iPhone. It shows them read-only.
- Retraining the model. Learning means learned weights and few-shot examples.
- A global default time to answer. The 120-second default stays on `onair ask`, and callers override it with `--timeout`.
- Theme switching on the Mac.

## 1. Window

A single main window with a sidebar: **Approvals**, **Devices**, **Activity**, **Preferences** (⌘,). The sidebar footer shows connection status ("iPhone connected"). The sidebar badge on Approvals shows the number waiting. The background is the Cloudy sky.

A Brilliant draft of all four screens is on the canvas "OnAir — Flight UI redesign" at x≥2000: Mac App · Approvals, Devices, Activity and Preferences.

- **Approvals:** pending cards with a risk badge, source, countdown and the choice buttons. Answers can come from the Mac or the watch, and the first valid answer wins. This is the existing `PromptHub` rule.
- **Devices:** a card for each paired device (iPhone and watch) with link kind, last seen, key fingerprint, an online badge and Unpair. A "Pair a new device" button shows the existing pairing QR. A card shows this Mac's own Wi‑Fi and Bluetooth state.
- **Activity:** the ranked list that is sent to the iPhone, with bucket badges, source, one-line summary and age.
- **Preferences:** see section 5.

The separate "OnAir Settings" window is removed. The existing menu-bar item and its panel stay.

**Activation mode.** `OnAirHost-Info.plist` currently sets `LSUIElement`, so the app has no Dock icon. The app will show a Dock icon while the main window is open and return to menu-bar only when it closes, if "Keep running in the menu bar" is on. This is a separate implementation task.

## 2. Notification reader

`NotificationReader` in `HostCore` turns Notification Center rows into `Activity` items. Ranking, the feed and the Activity tab only see `Activity`.

**Database.** `~/Library/Group Containers/group.com.apple.usernoted/db2/db`. Reading it without Full Disk Access fails with "Operation not permitted" (verified on this Mac).

**Reading.**
- Copy `db`, `db-wal` and `db-shm` to a temporary folder and read the copy read-only. This avoids locking `usernoted` and picks up rows still in the write-ahead log. Delete the copy straight after.
- Poll every 3 seconds. A modified-time check on the `-wal` file makes idle polls nearly free.
- Remember the last `rec_id` seen, in the app's own settings, so a restart doesn't replay old notifications.
- Each row's `data` blob is a binary plist. Take the title, subtitle, body, delivery date and the app's bundle id, and ignore the rest. A row that doesn't parse is skipped and logged.

**Sources.**
- The bundle id sets the source name and icon, for example `com.apple.MobileSMS` is Messages. An unknown app shows its display name.
- Terminal (`onair ask`) and Claude Code come through the existing socket as prompts. They enter the same `Activity` stream directly and do not read the database. Their switches gate that stream.
- OnAir's own notifications are excluded.
- Text from a source that is switched off is dropped before ranking or sending, not hidden afterwards.

**Grouping.** Rows from the same app within a few seconds become one item ("12 new messages in #general").

**Privacy.** Nothing is kept beyond the last-seen id and about the last 200 items in memory, gone on quit.

**Show everything.** An item is shown whether or not you already saw it on the Mac. Notification Center doesn't reliably say whether a banner was clicked, so ranking pushes low-value items down instead.

## 3. Ranking and learning

An `Activity` has an id, kind, source, title, body, received time and, once ranked, a bucket (URGENT, HIGH, NORMAL, LOW), a one-line summary and an optional "why" label. A `Ranker` returns the list in order.

### Stage 1: rules (always on, instant)

The score comes from:
- **Kind.** A pending approval is always URGENT and sorts first, by time left. Then an agent that failed or is blocked, then direct messages, mentions and calls, then an agent that finished, then routine items.
- **Source weight.** A fixed table: Messages, Mail and calendar count for more than App Store, system updates or chat channels with no mention of you.
- **Keyword hints.** A short plain list. "failed", "urgent", "due", "call me" and "expires" add. "newsletter", "sale" and "update available" subtract.
- **Age.** Scores decay over hours, except unanswered direct messages, which gain a little.

Fixed thresholds map scores to buckets. Without the model, the summary is the first line of the body, trimmed to about 80 characters.

### Stage 2: on-device model (optional, async)

Apple's model runs through the FoundationModels framework with guided generation. It receives the non-approval items from the last few hours, with title and body trimmed, in batches of about 20. For each item it returns a nudge of −1, 0 or +1 bucket and a summary of at most 80 characters.

- The list appears in rules order first and updates in place when the model answers. Results are cached by item id.
- **Approvals never go to the model.** They are not ranked by it and their text is never rewritten. You approve exactly what the requester wrote.
- The model can move an item at most one bucket, and **can promote it into URGENT** (a decision made in review).
- A promotion into URGENT needs the model's nudge **and** either a rule hit or a learned weight behind it. Notification wording alone can't talk an item into URGENT.
- A cap of about 3 non-approval items in URGENT at once. If more qualify, the highest scores win and the rest stay HIGH.
- URGENT only affects order and badge. It never triggers an action, an alert or an approval.
- Notification text is untrusted. It goes in as quoted data and the output is constrained to the schema. Output that doesn't match is discarded and the rules result stays.
- If the model is unavailable (Apple Intelligence off, still downloading), times out after about 10 seconds or errors, the rules result stands and Preferences shows the reason.

### Stage 3: learning from what you do

The model's weights are not changed. Two things adapt.

**Feedback events.** Each is stored on the Mac with the item's source, sender or thread, the bucket shown and what you did:

| Signal | From | Meaning |
|---|---|---|
| Answered an approval quickly, or at all | Watch or iPhone | That requester and source matter to you |
| Opened or expanded an item | iPhone | Mildly positive |
| Dismissed or ignored an item repeatedly | iPhone | Mildly negative |
| Marked Important or Not important (swipe) | iPhone | Strong and explicit |

1. **Learned weights.** A bounded adjustment per source, sender or thread, of at most one bucket, for example "Mom in Messages: +1". It decays over weeks. It lives in the rules stage, so it works with the model off and is explainable.
2. **Few-shot examples.** When the model is asked about a batch, the few most similar past decisions are included as plain examples.

Learning stays quiet until there are about 5 events for a source or sender. Each promoted item shows a "why" label ("You often answer these fast").

**Storage and control.** Feedback is stored in its own file on the Mac and never leaves it. Only the ranked list goes to the paired iPhone. A corrupt file is moved aside and learning restarts from empty.

## 4. iPhone feed

**Finding.** Today only the watch connects to the Mac. `WatchModel` (in the watch app) owns pairing, the Wi‑Fi-then-Bluetooth choice and the session loop. The iPhone only scans the QR code and hands the link to the watch (`WatchBridge`), so it has no key, registration or link to the Mac. The iPhone therefore becomes a second paired device.

**Device roles.**
- `Message.register` gains a `role` field (`watch` or `phone`). A missing field decodes as `watch`, so already-paired watches keep working.
- `DeviceRegistry` stores the role and the Devices tab shows the right icon.
- Prompts go only to watches. The feed goes only to phones.

**Pairing with one scan.** The iPhone scans the Mac's QR code and registers itself with that one-time code. The Mac then issues a second one-time code to the phone over the signed session, and the phone passes it to the watch through the existing WatchConnectivity handoff. **The Mac asks for two approvals**, one for the iPhone and one for the watch, so a stolen phone can't add devices without a Mac approval.

**Shared client.** Move pairing, Wi‑Fi-then-Bluetooth choice, signed frame handling and reconnect out of `WatchModel` into a `MacSession` type in `OnAirKit`. The watch and the iPhone both use it, rather than copying about 400 lines.

**Protocol.** New `Message` cases on the same signed frames and the same transports:
- Mac to phone: `feed(version, items)`, a full snapshot of the ranked list. Each item has an id, kind, source app (`SourceApp`), bucket, title, summary, "why" label and received time. The snapshot is capped at the top 50 items and sent when the list changes, at most once a second.
- Phone to Mac: the existing `sync` returns the feed to a phone, as it returns pending prompts to a watch. A new `feedback(itemId, signal)` carries `important`, `notImportant`, `opened` or `dismissed`.

**Updates.** The iPhone app connects when opened, fetches the snapshot, then receives updates live while it is open. It keeps the last snapshot on disk and shows it with "as of 14:32" until the link is up. Approvals appear as the top items, read-only on the phone.

**iPhone UI.** A new **Activity** tab in the existing glass style, grouped by bucket, with the "why" label on promoted items. Swiping right marks Important and swiping left marks Not important. Tapping expands an item (`opened`) and clearing it sends `dismissed`. An unpaired phone shows a "Pair with your Mac" card. If the Mac can't read notifications, a banner says so.

**Feedback while offline.** Queued, then sent in order on the next connection.

## 5. Preferences

One scrolling grouped form in the main window. ⌘, opens the window on Preferences. Existing settings classes (`AgentSettings`, `PushSettings`, `OpenClawSettings`) are kept, and `UserDefaults` remains the store.

Sections, most used first:
1. **Listen to.**
   - Switches for Mac app notifications, Terminal, Claude Code and Other agents. Other agents is off by default and the rest are on.
   - Under Mac app notifications, a list of apps seen so far, each with its own switch. An app is added the first time it notifies.
   - A Full Disk Access banner with an "Open System Settings" button when access is missing.
2. **Smart ranking.**
   - A switch for the on-device model, and a switch for "Learn from my actions". Both are on by default.
   - A **Reset learning** button with a confirmation.
   - A status line when the model can't run, with the reason.
3. **General.**
   - **Open at login**, using `SMAppService.mainApp`. The switch reads the system state directly.
   - **Keep running in the menu bar when the window closes**, on by default.
4. **Advanced.** Collapsed groups holding the existing Voice Requests model, OpenClaw gateway and the optional wake-up key, moved over as they are.
5. **Permissions** and **About**, moved over unchanged. Permissions gains **Full Disk Access** next to Keychain, Bluetooth, Local Network and Music.

**Full Disk Access check.** macOS has no query or prompt for it. The check is to try to open the notification database read-only. A "not permitted" error means denied. The app only appears in the System Settings list after it first tries to read, so the first poll doubles as the request. The Listen to banner and the Permissions item both read the reader's `needsPermission` state.

**Storage.** A new `FeedSettings` class in `HostCore`, following the `AgentSettings` pattern, with an injected `UserDefaults` so tests use a throwaway suite. It holds the four source switches, the muted app ids, the two ranking switches and the menu-bar switch. The learner's history is data, kept in its own file, and Reset learning deletes that file.

## 6. Error handling

Each failure degrades one capability and says so in the UI. Approvals, the watch link and the rest of the app keep working, and no error blocks the Approvals tab.

| Failure | What happens | Where it shows |
|---|---|---|
| Full Disk Access missing | Reader reports `needsPermission` and stops polling. Terminal, Claude Code and approvals still flow. | Preferences banner, Permissions pane, "n sources paused" in Activity |
| Notification database path or schema changed | Reader reports `unsupported` and stops, with a log line. | "Can't read Mac notifications on this macOS version" in Preferences |
| One row won't parse | Skipped and logged. If every row fails, treated as `unsupported`. | Nothing otherwise |
| Model unavailable, slow (10 s) or bad output | Rules order stands. The bad result is discarded and not retried in a loop. | Status line beside Smart ranking |
| Learner file corrupt | Moved aside, learning restarts empty, ranking continues on rules. | One-time note in Preferences |
| iPhone not connected | Phone shows its last snapshot with "as of". Feedback is queued. | "Offline" header on the iPhone |
| Feedback for an unknown item | Ignored, since it has aged out. | Nothing |
| Bad signature, replay or wrong role | Rejected by the existing frame checks. A phone asking for prompts or a watch asking for the feed gets an `error` and no data. | Log only |
| Feed too large | Capped to the top 50 items. | Nothing |

Rules for all of them:
- Messages name what to do ("Open System Settings"), not only that something failed.
- No tight retry loops. The reader waits longer after each consecutive failure, up to a minute, and resets on success.
- Logs carry source names, counts and error codes, never notification text.

## 7. Testing

**Automated** in the existing packages (`MacHost/Tests/HostCoreTests`, `Shared/OnAirKit/Tests`):
- **Reader:** a fixture database with hand-made rows. Cases: parsing, resume from the last id, a bad row, a switched-off app, OnAir's own notifications excluded, and the permission-denied and schema-changed paths with a fake opener.
- **Ranker:** a table of sample items with expected buckets. Approvals are always URGENT and never reach the model. The model moves an item at most one bucket. The URGENT cap holds. Bad or missing model output falls back to rules. The model is behind a protocol with a fake.
- **Learner:** a scripted event sequence grows a bounded adjustment, which decays and disappears after a reset. A corrupt file falls back to empty. Nothing is learned before about 5 events.
- **Protocol:** encode and decode of `feed` and `feedback`. A `register` without `role` decodes as `watch`. The feed goes only to phones and prompts only to watches. Queued feedback is delivered in order after a reconnect.
- **Settings:** a round-trip through a temporary `UserDefaults` suite.
- **Regression gate:** the existing watch pairing, transport and E2E tests (`WiFiTransportTests`, `SimulatorE2ETests` and others) pass after `MacSession` is extracted.

**Manual checklist** (can't run headless), written into the implementation plan:
- Full Disk Access prompt, and the banner clearing after access is granted
- the real notification database: a Messages notification appears in Activity
- real Apple model summaries read sensibly
- the iPhone Activity tab and swipes against the Mac, over Wi‑Fi and then Bluetooth
- open at login, the Dock icon appearing and disappearing with the window, and ⌘,
- two-approval pairing of an iPhone and a watch on a clean install

## Open items

- Verify the notification database table and column names on the target macOS version when building the reader. The format is undocumented. Manual checklist item: paste-verify the real schema here once checked.
- Confirm FoundationModels guided generation can express the per-item nudge and summary schema within the batch size and timeout above.
