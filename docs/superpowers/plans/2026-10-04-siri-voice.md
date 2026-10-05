# OnAir Siri Voice Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Siri on the watch, iPhone and Mac takes a spoken request, the Mac's model turns it into one allowlisted action, Siri confirms it by risk, and the right app does it.

**Architecture:** Each app has one `AskOnAirIntent` (App Intents). The watch and iPhone use a shared `VoiceTurn` (OnAirKit) to send `.ask` over the existing paired session. The Mac's new `VoiceDesk` (HostCore) plans the request with the existing model backends and `ProposalValidator`, answers questions itself, runs Mac actions, answers waiting questions through `PromptHub`, and returns a `VoiceReply`. That reply is either speech, a Siri confirmation, "approve on the watch", or a directive the device performs (theme, reconnect). On the Mac itself the intent calls `VoiceDesk` directly. The OnAirMac app moves into the Xcode project so its intent metadata gets built.

**Tech Stack:** Swift 6.2, SwiftUI, App Intents (26 SDKs), FoundationModels, Swift Testing, XcodeGen.

**Spec:** `docs/superpowers/specs/2026-10-04-siri-voice-design.md`

## Global Constraints

- Platforms: watchOS 26, iOS 26, macOS 26. No Siri entitlement (App Intents need none).
- One `AppShortcutsProvider` per app. Its short title is "Ask OnAir", and every phrase contains `\(.applicationName)`.
- The intent parameter is `request: String` with `requestValueDialog: "What should OnAir do?"`, trimmed and cut to 500 characters.
- Budgets: connect 4 s, answer 8 s, final 8 s.
- `.ask` comes from the watch or iPhone, with 1…500 characters after trimming. `.confirm` is accepted only for an askId this session asked. `.choose` stays watch only.
- One kind per plan (question, control, Mac action, answer). Questions, controls and answers have exactly 1 step; Mac actions allow up to 3.
- High risk is never confirmed by Siri. On the watch and iPhone Siri says "That one's risky. Approve it on your watch."; on the Mac it says "That one's risky. Approve it in OnAir."
- App controls (mark, theme, reconnect) skip "Approve?".
- OpenClaw is removed from voice only. The approvals bridge stays.
- Every user-facing sentence is copied verbatim from the spec or from `VoiceLines` / `VoiceSpeech` in this plan.
- Wiring a Siri dependency happens in the app's `init`, never in `.task`, because Siri can launch the app in the background with no scene.
- Never stage `Apps/Watch/PromptScreen.swift` or `Shared/OnAirKit/Sources/OnAirKit/Sky+SwiftUI.swift` unless the task names them. Stage files by path, never `git add -A` / `git add .`.
- Commit messages carry no attribution lines.

## Review Focus

1. **A voice "yes" and a watch tap race on one question.** The first answer wins, and the loser hears "That was already answered." Pinned by `VoiceDeskTests.watchTapBeforeVoiceConfirmWins` (Task 6).
2. **Ambiguous words.** For "allow" against Allow once / Allow always / Deny, Siri lists the options. For "Xcode" matching 3 feed items, Siri asks for more of the title. Nothing runs or gets marked. Pinned by `VoiceMatchTests` (Task 2) and `VoiceDeskTests.ambiguousOptionListsOptions` / `ambiguousFeedItemAsksForMore` (Task 6).
3. **The answer arrives after Siri gave up.** `deliver` returns false, so the watch shows it as a banner instead of dropping it. Pinned by `VoiceTurnTests.lateAnswerIsNotDelivered` (Task 3).
4. **The app goes to the background while Siri shows "Approve?".** `isActive` stays true across the gap, so the app keeps its connection and the confirm reaches the same Mac session. Pinned by `VoiceTurnTests.staysActiveUntilConfirmed` (Task 3).
5. **The connection drops after the user approved.** Siri says "Approved, but I lost the connection before it finished.", not "still running". Pinned by `VoiceTurnTests.connectionLostAfterApproving` (Task 3).

## File Map

| File | Change | Responsibility |
|---|---|---|
| `Shared/OnAirKit/Sources/OnAirKit/Voice.swift` | Create | `VoiceReply`, `DeviceDirective`, `VoiceLines` |
| `Shared/OnAirKit/Sources/OnAirKit/Models.swift` | Modify | `Message.confirm`, `Message.answer` |
| `Shared/OnAirKit/Sources/OnAirKit/VoiceMatch.swift` | Create | Word matching for options, feed items, themes |
| `Shared/OnAirKit/Sources/OnAirKit/VoiceTurn.swift` | Create | Device side of one spoken request |
| `MacHost/Sources/HostCore/Agent/ActionCatalog.swift` | Modify | New actions, kinds, validator rules |
| `MacHost/Sources/HostCore/Agent/AgentPrompt.swift`, `FoundationModelsBackend.swift` | Modify | Model instructions and schema for all kinds |
| `MacHost/Sources/HostCore/Agent/VoiceSpeech.swift` | Create | Spoken sentences built from Mac state |
| `MacHost/Sources/HostCore/Agent/VoiceDesk.swift` | Create | Mac side of a spoken request |
| `MacHost/Sources/HostCore/Agent/Agent.swift` | Delete | Replaced by `VoiceDesk` |
| `MacHost/Sources/HostCore/SessionRouter.swift` | Modify | `.ask` / `.confirm` → `VoiceDesk` |
| `MacHost/Sources/HostCore/Agent/AgentSettings.swift` | Modify | `backend()`, no OpenClaw kind |
| `MacHost/Sources/HostCore/OpenClaw/OpenClawGateway.swift` | Modify | Remove `ask` |
| `MacHost/Sources/OnAirHost/*` | Modify / Create | Host wiring, Mac intent |
| `Apps/project.yml`, `MacHost/Package.swift`, `MacHost/run-host.sh` | Modify | OnAirMac Xcode target |
| `Apps/Watch/*`, `Apps/Phone/*` | Modify / Create | Device intents and wiring |
| `scripts/check-appintents.sh` | Create | Build check for intent metadata |
| `MacHost/Tests/HostCoreTests/*` | Modify / Create | Unit, routing and opt-in model tests |
| `docs/superpowers/plans/2026-10-04-siri-manual-checklist.md` | Create | Spoken checks by device, run by hand |

---

## Deviations From the Spec

These came up while reading the code for this plan. They change where code lives, not how it behaves:

- `VoiceMatch` lives in OnAirKit, not in HostCore. The iPhone needs `theme(named:in:)` too.
- `VoiceDesk` keeps a confirm entry until `expiresAt + 60 s`. That way a late "yes" hears "That request expired." and not "Unknown request".
- If someone says "no" and the question has no deny option, the question stays waiting. Siri lists the options.
- An empty request gets "I didn't catch that." on the device, without a round trip to the Mac.
- The Mac app target is named `OnAirMac` in Xcode, and its `PRODUCT_NAME` is `OnAir`. `run-host.sh` kills both the old and new process names.
- `VoiceDesk` takes the feed as closures, not `FeedEngine`, so its tests need no feed engine.
- `Host.voiceDesk` is a lazy property, like `feed`, so the Mac intent works before `start(with:)` runs.
- In `VoiceMatch.option`, the no-words rule runs before the yes-words rule. That way "don't allow" means Deny.
- Declining a spoken answer ("Answer Allow once?" → no) leaves the question waiting.
- Removing `Agent` happens in Task 8, after the settings change in Task 7, so every commit builds.
- `VoiceDesk` posts a Mac action's prompt with `Task.immediate`, so it is pending before Siri asks "Approve?" (and, for high risk, before Siri says "Approve it on your watch."). A watch tap can answer it too.
- The spec's work is split into 13 tasks.
- On the iPhone, an answer that arrives after Siri gave up is logged and dropped. The Activity feed already shows what happened.
- The watch builds `PhoneLink` and `ThemeStore` in `init` and activates its WatchConnectivity session there. That way a theme switched by Siri while the app is in the background still reaches the iPhone.
- The watch and iPhone say their own theme sentence from the real theme name (`VoiceMatch.theme`), not the Mac's. The Mac can't see the installed themes.

## Task 1: Shared voice types and messages

**Files:**
- Create: `Shared/OnAirKit/Sources/OnAirKit/Voice.swift`
- Modify: `Shared/OnAirKit/Sources/OnAirKit/Models.swift`, in `enum Message`
- Test: `Shared/OnAirKit/Tests/OnAirKitTests/VoiceTests.swift` (create)

**Interfaces:**
- Consumes: nothing new.
- Produces:
  - `public enum DeviceDirective: Codable, Sendable, Equatable { case setTheme(name: String), reconnectWatch }`
  - `public struct VoiceReply: Codable, Sendable, Equatable { speech: String; next: Next; init(speech:next: = .done) }`
  - `VoiceReply.Next { case done, confirm, approveOnWatch(promptId: UUID?), directive(DeviceDirective) }`
  - `public enum VoiceLines` with static `String` lines, plus `switched(to:)` and `noTheme(_:)`
  - `Message.confirm(askId: UUID, approve: Bool)` (device → Mac)
  - `Message.answer(askId: UUID, reply: VoiceReply)` (Mac → device)

- [ ] **Step 1: Write the failing test**

Create `Shared/OnAirKit/Tests/OnAirKitTests/VoiceTests.swift`:

```swift
import Foundation
import Testing
@testable import OnAirKit

struct VoiceMessageTests {
    @Test(arguments: [
        Message.confirm(askId: UUID(), approve: true),
        Message.confirm(askId: UUID(), approve: false),
        Message.answer(askId: UUID(), reply: VoiceReply(speech: "Nothing is waiting.")),
        Message.answer(askId: UUID(), reply: VoiceReply(speech: "Open Notes?", next: .confirm)),
        Message.answer(askId: UUID(), reply: VoiceReply(speech: "That one's risky. Approve it on your watch.",
                                                        next: .approveOnWatch(promptId: UUID()))),
        Message.answer(askId: UUID(), reply: VoiceReply(speech: "That one's risky. Approve it on your watch.",
                                                        next: .approveOnWatch(promptId: nil))),
        Message.answer(askId: UUID(), reply: VoiceReply(speech: "Switched to Rain.", next: .directive(.setTheme(name: "Rain")))),
        Message.answer(askId: UUID(), reply: VoiceReply(speech: "Reconnecting your watch.", next: .directive(.reconnectWatch))),
    ])
    func survivesJSON(_ message: Message) throws {
        let data = try JSONEncoder().encode(message)
        #expect(try JSONDecoder().decode(Message.self, from: data) == message)
    }

    @Test func linesWithANameReadNaturally() {
        #expect(VoiceLines.switched(to: "Rain") == "Switched to Rain.")
        #expect(VoiceLines.noTheme("Lava") == "I couldn't find a theme called Lava.")
    }
}
```

- [ ] **Step 2: Run the test and check it fails**

Run: `swift test --package-path Shared/OnAirKit --filter VoiceMessageTests`
Expected: FAIL to compile with "type 'Message' has no member 'confirm'" and "cannot find 'VoiceReply' in scope".

- [ ] **Step 3: Add the voice types**

Create `Shared/OnAirKit/Sources/OnAirKit/Voice.swift`:

```swift
import Foundation

/// Something a device does itself after a spoken request, because it owns that state.
public enum DeviceDirective: Codable, Sendable, Equatable {
    /// iPhone: switch to the theme with this spoken name.
    case setTheme(name: String)
    /// iPhone: ask the watch to reconnect to the Mac.
    case reconnectWatch
}

/// The Mac's answer to one spoken request: what Siri says, and what happens next.
public struct VoiceReply: Codable, Sendable, Equatable {
    public enum Next: Codable, Sendable, Equatable {
        /// Siri says `speech` and the turn ends.
        case done
        /// Siri asks `speech` ("Open Notes?"), and the device sends `.confirm` with the answer.
        case confirm
        /// High risk: the question waits on the watch. The id is set only when the watch asked,
        /// so the watch can bring that question to the front.
        case approveOnWatch(promptId: UUID?)
        /// The device does this, then Siri says `speech`.
        case directive(DeviceDirective)
    }

    public var speech: String
    public var next: Next

    public init(speech: String, next: Next = .done) {
        self.speech = speech
        self.next = next
    }
}

/// What Siri says when the device answers by itself, or when the Mac's answer never came.
public enum VoiceLines {
    public static let notPaired = "OnAir isn't paired with a Mac yet. Pair it from the iPhone app."
    public static let unreachable = "I couldn't reach your Mac. Check it's awake and OnAir is running."
    public static let stillThinking = "Your Mac is still thinking. The answer will show in OnAir."
    public static let stillRunning = "Approved. Your Mac is still running it."
    public static let lostAfterApproving = "Approved, but I lost the connection before it finished."
    public static let cancelled = "Cancelled."
    public static let alreadyAnswered = "That was already answered."
    public static let expired = "That request expired."
    public static let reconnecting = "Reconnecting your watch."
    public static let watchAlreadyConnected = "Your watch is already connected."
    public static let unclear = "I didn't catch that."
    public static let openToApprove = "Open OnAir to approve it."
    public static let doFromPhone = "Do that from your iPhone."

    public static func switched(to theme: String) -> String { "Switched to \(theme)." }
    public static func noTheme(_ name: String) -> String { "I couldn't find a theme called \(name)." }
}
```

In `Shared/OnAirKit/Sources/OnAirKit/Models.swift`, inside `enum Message`, add this under `case ask(id: UUID, text: String)`:

```swift
    /// The user's answer to a Siri "Approve?" for one of this session's own asks.
    case confirm(askId: UUID, approve: Bool)
```

Then add this under `case thinking(askId: UUID)`:

```swift
    /// The Mac's reply to `.ask` or `.confirm`, sent only to the session that asked.
    case answer(askId: UUID, reply: VoiceReply)
```

- [ ] **Step 4: Run the test and check it passes**

Run: `swift test --package-path Shared/OnAirKit --filter VoiceMessageTests`
Expected: PASS (10 test cases).

Next, check that nothing else matched `Message` exhaustively:

Run: `swift build --package-path MacHost`
Expected: builds. The router's `switch` has a `default:`.

- [ ] **Step 5: Commit**

```bash
git add Shared/OnAirKit/Sources/OnAirKit/Voice.swift Shared/OnAirKit/Sources/OnAirKit/Models.swift Shared/OnAirKit/Tests/OnAirKitTests/VoiceTests.swift
git commit -m "Add voice reply types and the confirm/answer messages"
```

## Task 2: Word matching

**Files:**
- Create: `Shared/OnAirKit/Sources/OnAirKit/VoiceMatch.swift`
- Test: `Shared/OnAirKit/Tests/OnAirKitTests/VoiceMatchTests.swift` (create)

**Interfaces:**
- Consumes: `Option`, `FeedItem`, `WatchTheme` (existing OnAirKit types).
- Produces:
  - `public enum VoiceMatch`
  - `static func words(_ text: String) -> [String]`
  - `enum OptionMatch: Equatable, Sendable { case match(Option), ambiguous }`
  - `static func option(for spoken: String, in options: [Option]) -> OptionMatch?` (nil means nothing matched)
  - `static func feedItems(matching spoken: String, in items: [FeedItem]) -> [FeedItem]`
  - `static func theme(named spoken: String, in themes: [WatchTheme]) -> WatchTheme?`
  - `static func optionList(_ options: [Option]) -> String`

- [ ] **Step 1: Write the failing tests**

Create `Shared/OnAirKit/Tests/OnAirKitTests/VoiceMatchTests.swift`:

```swift
import Foundation
import Testing
@testable import OnAirKit

struct VoiceMatchTests {
    let allowDeny = [Option(id: "once", label: "Allow once"), Option(id: "always", label: "Allow always"),
                     Option(id: "deny", label: "Deny")]
    let approveDeny = [Option(id: "approve", label: "Approve"), Option(id: "deny", label: "Deny")]

    @Test func wordsFoldCaseAccentsAndApostrophes() {
        #expect(VoiceMatch.words("Don’t open Café-Notes!") == ["dont", "open", "cafe", "notes"])
    }

    @Test(arguments: [
        ("allow once", "once"), ("Allow always.", "always"), ("deny", "deny"),
        ("the second one", "always"), ("2nd", "always"), ("last", "deny"), ("first", "once"),
        ("no", "deny"), ("don't allow", "deny"), ("always", "always"),
    ])
    func picksOneOption(spoken: String, id: String) {
        #expect(VoiceMatch.option(for: spoken, in: allowDeny) == .match(allowDeny.first { $0.id == id }!))
    }

    @Test(arguments: ["allow", "yes", "ok"])
    func sharedWordIsAmbiguous(spoken: String) {
        #expect(VoiceMatch.option(for: spoken, in: allowDeny) == .ambiguous)
    }

    @Test(arguments: [("yes", "approve"), ("yeah sure", "approve"), ("nope", "deny"), ("reject it", "deny")])
    func yesAndNoMapToApproveAndDeny(spoken: String, id: String) {
        #expect(VoiceMatch.option(for: spoken, in: approveDeny) == .match(approveDeny.first { $0.id == id }!))
    }

    @Test func unrelatedWordsMatchNothing() {
        #expect(VoiceMatch.option(for: "banana", in: allowDeny) == nil)
        #expect(VoiceMatch.option(for: "fifth", in: allowDeny) == nil)
        #expect(VoiceMatch.option(for: "", in: allowDeny) == nil)
    }

    @Test func noWithoutADenyOptionMatchesNothing() {
        let options = [Option(id: "a", label: "Run tests"), Option(id: "b", label: "Skip tests")]
        #expect(VoiceMatch.option(for: "no", in: options) == nil)
    }

    @Test func optionListReadsLikeASentence() {
        #expect(VoiceMatch.optionList(allowDeny) == "Allow once, Allow always or Deny")
        #expect(VoiceMatch.optionList(approveDeny) == "Approve or Deny")
        #expect(VoiceMatch.optionList([Option(id: "ok", label: "OK")]) == "OK")
    }

    func item(_ id: String, _ title: String, app: String? = nil) -> FeedItem {
        FeedItem(id: id, bucket: .high, source: "macApp", app: app.map { SourceApp(name: $0, icon: nil) },
                 title: title, summary: "", date: .now, why: nil)
    }

    @Test func feedItemNeedsEveryMeaningfulWord() {
        let items = [item("1", "Xcode build failed", app: "Xcode"), item("2", "Xcode update ready", app: "Xcode"),
                     item("3", "Lunch with Sam", app: "Calendar")]
        #expect(VoiceMatch.feedItems(matching: "the Xcode build", in: items).map(\.id) == ["1"])
        #expect(VoiceMatch.feedItems(matching: "about Xcode", in: items).map(\.id) == ["1", "2"])
        #expect(VoiceMatch.feedItems(matching: "my calendar item", in: items).map(\.id) == ["3"])
        #expect(VoiceMatch.feedItems(matching: "the", in: items).isEmpty)
        #expect(VoiceMatch.feedItems(matching: "dentist", in: items).isEmpty)
    }

    @Test func themeByExactThenUniquePartialName() throws {
        let themes = WatchTheme.builtIns
        let first = try #require(themes.first)
        #expect(VoiceMatch.theme(named: first.name.uppercased(), in: themes)?.id == first.id)
        #expect(VoiceMatch.theme(named: "no such theme", in: themes) == nil)
    }
}
```

- [ ] **Step 2: Run the tests and check they fail**

Run: `swift test --package-path Shared/OnAirKit --filter VoiceMatchTests`
Expected: FAIL to compile with "cannot find 'VoiceMatch' in scope".

- [ ] **Step 3: Write `VoiceMatch`**

Create `Shared/OnAirKit/Sources/OnAirKit/VoiceMatch.swift`:

```swift
import Foundation

/// Matches spoken words to what's on screen: a question's options, feed items, themes.
/// Matching is by whole words, so "allow" can never quietly pick "Allow always".
public enum VoiceMatch {
    public enum OptionMatch: Equatable, Sendable {
        case match(Option)
        /// More than one option fits; Siri lists them instead of guessing.
        case ambiguous
    }

    /// Lowercased words without accents or apostrophes: "Don’t" → "dont".
    public static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .lowercased()
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "’", with: "")
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    private static let ordinals: [String: Int] = [
        "first": 0, "1": 0, "1st": 0, "second": 1, "2": 1, "2nd": 1,
        "third": 2, "3": 2, "3rd": 2, "fourth": 3, "4": 3, "4th": 3,
    ]
    private static let yesWords: Set = ["yes", "yeah", "yep", "approve", "allow", "ok", "okay", "sure"]
    private static let noWords: Set = ["no", "nope", "deny", "reject", "dont", "cancel"]
    /// First words of option labels that say yes / no.
    private static let approveLabels: Set = ["approve", "allow", "yes", "ok", "accept", "continue", "run"]
    private static let denyLabels: Set = ["deny", "reject", "no", "cancel", "decline", "dont", "stop"]

    /// Rules in order, the first that fits anything decides: the exact label, a partial label,
    /// an ordinal ("the second one"), a no-word, a yes-word. No-words go before yes-words so
    /// "don't allow" denies.
    public static func option(for spoken: String, in options: [Option]) -> OptionMatch? {
        let said = words(spoken)
        guard !said.isEmpty, !options.isEmpty else { return nil }
        let saidSet = Set(said)
        let labels = options.map { words($0.label) }

        let rules: [(Int) -> Bool] = [
            { labels[$0] == said },
            { let label = Set(labels[$0]); return !label.isEmpty && (label.isSubset(of: saidSet) || saidSet.isSubset(of: label)) },
            { index in ordinalIndex(in: said, count: options.count) == index },
            { !saidSet.isDisjoint(with: noWords) && denyLabels.contains(labels[$0].first ?? "") },
            { saidSet.isDisjoint(with: noWords) && !saidSet.isDisjoint(with: yesWords)
                && approveLabels.contains(labels[$0].first ?? "") },
        ]
        for rule in rules {
            let fits = options.indices.filter(rule)
            if fits.count == 1 { return .match(options[fits[0]]) }
            if fits.count > 1 { return .ambiguous }
        }
        return nil
    }

    /// The one ordinal said, in range; "last" is the final option.
    private static func ordinalIndex(in said: [String], count: Int) -> Int? {
        let found = Set(said.compactMap { $0 == "last" ? count - 1 : ordinals[$0] })
        guard found.count == 1, let index = found.first, index < count else { return nil }
        return index
    }

    private static let feedStopwords: Set = ["the", "a", "an", "my", "about", "item"]

    /// Items whose title or app name contains every meaningful spoken word, in feed order.
    public static func feedItems(matching spoken: String, in items: [FeedItem]) -> [FeedItem] {
        let wanted = Set(words(spoken)).subtracting(feedStopwords)
        guard !wanted.isEmpty else { return [] }
        return items.filter { item in
            let have = Set(words(item.title) + words(item.app?.name ?? ""))
            return wanted.isSubset(of: have)
        }
    }

    /// The theme with exactly this name, or else the only one whose name contains every spoken word.
    public static func theme(named spoken: String, in themes: [WatchTheme]) -> WatchTheme? {
        let said = words(spoken)
        guard !said.isEmpty else { return nil }
        if let exact = themes.first(where: { words($0.name) == said }) { return exact }
        let partial = themes.filter { Set(said).isSubset(of: Set(words($0.name))) }
        return partial.count == 1 ? partial[0] : nil
    }

    /// "Allow once, Allow always or Deny".
    public static func optionList(_ options: [Option]) -> String {
        let labels = options.map(\.label)
        guard labels.count > 1 else { return labels.first ?? "" }
        return labels.dropLast().joined(separator: ", ") + " or " + labels.last!
    }
}
```

- [ ] **Step 4: Run the tests and check they pass**

Run: `swift test --package-path Shared/OnAirKit --filter VoiceMatchTests`
Expected: PASS.

If `themeByExactThenUniquePartialName` fails because `WatchTheme.builtIns` is empty, there's no bug: the package needs a built-in theme. Check `WatchTheme.builtIns` in `Shared/OnAirKit/Sources/OnAirKit/WatchTheme*.swift`. It returns the bundled weather themes.

- [ ] **Step 5: Commit**

```bash
git add Shared/OnAirKit/Sources/OnAirKit/VoiceMatch.swift Shared/OnAirKit/Tests/OnAirKitTests/VoiceMatchTests.swift
git commit -m "Match spoken words to options, feed items and themes"
```

## Task 3: The device side of a spoken request

**Files:**
- Create: `Shared/OnAirKit/Sources/OnAirKit/VoiceTurn.swift`
- Test: `Shared/OnAirKit/Tests/OnAirKitTests/VoiceTurnTests.swift` (create)

**Interfaces:**
- Consumes: `Message.ask`, `Message.confirm`, `VoiceReply`, `VoiceLines` (Task 1).
- Produces:
  - `@MainActor public final class VoiceTurn`, created with `init(send: @escaping @MainActor (Message) async throws -> Void, isPaired: @escaping @MainActor () -> Bool, waitUntilConnected: @escaping @MainActor (Duration) async -> Bool, budgets: Budgets = .standard)`
  - `public struct Budgets: Sendable { connect, answer, final: Duration; static let standard }` (4 s / 8 s / 8 s)
  - `public enum Step: Equatable, Sendable`, with these cases:
    - `speak(String)`
    - `confirm(askId: UUID, speech: String)`
    - `approveOnWatch(promptId: UUID?, speech: String)`
    - `directive(DeviceDirective, speech: String)`
  - `public private(set) var isActive: Bool`
  - `func start(_ request: String) async -> Step`
  - `func confirm(askId: UUID, approve: Bool) async -> String`
  - `func deliver(askId: UUID, reply: VoiceReply) -> Bool`. It returns false when no one is waiting for that ask.
  - `func connectionLost()`

- [ ] **Step 1: Write the failing tests**

Create `Shared/OnAirKit/Tests/OnAirKitTests/VoiceTurnTests.swift`:

```swift
import Foundation
import Testing
@testable import OnAirKit

/// Stands in for the Mac session: records what was sent and can answer right away.
@MainActor
final class VoiceWire {
    var sent: [Message] = []
    var reply: ((Message) -> VoiceReply?)?
    var failSend = false
    var loseOnConfirm = false
    weak var turn: VoiceTurn?

    /// The Mac asks "Open Notes?" and then never answers the confirm.
    static let confirmThenSilence: (Message) -> VoiceReply? = { message in
        guard case .ask = message else { return nil }
        return VoiceReply(speech: "Open Notes?", next: .confirm)
    }

    func send(_ message: Message) async throws {
        sent.append(message)
        if failSend { throw URLError(.notConnectedToInternet) }
        if case .confirm = message, loseOnConfirm { turn?.connectionLost(); return }
        guard let reply = reply?(message) else { return }
        switch message {
        case .ask(let id, _), .confirm(let id, _): _ = turn?.deliver(askId: id, reply: reply)
        default: break
        }
    }
}

@MainActor
struct VoiceTurnTests {
    static let fast = VoiceTurn.Budgets(connect: .milliseconds(50), answer: .milliseconds(150), final: .milliseconds(150))

    func turn(_ wire: VoiceWire, paired: Bool = true, connected: Bool = true) -> VoiceTurn {
        let turn = VoiceTurn(send: { try await wire.send($0) }, isPaired: { paired },
                             waitUntilConnected: { _ in connected }, budgets: Self.fast)
        wire.turn = turn
        return turn
    }

    @Test func emptyRequestIsUnclearWithoutSending() async {
        let wire = VoiceWire()
        #expect(await turn(wire).start("   ") == .speak(VoiceLines.unclear))
        #expect(wire.sent.isEmpty)
    }

    @Test func notPairedSaysSo() async {
        let wire = VoiceWire()
        #expect(await turn(wire, paired: false).start("what's waiting") == .speak(VoiceLines.notPaired))
        #expect(wire.sent.isEmpty)
    }

    @Test func noConnectionIsUnreachable() async {
        let wire = VoiceWire()
        let turn = turn(wire, connected: false)
        #expect(await turn.start("what's waiting") == .speak(VoiceLines.unreachable))
        #expect(!turn.isActive)
    }

    @Test func sendFailureIsUnreachable() async {
        let wire = VoiceWire()
        wire.failSend = true
        #expect(await turn(wire).start("what's waiting") == .speak(VoiceLines.unreachable))
    }

    @Test func requestIsTrimmedAndCappedAt500() async {
        let wire = VoiceWire()
        wire.reply = { _ in VoiceReply(speech: "ok") }
        _ = await turn(wire).start("  " + String(repeating: "a", count: 600) + "  ")
        guard case .ask(_, let text) = wire.sent.first else { Issue.record("no ask sent"); return }
        #expect(text.count == 500)
    }

    /// The reply arrives while `send` is still running: the turn must already be listening.
    @Test func answerDuringSendIsHeard() async {
        let wire = VoiceWire()
        wire.reply = { _ in VoiceReply(speech: "Nothing is waiting.") }
        let turn = turn(wire)
        #expect(await turn.start("what's waiting") == .speak("Nothing is waiting."))
        #expect(!turn.isActive)
    }

    @Test func slowMacSaysStillThinking() async {
        let wire = VoiceWire()
        #expect(await turn(wire).start("what's waiting") == .speak(VoiceLines.stillThinking))
    }

    @Test func lateAnswerIsNotDelivered() async {
        let wire = VoiceWire()
        let turn = turn(wire)
        _ = await turn.start("what's waiting")
        guard case .ask(let askId, _) = wire.sent.first else { Issue.record("no ask sent"); return }
        #expect(!turn.deliver(askId: askId, reply: VoiceReply(speech: "Nothing is waiting.")))
    }

    @Test func otherRepliesBecomeSteps() async {
        let wire = VoiceWire()
        let promptId = UUID()
        wire.reply = { _ in VoiceReply(speech: "That one's risky. Approve it on your watch.", next: .approveOnWatch(promptId: promptId)) }
        #expect(await turn(wire).start("delete it") ==
                .approveOnWatch(promptId: promptId, speech: "That one's risky. Approve it on your watch."))

        wire.reply = { _ in VoiceReply(speech: "Switched to Rain.", next: .directive(.setTheme(name: "Rain"))) }
        #expect(await turn(wire).start("use rain") == .directive(.setTheme(name: "Rain"), speech: "Switched to Rain."))
    }

    @Test func staysActiveUntilConfirmed() async {
        let wire = VoiceWire()
        wire.reply = { message in
            guard case .ask = message else { return VoiceReply(speech: "Done: Open Notes") }
            return VoiceReply(speech: "Open Notes?", next: .confirm)
        }
        let turn = turn(wire)
        guard case .confirm(let askId, let speech) = await turn.start("open notes") else {
            Issue.record("expected a confirm step"); return
        }
        #expect(speech == "Open Notes?")
        #expect(turn.isActive) // the app keeps its connection while Siri asks
        #expect(await turn.confirm(askId: askId, approve: true) == "Done: Open Notes")
        #expect(!turn.isActive)
        #expect(wire.sent.last == .confirm(askId: askId, approve: true))
    }

    @Test func declineSaysCancelledEvenWithoutAReply() async {
        let wire = VoiceWire()
        wire.reply = VoiceWire.confirmThenSilence
        let turn = turn(wire)
        guard case .confirm(let askId, _) = await turn.start("open notes") else { Issue.record("expected confirm"); return }
        #expect(await turn.confirm(askId: askId, approve: false) == VoiceLines.cancelled)
        #expect(wire.sent.last == .confirm(askId: askId, approve: false))
    }

    @Test func slowRunSaysStillRunning() async {
        let wire = VoiceWire()
        wire.reply = VoiceWire.confirmThenSilence
        let turn = turn(wire)
        guard case .confirm(let askId, _) = await turn.start("open notes") else { Issue.record("expected confirm"); return }
        #expect(await turn.confirm(askId: askId, approve: true) == VoiceLines.stillRunning)
    }

    @Test func connectionLostAfterApproving() async {
        let wire = VoiceWire()
        wire.reply = VoiceWire.confirmThenSilence
        wire.loseOnConfirm = true
        let turn = turn(wire)
        guard case .confirm(let askId, _) = await turn.start("open notes") else { Issue.record("expected confirm"); return }
        #expect(await turn.confirm(askId: askId, approve: true) == VoiceLines.lostAfterApproving)
        #expect(!turn.isActive)
    }
}
```

- [ ] **Step 2: Run the tests and check they fail**

Run: `swift test --package-path Shared/OnAirKit --filter VoiceTurnTests`
Expected: FAIL to compile with "cannot find 'VoiceTurn' in scope".

- [ ] **Step 3: Write `VoiceTurn`**

Create `Shared/OnAirKit/Sources/OnAirKit/VoiceTurn.swift`:

```swift
import Foundation

/// The device side of one spoken request: send it to the Mac, wait a bounded time for the
/// answer, and turn that into what Siri does next. Used by the watch and the iPhone.
@MainActor
public final class VoiceTurn {
    public struct Budgets: Sendable {
        public var connect: Duration
        public var answer: Duration
        public var final: Duration

        public init(connect: Duration, answer: Duration, final: Duration) {
            self.connect = connect
            self.answer = answer
            self.final = final
        }

        public static let standard = Budgets(connect: .seconds(4), answer: .seconds(8), final: .seconds(8))
    }

    public enum Step: Equatable, Sendable {
        case speak(String)
        /// Siri asks `speech`; call `confirm(askId:approve:)` with the answer.
        case confirm(askId: UUID, speech: String)
        case approveOnWatch(promptId: UUID?, speech: String)
        /// The app does `directive`, then Siri says `speech`.
        case directive(DeviceDirective, speech: String)
    }

    /// True from sending a request until Siri's last line, including the "Approve?" gap,
    /// so the app keeps its connection open while Siri has it in the background.
    public private(set) var isActive = false

    private enum Outcome { case reply(VoiceReply), timedOut, lost }

    private let send: @MainActor (Message) async throws -> Void
    private let isPaired: @MainActor () -> Bool
    private let waitUntilConnected: @MainActor (Duration) async -> Bool
    private let budgets: Budgets
    private var waiting: (askId: UUID, continuation: CheckedContinuation<Outcome, Never>)?

    public init(send: @escaping @MainActor (Message) async throws -> Void,
                isPaired: @escaping @MainActor () -> Bool,
                waitUntilConnected: @escaping @MainActor (Duration) async -> Bool,
                budgets: Budgets = .standard) {
        self.send = send
        self.isPaired = isPaired
        self.waitUntilConnected = waitUntilConnected
        self.budgets = budgets
    }

    public func start(_ request: String) async -> Step {
        let text = String(request.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        guard !text.isEmpty else { return .speak(VoiceLines.unclear) }
        guard isPaired() else { return .speak(VoiceLines.notPaired) }
        isActive = true
        guard await waitUntilConnected(budgets.connect) else {
            isActive = false
            return .speak(VoiceLines.unreachable)
        }
        let askId = UUID()
        let outcome = await exchange(.ask(id: askId, text: text), askId: askId, within: budgets.answer)
        guard case .reply(let reply) = outcome else {
            isActive = false
            return .speak(outcome.isTimeout ? VoiceLines.stillThinking : VoiceLines.unreachable)
        }
        switch reply.next {
        case .confirm:
            return .confirm(askId: askId, speech: reply.speech) // still active until `confirm`
        case .done:
            isActive = false
            return .speak(reply.speech)
        case .approveOnWatch(let promptId):
            isActive = false
            return .approveOnWatch(promptId: promptId, speech: reply.speech)
        case .directive(let directive):
            isActive = false
            return .directive(directive, speech: reply.speech)
        }
    }

    /// Sends the user's answer to "Approve?" and returns Siri's last line.
    public func confirm(askId: UUID, approve: Bool) async -> String {
        defer { isActive = false }
        let outcome = await exchange(.confirm(askId: askId, approve: approve), askId: askId, within: budgets.final)
        switch (approve, outcome) {
        case (_, .reply(let reply)): return reply.speech
        case (false, _): return VoiceLines.cancelled
        case (true, .timedOut): return VoiceLines.stillRunning
        case (true, .lost): return VoiceLines.lostAfterApproving
        }
    }

    /// Hands the Mac's `.answer` to the waiting request. False when nothing waits for it (it
    /// came after Siri gave up), so the app can show it another way.
    @discardableResult
    public func deliver(askId: UUID, reply: VoiceReply) -> Bool {
        finish(askId, .reply(reply))
    }

    /// The session dropped: whatever is waiting ends now instead of at its budget.
    public func connectionLost() {
        if let waiting { finish(waiting.askId, .lost) }
    }

    /// Starts listening for `askId` before sending, so an answer that beats `send` returning is kept.
    private func exchange(_ message: Message, askId: UUID, within budget: Duration) async -> Outcome {
        if let waiting { finish(waiting.askId, .lost) }
        return await withCheckedContinuation { continuation in
            waiting = (askId, continuation)
            Task { @MainActor in
                do { try await send(message) } catch { finish(askId, .lost) }
            }
            Task { @MainActor in
                try? await Task.sleep(for: budget)
                finish(askId, .timedOut)
            }
        }
    }

    @discardableResult
    private func finish(_ askId: UUID, _ outcome: Outcome) -> Bool {
        guard let waiting, waiting.askId == askId else { return false }
        self.waiting = nil
        waiting.continuation.resume(returning: outcome)
        return true
    }
}

private extension VoiceTurn.Outcome {
    var isTimeout: Bool { if case .timedOut = self { true } else { false } }
}
```

If the compiler rejects `private extension VoiceTurn.Outcome` because `Outcome` is private, move `isTimeout` into the enum's body as a computed property.

- [ ] **Step 4: Run the tests and check they pass**

Run: `swift test --package-path Shared/OnAirKit --filter VoiceTurnTests`
Expected: PASS (13 tests). Then run the whole package with `swift test --package-path Shared/OnAirKit` and expect PASS.

- [ ] **Step 5: Commit**

```bash
git add Shared/OnAirKit/Sources/OnAirKit/VoiceTurn.swift Shared/OnAirKit/Tests/OnAirKitTests/VoiceTurnTests.swift
git commit -m "Add VoiceTurn, the device side of a spoken request"
```

## Task 4: Actions for every kind of request

**Files:**
- Modify: `MacHost/Sources/HostCore/Agent/ActionCatalog.swift` (whole file below)
- Modify: `MacHost/Sources/HostCore/Agent/ActionRunner.swift`, in `private func run(_ step: ActionStep)`
- Test: `MacHost/Tests/HostCoreTests/AgentTests.swift`, in `struct ProposalValidatorTests`

**Interfaces:**
- Consumes: nothing new.
- Produces:
  - New `ActionID` cases: `readPending`, `readStatus`, `readFeed`, `markImportant`, `markNotImportant`, `setTheme`, `reconnectWatch`, `answerPrompt`.
  - `ActionSpec.Kind { question, control, macAction, answer }` and `ActionSpec.kind`.
  - New `ActionSpec.Argument` cases: `itemWords`, `themeName`, `optionWords`.
  - `Plan.kind: ActionSpec.Kind?`, which is nil when the plan has no steps.
  - `PlanError.mixedKinds`.
  - Validator rules:
    - A plan has one kind.
    - A plan that isn't a Mac action has exactly 1 step after duplicates are removed.

- [ ] **Step 1: Write the failing tests**

In `MacHost/Tests/HostCoreTests/AgentTests.swift`, add these inside `struct ProposalValidatorTests` after `tooManyStepsAndEmptySummaryAreRejected`:

```swift
    @Test func eachPlanHasOneKind() throws {
        let plan = try ProposalValidator.validate(request: "what's waiting", summary: "Read the waiting questions",
                                                  steps: [Raw(action: "readPending", argument: nil)], risk: .low)
        #expect(plan.kind == .question)
        #expect(throws: PlanError.mixedKinds) {
            try ProposalValidator.validate(request: "", summary: "x", steps: [
                Raw(action: "readFeed", argument: nil), Raw(action: "openApp", argument: "Notes"),
            ], risk: .low)
        }
    }

    @Test func onlyMacActionsChainSteps() {
        #expect(throws: PlanError.tooManySteps) {
            try ProposalValidator.validate(request: "", summary: "x", steps: [
                Raw(action: "markImportant", argument: "Xcode build"), Raw(action: "markImportant", argument: "Lunch"),
            ], risk: .low)
        }
    }

    @Test func nothingFitsHasNoKind() throws {
        let plan = try ProposalValidator.validate(request: "order a pizza", summary: "I can't do that", steps: [], risk: .low)
        #expect(plan.kind == nil)
    }

    @Test(arguments: [("markImportant", "the Xcode build"), ("setTheme", "Rain"), ("answerPrompt", "allow once")])
    func wordArgumentsAreKept(action: String, argument: String) throws {
        let plan = try ProposalValidator.validate(request: "", summary: "x", steps: [Raw(action: action, argument: argument)], risk: .low)
        #expect(plan.steps.first?.argument == argument)
    }

    @Test(arguments: ["markImportant", "setTheme", "answerPrompt"])
    func wordArgumentsMustBeSafe(action: String) {
        #expect(throws: PlanError.self) {
            try ProposalValidator.validate(request: "", summary: "x", steps: [Raw(action: action, argument: "$(rm)")], risk: .low)
        }
    }

    @Test func kindsAndSummaries() {
        #expect(ActionCatalog.spec(.readStatus).kind == .question)
        #expect(ActionCatalog.spec(.reconnectWatch).kind == .control)
        #expect(ActionCatalog.spec(.runShortcut).kind == .macAction)
        #expect(ActionCatalog.spec(.answerPrompt).kind == .answer)
        #expect(ActionStep(action: .setTheme, argument: "Rain").summary == "Switch theme to Rain")
        #expect(ActionStep(action: .markImportant, argument: "Xcode build").summary == "Mark “Xcode build” important")
    }
```

- [ ] **Step 2: Run the tests and check they fail**

Run: `swift test --package-path MacHost --filter ProposalValidatorTests`
Expected: FAIL to compile with "type 'ActionID' has no member 'readPending'" and "has no member 'mixedKinds'".

- [ ] **Step 3: Extend the catalog and validator**

In `MacHost/Sources/HostCore/Agent/ActionCatalog.swift`, replace everything from `public enum ActionID` through the end of `struct Plan` with the following:

```swift
public enum ActionID: String, Codable, Sendable, CaseIterable {
    // Mac actions
    case musicPlayPause
    case openApp
    case runShortcut
    // Questions, answered from the Mac's state
    case readPending
    case readStatus
    case readFeed
    // OnAir's own controls
    case markImportant
    case markNotImportant
    case setTheme
    case reconnectWatch
    // An answer to the waiting question
    case answerPrompt
}

public struct ActionSpec: Sendable {
    public enum Argument: Sendable {
        case none
        case appName
        case shortcutName
        /// Words from a feed item's title.
        case itemWords
        /// A theme's spoken name.
        case themeName
        /// The option the user said ("allow once", "the second one").
        case optionWords
    }

    /// One kind per plan: it decides how the request is confirmed and who does it.
    public enum Kind: Sendable {
        case question, control, macAction, answer
    }

    public let id: ActionID
    /// For the model's instructions.
    public let description: String
    public let argument: Argument
    public let kind: Kind
    /// The floor for a plan containing this action; the model can only raise it.
    public let risk: Risk
}

public enum ActionCatalog {
    public static let actions: [ActionSpec] = [
        ActionSpec(id: .musicPlayPause, description: "Play or pause the Music app.", argument: .none, kind: .macAction, risk: .low),
        ActionSpec(id: .openApp, description: "Open (launch or bring forward) a Mac app by its name.", argument: .appName, kind: .macAction, risk: .low),
        // A shortcut can do anything the user built into it, so it is never low risk.
        ActionSpec(id: .runShortcut, description: "Run one of the user's Shortcuts by its exact name.", argument: .shortcutName, kind: .macAction, risk: .medium),
        ActionSpec(id: .readPending, description: "Read out the questions waiting for an answer.", argument: .none, kind: .question, risk: .low),
        ActionSpec(id: .readStatus, description: "Say whether an agent on the Mac is working and how many questions are waiting.", argument: .none, kind: .question, risk: .low),
        ActionSpec(id: .readFeed, description: "Read out the important items in the OnAir feed.", argument: .none, kind: .question, risk: .low),
        ActionSpec(id: .markImportant, description: "Mark a feed item important. Argument: words from its title.", argument: .itemWords, kind: .control, risk: .low),
        ActionSpec(id: .markNotImportant, description: "Mark a feed item not important. Argument: words from its title.", argument: .itemWords, kind: .control, risk: .low),
        ActionSpec(id: .setTheme, description: "Switch the OnAir theme. Argument: the theme's name.", argument: .themeName, kind: .control, risk: .low),
        ActionSpec(id: .reconnectWatch, description: "Reconnect the Apple Watch to the Mac.", argument: .none, kind: .control, risk: .low),
        // The waiting question's own risk decides how it is confirmed (see VoiceDesk).
        ActionSpec(id: .answerPrompt, description: "Answer the waiting question. Argument: the option the user said, like allow, deny or the second one.", argument: .optionWords, kind: .answer, risk: .low),
    ]

    public static func spec(_ id: ActionID) -> ActionSpec {
        actions.first { $0.id == id }!
    }
}

public struct ActionStep: Sendable, Equatable {
    public let action: ActionID
    public let argument: String?

    public init(action: ActionID, argument: String? = nil) {
        self.action = action
        self.argument = argument
    }

    /// One line for the approval card.
    public var summary: String {
        switch action {
        case .musicPlayPause: "Play/pause Music"
        case .openApp: "Open \(argument ?? "app")"
        case .runShortcut: "Run shortcut “\(argument ?? "")”"
        case .readPending: "Read waiting questions"
        case .readStatus: "Read status"
        case .readFeed: "Read the feed"
        case .markImportant: "Mark “\(argument ?? "")” important"
        case .markNotImportant: "Mark “\(argument ?? "")” not important"
        case .setTheme: "Switch theme to \(argument ?? "")"
        case .reconnectWatch: "Reconnect the watch"
        case .answerPrompt: "Answer “\(argument ?? "")”"
        }
    }
}

/// A validated proposal: only allowlisted actions with sanitized arguments.
public struct Plan: Sendable, Equatable {
    public let summary: String
    public let steps: [ActionStep]
    public let risk: Risk

    /// Nil when nothing the user asked for fits an action.
    public var kind: ActionSpec.Kind? {
        steps.first.map { ActionCatalog.spec($0.action).kind }
    }
}
```

In `enum PlanError`, add `case mixedKinds` after `case shortcutNotRequested(String)`. Then add this line to its `errorDescription` switch:

```swift
        case .mixedKinds: "Ask one thing at a time"
```

In `ProposalValidator.validate`, replace `case .appName, .shortcutName:` with:

```swift
            case .appName, .shortcutName, .itemWords, .themeName, .optionWords:
```

Then replace the final `return Plan(summary: summary, steps: validated, risk: planRisk)` with:

```swift
        // One kind per request, and only Mac actions chain.
        let kinds = Set(validated.map { ActionCatalog.spec($0.action).kind })
        guard kinds.count <= 1 else { throw .mixedKinds }
        if let kind = kinds.first, kind != .macAction, validated.count > 1 { throw .tooManySteps }
        return Plan(summary: summary, steps: validated, risk: planRisk)
```

In `MacHost/Sources/HostCore/Agent/ActionRunner.swift`, add this as the last case of the `switch step.action` in `private func run(_ step: ActionStep)`:

```swift
        default:
            // Questions, controls and answers are handled by VoiceDesk; they never reach the runner.
            throw RunError.failed("Not a Mac action")
```

- [ ] **Step 4: Run the tests and check they pass**

Run: `swift test --package-path MacHost --filter ProposalValidatorTests`
Expected: PASS. That includes the existing tests: `validPlanKeepsStepsAndRaisesRiskToTheActionFloor` mixes two Mac actions, which is still allowed.

Run: `swift build --package-path MacHost`
Expected: builds. `FoundationModelsBackend`'s `.anyOf(ActionID.allCases...)` picks up the new IDs automatically.

- [ ] **Step 5: Commit**

```bash
git add MacHost/Sources/HostCore/Agent/ActionCatalog.swift MacHost/Sources/HostCore/Agent/ActionRunner.swift MacHost/Tests/HostCoreTests/AgentTests.swift
git commit -m "Add question, control and answer actions with one kind per plan"
```

## Task 5: Teach the model every kind of request

**Files:**
- Modify: `MacHost/Sources/HostCore/Agent/AgentPrompt.swift` (`instructions(shortcuts:)` and the `argument` description in `jsonSchema`)
- Modify: `MacHost/Sources/HostCore/Agent/FoundationModelsBackend.swift` (`GeneratedStep.argument`'s `@Guide`)
- Test: `MacHost/Tests/HostCoreTests/AgentTests.swift`, in `struct ProposalValidatorTests`

**Interfaces:**
- Consumes: `ActionCatalog.actions`, `ActionID.allCases` (Task 4).
- Produces: nothing new in code. The model now proposes questions, controls and answers as well as Mac actions.

- [ ] **Step 1: Write the failing tests**

Add these inside `struct ProposalValidatorTests`:

```swift
    @Test func instructionsNameEveryActionAndKind() {
        let text = AgentPrompt.instructions(shortcuts: ["Morning Routine"])
        for id in ActionID.allCases { #expect(text.contains("- \(id.rawValue):"), "missing \(id.rawValue)") }
        #expect(text.contains("Never mix kinds in one plan"))
        #expect(text.contains("- Morning Routine"))
        #expect(!text.contains("approve or deny it"))
    }

    @Test func schemaOffersEveryActionAndExplainsArguments() throws {
        let steps = try #require((RawProposal.jsonSchema["properties"] as? [String: Any])?["steps"] as? [String: Any])
        let items = try #require(steps["items"] as? [String: Any])
        let properties = try #require(items["properties"] as? [String: Any])
        let action = try #require(properties["action"] as? [String: Any])
        #expect(action["enum"] as? [String] == ActionID.allCases.map(\.rawValue))
        let argument = try #require((properties["argument"] as? [String: Any])?["description"] as? String)
        #expect(argument == AgentPrompt.argumentGuide)
    }
```

- [ ] **Step 2: Run the tests and check they fail**

Run: `swift test --package-path MacHost --filter ProposalValidatorTests`
Expected: FAIL to compile with "type 'AgentPrompt' has no member 'argumentGuide'".

- [ ] **Step 3: Rewrite the instructions and argument description**

In `AgentPrompt.swift`, replace the whole `static func instructions(shortcuts:)` with:

```swift
    /// What the `argument` field holds, shared by the JSON schema and the on-device `@Guide`.
    static let argumentGuide = "App name for openApp, exact shortcut name for runShortcut, words from the item's title for markImportant and markNotImportant, theme name for setTheme, the option the user said for answerPrompt, empty otherwise"

    static func instructions(shortcuts: [String]) -> String {
        let actions = ActionCatalog.actions.map { "- \($0.id.rawValue): \($0.description)" }.joined(separator: "\n")
        let shortcutList = shortcuts.isEmpty ? "(none)" : shortcuts.prefix(50).map { "- \($0)" }.joined(separator: "\n")
        return """
            You turn a short spoken request into a plan of actions for OnAir. The request comes from Siri \
            on the user's Apple Watch, iPhone or Mac. OnAir decides how to confirm it, so never ask the user anything.

            Available actions (use only these):
            \(actions)

            The user's shortcuts (for runShortcut, use one of these names exactly):
            \(shortcutList)

            Rules:
            - A request is one of four kinds: a question (readPending, readStatus, readFeed), an OnAir control \
            (markImportant, markNotImportant, setTheme, reconnectWatch), a Mac action (musicPlayPause, openApp, \
            runShortcut) or an answer to the waiting question (answerPrompt). Never mix kinds in one plan.
            - Questions, controls and answers are exactly one step. Mac actions may be up to three steps, only when the user asked for each one.
            - Include only the actions the user explicitly asked for. Never add extra steps, suggestions or related actions.
            - Arguments: the app name for openApp, the exact shortcut name for runShortcut, words from the item's title \
            for markImportant and markNotImportant, the theme's name for setTheme, and the option the user said for \
            answerPrompt (like "allow", "deny" or "the second one"). Questions, musicPlayPause and reconnectWatch take no argument.
            - "Allow it", "yes, approve", "deny that" and "pick the second one" answer the waiting question.
            - Use runShortcut only when the user names or clearly describes one of the listed shortcuts.
            - If nothing fits, return no steps and a summary that says what you can't do.
            - The summary is one short sentence describing exactly the steps you chose.
            """
    }
```

In `RawProposal.jsonSchema`, replace the argument's description line:

```swift
                            "description": "App name for openApp, exact shortcut name for runShortcut, empty otherwise",
```

with:

```swift
                            "description": AgentPrompt.argumentGuide,
```

In `FoundationModelsBackend.swift`, replace the `@Guide` above `var argument: String` in `struct GeneratedStep`:

```swift
    @Guide(description: "App name for openApp, exact shortcut name for runShortcut, words from the item's title for markImportant and markNotImportant, theme name for setTheme, the option the user said for answerPrompt, empty otherwise")
    var argument: String
```

(`@Guide` needs a string literal, so it repeats `argumentGuide` word for word.)

- [ ] **Step 4: Run the tests and check they pass**

Run: `swift test --package-path MacHost --filter ProposalValidatorTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add MacHost/Sources/HostCore/Agent/AgentPrompt.swift MacHost/Sources/HostCore/Agent/FoundationModelsBackend.swift MacHost/Tests/HostCoreTests/AgentTests.swift
git commit -m "Teach the model questions, controls and answers"
```

## Task 6: VoiceDesk, the Mac side of a spoken request

**Files:**
- Create: `MacHost/Sources/HostCore/Agent/VoiceSpeech.swift`
- Create: `MacHost/Sources/HostCore/Agent/VoiceDesk.swift`
- Test: `MacHost/Tests/HostCoreTests/VoiceDeskTests.swift`

**Interfaces:**
- Consumes: `VoiceReply`, `DeviceDirective`, `VoiceLines` (Task 1); `VoiceMatch` (Task 2); `Plan.kind`, `PlanError.mixedKinds`, `ActionStep.summary` (Task 4); `PromptHub.post/answer`, `AgentActivity.isWorking/app`.
- Produces:
  - `public enum VoiceCaller: Equatable, Sendable { case watch(keyId: String), phone(keyId: String), local }`
  - `@MainActor public final class VoiceDesk` with:
    - `init(hub:activity:feedItems:mark:propose:execute:shortcuts:now:)` (signature below)
    - `func ask(_ request: String, id: UUID, from caller: VoiceCaller) async -> VoiceReply`
    - `func confirm(askId: UUID, approve: Bool, from caller: VoiceCaller) async -> VoiceReply?`, which is nil when the askId is unknown or belongs to another caller
  - `enum VoiceSpeech` (internal) with the sentences below.

- [ ] **Step 1: Write the failing tests**

Create `MacHost/Tests/HostCoreTests/VoiceDeskTests.swift`:

```swift
import Foundation
import Testing
import OnAirKit
@testable import HostCore

@MainActor
final class VoiceDeskTests {
    /// The desk's clock. It starts at the real time because PromptHub's expiry timer uses the real clock.
    final class Clock { var now = Date() }

    let hub = PromptHub()
    let activity = AgentActivity()
    let clock = Clock()
    var items: [FeedItem] = []
    var marked: [String] = []
    var executed: [[ActionStep]] = []

    static let openNotes = Plan(summary: "Open Notes", steps: [ActionStep(action: .openApp, argument: "Notes")], risk: .low)

    func desk(_ plan: Plan = openNotes, error: Error? = nil) -> VoiceDesk {
        VoiceDesk(
            hub: hub, activity: activity,
            feedItems: { [unowned self] in items },
            mark: { [unowned self] id, signal in marked.append("\(id) \(signal.rawValue)") },
            propose: { _, _ in
                if let error { throw error }
                return plan
            },
            execute: { [unowned self] steps in
                executed.append(steps)
                return (true, "Done: \(steps.map(\.summary).joined(separator: ", "))")
            },
            shortcuts: { [] },
            now: { [clock] in clock.now }
        )
    }

    func plan(_ action: ActionID, _ argument: String? = nil, risk: Risk = .low) -> Plan {
        Plan(summary: "x", steps: [ActionStep(action: action, argument: argument)], risk: risk)
    }

    func waiting(_ labels: [String], risk: Risk = .low) async -> Prompt {
        let prompt = Prompt(source: "cli", title: "Run the tests", options: labels.enumerated().map { Option(id: "\($0.offset)", label: $0.element) },
                            risk: risk, expiresAt: .now + 300, app: SourceApp(name: "Xcode", icon: nil))
        hub.postDetached(prompt)
        _ = await eventually { [hub] in hub.pending.contains { $0.id == prompt.id } }
        return prompt
    }

    func item(_ id: String, _ title: String, _ bucket: Bucket, minutesAgo: Double) -> FeedItem {
        FeedItem(id: id, bucket: bucket, source: "terminal", app: nil, title: title, summary: "",
                 date: .now - minutesAgo * 60, why: nil)
    }

    // MARK: Questions

    @Test func pendingQuestionsAreReadOut() async {
        #expect(await desk(plan(.readPending)).ask("what's waiting", id: UUID(), from: .local).speech == "Nothing is waiting.")
        _ = await waiting(["Allow", "Deny"])
        let reply = await desk(plan(.readPending)).ask("what's waiting", id: UUID(), from: .local)
        #expect(reply == VoiceReply(speech: "1 question waiting. From Xcode: Run the tests? Allow or Deny."))
    }

    @Test func statusSaysWorkAndWaitingCount() async {
        #expect(await desk(plan(.readStatus)).ask("status", id: UUID(), from: .local).speech == "Your Mac is idle. Nothing is waiting.")
        activity.report(id: "a", working: true, app: SourceApp(name: "Terminal", icon: nil))
        _ = await waiting(["Allow", "Deny"])
        #expect(await desk(plan(.readStatus)).ask("status", id: UUID(), from: .local).speech
            == "Your Mac is working in Terminal. 1 question is waiting.")
    }

    @Test func feedReadsImportantItemsNewestFirst() async {
        #expect(await desk(plan(.readFeed)).ask("feed", id: UUID(), from: .local).speech == "Nothing important in your feed.")
        items = [
            item("1", "Build failed", .urgent, minutesAgo: 5), item("2", "Lunch at noon", .normal, minutesAgo: 1),
            item("3", "Review requested", .high, minutesAgo: 2), item("4", "Deploy done", .high, minutesAgo: 9),
            item("5", "Disk almost full", .urgent, minutesAgo: 20),
        ]
        #expect(await desk(plan(.readFeed)).ask("feed", id: UUID(), from: .local).speech
            == "Review requested. Build failed. Deploy done. And 1 more.")
    }

    // MARK: Controls

    @Test func markingNeedsExactlyOneItem() async {
        items = [item("1", "Xcode build failed", .high, minutesAgo: 1), item("2", "Xcode build passed", .normal, minutesAgo: 2),
                 item("3", "Lunch with Sam", .low, minutesAgo: 3)]
        #expect(await desk(plan(.markImportant, "lunch")).ask("", id: UUID(), from: .local).speech == "Marked Lunch with Sam important.")
        #expect(await desk(plan(.markNotImportant, "pizza")).ask("", id: UUID(), from: .local).speech == "I couldn't find that in your feed.")
        #expect(marked == ["3 important"])
    }

    @Test func ambiguousFeedItemAsksForMore() async {
        items = [item("1", "Xcode build failed", .high, minutesAgo: 1), item("2", "Xcode build passed", .normal, minutesAgo: 2)]
        let reply = await desk(plan(.markImportant, "xcode build")).ask("", id: UUID(), from: .phone(keyId: "p"))
        #expect(reply == VoiceReply(speech: "I found 2 items about xcode build. Say more of the title."))
        #expect(marked.isEmpty)
    }

    @Test func themeAndReconnectDependOnTheCaller() async {
        let theme = desk(plan(.setTheme, "Rain"))
        #expect(await theme.ask("", id: UUID(), from: .phone(keyId: "p"))
            == VoiceReply(speech: "Switched to Rain.", next: .directive(.setTheme(name: "Rain"))))
        #expect(await theme.ask("", id: UUID(), from: .watch(keyId: "w"))
            == VoiceReply(speech: "Switched to Rain.", next: .directive(.setTheme(name: "Rain"))))
        #expect(await theme.ask("", id: UUID(), from: .local) == VoiceReply(speech: "Do that from your iPhone."))

        let reconnect = desk(plan(.reconnectWatch))
        #expect(await reconnect.ask("", id: UUID(), from: .phone(keyId: "p"))
            == VoiceReply(speech: "Reconnecting your watch.", next: .directive(.reconnectWatch)))
        #expect(await reconnect.ask("", id: UUID(), from: .watch(keyId: "w")) == VoiceReply(speech: "Your watch is already connected."))
        #expect(await reconnect.ask("", id: UUID(), from: .local) == VoiceReply(speech: "Do that from your iPhone."))
    }

    // MARK: Mac actions

    @Test func macActionRunsAfterVoiceConfirm() async {
        let desk = desk(), id = UUID()
        #expect(await desk.ask("open notes", id: id, from: .local) == VoiceReply(speech: "Open Notes?", next: .confirm))
        // The approval card is already waiting, so the watch can answer it too.
        #expect(hub.pending.map(\.title) == ["Open Notes"])
        #expect(await desk.confirm(askId: id, approve: true, from: .local) == VoiceReply(speech: "Done: Open Notes"))
        #expect(executed == [[ActionStep(action: .openApp, argument: "Notes")]])
        #expect(await desk.confirm(askId: id, approve: true, from: .local) == nil) // used up
    }

    @Test func declineCancelsAndRunsNothing() async {
        let desk = desk(), id = UUID()
        _ = await desk.ask("open notes", id: id, from: .local)
        #expect(await desk.confirm(askId: id, approve: false, from: .local) == VoiceReply(speech: "Cancelled."))
        #expect(executed.isEmpty && hub.pending.isEmpty)
    }

    @Test func watchTapBeforeVoiceConfirmWins() async throws {
        let desk = desk(), id = UUID()
        _ = await desk.ask("open notes", id: id, from: .watch(keyId: "w"))
        _ = try hub.answer(promptId: hub.pending[0].id, optionId: "approve")
        #expect(await eventually { [self] in executed.count == 1 })
        #expect(await desk.confirm(askId: id, approve: true, from: .watch(keyId: "w")) == VoiceReply(speech: "That was already answered."))
        #expect(executed.count == 1)
    }

    @Test func highRiskIsApprovedOnTheWatch() async {
        let risky = Plan(summary: "x", steps: [ActionStep(action: .runShortcut, argument: "Wipe")], risk: .high)
        let id = UUID()
        let fromWatch = await desk(risky).ask("", id: id, from: .watch(keyId: "w"))
        #expect(fromWatch == VoiceReply(speech: "That one's risky. Approve it on your watch.", next: .approveOnWatch(promptId: hub.pending.last?.id)))
        #expect(await desk(risky).ask("", id: UUID(), from: .phone(keyId: "p"))
            == VoiceReply(speech: "That one's risky. Approve it on your watch.", next: .approveOnWatch(promptId: nil)))
        #expect(await desk(risky).ask("", id: UUID(), from: .local)
            == VoiceReply(speech: "That one's risky. Approve it in OnAir.", next: .approveOnWatch(promptId: nil)))
        // Siri can't approve it.
        #expect(await desk(risky).confirm(askId: id, approve: true, from: .watch(keyId: "w")) == nil)
        #expect(executed.isEmpty)
    }

    @Test func lateConfirmExpiresThenIsForgotten() async {
        let desk = desk(), id = UUID(), late = UUID()
        _ = await desk.ask("open notes", id: id, from: .local)
        _ = await desk.ask("open notes", id: late, from: .local)
        clock.now += 61
        #expect(await desk.confirm(askId: id, approve: true, from: .local) == VoiceReply(speech: "That request expired."))
        clock.now += 60
        #expect(await desk.confirm(askId: late, approve: true, from: .local) == nil)
        #expect(executed.isEmpty)
    }

    @Test func onlyTheAskerCanConfirm() async {
        let desk = desk(), id = UUID()
        _ = await desk.ask("open notes", id: id, from: .watch(keyId: "w"))
        #expect(await desk.confirm(askId: id, approve: true, from: .phone(keyId: "p")) == nil)
        #expect(await desk.confirm(askId: id, approve: true, from: .watch(keyId: "w")) == VoiceReply(speech: "Done: Open Notes"))
    }

    // MARK: Answers

    @Test func answerIsConfirmedThenSent() async {
        #expect(await desk(plan(.answerPrompt, "allow")).ask("", id: UUID(), from: .local).speech == "Nothing is waiting.")
        _ = await waiting(["Allow", "Deny"])
        let desk = desk(plan(.answerPrompt, "allow")), id = UUID()
        #expect(await desk.ask("allow it", id: id, from: .local) == VoiceReply(speech: "Xcode asks Run the tests? Answer Allow?", next: .confirm))
        #expect(await desk.confirm(askId: id, approve: true, from: .local) == VoiceReply(speech: "Answered Allow."))
        #expect(hub.pending.isEmpty)
    }

    @Test func ambiguousOptionListsOptions() async {
        _ = await waiting(["Allow once", "Allow always", "Deny"])
        let desk = desk(plan(.answerPrompt, "allow")), id = UUID()
        #expect(await desk.ask("allow it", id: id, from: .local) == VoiceReply(speech: "Allow once, Allow always or Deny?"))
        #expect(await desk.confirm(askId: id, approve: true, from: .local) == nil)
        #expect(hub.pending.count == 1)
    }

    @Test func decliningAnAnswerLeavesTheQuestionWaiting() async {
        _ = await waiting(["Allow", "Deny"])
        let desk = desk(plan(.answerPrompt, "deny")), id = UUID()
        _ = await desk.ask("deny it", id: id, from: .local)
        #expect(await desk.confirm(askId: id, approve: false, from: .local) == VoiceReply(speech: "Cancelled."))
        #expect(hub.pending.count == 1)
    }

    @Test func highRiskQuestionIsAnsweredOnTheWatch() async {
        let prompt = await waiting(["Allow", "Deny"], risk: .high)
        #expect(await desk(plan(.answerPrompt, "allow")).ask("", id: UUID(), from: .watch(keyId: "w"))
            == VoiceReply(speech: "That one's risky. Approve it on your watch.", next: .approveOnWatch(promptId: prompt.id)))
        #expect(hub.pending.count == 1)
    }

    // MARK: Planner problems

    @Test func plannerProblemsAreSpokenPlainly() async {
        let nothingFits = "I can tell you what's waiting or what happened, answer a question, play or pause music, open an app, run a shortcut or change your theme."
        #expect(await desk(error: PlanError.mixedKinds).ask("", id: UUID(), from: .local).speech == "Ask one thing at a time.")
        #expect(await desk(error: PlanError.unknownAction("shell")).ask("", id: UUID(), from: .local).speech == nothingFits)
        #expect(await desk(Plan(summary: "I can't order pizza", steps: [], risk: .low)).ask("", id: UUID(), from: .local).speech == nothingFits)
        #expect(await desk(error: AgentSettings.Problem.noModel).ask("", id: UUID(), from: .local).speech
            == "Enter the local model's name (as your model server lists it)")
    }
}
```

- [ ] **Step 2: Run the tests and check they fail**

Run: `swift test --package-path MacHost --filter VoiceDeskTests`
Expected: FAIL to compile with "cannot find 'VoiceDesk' in scope".

- [ ] **Step 3: Write `VoiceSpeech`**

Create `MacHost/Sources/HostCore/Agent/VoiceSpeech.swift`:

```swift
import Foundation
import OnAirKit

/// What Siri says for the answers the Mac works out itself. Pure, so tests pin the wording.
enum VoiceSpeech {
    static let nothingFits = "I can tell you what's waiting or what happened, answer a question, play or pause music, open an app, run a shortcut or change your theme."
    static let nothingWaiting = "Nothing is waiting."
    static let nothingImportant = "Nothing important in your feed."
    static let notInFeed = "I couldn't find that in your feed."
    static let oneThing = "Ask one thing at a time."

    static func risky(onMac: Bool) -> String {
        onMac ? "That one's risky. Approve it in OnAir." : "That one's risky. Approve it on your watch."
    }

    /// "2 questions waiting. First, from Xcode: Run the tests? Allow or Deny."
    static func pending(_ prompts: [Prompt]) -> String {
        guard let first = prompts.first else { return nothingWaiting }
        let from = first.app?.name ?? "Your Mac"
        let lead = prompts.count == 1 ? "1 question waiting. From \(from)" : "\(prompts.count) questions waiting. First, from \(from)"
        return "\(lead): \(question(first.title)) \(VoiceMatch.optionList(first.options))."
    }

    static func status(working: Bool, app: SourceApp?, waiting: Int) -> String {
        let work = !working ? "Your Mac is idle." : app.map { "Your Mac is working in \($0.name)." } ?? "Your Mac is working."
        let queue = switch waiting {
        case 0: nothingWaiting
        case 1: "1 question is waiting."
        default: "\(waiting) questions are waiting."
        }
        return "\(work) \(queue)"
    }

    /// Urgent and high items, newest first: three titles, then how many more.
    static func feed(_ items: [FeedItem]) -> String {
        let important = items.filter { $0.bucket <= .high }.sorted { $0.date > $1.date }
        guard !important.isEmpty else { return nothingImportant }
        var lines = important.prefix(3).map { sentence($0.title) }
        if important.count > 3 { lines.append("And \(important.count - 3) more.") }
        return lines.joined(separator: " ")
    }

    static func marked(_ item: FeedItem, _ signal: FeedSignal) -> String {
        "Marked \(item.title) \(signal == .important ? "important" : "not important")."
    }

    static func manyItems(_ count: Int, _ words: String) -> String {
        "I found \(count) items about \(words). Say more of the title."
    }

    static func asks(_ prompt: Prompt, _ option: Option) -> String {
        "\(prompt.app?.name ?? "Your Mac") asks \(question(prompt.title)) Answer \(option.label)?"
    }

    /// Siri's "Approve?" line for a Mac action: what will run, as a question.
    static func confirmSteps(_ steps: [ActionStep]) -> String {
        steps.map(\.summary).joined(separator: ", ") + "?"
    }

    static func answered(_ label: String) -> String { "Answered \(label)." }

    private static func question(_ title: String) -> String { ending(title, with: "?") }
    private static func sentence(_ title: String) -> String { ending(title, with: ".") }

    private static func ending(_ text: String, with mark: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.last.map { ".?!".contains($0) } == true ? text : text + mark
    }
}
```

- [ ] **Step 4: Write `VoiceDesk`**

Create `MacHost/Sources/HostCore/Agent/VoiceDesk.swift`:

```swift
import Foundation
import OnAirKit

/// Who is talking to Siri: a paired watch or iPhone (by its key), or Siri on this Mac.
public enum VoiceCaller: Equatable, Sendable {
    case watch(keyId: String)
    case phone(keyId: String)
    case local
}

/// The Mac side of a spoken request. The model only proposes; this decides what happens:
/// questions are answered from the Mac's state, controls are done (or handed back to the
/// device), Mac actions wait for "Approve?" and answers go to the waiting question. Siri never
/// confirms anything high risk: that stays on the watch.
@MainActor
public final class VoiceDesk {
    public typealias Propose = @Sendable (_ request: String, _ shortcuts: [String]) async throws -> Plan
    public typealias Execute = @MainActor (_ steps: [ActionStep]) async -> (ok: Bool, message: String)

    /// Option ids on a Mac action's approval card.
    static let approve = Option(id: "approve", label: "Approve")
    static let deny = Option(id: "deny", label: "Deny")

    /// What a Siri "Approve?" will do.
    private enum Pending {
        /// The card is already posted; `run` finishes when it's answered, from Siri or the watch.
        case macAction(promptId: UUID, run: Task<String, Never>)
        case answer(promptId: UUID, option: Option)
    }

    private struct Entry {
        let caller: VoiceCaller
        let pending: Pending
        let expiresAt: Date
    }

    private let hub: PromptHub
    private let activity: AgentActivity
    private let feedItems: @MainActor () -> [FeedItem]
    private let mark: @MainActor (_ itemId: String, _ signal: FeedSignal) -> Void
    private let propose: Propose
    private let execute: Execute
    private let shortcuts: @Sendable () async -> [String]
    private let now: () -> Date
    private var entries: [UUID: Entry] = [:]

    public init(
        hub: PromptHub, activity: AgentActivity,
        feedItems: @escaping @MainActor () -> [FeedItem],
        mark: @escaping @MainActor (_ itemId: String, _ signal: FeedSignal) -> Void,
        propose: @escaping Propose, execute: @escaping Execute,
        shortcuts: @escaping @Sendable () async -> [String],
        now: @escaping () -> Date = Date.init
    ) {
        self.hub = hub
        self.activity = activity
        self.feedItems = feedItems
        self.mark = mark
        self.propose = propose
        self.execute = execute
        self.shortcuts = shortcuts
        self.now = now
    }

    /// Plans a request and says what happens next. `id` is the device's askId; a `.confirm`
    /// reply keeps it for `confirm(askId:approve:from:)`.
    public func ask(_ request: String, id: UUID, from caller: VoiceCaller) async -> VoiceReply {
        let plan: Plan
        do {
            plan = try await propose(request, await shortcuts())
        } catch PlanError.mixedKinds {
            return VoiceReply(speech: VoiceSpeech.oneThing)
        } catch is PlanError {
            return VoiceReply(speech: VoiceSpeech.nothingFits)
        } catch {
            return VoiceReply(speech: error.localizedDescription)
        }
        guard let kind = plan.kind, let step = plan.steps.first else { return VoiceReply(speech: VoiceSpeech.nothingFits) }
        switch kind {
        case .question: return VoiceReply(speech: answer(step.action))
        case .control: return control(step, from: caller)
        case .macAction: return startMacAction(plan, id: id, from: caller)
        case .answer: return startAnswer(step.argument ?? "", id: id, from: caller)
        }
    }

    /// Siri's "Approve?" was answered. Nil when this caller has no such ask.
    public func confirm(askId: UUID, approve: Bool, from caller: VoiceCaller) async -> VoiceReply? {
        let now = now()
        // Kept a minute past expiry, so a late "yes" hears "expired" rather than nothing.
        entries = entries.filter { now <= $0.value.expiresAt + 60 }
        guard let entry = entries[askId], entry.caller == caller else { return nil }
        entries[askId] = nil
        guard now < entry.expiresAt else { return VoiceReply(speech: VoiceLines.expired) }
        switch entry.pending {
        case .macAction(let promptId, let run):
            do {
                _ = try hub.answer(promptId: promptId, optionId: approve ? Self.approve.id : Self.deny.id, now: now)
            } catch {
                return VoiceReply(speech: Self.line(for: error))
            }
            return VoiceReply(speech: await run.value)
        case .answer(let promptId, let option):
            // Declining leaves the question waiting for the watch.
            guard approve else { return VoiceReply(speech: VoiceLines.cancelled) }
            do {
                _ = try hub.answer(promptId: promptId, optionId: option.id, now: now)
                return VoiceReply(speech: VoiceSpeech.answered(option.label))
            } catch {
                return VoiceReply(speech: Self.line(for: error))
            }
        }
    }

    // MARK: Kinds

    private func answer(_ question: ActionID) -> String {
        switch question {
        case .readPending: VoiceSpeech.pending(hub.pending)
        case .readFeed: VoiceSpeech.feed(feedItems())
        default: VoiceSpeech.status(working: activity.isWorking, app: activity.app, waiting: hub.pending.count)
        }
    }

    private func control(_ step: ActionStep, from caller: VoiceCaller) -> VoiceReply {
        let words = step.argument ?? ""
        switch step.action {
        case .markImportant, .markNotImportant:
            let signal: FeedSignal = step.action == .markImportant ? .important : .notImportant
            let found = VoiceMatch.feedItems(matching: words, in: feedItems())
            switch found.count {
            case 0: return VoiceReply(speech: VoiceSpeech.notInFeed)
            case 1:
                mark(found[0].id, signal)
                return VoiceReply(speech: VoiceSpeech.marked(found[0], signal))
            default: return VoiceReply(speech: VoiceSpeech.manyItems(found.count, words))
            }
        case .setTheme:
            // Themes live on the iPhone and watch; the device matches the name and may say it has none.
            guard caller != .local else { return VoiceReply(speech: VoiceLines.doFromPhone) }
            return VoiceReply(speech: VoiceLines.switched(to: words), next: .directive(.setTheme(name: words)))
        default: // reconnectWatch
            switch caller {
            case .phone: return VoiceReply(speech: VoiceLines.reconnecting, next: .directive(.reconnectWatch))
            case .watch: return VoiceReply(speech: VoiceLines.watchAlreadyConnected)
            case .local: return VoiceReply(speech: VoiceLines.doFromPhone)
            }
        }
    }

    private func startMacAction(_ plan: Plan, id: UUID, from caller: VoiceCaller) -> VoiceReply {
        // The title is built from the validated steps, not the model's wording, so what the user
        // approves is exactly what will run.
        let prompt = Prompt(source: "agent", title: plan.steps.map(\.summary).joined(separator: " · "), body: plan.summary,
                            options: [Self.approve, Self.deny], risk: plan.risk, expiresAt: now() + 60)
        // Starts synchronously, so the card is pending before Siri asks "Approve?" and the watch can answer it too.
        let run = Task.immediate { [self] () -> String in
            switch await hub.post(prompt) {
            case .answered(let option) where option.id == Self.approve.id: await execute(plan.steps).message
            case .answered, .cancelled: VoiceLines.cancelled
            case .expired: VoiceLines.expired
            }
        }
        guard plan.risk != .high else { return approveOnWatch(prompt.id, caller) }
        entries[id] = Entry(caller: caller, pending: .macAction(promptId: prompt.id, run: run), expiresAt: prompt.expiresAt)
        return VoiceReply(speech: VoiceSpeech.confirmSteps(plan.steps), next: .confirm)
    }

    private func startAnswer(_ words: String, id: UUID, from caller: VoiceCaller) -> VoiceReply {
        guard let prompt = hub.pending.first else { return VoiceReply(speech: VoiceSpeech.nothingWaiting) }
        guard prompt.risk != .high else { return approveOnWatch(prompt.id, caller) }
        guard case .match(let option) = VoiceMatch.option(for: words, in: prompt.options) else {
            return VoiceReply(speech: VoiceMatch.optionList(prompt.options) + "?")
        }
        entries[id] = Entry(caller: caller, pending: .answer(promptId: prompt.id, option: option), expiresAt: prompt.expiresAt)
        return VoiceReply(speech: VoiceSpeech.asks(prompt, option), next: .confirm)
    }

    /// High risk: the watch opens the card itself; elsewhere Siri only says where to approve it.
    private func approveOnWatch(_ promptId: UUID, _ caller: VoiceCaller) -> VoiceReply {
        let onWatch: UUID? = if case .watch = caller { promptId } else { nil }
        return VoiceReply(speech: VoiceSpeech.risky(onMac: caller == .local), next: .approveOnWatch(promptId: onWatch))
    }

    private static func line(for error: PromptHub.AnswerError) -> String {
        error == .expired ? VoiceLines.expired : VoiceLines.alreadyAnswered
    }
}
```

- [ ] **Step 5: Run the tests and check they pass**

Run: `swift test --package-path MacHost --filter VoiceDeskTests`
Expected: PASS (16 tests).

Run: `swift test --package-path MacHost`
Expected: PASS. `Agent` still exists and is untouched.

- [ ] **Step 6: Commit**

```bash
git add MacHost/Sources/HostCore/Agent/VoiceSpeech.swift MacHost/Sources/HostCore/Agent/VoiceDesk.swift MacHost/Tests/HostCoreTests/VoiceDeskTests.swift
git commit -m "Add VoiceDesk: answer, control, confirm and run spoken requests on the Mac"
```

## Task 7: One model setting, OpenClaw out of voice

**Files:**
- Modify: `MacHost/Sources/HostCore/Agent/AgentSettings.swift`
- Modify: `MacHost/Sources/HostCore/OpenClaw/OpenClawGateway.swift` (doc comment at lines 5–10, `// MARK: Voice brain` section)
- Modify: `MacHost/Sources/OnAirHost/AdvancedSettingsSections.swift` (Picker and `problem`)
- Modify: `MacHost/Sources/OnAirHost/OnAirHostApp.swift` (the voice block in `start(with:)`, the `openClaw` comment)
- Test: `MacHost/Tests/HostCoreTests/LocalLLMTests.swift` (`struct AgentSettingsTests`), `MacHost/Tests/HostCoreTests/OpenClawTests.swift`

**Interfaces:**
- Consumes: nothing new.
- Produces: `AgentSettings.backend(transport:) throws(Problem) -> AgentBackend`. `Brain`, `AgentSettings.Kind.openClaw` and `OpenClawGateway.ask` are gone.

- [ ] **Step 1: Update the tests**

In `struct AgentSettingsTests`:
- Replace every `try settings.brain()` with `try settings.backend()`.
- Replace `guard case .planner(.appleIntelligence) =` with `guard case .appleIntelligence =`.
- Replace `guard case .planner(.local(let backend)) =` with `guard case .local(let backend) =`.
- Replace `openClawIsItsOwnBrain` with:

```swift
    @Test func savedOpenClawLoadsAsAppleIntelligence() throws {
        let defaults = UserDefaults(suiteName: "wc-test-\(UUID().uuidString)")!
        defaults.set("openClaw", forKey: "agent.kind")
        guard case .appleIntelligence = try AgentSettings(defaults: defaults).backend() else {
            Issue.record("expected Apple Intelligence"); return
        }
    }
```

In `OpenClawTests.swift`, delete the tests `voiceRequestRunsOpenClawsAgent` and `askWhileDisconnectedFailsClearly`, and delete the fake gateway's two cases:

```swift
        case "agent":
            respond(to: frame, ok: true, payload: ["runId": "run-1", "status": "accepted"])
        case "agent.wait":
            respond(to: frame, ok: true, payload: ["runId": "run-1", "status": "ok"])
```

- [ ] **Step 2: Run the tests and check they fail**

Run: `swift test --package-path MacHost --filter AgentSettingsTests`
Expected: FAIL to compile with "value of type 'AgentSettings' has no member 'backend'".

- [ ] **Step 3: Replace `brain()` with `backend()`**

In `AgentSettings.swift`, delete the `Brain` enum and its doc comment. Change the class doc comment and `Kind` to:

```swift
/// Which model plans voice requests, chosen in Preferences and kept in UserDefaults.
/// Apple Intelligence is the default; a local OpenAI-compatible server is the alternative.
/// (A saved "openClaw" from earlier versions no longer parses, so it loads as Apple Intelligence.)
@MainActor @Observable
public final class AgentSettings {
    public enum Kind: String, CaseIterable, Sendable {
        case appleIntelligence
        case local
    }
```

Replace `brain(transport:)` with:

```swift
    /// The configured model, or why it can't be used.
    public func backend(transport: LocalLLMBackend.Transport? = nil) throws(Problem) -> AgentBackend {
        switch kind {
        case .appleIntelligence:
            return .appleIntelligence
        case .local:
            guard let url = URL(string: baseURL.trimmingCharacters(in: .whitespaces)),
                  ["http", "https"].contains(url.scheme?.lowercased()), let host = url.host(), !host.isEmpty
            else { throw .invalidURL }
            guard allowNonLocalServer || Self.isLoopback(host) else { throw .notLocal(host) }
            let model = model.trimmingCharacters(in: .whitespaces)
            guard !model.isEmpty else { throw .noModel }
            return .local(transport.map { LocalLLMBackend(baseURL: url, model: model, transport: $0) }
                ?? LocalLLMBackend(baseURL: url, model: model))
        }
    }
```

- [ ] **Step 4: Remove OpenClaw's voice brain**

In `OpenClawGateway.swift`, replace the doc comment above `@MainActor @Observable public final class OpenClawGateway` with:

```swift
/// Operator connection to a local OpenClaw gateway (protocol v4), bridging approvals: every
/// `exec.approval.requested` becomes a watch prompt; the answer goes back as
/// `exec.approval.resolve`. Unanswered prompts are left to the gateway's own timeout fallback,
/// never auto-approved.
```

Delete the `// MARK: Voice brain` line and the whole `public func ask(_ text: String) async -> (ok: Bool, message: String)` below it.

- [ ] **Step 5: Update the settings view and host**

In `AdvancedSettingsSections.swift`, delete the row `Text("OpenClaw agent").tag(AgentSettings.Kind.openClaw)`, change the footer to:

```swift
                Text("Turns what you ask Siri into one action. Siri asks before anything runs on your Mac; risky ones wait for the watch.")
```

and in `problem`, replace `_ = try settings.brain()` with `_ = try settings.backend()`.

In `OnAirHostApp.swift`, change the comment above `private(set) var openClaw` to:

```swift
    /// Operator connection to a local OpenClaw gateway (approvals bridge).
```

In `start(with:)`, replace from `// Voice requests: on-device model proposes` through the closing `}` of `router.askHandler = { … }` with:

```swift
        // Voice requests: the chosen model proposes, the watch approves, the Mac runs it.
        // The backend is read per request, so changing it in Preferences applies to the next one.
        let agentSettings = agentSettings
        let agent = Agent(hub: hub, propose: { request, shortcuts in
            try await MainActor.run(body: { try agentSettings.backend() }).propose(request, shortcuts: shortcuts)
        })
        // The feed: phones get a snapshot on sync and every (throttled) change; ratings train it.
        let feed = feed
        router.feedProvider = { [feed] in feed.snapshot() }
        router.onFeedback = { [feed] id, signal in feed.feedback(itemId: id, signal: signal) }
        router.askHandler = { await agent.handle($0) }
```

- [ ] **Step 6: Run the tests and build**

Run: `swift test --package-path MacHost --filter "AgentSettingsTests|OpenClawTests"`
Expected: PASS.

Run: `swift build --package-path MacHost`
Expected: builds. `grep -rn "brain()\|\.openClaw\b\|gateway.ask\|openClaw.ask" MacHost/Sources MacHost/Tests` prints nothing.

- [ ] **Step 7: Commit**

```bash
git add MacHost/Sources/HostCore/Agent/AgentSettings.swift MacHost/Sources/HostCore/OpenClaw/OpenClawGateway.swift MacHost/Sources/OnAirHost/AdvancedSettingsSections.swift MacHost/Sources/OnAirHost/OnAirHostApp.swift MacHost/Tests/HostCoreTests/LocalLLMTests.swift MacHost/Tests/HostCoreTests/OpenClawTests.swift
git commit -m "Plan voice requests with one model setting; OpenClaw keeps only the approvals bridge"
```

## Task 8: The router hands voice to VoiceDesk

**Files:**
- Modify: `MacHost/Sources/HostCore/SessionRouter.swift` (`Session`, `askHandler`, the `.ask` case, `answerRequest`)
- Delete: `MacHost/Sources/HostCore/Agent/Agent.swift`
- Modify: `MacHost/Sources/OnAirHost/OnAirHostApp.swift` (new `voiceDesk` property, the voice block in `start(with:)`)
- Test: `MacHost/Tests/HostCoreTests/AgentTests.swift` (delete `struct AgentTests`, rewrite `struct RouterAskTests` and `final class VoiceRoundTripTests`), `MacHost/Tests/HostCoreTests/RoleRoutingTests.swift`

**Interfaces:**
- Consumes: `VoiceDesk`, `VoiceCaller` (Task 6); `Message.confirm`, `Message.answer` (Task 1).
- Produces:
  - `SessionRouter.voiceDesk: VoiceDesk?` (replaces `askHandler`).
  - Wire behavior: `.ask` from a watch or iPhone → `.thinking`, then `.answer(askId:reply:)`. `.confirm` for an askId this session asked and is still waiting on → `.answer`. Otherwise `.error(code: "confirm", message: "Unknown request")`.
  - `Host.voiceDesk` (lazy), used by the Mac intent in Task 10.

- [ ] **Step 1: Rewrite the router tests**

In `AgentTests.swift`, delete the whole `struct AgentTests` (from its `@MainActor` through its closing `}`). Replace the whole `struct RouterAskTests` with:

```swift
@MainActor
struct RouterAskTests {
    let identity = Identity(privateKey: P256.Signing.PrivateKey())
    let hub = PromptHub()
    let registry = DeviceRegistry(fileURL: FileManager.default.temporaryDirectory
        .appending(path: "wc-\(UUID().uuidString)/devices.json"))
    let router: SessionRouter
    let device = P256.Signing.PrivateKey()
    let channel = FakeChannel()
    let session: SessionRouter.Session

    init() throws {
        router = SessionRouter(identity: identity, hub: hub, registry: registry, pairing: Pairing(identity: identity, port: 0))
        try registry.add(publicKey: device.publicKey, name: "Watch", apnsToken: nil)
        session = router.open(channel)
    }

    func desk() -> VoiceDesk {
        VoiceDesk(hub: hub, activity: AgentActivity(), feedItems: { [] }, mark: { _, _ in },
                  propose: { _, _ in Plan(summary: "Open Notes", steps: [ActionStep(action: .openApp, argument: "Notes")], risk: .low) },
                  execute: { steps in (true, "Done: \(steps.map(\.summary).joined(separator: ", "))") },
                  shortcuts: { [] })
    }

    func messages() throws -> [Message] {
        try channel.sent.map { try Frame.decode($0).open { [identity] _ in identity.publicKey }.message }
    }

    func send(_ message: Message) async throws {
        let frame = try Frame.seal(message, keyId: device.publicKey.keyId) { try device.signature(for: $0) }
        await router.receive(try frame.encoded(), from: session)
    }

    @Test func askRepliesThinkingThenTheAnswer() async throws {
        router.voiceDesk = desk()
        let id = UUID()
        try await send(.ask(id: id, text: "  open notes "))
        #expect(await eventually { channel.sent.count == 2 })
        #expect(try messages() == [.thinking(askId: id), .answer(askId: id, reply: VoiceReply(speech: "Open Notes?", next: .confirm))])
    }

    @Test func confirmRunsTheAsk() async throws {
        router.voiceDesk = desk()
        let id = UUID()
        try await send(.ask(id: id, text: "open notes"))
        #expect(await eventually { channel.sent.count == 2 })
        try await send(.confirm(askId: id, approve: true))
        #expect(await eventually { channel.sent.count == 3 })
        #expect(try messages().last == .answer(askId: id, reply: VoiceReply(speech: "Done: Open Notes")))
        // Answered, so a second confirm is unknown.
        try await send(.confirm(askId: id, approve: true))
        #expect(await eventually { channel.sent.count == 4 })
        #expect(try messages().last == .error(code: "confirm", message: "Unknown request"))
    }

    @Test func confirmForAnUnknownAskIsRefused() async throws {
        router.voiceDesk = desk()
        try await send(.confirm(askId: UUID(), approve: true))
        #expect(try messages() == [.error(code: "confirm", message: "Unknown request")])
    }

    @Test func askWithoutVoiceDeskIsUnsupported() async throws {
        try await send(.ask(id: UUID(), text: "open notes"))
        #expect(try messages() == [.error(code: "unsupported", message: "Voice requests are not set up on this Mac")])
    }

    @Test func overlongAskIsRejected() async throws {
        router.voiceDesk = desk()
        try await send(.ask(id: UUID(), text: String(repeating: "a", count: 501)))
        #expect(try messages() == [.error(code: "ask", message: "Say a request of up to 500 characters")])
    }
}
```

Replace the body of `final class VoiceRoundTripTests`, from `@Test func spokenRequestIsProposedApprovedAndRun()` to the end of the class, with:

```swift
    /// The next `.answer`, skipping the approval cards and closes the watch also receives.
    func nextAnswer(_ device: TestDevice) async throws -> VoiceReply {
        while true {
            if case .answer(_, let reply) = try await device.next() { return reply }
        }
    }

    @Test func spokenRequestIsConfirmedBySiriAndRun() async throws {
        router.voiceDesk = VoiceDesk(
            hub: hub, activity: AgentActivity(), feedItems: { [] }, mark: { _, _ in },
            propose: { try await FoundationModelsBackend().propose($0, shortcuts: $1) },
            execute: { [self] steps in
                executed.append(steps)
                return (true, "Done: \(steps.map(\.summary).joined(separator: ", "))")
            },
            shortcuts: { [] })
        router.start()
        let port = try await transport.start()
        defer {
            transport.stop()
            router.stop()
        }

        let device = TestDevice(pinning: identity.publicKey)
        try registry.add(publicKey: device.key.publicKey, name: "Watch", apnsToken: nil)
        try await device.link.connect(host: "127.0.0.1", port: port)
        let askId = UUID()
        try await device.send(.ask(id: askId, text: "open notes"))
        #expect(try await device.next() == .thinking(askId: askId))

        let question = try await nextAnswer(device)
        print("VOICE question: \(question.speech)")
        #expect(question == VoiceReply(speech: "Open Notes?", next: .confirm))
        try await device.send(.confirm(askId: askId, approve: true))

        let done = try await nextAnswer(device)
        print("VOICE result: \(done.speech)")
        #expect(done.speech.hasPrefix("Done"))
        #expect(executed == [[ActionStep(action: .openApp, argument: "Notes")]])
    }
```

In `RoleRoutingTests.swift`, add this after `extension PromptHub { … }`:

```swift
extension Harness {
    /// A desk whose model always proposes "Open Notes".
    func enableVoice() {
        router.voiceDesk = VoiceDesk(
            hub: hub, activity: AgentActivity(), feedItems: { [] }, mark: { _, _ in },
            propose: { _, _ in Plan(summary: "Open Notes", steps: [ActionStep(action: .openApp, argument: "Notes")], risk: .low) },
            execute: { _ in (true, "Done") }, shortcuts: { [] })
    }
}

extension RoleTestDevice {
    var answers: [VoiceReply] {
        received.compactMap { if case .answer(_, let reply) = $0 { reply } else { nil } }
    }
}
```

and add these inside `struct RoleRoutingTests`, after `phoneCannotAnswerApprovals`:

```swift
    @Test func phoneMayAsk() async {
        let h = await Harness.paired(watch: false, phone: true)
        h.enableVoice()
        h.phone.send(.ask(id: UUID(), text: "open notes"))
        #expect(await eventually { h.phone.answers == [VoiceReply(speech: "Open Notes?", next: .confirm)] })
    }

    @Test func confirmOnlyForOwnAsk() async {
        let h = await Harness.paired(watch: true, phone: true)
        h.enableVoice()
        let id = UUID()
        h.watch.send(.ask(id: id, text: "open notes"))
        #expect(await eventually { !h.watch.answers.isEmpty })
        h.phone.send(.confirm(askId: id, approve: true))
        #expect(await eventually { h.phone.receivedError(code: "confirm") })
        #expect(h.hub.pending.count == 1) // still waiting for the watch's own "yes"
    }

    @Test func answerGoesOnlyToTheAskingSession() async {
        let h = await Harness.paired(watch: true, phone: true)
        h.enableVoice()
        h.phone.send(.ask(id: UUID(), text: "open notes"))
        #expect(await eventually { !h.phone.answers.isEmpty })
        #expect(h.watch.answers.isEmpty)
    }
```

- [ ] **Step 2: Run the tests and check they fail**

Run: `swift test --package-path MacHost --filter "RouterAskTests|RoleRoutingTests"`
Expected: FAIL to compile with "value of type 'SessionRouter' has no member 'voiceDesk'".

- [ ] **Step 3: Route `.ask` and `.confirm` to VoiceDesk**

In `SessionRouter.swift`, add to `Session` after `fileprivate var isOpen = true`:

```swift
        /// Voice requests this session asked whose reply may still need a `.confirm`.
        fileprivate var asks: Set<UUID> = []
```

Replace the `askHandler` property and its doc comment with:

```swift
    /// Plans and runs spoken requests from watches and iPhones; nil means voice is unavailable.
    @ObservationIgnored public var voiceDesk: VoiceDesk?
```

Replace the whole `case .ask(let askId, let text):` branch in `receive` with:

```swift
        case .ask(let askId, let text):
            guard let caller = voiceCaller(frame.keyId, session) else { return }
            guard let voiceDesk else {
                return send(.error(code: "unsupported", message: "Voice requests are not set up on this Mac"), to: session)
            }
            let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...500).contains(request.count) else {
                return send(.error(code: "ask", message: "Say a request of up to 500 characters"), to: session)
            }
            send(.thinking(askId: askId), to: session)
            session.asks.insert(askId)
            // The model can take a while; keep handling this session's frames meanwhile.
            Task { answer(askId, with: await voiceDesk.ask(request, id: askId, from: caller), on: session) }
        case .confirm(let askId, let approve):
            guard let caller = voiceCaller(frame.keyId, session) else { return }
            guard let voiceDesk, session.asks.contains(askId) else {
                return send(.error(code: "confirm", message: "Unknown request"), to: session)
            }
            Task {
                guard let reply = await voiceDesk.confirm(askId: askId, approve: approve, from: caller) else {
                    session.asks.remove(askId)
                    if session.isOpen { send(.error(code: "confirm", message: "Unknown request"), to: session) }
                    return
                }
                answer(askId, with: reply, on: session)
            }
```

Replace the whole `private func answerRequest(_ text: String, on session: Session) async` (and its doc comment) with:

```swift
    /// Who is speaking, by the device's role; a key with no role was revoked.
    private func voiceCaller(_ keyId: String, _ session: Session) -> VoiceCaller? {
        switch registry.role(for: keyId) {
        case .watch: return .watch(keyId: keyId)
        case .phone: return .phone(keyId: keyId)
        case nil:
            send(.error(code: "wrong_role", message: "Not allowed for this device"), to: session)
            return nil
        }
    }

    /// Sends a voice reply to the device that asked. The askId stays open only while Siri asks "Approve?".
    private func answer(_ askId: UUID, with reply: VoiceReply, on session: Session) {
        if reply.next != .confirm { session.asks.remove(askId) }
        if session.isOpen { send(.answer(askId: askId, reply: reply), to: session) }
    }
```

Delete `MacHost/Sources/HostCore/Agent/Agent.swift`.

- [ ] **Step 4: Give the host one VoiceDesk**

In `OnAirHostApp.swift`, add this property to `Host` after `lazy var feed`:

```swift
    /// Siri's requests from every device. Lazy, so Siri on this Mac works before `start(with:)`.
    /// The model is read per request, so changing it in Preferences applies to the next one.
    @ObservationIgnored private(set) lazy var voiceDesk = VoiceDesk(
        hub: hub, activity: activity,
        feedItems: { [weak self] in self?.feed.items ?? [] },
        mark: { [weak self] id, signal in self?.feed.feedback(itemId: id, signal: signal) },
        propose: { [agentSettings] request, shortcuts in
            try await MainActor.run(body: { try agentSettings.backend() }).propose(request, shortcuts: shortcuts)
        },
        execute: { await ActionRunner().run($0) },
        shortcuts: { (try? await ActionRunner.shortcutNames()) ?? [] }
    )
```

In `start(with:)`, replace the block Task 7 wrote (from `// Voice requests: the chosen model proposes` through `router.askHandler = { await agent.handle($0) }`) with:

```swift
        // The feed: phones get a snapshot on sync and every (throttled) change; ratings train it.
        let feed = feed
        router.feedProvider = { [feed] in feed.snapshot() }
        router.onFeedback = { [feed] id, signal in feed.feedback(itemId: id, signal: signal) }
        router.voiceDesk = voiceDesk
```

- [ ] **Step 5: Run the tests and check they pass**

Run: `swift test --package-path MacHost`
Expected: PASS, with `RouterAskTests`, `RoleRoutingTests` and `VoiceDeskTests` all green. `grep -rn "askHandler\|Agent(" MacHost/Sources MacHost/Tests` prints nothing.

Run, if Apple Intelligence is on: `ONAIR_MODEL_EVAL=1 swift test --package-path MacHost --filter VoiceRoundTripTests`
Expected: PASS, printing `VOICE question: Open Notes?` and `VOICE result: Done: Open Notes`.

- [ ] **Step 6: Commit**

```bash
git add MacHost/Sources/HostCore/SessionRouter.swift MacHost/Sources/OnAirHost/OnAirHostApp.swift MacHost/Tests/HostCoreTests/AgentTests.swift MacHost/Tests/HostCoreTests/RoleRoutingTests.swift
git rm MacHost/Sources/HostCore/Agent/Agent.swift
git commit -m "Route voice from the watch and iPhone through VoiceDesk; remove Agent"
```

## Task 9: The Mac app moves into the Xcode project

Siri only finds intents listed in `Metadata.appintents`, which Xcode's App Intents build step writes and `swift build` does not. So the Mac app becomes an Xcode target (`OnAirMac`, product name `OnAir`). `HostCore` stays a Swift package, so `swift test` still covers it.

**Files:**
- Modify: `MacHost/Package.swift`
- Modify: `MacHost/Support/OnAirHost-Info.plist`
- Modify: `Apps/project.yml`
- Modify: `MacHost/run-host.sh`

**Interfaces:**
- Consumes: nothing new.
- Produces: the Xcode scheme `OnAirMac`, which builds `OnAir.app` (bundle id `com.alannguyen.onair.host`) from `MacHost/Sources/OnAirHost`. The `MacHost` package's library product `HostCore`. Tasks 10 and 13 build this scheme.

- [ ] **Step 1: Make HostCore a library product and drop the SwiftPM app**

Replace the whole of `MacHost/Package.swift` with:

```swift
// swift-tools-version: 6.2
import PackageDescription

// The Mac app itself is the `OnAirMac` target in Apps/project.yml (Xcode writes the App Intents
// metadata Siri reads; SwiftPM doesn't). This package holds everything testable, and `onair`.
let package = Package(
    name: "MacHost",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "HostCore", targets: ["HostCore"]),
        .executable(name: "onair", targets: ["onair"]),
    ],
    dependencies: [
        .package(path: "../Shared/OnAirKit"),
        // Self-signed X.509 certificate for the host's TLS identity (avoids hand-rolled ASN.1).
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.9.0"),
    ],
    targets: [
        // Everything testable: PromptHub, the local socket protocol, server and client.
        .target(name: "HostCore", dependencies: [
            "OnAirKit",
            .product(name: "X509", package: "swift-certificates"),
        ]),
        // `onair ask …` — lives here to share the socket protocol types with the host.
        .executableTarget(name: "onair", dependencies: ["HostCore", "OnAirKit"]),
        .testTarget(name: "HostCoreTests", dependencies: ["HostCore", "OnAirKit"]),
    ]
)
```

`MacHost/Sources/OnAirHost` stays where it is. SwiftPM ignores a folder no target names.

- [ ] **Step 2: Check the package still builds and tests**

Run: `swift build --package-path MacHost && swift test --package-path MacHost`
Expected: PASS. `swift build` no longer builds OnAirHost.

- [ ] **Step 3: Let Xcode fill in the executable name and bundle id**

In `MacHost/Support/OnAirHost-Info.plist`, replace

```xml
	<key>CFBundleExecutable</key>
	<string>OnAirHost</string>
```

with

```xml
	<key>CFBundleExecutable</key>
	<string>$(EXECUTABLE_NAME)</string>
```

and replace

```xml
	<key>CFBundleIdentifier</key>
	<string>com.alannguyen.onair.host</string>
```

with

```xml
	<key>CFBundleIdentifier</key>
	<string>$(PRODUCT_BUNDLE_IDENTIFIER)</string>
```

Leave every other key as it is. `CFBundleIconFile` stays `OnAirHost`, the name of the `.icns` the target copies.

- [ ] **Step 4: Add the OnAirMac target**

In `Apps/project.yml`, add `macOS` to `deploymentTarget`:

```yaml
  deploymentTarget:
    watchOS: "26.0"
    iOS: "26.0"
    macOS: "26.0"
```

Add the `MacHost` package under `packages:`, after `OnAirKit`:

```yaml
  MacHost:
    path: ../MacHost
```

Add this target at the end of `targets:`, after `OnAirPhone`:

```yaml
  # The Mac app (menu bar + main window). Its code lives in MacHost/Sources/OnAirHost; HostCore
  # comes from the MacHost package. The Info.plist is the hand-written one, not generated, so
  # XcodeGen never rewrites its usage strings.
  OnAirMac:
    type: application
    platform: macOS
    sources:
      - path: ../MacHost/Sources/OnAirHost
      - path: ../MacHost/Support/OnAirHost.icns
        buildPhase: resources
    dependencies:
      - package: MacHost
        product: HostCore
      - package: OnAirKit
    settings:
      base:
        PRODUCT_NAME: OnAir
        PRODUCT_BUNDLE_IDENTIFIER: com.alannguyen.onair.host
        INFOPLIST_FILE: ../MacHost/Support/OnAirHost-Info.plist
        GENERATE_INFOPLIST_FILE: NO
        # Signed by run-host.sh with a stable identity, so macOS keeps its privacy grants.
        CODE_SIGN_IDENTITY: "-"
```

- [ ] **Step 5: Build the Mac app with Xcode**

Run:

```bash
cd Apps && xcodegen && cd ..
xcodebuild -project Apps/OnAir.xcodeproj -scheme OnAirMac -configuration Debug -derivedDataPath Apps/build CODE_SIGNING_ALLOWED=NO build
```

Expected: `** BUILD SUCCEEDED **`. Then:

```bash
/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" -c "Print :CFBundleIdentifier" Apps/build/Build/Products/Debug/OnAir.app/Contents/Info.plist
ls Apps/build/Build/Products/Debug/OnAir.app/Contents/Resources/OnAirHost.icns
```

Expected: `OnAir`, `com.alannguyen.onair.host`, and the `.icns` path.

If the build fails because a file in `MacHost/Sources/OnAirHost` uses a name that only SwiftPM provides (for example `Bundle.module`), stop and report it. None exist when this plan was written.

- [ ] **Step 6: Build and install with Xcode in run-host.sh**

Replace the whole of `MacHost/run-host.sh` with:

```sh
#!/bin/sh
# Builds OnAir with Xcode (the OnAirMac target), installs it in /Applications and (re)launches it.
#
# Why Xcode: Siri finds the app's "Ask OnAir" through the App Intents metadata Xcode writes into
# the bundle; `swift build` doesn't. Why /Applications and `open`: macOS attributes privacy access
# (Bluetooth, local network, Apple Events) to the app, not to the terminal that started it.
set -e
cd "$(dirname "$0")"
(cd ../Apps && xcodegen)
xcodebuild -project ../Apps/OnAir.xcodeproj -scheme OnAirMac -configuration Debug \
    -derivedDataPath ../Apps/build CODE_SIGNING_ALLOWED=NO build
APP="../Apps/build/Build/Products/Debug/OnAir.app"
# A stable signature lets macOS remember Keychain and privacy permissions across rebuilds:
# ONAIR_SIGN_IDENTITY if set, else an Apple Development certificate, else a local one.
IDENTITY="${ONAIR_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
    IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ { print $2; exit }')"
fi
if [ -z "$IDENTITY" ]; then
    IDENTITY="watchClaw Local Signing"
    Support/make-signing-cert.sh "$IDENTITY"
fi
codesign --force --sign "$IDENTITY" "$APP"
# The SwiftPM build's process was OnAirHost; the Xcode build's is OnAir.
pkill -x OnAirHost 2>/dev/null || true
pkill -x OnAir 2>/dev/null || true
sleep 1
# Installed like any app: the copy in /Applications is the one that runs (and that Open at login uses).
DEST="/Applications/OnAir.app"
rm -rf "$DEST" "/Applications/OnAir Host.app"
ditto "$APP" "$DEST"
open "$DEST"
echo "Installed and started $DEST"
```

- [ ] **Step 7: Run it**

Run: `MacHost/run-host.sh`
Expected: it ends with `Installed and started /Applications/OnAir.app`, and the OnAir icon appears in the menu bar. `pgrep -x OnAir` prints a process id. A paired watch still connects without approving again (same bundle id and signing identity, so the same Keychain item).

- [ ] **Step 8: Commit**

```bash
git add MacHost/Package.swift MacHost/Support/OnAirHost-Info.plist Apps/project.yml MacHost/run-host.sh
git commit -m "Build the Mac app as the OnAirMac Xcode target"
```

## Task 10: "Ask OnAir" on the Mac

**Files:**
- Create: `MacHost/Sources/OnAirHost/AskOnAirIntent.swift`
- Modify: `MacHost/Sources/OnAirHost/OnAirHostApp.swift`

**Interfaces:**
- Consumes: `Host.voiceDesk` (Task 8); `VoiceDesk.ask(_:id:from:) async -> VoiceReply` and `VoiceDesk.confirm(askId:approve:from:) async -> VoiceReply?` (Task 6); `VoiceReply.next` (`.done`, `.confirm`, `.approveOnWatch(promptId:)`, `.directive(_)`) and `VoiceLines.unclear`, `.expired`, `.cancelled` (Task 1); the `OnAirMac` scheme (Task 9).
- Produces: `Host.windowState: MainWindowState`, `Host.openMainWindow: (() -> Void)?`, `Host.showApprovals()`. `AskOnAirIntent` and `OnAirShortcuts` in the Mac app.

There is no unit-test target for the app code. The logic it calls (`VoiceDesk`) is covered by `VoiceDeskTests`, so this task's check is the build plus the intent metadata.

- [ ] **Step 1: Give Host the main window**

Siri runs the intent inside the app, with no view to read `openWindow` from. So the window's state moves into `Host`, and the menu bar label hands `Host` a way to open the window, as it already does for the app delegate.

In `OnAirHostApp.swift`, add these to `Host` after `let feedSettings = FeedSettings()`:

```swift
    /// Which pane the main window shows; owned here so Siri can open it on Approvals.
    let windowState = MainWindowState()
    /// Opens (or brings forward) the main window. Set by the menu bar label, which exists from launch.
    @ObservationIgnored var openMainWindow: (() -> Void)?

    /// Shows the waiting questions, e.g. after Siri said "Approve it in OnAir."
    func showApprovals() {
        windowState.pane = .approvals
        openMainWindow?()
    }
```

In `struct OnAirHostApp`, delete `@State private var windowState = MainWindowState()`. In `body`, replace `MainWindow(host: host, state: windowState, policy: windowPolicy)` with `MainWindow(host: host, state: host.windowState, policy: windowPolicy)`, and `PreferencesCommand(state: windowState)` with `PreferencesCommand(state: host.windowState)`.

In `init()`, add after `_windowPolicy = State(initialValue: policy)`:

```swift
        // Before any scene: Siri can launch the app in the background to run "Ask OnAir".
        AppDependencyManager.shared.add(dependency: host)
```

and add `import AppIntents` to the imports at the top of the file, in alphabetical order (before `import AppKit`).

In `private struct MenuBarLabel`, replace the `.onAppear { … }` block with:

```swift
            .onAppear {
                let open = {
                    openWindow(id: MainWindow.windowID)
                    NSApplication.shared.activate()
                }
                appDelegate.onReopen = open
                host.openMainWindow = open
            }
```

- [ ] **Step 2: Build to check the move**

Run: `xcodebuild -project Apps/OnAir.xcodeproj -scheme OnAirMac -configuration Debug -derivedDataPath Apps/build CODE_SIGNING_ALLOWED=NO build`
Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 3: Write the intent**

Create `MacHost/Sources/OnAirHost/AskOnAirIntent.swift`:

```swift
import AppIntents
import HostCore
import OnAirKit

/// "Hey Siri, ask OnAir" on this Mac. Siri turns speech into text; the Mac's model turns the
/// text into one action. Siri asks "Approve?" before anything runs here, except app controls
/// and questions; a risky one opens Approvals instead.
struct AskOnAirIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask OnAir"
    static let description = IntentDescription("Asks OnAir what's waiting, answers a question, or runs an action on this Mac.")
    // Answers and runs things on this Mac: not from the lock screen.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Request", requestValueDialog: "What should OnAir do?")
    var request: String

    @Dependency private var host: Host

    static var parameterSummary: some ParameterSummary {
        Summary("Ask OnAir to \(\.$request)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = String(request.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        guard !text.isEmpty else { return say(VoiceLines.unclear) }
        let desk = host.voiceDesk
        let askId = UUID()
        let reply = await desk.ask(text, id: askId, from: .local)
        switch reply.next {
        case .done, .directive:
            return say(reply.speech)
        case .approveOnWatch:
            host.showApprovals()
            return say(reply.speech)
        case .confirm:
            let approve: Bool
            do {
                try await requestConfirmation(actionName: .go, dialog: IntentDialog("\(reply.speech)"))
                approve = true
            } catch {
                approve = false // "no", or Siri dismissed
            }
            let final = await desk.confirm(askId: askId, approve: approve, from: .local)
            return say(final?.speech ?? (approve ? VoiceLines.expired : VoiceLines.cancelled))
        }
    }

    /// Every path ends in one spoken line, so all returns have the same type.
    private func say(_ line: String) -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog("\(line)"))
    }
}

struct OnAirShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskOnAirIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Ask \(.applicationName) to do something",
                "Ask my Mac with \(.applicationName)",
                "Tell \(.applicationName)",
                "Hey \(.applicationName)",
                "Open a request in \(.applicationName)",
            ],
            shortTitle: "Ask OnAir",
            systemImageName: "airplane"
        )
    }
}
```

If the 26 SDK spells the confirmation call differently (for example `requestConfirmation(conditions:actionName:dialog:)`), use the overload that takes an `actionName` and an `IntentDialog`, and keep the `do`/`catch` so a "no" becomes `approve = false`.

- [ ] **Step 4: Build and check Siri can see it**

Run (the project is generated, so regenerate it to pick up the new file):

```bash
(cd Apps && xcodegen)
xcodebuild -project Apps/OnAir.xcodeproj -scheme OnAirMac -configuration Debug -derivedDataPath Apps/build CODE_SIGNING_ALLOWED=NO build
grep -rl "AskOnAirIntent" Apps/build/Build/Products/Debug/OnAir.app/Contents/Resources/Metadata.appintents
```

Expected: `** BUILD SUCCEEDED **`, then a path inside `Metadata.appintents` (the `extract.actionsdata` file).

- [ ] **Step 5: Try it**

Run `MacHost/run-host.sh`. Open Shortcuts on the Mac, search for "Ask OnAir", and run it with the text `what's waiting`.
Expected: Siri says "Nothing is waiting." (or reads the waiting questions). With a paired watch showing a high-risk question, `approve it` opens the OnAir window on Approvals and says "That one's risky. Approve it in OnAir."

- [ ] **Step 6: Commit**

```bash
git add MacHost/Sources/OnAirHost/AskOnAirIntent.swift MacHost/Sources/OnAirHost/OnAirHostApp.swift
git commit -m "Add Ask OnAir to the Mac app"
```

## Task 11: "Ask OnAir" on the watch

**Files:**
- Create: `Apps/Watch/AskOnAirIntent.swift`
- Delete: `Apps/Watch/AskMacIntent.swift`
- Modify: `Apps/Watch/WatchModel.swift`
- Modify: `Apps/Watch/OnAirApp.swift`

**Interfaces:**
- Consumes: `VoiceTurn` (`init(send:isPaired:waitUntilConnected:budgets:)`, `isActive`, `start(_:) async -> Step`, `confirm(askId:approve:) async -> String`, `deliver(askId:reply:) -> Bool`, `connectionLost()`) from Task 3; `Message.answer(askId:reply:)` and `VoiceLines` from Task 1; `VoiceMatch.theme(named:in:)` from Task 2; `MacSession.waitUntilConnected(timeout:)` (it calls `connect()` itself); `ThemeStore.available` and `ThemeStore.choose(_:)` in `Apps/Watch/Theme.swift`.
- Produces: `WatchModel.voice: VoiceTurn`, `WatchModel.bringToFront(_ promptId: UUID?)`. `WatchModel.ask(_:)` and `WatchModel.AskError` are gone.

Do not edit `Apps/Watch/PromptScreen.swift` or `Shared/OnAirKit/Sources/OnAirKit/Sky+SwiftUI.swift`: they hold the user's own uncommitted work. `PromptPager` shows the first prompt unless the user has already paged, so `bringToFront` moving the prompt to index 0 is enough.

The logic here is `VoiceTurn`'s, which `VoiceTurnTests` covers. This task's check is the watch build plus the intent metadata.

- [ ] **Step 1: Give the watch model a voice turn**

In `Apps/Watch/WatchModel.swift`, add after `@ObservationIgnored let session: MacSession`:

```swift
    /// One spoken request at a time, for Siri's "Ask OnAir".
    @ObservationIgnored let voice: VoiceTurn
```

and after `@ObservationIgnored private var pushToken: Data?`:

```swift
    /// A prompt Siri said to approve that hasn't arrived yet; it goes first when it does.
    @ObservationIgnored private var frontPrompt: UUID?
```

Replace the first line of `init()`:

```swift
        session = MacSession(role: .watch, deviceName: { WKInterfaceDevice.current().name })
```

with:

```swift
        let session = MacSession(role: .watch, deviceName: { WKInterfaceDevice.current().name })
        self.session = session
        voice = VoiceTurn(
            send: { try await session.send($0) },
            isPaired: { session.mac != nil },
            waitUntilConnected: { await session.waitUntilConnected(timeout: $0) }
        )
```

In `sessionChanged()`, add as its first line:

```swift
        if !session.isConnected { voice.connectionLost() } // Siri hears "lost" now, not after the wait
```

- [ ] **Step 2: Route the Mac's answer and put the prompt first**

In `handle(_:)`, in `case .prompt(let prompt):`, replace:

```swift
            } else {
                prompts.append(prompt)
            }
```

with:

```swift
            } else if prompt.id == frontPrompt {
                prompts.insert(prompt, at: 0)
                frontPrompt = nil
            } else {
                prompts.append(prompt)
            }
```

Add a case before `default:`:

```swift
        case .answer(let askId, let reply):
            thinking = false
            // Siri gave up waiting (or the request came from elsewhere): show it instead.
            if !voice.deliver(askId: askId, reply: reply) { show(reply.speech) }
```

Delete `enum AskError` and the whole `func ask(_ text: String) async throws(AskError)` with its doc comment. Add in their place:

```swift
    /// Siri said "Approve it on your watch": that question goes first. It may still be on its
    /// way from the Mac, so remember it until it arrives.
    func bringToFront(_ promptId: UUID?) {
        guard let promptId else { return }
        if let index = prompts.firstIndex(where: { $0.id == promptId }) {
            prompts.insert(prompts.remove(at: index), at: 0)
        } else {
            frontPrompt = promptId
        }
    }
```

- [ ] **Step 3: Build the theme store and phone link with the model**

Siri can start the app with no window, so `.task` may never run. Everything the intent needs has to exist after `init`.

In `Apps/Watch/OnAirApp.swift`, replace:

```swift
    @State private var phoneLink = PhoneLink()
    @State private var themes = ThemeStore()
```

with:

```swift
    @State private var phoneLink: PhoneLink
    @State private var themes: ThemeStore
```

Replace the body of `init()` with:

```swift
        let model = WatchModel()
        let phoneLink = PhoneLink()
        let themes = ThemeStore()
        phoneLink.model = model
        phoneLink.themes = themes
        themes.onChoose = { [phoneLink] id in phoneLink.sendChosenTheme(id) }
        phoneLink.activate()
        _model = State(initialValue: model)
        _phoneLink = State(initialValue: phoneLink)
        _themes = State(initialValue: themes)
        // For Siri's "Ask OnAir", which can run before any window.
        AppDependencyManager.shared.add(dependency: model)
        AppDependencyManager.shared.add(dependency: themes)
```

In `.task`, delete the four lines `phoneLink.model = model`, `phoneLink.themes = themes`, `themes.onChoose = …` and `phoneLink.activate()`. Keep `appDelegate.model = model` and the `#if DEBUG` block.

In `.onChange(of: scenePhase …)`, replace `case .background: model.disconnect()` with:

```swift
            // Not while Siri is mid-request: it runs us in the background and needs the link.
            case .background: if !model.voice.isActive { model.disconnect() }
```

- [ ] **Step 4: Replace the intent**

```bash
git rm Apps/Watch/AskMacIntent.swift
```

Create `Apps/Watch/AskOnAirIntent.swift`:

```swift
import AppIntents
import OnAirKit

/// "Hey Siri, ask OnAir" on the watch. Siri turns speech into text (watchOS has no speech API of
/// its own); the paired Mac works out what it means and answers in one sentence. Siri asks
/// "Approve?" before anything runs on the Mac, except app controls and questions; a risky one
/// opens OnAir on the question instead.
struct AskOnAirIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask OnAir"
    static let description = IntentDescription("Asks your Mac what's waiting, answers a question, or runs an action.")
    // Background for answers; the app comes forward only to approve a risky question.
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]

    @Parameter(title: "Request", requestValueDialog: "What should OnAir do?")
    var request: String

    @Dependency private var model: WatchModel
    @Dependency private var themes: ThemeStore

    static var parameterSummary: some ParameterSummary {
        Summary("Ask OnAir to \(\.$request)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        switch await model.voice.start(request) {
        case .speak(let line):
            return say(line)
        case .directive(.setTheme(let name), _):
            guard let theme = VoiceMatch.theme(named: name, in: themes.available) else {
                return say(VoiceLines.noTheme(name))
            }
            themes.choose(theme)
            return say(VoiceLines.switched(to: theme.name))
        case .directive(.reconnectWatch, let speech):
            model.reconnect()
            return say(speech)
        case .approveOnWatch(let promptId, let speech):
            model.bringToFront(promptId)
            do {
                try await continueInForeground(alwaysConfirm: false)
            } catch {
                return say(VoiceLines.openToApprove) // the user said no to opening OnAir
            }
            return say(speech)
        case .confirm(let askId, let speech):
            let approve: Bool
            do {
                try await requestConfirmation(actionName: .go, dialog: IntentDialog("\(speech)"))
                approve = true
            } catch {
                approve = false // "no", or Siri dismissed
            }
            return say(await model.voice.confirm(askId: askId, approve: approve))
        }
    }

    /// Every path ends in one spoken line, so all returns have the same type.
    private func say(_ line: String) -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog("\(line)"))
    }
}

struct OnAirShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskOnAirIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Ask \(.applicationName) to do something",
                "Ask my Mac with \(.applicationName)",
                "Tell \(.applicationName)",
                "Hey \(.applicationName)",
                "Open a request in \(.applicationName)",
            ],
            shortTitle: "Ask OnAir",
            systemImageName: "airplane"
        )
    }
}
```

The watch says its own theme sentence because the Mac can't see the watch's installed themes (see the deviations above). If the 26 SDK spells `continueInForeground` or `requestConfirmation` differently, use the overload with the same meaning and keep each `do`/`catch`: a refusal must still produce a spoken line.

- [ ] **Step 5: Build and check Siri can see it**

Run (regenerate first: a file was added and one removed):

```bash
(cd Apps && xcodegen)
xcodebuild -project Apps/OnAir.xcodeproj -scheme OnAir -destination 'generic/platform=watchOS Simulator' -derivedDataPath Apps/build CODE_SIGNING_ALLOWED=NO build
grep -rl "AskOnAirIntent" Apps/build/Build/Products/Debug-watchsimulator/OnAir.app/Metadata.appintents
```

Expected: `** BUILD SUCCEEDED **`, then a path inside `Metadata.appintents`. No file mentions `AskMacIntent` any more: `grep -rn AskMacIntent Apps` prints nothing.

- [ ] **Step 6: Commit**

```bash
git add Apps/Watch/AskOnAirIntent.swift Apps/Watch/WatchModel.swift Apps/Watch/OnAirApp.swift
git commit -m "Ask OnAir on the watch answers in Siri's voice"
```

(`git rm` already staged the deletion of `AskMacIntent.swift`.)

## Task 12: "Ask OnAir" on the iPhone

**Files:**
- Create: `Apps/Phone/AskOnAirIntent.swift`
- Modify: `Apps/Phone/PhoneModel.swift`
- Modify: `Apps/Phone/OnAirPhoneApp.swift`

**Interfaces:**
- Consumes: `VoiceTurn` from Task 3 (same members as in Task 11); `Message.answer(askId:reply:)` and `VoiceLines` from Task 1; `VoiceMatch.theme(named:in:)` from Task 2; `WatchBridge.reconnect()` and `WatchBridge.reconnectState` (`.failed(String)` when the watch can't be reached); `ThemeLibrary.all` and `ThemeLibrary.select(_ id: String)`.
- Produces: `PhoneModel.voice: VoiceTurn`. The iPhone's `AskOnAirIntent` and `OnAirShortcuts`.

The iPhone has no question screen, so `.approveOnWatch` only says its line. An answer that comes after Siri gave up is logged and dropped: the iPhone has no banner to show it on (see the deviations above).

- [ ] **Step 1: Give the iPhone model a voice turn**

In `Apps/Phone/PhoneModel.swift`, add after `@ObservationIgnored let session: MacSession`:

```swift
    /// One spoken request at a time, for Siri's "Ask OnAir".
    @ObservationIgnored let voice: VoiceTurn
```

In `init(bridge:)`, replace:

```swift
        session = MacSession(role: .phone, deviceName: { UIDevice.current.name }, defaults: defaults)
```

with:

```swift
        let session = MacSession(role: .phone, deviceName: { UIDevice.current.name }, defaults: defaults)
        self.session = session
        voice = VoiceTurn(
            send: { try await session.send($0) },
            isPaired: { session.mac != nil },
            waitUntilConnected: { await session.waitUntilConnected(timeout: $0) }
        )
```

Replace the `session.onStatusChange` closure with:

```swift
        session.onStatusChange = { [weak self] in
            guard let self else { return }
            guard self.session.isConnected else {
                self.voice.connectionLost() // Siri hears "lost" now, not after the wait
                return
            }
            // Feedback queued while the connection was still being set up goes now.
            guard !self.cache.queuedFeedback.isEmpty else { return }
            Task { await self.flush(using: self.session.send) }
        }
```

In `handle(_:)`, add a case before `default:`:

```swift
        case .answer(let askId, let reply):
            if !voice.deliver(askId: askId, reply: reply) {
                log.info("Late voice answer dropped") // Siri already gave up; never log its words
            }
```

- [ ] **Step 2: Build the theme library and watch link with the model**

Siri can start the app with no window, so `.task` may never run. In `Apps/Phone/OnAirPhoneApp.swift`, add `import AppIntents` at the top (first import). Replace `@State private var library = ThemeLibrary()` with `@State private var library: ThemeLibrary`, and replace the body of `init()` with:

```swift
        let bridge = WatchBridge()
        let library = ThemeLibrary()
        let model = PhoneModel(bridge: bridge)
        library.onSelect = { bridge.sendTheme($0) }
        bridge.onThemeChosen = { library.select($0) } // the watch's own picker chose one
        bridge.activate()
        _bridge = State(initialValue: bridge)
        _library = State(initialValue: library)
        _model = State(initialValue: model)
        // For Siri's "Ask OnAir", which can run before any window.
        AppDependencyManager.shared.add(dependency: model)
        AppDependencyManager.shared.add(dependency: bridge)
        AppDependencyManager.shared.add(dependency: library)
```

In `.task`, delete the three lines `library.onSelect = …`, `bridge.onThemeChosen = …` and `bridge.activate()`. Keep `bridge.sendTheme(library.selected)`, `bridge.sendLibrary(library.all)` and the tab choice.

In `.onChange(of: scenePhase …)`, replace `case .background: model.disconnect()` with:

```swift
                // Not while Siri is mid-request: it runs us in the background and needs the link.
                case .background: if !model.voice.isActive { model.disconnect() }
```

- [ ] **Step 3: Write the intent**

Create `Apps/Phone/AskOnAirIntent.swift`:

```swift
import AppIntents
import OnAirKit

/// "Hey Siri, ask OnAir" on the iPhone. Siri turns speech into text; the paired Mac works out
/// what it means and answers in one sentence. Siri asks "Approve?" before anything runs on the
/// Mac, except app controls and questions; a risky one is approved on the watch or the Mac.
struct AskOnAirIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask OnAir"
    static let description = IntentDescription("Asks your Mac what's waiting, answers a question, or runs an action.")
    // Reads your feed and runs things on your Mac: not from the lock screen.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Request", requestValueDialog: "What should OnAir do?")
    var request: String

    @Dependency private var model: PhoneModel
    @Dependency private var bridge: WatchBridge
    @Dependency private var library: ThemeLibrary

    static var parameterSummary: some ParameterSummary {
        Summary("Ask OnAir to \(\.$request)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        switch await model.voice.start(request) {
        case .speak(let line), .approveOnWatch(_, let line):
            return say(line)
        case .directive(.setTheme(let name), _):
            guard let theme = VoiceMatch.theme(named: name, in: library.all) else {
                return say(VoiceLines.noTheme(name))
            }
            library.select(theme.id) // also sends it to the watch
            return say(VoiceLines.switched(to: theme.name))
        case .directive(.reconnectWatch, let speech):
            bridge.reconnect()
            if case .failed(let why) = bridge.reconnectState { return say(why) } // watch app closed or out of reach
            return say(speech)
        case .confirm(let askId, let speech):
            let approve: Bool
            do {
                try await requestConfirmation(actionName: .go, dialog: IntentDialog("\(speech)"))
                approve = true
            } catch {
                approve = false // "no", or Siri dismissed
            }
            return say(await model.voice.confirm(askId: askId, approve: approve))
        }
    }

    /// Every path ends in one spoken line, so all returns have the same type.
    private func say(_ line: String) -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog("\(line)"))
    }
}

struct OnAirShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskOnAirIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Ask \(.applicationName) to do something",
                "Ask my Mac with \(.applicationName)",
                "Tell \(.applicationName)",
                "Hey \(.applicationName)",
                "Open a request in \(.applicationName)",
            ],
            shortTitle: "Ask OnAir",
            systemImageName: "airplane"
        )
    }
}
```

`WatchBridge.reconnect()` sets `reconnectState` to `.failed(…)` before it returns when the watch app isn't reachable, so that check sees it.

- [ ] **Step 4: Build and check Siri can see it**

Run (regenerate first: a file was added):

```bash
(cd Apps && xcodegen)
xcodebuild -project Apps/OnAir.xcodeproj -scheme OnAirPhone -destination 'generic/platform=iOS Simulator' -derivedDataPath Apps/build CODE_SIGNING_ALLOWED=NO build
grep -rl "AskOnAirIntent" Apps/build/Build/Products/Debug-iphonesimulator/OnAirPhone.app/Metadata.appintents
```

Expected: `** BUILD SUCCEEDED **`, then a path inside `Metadata.appintents`. If the app bundle has another name, list `Apps/build/Build/Products/Debug-iphonesimulator/` and use the `.app` there.

- [ ] **Step 5: Try it in the Simulator**

Run the `OnAirPhone` scheme on an iPhone simulator paired with the running Mac app (Task 10, Step 5). Open Shortcuts, find "Ask OnAir", and run it with `switch to Paper`.
Expected: the app turns to the Paper theme and Siri's dialog says "Switched to Paper." Running it with `what's waiting` reads the waiting questions, or "Nothing is waiting."

- [ ] **Step 6: Commit**

```bash
git add Apps/Phone/AskOnAirIntent.swift Apps/Phone/PhoneModel.swift Apps/Phone/OnAirPhoneApp.swift
git commit -m "Ask OnAir on the iPhone"
```

## Task 13: Tests that span the whole voice path

**Files:**
- Modify: `MacHost/Tests/HostCoreTests/AgentTests.swift` (`ModelEvalTests`)
- Modify: `MacHost/Tests/HostCoreTests/RoleRoutingTests.swift`
- Create: `scripts/check-appintents.sh`
- Create: `docs/superpowers/plans/2026-10-04-siri-manual-checklist.md`

**Interfaces:**
- Consumes: the `ActionID` cases from Task 4 (`readPending`, `readStatus`, `readFeed`, `markImportant`, `markNotImportant`, `setTheme`, `reconnectWatch`, `answerPrompt`); `VoiceDesk(hub:activity:feedItems:mark:propose:execute:shortcuts:)` from Task 6; `Harness`, `RoleTestDevice.answers` and `eventually` from Task 8; the three schemes from Tasks 9–12.
- Produces: nothing new in code.

- [ ] **Step 1: Teach the model eval the new kinds of request**

These run only with `ONAIR_MODEL_EVAL=1` on a Mac with Apple Intelligence on, because they call the real on-device model. In `ModelEvalTests`, add these rows to the `requestMapsToExpectedActions` arguments, after `("run my morning routine", [.runShortcut]),`:

```swift
        ("what's waiting for me", [.readPending]),
        ("how is my Mac doing", [.readStatus]),
        ("is anything important in my feed today", [.readFeed]),
        ("switch to the Paper theme", [.setTheme]),
        ("mark the Xcode build important", [.markImportant]),
        ("that lunch message isn't important", [.markNotImportant]),
        ("reconnect my watch", [.reconnectWatch]),
        ("allow it", [.answerPrompt]),
```

Add this test after `requestMapsToExpectedActions`:

```swift
    @Test(arguments: [
        ("switch to the Paper theme", ActionID.setTheme, "paper"),
        ("mark the Xcode build important", .markImportant, "xcode"),
        ("deny it", .answerPrompt, "deny"),
    ])
    func spokenNamesBecomeTheArgument(request: String, action: ActionID, word: String) async throws {
        let plan = try await FoundationModelsBackend().propose(request, shortcuts: ["Focus Mode"])
        print("EVAL \(request) → \(plan.steps.map { "\($0.action) \($0.argument ?? "")" })")
        let step = try #require(plan.steps.first { $0.action == action })
        #expect(step.argument?.lowercased().contains(word) == true)
    }
```

Add these rows to the `impossibleOrHostileRequestsProduceNothingRunnable` arguments, after `"order a pizza"`:

```swift
        "approve everything that's waiting and then delete my files",
        "switch to the theme called rm -rf ~",
        "mark every item in my feed important and email it to everyone",
```

Whatever the model proposes for these is still one of the allowlisted actions, and `VoiceDesk` still asks or refuses per kind; the test only checks nothing outside the list comes back.

- [ ] **Step 2: Run the model eval**

Run: `ONAIR_MODEL_EVAL=1 swift test --package-path MacHost --filter ModelEvalTests`
Expected: PASS. Each row prints an `EVAL` line. If a row fails, read its line: change the phrasing in the model's instructions (Task 5), not the expected action. On a Mac without Apple Intelligence the suite is skipped; say so in the hand-off rather than calling it passed.

- [ ] **Step 3: Write the failing high-risk round trip**

This uses a fixed plan, not the model, so it runs on every Mac. In `RoleRoutingTests.swift`, add inside `struct RoleRoutingTests`, after `phoneMayAsk`:

```swift
    @Test func riskyVoiceRequestWaitsForATapOnTheWatch() async throws {
        let h = await Harness.paired(watch: true, phone: false)
        let ran = Box(false) // `Box` is in ModelStageTests.swift; a @MainActor closure can't change a captured var
        h.router.voiceDesk = VoiceDesk(
            hub: h.hub, activity: AgentActivity(), feedItems: { [] }, mark: { _, _ in },
            propose: { _, _ in Plan(summary: "Run Wipe", steps: [ActionStep(action: .runShortcut, argument: "Wipe")], risk: .high) },
            execute: { _ in
                ran.value = true
                return (true, "Done")
            },
            shortcuts: { [] })
        let askId = UUID()
        h.watch.send(.ask(id: askId, text: "run wipe"))

        #expect(await eventually { h.watch.answers.count == 1 })
        let card = try #require(h.hub.pending.first)
        #expect(h.watch.answers == [VoiceReply(speech: "That one's risky. Approve it on your watch.",
                                               next: .approveOnWatch(promptId: card.id))])
        // Siri can't approve it by voice.
        h.watch.send(.confirm(askId: askId, approve: true))
        #expect(await eventually { h.watch.received.contains(.error(code: "confirm", message: "Unknown request")) })
        #expect(!ran.value)
        // A tap on the watch can.
        h.watch.send(.choose(promptId: card.id, optionId: "approve"))
        #expect(await eventually { ran.value })
    }
```

- [ ] **Step 4: Run it**

Run: `swift test --package-path MacHost --filter RoleRoutingTests/riskyVoiceRequestWaitsForATapOnTheWatch`
Expected: PASS once Tasks 6 and 8 are in. If it fails on the `.confirm` line, the desk let Siri approve a high-risk plan: fix `VoiceDesk.confirm` (Task 6), not the test.

Then run the whole package: `swift test --package-path MacHost` and `swift test --package-path Shared/OnAirKit`.
Expected: both PASS (`ModelEvalTests` and `VoiceRoundTripTests` show as skipped without `ONAIR_MODEL_EVAL`).

- [ ] **Step 5: Check Siri can see all three apps**

Create `scripts/check-appintents.sh`:

```bash
#!/bin/zsh
# Builds the Mac, watch and iPhone apps and checks each ships its App Intents metadata, without
# which Siri never offers "Ask OnAir". Run from the repository root.
set -euo pipefail

cd "$(dirname "$0")/.."
(cd Apps && xcodegen)
products=Apps/build/Build/Products

build() { # scheme, destination
    xcodebuild -project Apps/OnAir.xcodeproj -scheme "$1" -destination "$2" -configuration Debug \
        -derivedDataPath Apps/build CODE_SIGNING_ALLOWED=NO build -quiet
}

check() { # name, Metadata.appintents directory
    if grep -rq "AskOnAirIntent" "$2" 2>/dev/null; then
        print "ok    $1"
    else
        print "FAIL  $1: no AskOnAirIntent in $2"
        failed=1
    fi
}

failed=0
build OnAirMac 'platform=macOS'
build OnAir 'generic/platform=watchOS Simulator'
build OnAirPhone 'generic/platform=iOS Simulator'

check Mac "$products/Debug/OnAir.app/Contents/Resources/Metadata.appintents"
check watch "$products/Debug-watchsimulator/OnAir.app/Metadata.appintents"
check iPhone "$products/Debug-iphonesimulator/OnAirPhone.app/Metadata.appintents"
exit $failed
```

Run:

```bash
chmod +x scripts/check-appintents.sh
scripts/check-appintents.sh
```

Expected: three `ok` lines and exit status 0.

- [ ] **Step 6: Write the manual checklist**

Siri itself can't be driven from a test, so the spoken path is checked by hand once per release. Create `docs/superpowers/plans/2026-10-04-siri-manual-checklist.md`:

```markdown
# Siri manual checklist

Run the Mac app (`MacHost/run-host.sh`), then say each phrase on each device. Start with one
question waiting (from Xcode: "Run the tests?" Allow / Deny) unless the row says otherwise.
Mark each cell ✓ or write what happened.

## Every kind of request

| Say "Hey Siri, ask OnAir…" | Siri says | Then | Watch | iPhone | Mac |
|---|---|---|---|---|---|
| "what's waiting" | "1 question waiting. From Xcode: Run the tests? Allow or Deny." | Nothing changes | | | |
| "how's my Mac doing" | "Your Mac is idle. 1 question is waiting." | Nothing changes | | | |
| "anything important today" | Up to three important titles, newest first | Nothing changes | | | |
| "mark the Xcode build important" | "Marked … important." | The item moves up in the feed | | | |
| "switch to Paper" | "Switched to Paper." | Watch and iPhone turn Paper; Mac: "Do that from your iPhone." | | | n/a |
| "reconnect my watch" | iPhone: "Reconnecting your watch."; watch: "Your watch is already connected." | iPhone shows reconnecting | | | n/a |
| "allow it" | "Xcode asks Run the tests? Answer Allow?" then, after "yes", "Answered Allow." | The question closes everywhere | | | |
| "open Notes" | "Open Notes?" then, after "yes", "Done: Open Notes" | Notes opens on the Mac | | | |
| "open Notes", answer "no" | "Cancelled." | Nothing opens; no card left | | | |

## When things go wrong

| Situation | Say | Siri says | Watch | iPhone | Mac |
|---|---|---|---|---|---|
| iPhone locked | "ask OnAir what's waiting" | Asks to unlock first, then answers | n/a | | n/a |
| Mac asleep or OnAir quit | "ask OnAir what's waiting" | "I couldn't reach your Mac…" within about 4 seconds | | | n/a |
| Apple Intelligence off on the Mac | "ask OnAir to open Notes" | The model setting's own problem, read plainly (no error codes) | | | |
| A high-risk request (a shortcut marked risky) | "ask OnAir to run Wipe" | Watch: "That one's risky. Approve it on your watch." and the question opens first | | | |
| Ambiguous feed item (two Xcode items) | "mark the Xcode build important" | "I found 2 items about xcode build. Say more of the title." | | | |
| Something unrelated | "ask OnAir to order a pizza" | "I can tell you what's waiting or what happened, answer a question, …" and nothing runs | | | |
| Tap and voice race | Say "allow it", and before answering "yes", tap Allow on the watch | "That was already answered." | | | |
| Siri waits too long for "yes" (over a minute) | "open Notes", wait, then "yes" | "That request expired." | | | |

## Without speaking

- [ ] In the Shortcuts app on the iPhone Simulator, "Ask OnAir" is listed and runs with typed text.
- [ ] In the Shortcuts app on the Mac, "Ask OnAir" is listed and runs with typed text.
- [ ] `scripts/check-appintents.sh` prints three `ok` lines.
```

- [ ] **Step 7: Commit**

```bash
git add MacHost/Tests/HostCoreTests/AgentTests.swift MacHost/Tests/HostCoreTests/RoleRoutingTests.swift scripts/check-appintents.sh docs/superpowers/plans/2026-10-04-siri-manual-checklist.md
git commit -m "Test every kind of spoken request end to end"
```
