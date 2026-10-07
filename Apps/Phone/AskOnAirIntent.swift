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
