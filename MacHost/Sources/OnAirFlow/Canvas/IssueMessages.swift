import Foundation

extension FlowIssue {
    /// The block this issue is about, when it is about one.
    public var node: UUID? {
        switch self {
        case .unknownKind(let n, _), .wrongScope(let n), .unknownParam(let n, _), .badParam(let n, _),
             .missingParam(let n, _), .unknownPort(let n, _), .duplicatePort(let n, _), .edgeIntoAny(let n),
             .unreachable(let n):
            n
        case .noTrigger, .multipleTriggers, .danglingEdge, .cycle:
            nil
        }
    }

    /// Plain words for the person editing the flow.
    public var message: String {
        switch self {
        case .noTrigger: "Add a starting block"
        case .multipleTriggers: "Only one starting block is allowed"
        case .cycle: "The rule loops back on itself"
        case .unreachable: "Not connected to the start"
        case .missingParam(_, let name): "“\(Inspector.label(name))” is required"
        case .badParam(_, let name): "“\(Inspector.label(name))” has a value that isn't allowed"
        case .unknownParam(_, let name): "Unknown setting “\(Inspector.label(name))”"
        case .unknownKind: "This block isn't supported"
        case .wrongScope: "This block can't be used in this kind of rule"
        case .unknownPort(_, let port): "This block has no “\(port)” output"
        case .duplicatePort(_, let port): "“\(port)” leads to the same block twice"
        case .edgeIntoAny: "Nothing can lead into Any state"
        case .danglingEdge: "A connection points at a missing block"
        }
    }
}
