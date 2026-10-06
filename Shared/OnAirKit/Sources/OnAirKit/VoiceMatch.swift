import Foundation

/// Matches spoken words to what's on screen: a question's options, feed items, themes.
/// Matching is by whole words, so "allow" can never quietly pick "Allow always".
public enum VoiceMatch {
    public enum OptionMatch: Equatable, Sendable {
        case match(Option)
        /// More than one option fits; Siri lists them instead of guessing.
        case ambiguous
    }

    /// Lowercased words without accents or apostrophes: "Don't" → "dont".
    public static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .lowercased()
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "")
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    private static let ordinals: [String: Int] = [
        "first": 0, "1": 0, "1st": 0, "second": 1, "2": 1, "2nd": 1,
        "third": 2, "3": 2, "3rd": 2, "fourth": 3, "4": 3, "4th": 3,
    ]
    private static let yesWords: Set = ["yes", "yeah", "yep", "approve", "allow", "ok", "okay", "sure"]
    private static let noWords: Set = ["no", "nope", "deny", "reject", "dont", "not", "never", "cancel"]
    /// First words of option labels that say yes / no.
    private static let approveLabels: Set = ["approve", "allow", "yes", "ok", "accept", "continue", "run"]
    private static let denyLabels: Set = ["deny", "reject", "no", "cancel", "decline", "dont", "never", "stop"]

    /// Rules in order, the first that fits anything decides: the exact label, a partial label,
    /// an ordinal ("the second one"), a no-word, a yes-word. A request with a no-word in it
    /// ("don't allow", "no, allow once") never picks a yes option by any rule, so it denies.
    public static func option(for spoken: String, in options: [Option]) -> OptionMatch? {
        let said = words(spoken)
        guard !said.isEmpty, !options.isEmpty else { return nil }
        let saidSet = Set(said)
        let labels = options.map { words($0.label) }
        let negated = !saidSet.isDisjoint(with: noWords)
        let saysYes = { (index: Int) in approveLabels.contains(labels[index].first ?? "") }

        let rules: [(Int) -> Bool] = [
            { labels[$0] == said },
            { let label = Set(labels[$0]); return !label.isEmpty && (label.isSubset(of: saidSet) || saidSet.isSubset(of: label)) },
            { index in ordinalIndex(in: said, count: options.count) == index },
            { negated && denyLabels.contains(labels[$0].first ?? "") },
            { !negated && !saidSet.isDisjoint(with: yesWords) && saysYes($0) },
        ]
        for rule in rules {
            let fits = options.indices.filter { rule($0) && !(negated && saysYes($0)) }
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
