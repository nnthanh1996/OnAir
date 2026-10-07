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
        // Siri won't wait long: past the budget it hears "still thinking" / "still running" and the
        // work carries on (a risky action still waits for a tap; a timeout never runs anything).
        let budgets = VoiceTurn.Budgets.standard
        let reply = await desk.ask(text, id: askId, from: .local, within: budgets.answer)
        switch reply.next {
        case .done, .directive:
            return say(reply.speech)
        case .approveOnWatch:
            host.showApprovals()
            return say(reply.speech)
        case .confirm:
            // Siri giving up throws past this: nothing is sent and the card stays waiting.
            let approve = try await approval(reply.speech)
            let final = await desk.confirm(askId: askId, approve: approve, from: .local, within: budgets.final)
            return say(final?.speech ?? (approve ? VoiceLines.expired : VoiceLines.cancelled))
        }
    }

    /// Siri asks `question` with Yes and No. Throws when Siri gives up, which is not a "No".
    private func approval(_ question: String) async throws -> Bool {
        let yes = IntentChoiceOption(title: "Yes"), no = IntentChoiceOption(title: "No")
        switch try await requestChoice(between: [yes, no], dialog: IntentDialog("\(question)")) {
        case yes: return true
        case no: return false
        default: throw CancellationError()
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
