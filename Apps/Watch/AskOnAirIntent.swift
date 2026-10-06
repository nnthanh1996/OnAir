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
                approve = try await approval(speech)
            } catch {
                model.voice.abandon() // Siri gave up: the question stays waiting, it isn't denied
                throw error
            }
            return say(await model.voice.confirm(askId: askId, approve: approve))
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
