/// The problems the menu bar panel lists, one per source. Setting a source again replaces its
/// line (so a repeated failure shows once) and setting it to nil clears it (so a fixed problem
/// goes away).
public struct ProblemLog: Equatable, Sendable {
    /// Where a problem came from. Each has at most one line.
    public enum Source: Hashable, Sendable {
        case localSocket
        case openClawKey
        case openClawURL
        case wifi
        case revoke
        case flows
    }

    private var entries: [(source: Source, text: String)] = []

    public init() {}

    /// Replaces `source`'s line with `text`, or removes it when `text` is nil. A replaced line
    /// keeps its place; a new one goes last.
    public mutating func set(_ source: Source, _ text: String?) {
        let index = entries.firstIndex { $0.source == source }
        switch (index, text) {
        case (let index?, let text?): entries[index].text = text
        case (let index?, nil): entries.remove(at: index)
        case (nil, let text?): entries.append((source, text))
        case (nil, nil): break
        }
    }

    /// The current lines, oldest first.
    public var messages: [String] { entries.map(\.text) }

    /// The lines followed by `others` (nil ones skipped), without repeats, so each line can be
    /// its own identity in a list.
    public func merged(with others: [String?]) -> [String] {
        var seen = Set<String>()
        return (messages + others.compactMap { $0 }).filter { seen.insert($0).inserted }
    }

    public static func == (lhs: ProblemLog, rhs: ProblemLog) -> Bool {
        lhs.entries.map(\.source) == rhs.entries.map(\.source) && lhs.messages == rhs.messages
    }
}
