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

    func desk(_ plan: Plan = openNotes, error: Error? = nil, planning: Duration = .zero, running: Duration = .zero) -> VoiceDesk {
        VoiceDesk(
            hub: hub, activity: activity,
            feedItems: { [unowned self] in items },
            mark: { [unowned self] id, signal in marked.append("\(id) \(signal.rawValue)") },
            propose: { _, _ in
                if planning > .zero { try await Task.sleep(for: planning) }
                if let error { throw error }
                return plan
            },
            execute: { [unowned self] steps in
                if running > .zero { try? await Task.sleep(for: running) }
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
        let ran = await eventually { [self] in executed.count == 1 }
        #expect(ran)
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

    @Test func iPhoneCannotAnswerQuestions() async {
        _ = await waiting(["Allow", "Deny"])
        let desk = desk(plan(.answerPrompt, "allow")), id = UUID()
        #expect(await desk.ask("allow it", id: id, from: .phone(keyId: "p")) == VoiceReply(speech: "Answer that on your watch."))
        #expect(await desk.confirm(askId: id, approve: true, from: .phone(keyId: "p")) == nil)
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

    @Test func answersSkipTheDesksOwnApprovalCards() async {
        _ = await desk().ask("open notes", id: UUID(), from: .watch(keyId: "w"))
        #expect(hub.pending.count == 1)
        #expect(await desk(plan(.answerPrompt, "approve")).ask("approve it", id: UUID(), from: .local).speech == "Nothing is waiting.")
        #expect(hub.pending.count == 1)
    }

    @Test func systemErrorsAreNotSpoken() async {
        #expect(await desk(error: CancellationError()).ask("", id: UUID(), from: .local).speech == VoiceLines.unclear)
    }

    // MARK: Budgets (the Mac intent and relayed confirms)

    @Test func slowPlanningSaysStillThinkingAndRunsNothing() async {
        let desk = desk(planning: .milliseconds(300))
        let reply = await desk.ask("open notes", id: UUID(), from: .local, within: .milliseconds(50))
        #expect(reply == VoiceReply(speech: VoiceLines.stillThinking))
        // The plan still lands as a card that waits for a tap; nothing runs on a timeout.
        let posted = await eventually { [hub] in hub.pending.count == 1 }
        #expect(posted)
        #expect(executed.isEmpty)
    }

    @Test func slowRiskyPlanningStillWaitsForTheWatch() async {
        let desk = desk(plan(.runShortcut, "Wipe", risk: .high), planning: .milliseconds(300))
        #expect(await desk.ask("run wipe", id: UUID(), from: .local, within: .milliseconds(50)).speech == VoiceLines.stillThinking)
        let posted = await eventually { [hub] in hub.pending.count == 1 }
        #expect(posted)
        #expect(executed.isEmpty)
    }

    @Test func slowRunSaysStillRunningAndFinishes() async {
        let desk = desk(running: .milliseconds(300))
        let id = UUID()
        #expect(await desk.ask("open notes", id: id, from: .local).next == .confirm)
        let reply = await desk.confirm(askId: id, approve: true, from: .local, within: .milliseconds(50))
        #expect(reply == VoiceReply(speech: VoiceLines.stillRunning))
        let ran = await eventually { [unowned self] in executed.count == 1 }
        #expect(ran) // the run keeps going
    }

    @Test func quickRunAnswersWithinTheBudget() async {
        let desk = desk()
        let id = UUID()
        _ = await desk.ask("open notes", id: id, from: .local, within: .seconds(5))
        #expect(await desk.confirm(askId: id, approve: true, from: .local, within: .seconds(5)) == VoiceReply(speech: "Done: Open Notes"))
    }
}
