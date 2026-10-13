import Foundation

/// Why a sentence did not become a rule. The text is shown to the user as is.
public enum AuthoringFailure: Error, Equatable, Sendable {
    case emptyRequest
    case noBlocks
    case blankBlockName
    case duplicateBlock(String)
    case unknownKind(block: String, kind: String)
    case triggerBlock(String)
    case unknownSetting(block: String, name: String)
    case badSetting(block: String, name: String, expected: String)
    case unknownBlock(String)
    /// A link pointed at the start; nothing can lead into it.
    case linkIntoStart
    /// The validator's findings, in plain words.
    case invalid([String])
}

extension AuthoringFailure: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .emptyRequest: "Describe the rule first."
        case .noBlocks: "That didn't describe anything a rule can do. Try naming a condition or an action."
        case .blankBlockName: "A block had no name."
        case .duplicateBlock(let key): "Two blocks were both called “\(clip(key))”."
        case .unknownKind(let block, let kind): "Block “\(clip(block))” used “\(clip(kind))”, which rules can't do."
        case .triggerBlock(let block): "Block “\(clip(block))” tried to add a trigger; a rule already has exactly one."
        case .unknownSetting(let block, let name): "Block “\(clip(block))” has no setting called “\(clip(name))”."
        case .badSetting(let block, let name, let expected):
            "Block “\(clip(block))”: “\(clip(name))” should be \(expected)."
        case .unknownBlock(let key): "A link pointed at “\(clip(key))”, which isn't a block."
        case .linkIntoStart: "Nothing can lead into the start."
        case .invalid(let messages): "The rule didn't hold together: " + clip(messages.joined(separator: ". "), limit: 160)
        }
    }
}

/// Model-chosen text in a message: whitespace runs become one space, trimmed, capped.
private func clip(_ text: String, limit: Int = 24) -> String {
    let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
}

/// A rule as a model writes it: blocks with short names, settings as text, links between names.
/// The trigger is implicit and is called `start`. `build` turns it into a real `Flow` or says why not.
public struct FlowSpec: Equatable, Sendable {
    public struct Block: Equatable, Sendable {
        public var key: String
        public var kind: String
        public var settings: [Setting]
        public init(key: String, kind: String, settings: [Setting] = []) {
            self.key = key; self.kind = kind; self.settings = settings
        }
    }

    public struct Setting: Equatable, Sendable {
        public var name: String
        public var value: String
        public init(name: String, value: String) { self.name = name; self.value = value }
    }

    public struct Link: Equatable, Sendable {
        public var from: String
        /// Empty means `next`.
        public var port: String
        public var to: String
        public init(from: String, port: String = "", to: String) { self.from = from; self.port = port; self.to = to }
    }

    public static let startKey = "start"
    public static let maxNameLength = 60

    public var name: String
    public var scope: Flow.Scope
    public var blocks: [Block]
    public var links: [Link]

    public init(name: String, scope: Flow.Scope, blocks: [Block], links: [Link]) {
        self.name = name; self.scope = scope; self.blocks = blocks; self.links = links
    }

    /// A disabled draft, validated against `catalog`. Throws `AuthoringFailure` and builds nothing
    /// when anything is off: the model's output is never trusted to be well formed.
    public func build(catalog: Catalog = .v1) throws -> Flow {
        guard !blocks.isEmpty else { throw AuthoringFailure.noBlocks }
        let trigger = FlowDraft.blank(scope: scope, name: "", catalog: catalog).flow.nodes
        var nodes = trigger
        var ids: [String: UUID] = [Self.startKey: trigger[0].id]

        for block in blocks {
            let key = block.key.trimmed
            guard !key.isEmpty else { throw AuthoringFailure.blankBlockName }
            guard ids[key] == nil else { throw AuthoringFailure.duplicateBlock(key) }
            guard let kind = catalog[block.kind.trimmed] else {
                throw AuthoringFailure.unknownKind(block: key, kind: block.kind)
            }
            guard kind.category != .trigger else { throw AuthoringFailure.triggerBlock(key) }
            var params: [String: Param] = [:]
            for setting in block.settings {
                let name = setting.name.trimmed
                guard let spec = kind.params.first(where: { $0.name == name }) else {
                    throw AuthoringFailure.unknownSetting(block: key, name: name)
                }
                guard let value = Self.parse(setting.value, as: spec) else {
                    throw AuthoringFailure.badSetting(block: key, name: name, expected: Self.describe(spec))
                }
                params[name] = value
            }
            let node = Node(kind: kind.id, params: params)
            ids[key] = node.id
            nodes.append(node)
        }

        var edges: [Edge] = []
        for link in links {
            guard let from = ids[link.from.trimmed] else { throw AuthoringFailure.unknownBlock(link.from) }
            guard let to = ids[link.to.trimmed] else { throw AuthoringFailure.unknownBlock(link.to) }
            guard link.to.trimmed != Self.startKey else { throw AuthoringFailure.linkIntoStart }
            let port = link.port.trimmed.lowercased()
            edges.append(Edge(from: from, port: port.isEmpty ? "next" : port, to: to))
        }

        let flow = FlowLayout.arrange(
            Flow(name: Self.cleanName(name), status: .draft, scope: scope, nodes: nodes, edges: edges),
            catalog: catalog)
        let report = FlowValidator.validate(flow, catalog: catalog)
        guard report.isValid else {
            var seen = Set<String>()
            throw AuthoringFailure.invalid(report.issues.map(\.message).filter { seen.insert($0).inserted })
        }
        return flow
    }

    static func cleanName(_ name: String) -> String {
        let trimmed = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return trimmed.isEmpty ? "AI rule" : String(trimmed.prefix(maxNameLength))
    }

    /// Text → typed value, or nil when it isn't one the kind accepts. Choices ignore case; nothing
    /// else is guessed at ("22:00" is not an hour).
    static func parse(_ raw: String, as spec: ParamSpec) -> Param? {
        let text = raw.trimmed
        let value: Param?
        switch spec.type {
        case .string: value = .string(text)
        case .int: value = Int(text).map(Param.int)
        case .bool:
            switch text.lowercased() {
            case "true", "yes": value = .bool(true)
            case "false", "no": value = .bool(false)
            default: value = nil
            }
        case .choice: value = spec.choices.first { $0.caseInsensitiveCompare(text) == .orderedSame }.map(Param.choice)
        case .list:
            let words = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            // A list with fixed choices (days) is matched case-insensitively; `accepts` rejects the rest.
            value = .list(spec.choices.isEmpty ? words : words.map { word in
                spec.choices.first { $0.caseInsensitiveCompare(word) == .orderedSame } ?? word
            })
        case .duration: value = Double(text).flatMap { $0.isFinite ? Param.duration($0) : nil }
        }
        return value.flatMap { spec.accepts($0) ? $0 : nil }
    }

    /// What a setting should be, for the failure message.
    static func describe(_ spec: ParamSpec) -> String {
        switch spec.type {
        case .string: "some text"
        case .int: spec.range.map { "a whole number from \($0.lowerBound) to \($0.upperBound)" } ?? "a whole number"
        case .bool: "yes or no"
        case .choice: "one of " + spec.choices.joined(separator: ", ")
        case .list: spec.choices.isEmpty ? "words separated by commas" : "some of " + spec.choices.joined(separator: ", ") + ", separated by commas"
        case .duration:
            "a number of seconds" + (spec.durationRange.map { " (\(Int($0.lowerBound)) to \(Int($0.upperBound)) seconds)" } ?? "")
        }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
