import AppIntents

/// Siri's side of "Ask OnAir", shared by the Mac, iPhone and watch intents. The intents
/// themselves (title, parameter, phrases) stay in each app target, where App Intents
/// metadata extraction sees them.
extension AppIntent {
    /// Every path ends in one spoken line, so all returns have the same type.
    public func say(_ line: String) -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog("\(line)"))
    }

    /// Siri asks `question` with Yes and No. Throws when Siri gives up, which is not a "No".
    public func approval(_ question: String) async throws -> Bool {
        let yes = IntentChoiceOption(title: "Yes"), no = IntentChoiceOption(title: "No")
        switch try await requestChoice(between: [yes, no], dialog: IntentDialog("\(question)")) {
        case yes: return true
        case no: return false
        default: throw CancellationError()
        }
    }
}
