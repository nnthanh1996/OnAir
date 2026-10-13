import Foundation

public enum ParamType: String, Codable, Sendable, CaseIterable {
    case string, int, bool, choice, list, duration
}

/// A node parameter. A closed set of plain values, so a flow is always data: no nesting, no code.
public enum Param: Equatable, Sendable {
    case string(String)
    case int(Int)
    case bool(Bool)
    /// One of the values the node kind allows.
    case choice(String)
    case list([String])
    /// Seconds.
    case duration(Double)

    public var type: ParamType {
        switch self {
        case .string: .string
        case .int: .int
        case .bool: .bool
        case .choice: .choice
        case .list: .list
        case .duration: .duration
        }
    }
}

extension Param: Codable {
    private enum CodingKeys: String, CodingKey { case type, value }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "string": self = .string(try c.decode(String.self, forKey: .value))
        case "int": self = .int(try c.decode(Int.self, forKey: .value))
        case "bool": self = .bool(try c.decode(Bool.self, forKey: .value))
        case "choice": self = .choice(try c.decode(String.self, forKey: .value))
        case "list": self = .list(try c.decode([String].self, forKey: .value))
        case "duration": self = .duration(try c.decode(Double.self, forKey: .value))
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown param type \(type)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type.rawValue, forKey: .type)
        switch self {
        case .string(let v), .choice(let v): try c.encode(v, forKey: .value)
        case .int(let v): try c.encode(v, forKey: .value)
        case .bool(let v): try c.encode(v, forKey: .value)
        case .list(let v): try c.encode(v, forKey: .value)
        case .duration(let v): try c.encode(v, forKey: .value)
        }
    }
}
