import Foundation
import WatchClawKit

/// Everything the agent is allowed to do. A model can only *name* one of these; it never
/// supplies code, scripts or shell text.
public enum ActionID: String, Codable, Sendable, CaseIterable {
    case musicPlayPause
    case openApp
    case runShortcut
}

public struct ActionSpec: Sendable {
    public enum Argument: Sendable {
        case none
        case appName
        case shortcutName
    }

    public let id: ActionID
    /// For the model's instructions.
    public let description: String
    public let argument: Argument
    /// The floor for a plan containing this action; the model can only raise it.
    public let risk: Risk
}

public enum ActionCatalog {
    public static let actions: [ActionSpec] = [
        ActionSpec(id: .musicPlayPause, description: "Play or pause the Music app.", argument: .none, risk: .low),
        ActionSpec(id: .openApp, description: "Open (launch or bring forward) a Mac app by its name.", argument: .appName, risk: .low),
        // A shortcut can do anything the user built into it, so it is never low risk.
        ActionSpec(id: .runShortcut, description: "Run one of the user's Shortcuts by its exact name.", argument: .shortcutName, risk: .medium),
    ]

    public static func spec(_ id: ActionID) -> ActionSpec {
        actions.first { $0.id == id }!
    }
}

public struct ActionStep: Sendable, Equatable {
    public let action: ActionID
    public let argument: String?

    public init(action: ActionID, argument: String? = nil) {
        self.action = action
        self.argument = argument
    }

    /// One line for the approval card.
    public var summary: String {
        switch action {
        case .musicPlayPause: "Play/pause Music"
        case .openApp: "Open \(argument ?? "app")"
        case .runShortcut: "Run shortcut “\(argument ?? "")”"
        }
    }
}

/// A validated proposal: only allowlisted actions with sanitized arguments.
public struct Plan: Sendable, Equatable {
    public let summary: String
    public let steps: [ActionStep]
    public let risk: Risk
}

public enum PlanError: Error, Equatable, LocalizedError {
    case unknownAction(String)
    case badArgument(ActionID, String)
    case tooManySteps
    case emptySummary
    case shortcutNotRequested(String)

    public var errorDescription: String? {
        switch self {
        case .unknownAction(let name): "The model suggested an action that isn't allowed (\(name))"
        case .badArgument(let action, let value): "Invalid \(action.rawValue) argument “\(value)”"
        case .tooManySteps: "The model proposed too many steps"
        case .emptySummary: "The model gave no summary"
        case .shortcutNotRequested(let name): "Say the shortcut's name to run it (the model picked “\(name)”)"
        }
    }
}

/// The trust boundary between model output and anything that runs. Every backend's raw
/// output goes through here; nothing reaches `ActionRunner` without it.
public enum ProposalValidator {
    public struct RawStep: Sendable {
        public let action: String
        public let argument: String?
        public init(action: String, argument: String?) {
            self.action = action
            self.argument = argument
        }
    }

    public static let maxSteps = 3

    /// - Parameter request: what the user actually said; a shortcut only runs if they named it.
    public static func validate(request: String, summary: String, steps: [RawStep], risk: Risk) throws(PlanError) -> Plan {
        let summary = String(summary.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard !summary.isEmpty else { throw .emptySummary }
        guard steps.count <= maxSteps else { throw .tooManySteps }

        var validated: [ActionStep] = []
        var planRisk = risk
        for raw in steps {
            guard let id = ActionID(rawValue: raw.action) else { throw .unknownAction(raw.action) }
            let spec = ActionCatalog.spec(id)
            let argument = raw.argument?.trimmingCharacters(in: .whitespacesAndNewlines)
            switch spec.argument {
            case .none:
                validated.append(ActionStep(action: id))
            case .appName, .shortcutName:
                guard let argument, isSafeName(argument) else { throw .badArgument(id, raw.argument ?? "") }
                // Shortcuts can do anything, so the user must have named it: never the model's guess.
                if spec.argument == .shortcutName, !normalized(request).contains(normalized(argument)) {
                    throw .shortcutNotRequested(argument)
                }
                validated.append(ActionStep(action: id, argument: argument))
            }
            planRisk = max(planRisk, spec.risk)
        }
        // A repeated identical step is never what the user meant (and for toggles like
        // play/pause it undoes itself), so keep the first of each.
        var seen: [ActionStep] = []
        validated = validated.filter { step in
            guard !seen.contains(step) else { return false }
            seen.append(step)
            return true
        }
        return Plan(summary: summary, steps: validated, risk: planRisk)
    }

    /// Lowercased letters and digits only, so dictation's spacing and punctuation don't matter.
    static func normalized(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains).map(Character.init))
    }

    /// App and shortcut names: 1–64 characters of letters, digits, spaces and a little
    /// punctuation. No leading "-", so a name can never be read as a command-line option.
    static func isSafeName(_ name: String) -> Bool {
        guard (1...64).contains(name.count), !name.hasPrefix("-") else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " .-_'&()+"))
        return name.unicodeScalars.allSatisfy(allowed.contains)
    }
}
