import AppIntents

/// "Hey Siri, ask OnAir": Siri asks what to do, turns the answer into text (watchOS has no
/// speech API of its own) and this sends it to the paired Mac. The Mac's plan comes back as a
/// question to approve in the app, so Siri only confirms that the request arrived.
struct AskMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Your Mac"
    static let description = IntentDescription("Sends a request to the Mac paired with OnAir.")

    @Parameter(title: "Request", requestValueDialog: "What should your Mac do?")
    var request: String

    @Dependency private var model: WatchModel

    static var parameterSummary: some ParameterSummary {
        Summary("Ask your Mac to \(\.$request)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        do {
            try await model.ask(request)
            return .result(dialog: "Sent to your Mac. Approve its plan in OnAir.")
        } catch .notPaired {
            return .result(dialog: "OnAir isn't paired with a Mac yet. Pair it from the iPhone app.")
        } catch .unreachable {
            return .result(dialog: "I couldn't reach your Mac. Check it's awake and OnAir is running.")
        }
    }
}

struct OnAirShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskMacIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Ask \(.applicationName) to do something",
                "Ask my Mac with \(.applicationName)",
                "Tell \(.applicationName)",
                "Hey \(.applicationName)",
                "Open a request in \(.applicationName)",
            ],
            shortTitle: "Ask Your Mac",
            systemImageName: "desktopcomputer"
        )
    }
}
