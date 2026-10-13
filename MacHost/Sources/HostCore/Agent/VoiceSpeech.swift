import Foundation
import OnAirKit

/// What Siri says for the answers the Mac works out itself. Pure, so tests pin the wording.
enum VoiceSpeech {
    static let nothingFits = "I can tell you what's waiting or what happened, answer a question, play or pause music, open an app, run a shortcut or change your theme."
    static let nothingWaiting = "Nothing is waiting."
    static let nothingImportant = "Nothing important in your feed."
    static let notInFeed = "I couldn't find that in your feed."
    static let oneThing = "Ask one thing at a time."
    static let answerOnWatch = "Answer that on your watch."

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
