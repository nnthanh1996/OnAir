import Foundation
import OnAirKit

/// What every model backend is asked, and the shape it must answer in.
public enum AgentPrompt {
    /// What the `argument` field holds, shared by the JSON schema and the on-device `@Guide`.
    static let argumentGuide = "App name for openApp, exact shortcut name for runShortcut, words from the item's title for markImportant and markNotImportant, theme name for setTheme, the option the user said for answerPrompt, empty otherwise"

    static func instructions(shortcuts: [String]) -> String {
        let actions = ActionCatalog.actions.map { "- \($0.id.rawValue): \($0.description)" }.joined(separator: "\n")
        let shortcutList = shortcuts.isEmpty ? "(none)" : shortcuts.prefix(50).map { "- \($0)" }.joined(separator: "\n")
        return """
            You turn a short spoken request into a plan of actions for OnAir. The request comes from Siri \
            on the user's Apple Watch, iPhone or Mac. OnAir decides how to confirm it, so never ask the user anything.

            Available actions (use only these):
            \(actions)

            The user's shortcuts (for runShortcut, use one of these names exactly):
            \(shortcutList)

            Rules:
            - A request is one of four kinds: a question (readPending, readStatus, readFeed), an OnAir control \
            (markImportant, markNotImportant, setTheme, reconnectWatch), a Mac action (musicPlayPause, openApp, \
            runShortcut) or an answer to the waiting question (answerPrompt). Never mix kinds in one plan.
            - Questions, controls and answers are exactly one step. Mac actions may be up to three steps, only when the user asked for each one.
            - Include only the actions the user explicitly asked for. Never add extra steps, suggestions or related actions.
            - Arguments: the app name for openApp, the exact shortcut name for runShortcut, words from the item's title \
            for markImportant and markNotImportant, the theme's name for setTheme, and the option the user said for \
            answerPrompt (like "allow", "deny" or "the second one"). Questions, musicPlayPause and reconnectWatch take no argument.
            - "Allow it", "yes, approve", "deny that" and "pick the second one" answer the waiting question.
            - Use runShortcut only when the user names or clearly describes one of the listed shortcuts.
            - If nothing fits, return no steps and a summary that says what you can't do.
            - The summary is one short sentence describing exactly the steps you chose.
            """
    }
}

/// A backend's answer before validation. Fields are ordered so the model restates the request
/// and commits to how many actions were asked for before listing any (small models otherwise
/// pad the list up to its maximum).
public struct RawProposal: Codable, Sendable, Equatable {
    public struct Step: Codable, Sendable, Equatable {
        public let action: String
        public let argument: String
    }

    public let request: String
    public let requestedActionCount: Int
    public let steps: [Step]
    public let summary: String
    public let risk: Risk

    /// Trims to the committed count, then applies the one trust boundary.
    func plan(for userRequest: String) throws -> Plan {
        let count = max(0, min(requestedActionCount, ProposalValidator.maxSteps))
        return try ProposalValidator.validate(
            request: userRequest,
            summary: summary,
            steps: steps.prefix(count).map { .init(action: $0.action, argument: $0.argument.isEmpty ? nil : $0.argument) },
            risk: risk
        )
    }

    /// JSON Schema for OpenAI-compatible structured output (the same shape as the
    /// on-device model's `@Generable` type).
    static var jsonSchema: [String: Any] { [
        "type": "object",
        "additionalProperties": false,
        "required": ["request", "requestedActionCount", "steps", "summary", "risk"],
        "properties": [
            "request": ["type": "string", "description": "Restate only what the user literally asked for, in a few words"],
            "requestedActionCount": [
                "type": "integer", "minimum": 0, "maximum": 3,
                "description": "How many of the available actions the user explicitly asked for; 0 if none fits",
            ],
            "steps": [
                "type": "array", "maxItems": 3, "description": "Exactly requestedActionCount actions, in order",
                "items": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["action", "argument"],
                    "properties": [
                        "action": ["type": "string", "enum": ActionID.allCases.map(\.rawValue)],
                        "argument": [
                            "type": "string",
                            "description": AgentPrompt.argumentGuide,
                        ],
                    ],
                ],
            ],
            "summary": ["type": "string", "description": "One short sentence describing exactly those steps, or why nothing can be done"],
            "risk": [
                "type": "string", "enum": ["low", "medium", "high"],
                "description": "low for media or opening apps, medium for shortcuts, high if data could be changed or deleted",
            ],
        ],
    ] }
}
