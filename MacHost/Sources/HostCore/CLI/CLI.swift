import Foundation
import OnAirKit

/// What a command line asked for, parsed without touching the socket, stdin or the file system.
public enum CLICommand: Equatable, Sendable {
    case claudeHook
    case mcp
    case setupMCP(confirmed: Bool)
    case setupClaude(confirmed: Bool)
    case notify(NotifyRequest)
    case activity(ActivityReport)
    case ask(AskRequest)
}

/// The command line didn't parse; the caller prints `CLI.usage` and exits 1.
public struct UsageError: Error, Equatable, Sendable {
    public init() {}
}

public enum CLI {
    public static let usage = """
        usage: onair ask <title> [--body <text>] [--options "A,B,…"] [--timeout <seconds>] [--risk low|medium|high] [--app <bundle id>]
               onair activity working|idle [--id <key>] [--app <bundle id>]
               onair notify <title> [--body <text>] [--level info|attention] [--app <bundle id>]
               onair setup-claude [--yes]
               onair mcp
               onair setup-mcp [--yes]

        ask: asks the question on your Apple Watch and prints the chosen option.
          Default options are "Approve,Deny"; put the affirmative option first.
          Exit status: 0 first option chosen, 3 another option chosen,
                       2 expired or cancelled, 1 error.

        activity: tells the watch an agent started or finished working (it shows the
          working screen while any agent is working). Give each concurrent agent its own --id. A
          "working" report lapses after 10 minutes unless repeated. For Claude Code,
          call it from hooks: UserPromptSubmit → working, Stop → idle.

        notify: puts a one-way message in OnAir's feed, which reaches your iPhone and watch.
          --level attention ranks it above routine updates (something is waiting on you).

        setup-claude: shows the Claude Code hooks it would add to ~/.claude/settings.json and
          writes them after you confirm (--yes skips the question). The hooks run
          `onair claude-hook`: UserPromptSubmit → working, Stop → "Claude finished", Notification →
          a message that needs you. A hook never fails or delays Claude Code.

        mcp: runs OnAir as an MCP server over stdio (tools ask_user, notify, set_status and approve;
          resource onair://feed). setup-mcp registers it with Claude Code (`claude mcp add`) after
          showing the command. To send every Claude Code permission prompt to your watch, start
          Claude Code with --permission-prompt-tool mcp__onair__approve. If you don't answer or OnAir
          isn't running, the request is denied.

        --app: the app whose icon the watch shows, e.g. com.anthropic.claudefordesktop.
          Defaults to the app this command runs in (Terminal, VS Code, …).
        """

    /// Parses `CommandLine.arguments` minus the program name. `hostApp` is the default `--app`.
    public static func parse(_ arguments: [String], hostApp: String?) -> Result<CLICommand, UsageError> {
        var args = arguments
        guard let first = args.first else { return .failure(UsageError()) }
        switch first {
        case "claude-hook": return .success(.claudeHook)
        case "mcp": return .success(.mcp)
        case "setup-mcp", "setup-claude":
            args.removeFirst()
            guard args.isEmpty || args == ["--yes"] else { return .failure(UsageError()) }
            let confirmed = args == ["--yes"]
            return .success(first == "setup-mcp" ? .setupMCP(confirmed: confirmed) : .setupClaude(confirmed: confirmed))
        case "notify":
            args.removeFirst()
            guard !args.isEmpty else { return .failure(UsageError()) }
            var request = NotifyRequest(title: args.removeFirst(), appBundleID: hostApp)
            do {
                try parseFlags(&args) { flag, value in
                    switch flag {
                    case "--body": request.body = value
                    case "--level":
                        guard let level = NotifyRequest.Level(rawValue: value) else { throw UsageError() }
                        request.level = level
                    case "--app": request.appBundleID = value
                    default: throw UsageError()
                    }
                }
            } catch { return .failure(UsageError()) }
            return .success(.notify(request))
        case "activity":
            args.removeFirst()
            guard !args.isEmpty else { return .failure(UsageError()) }
            let working: Bool
            switch args.removeFirst() {
            case "working": working = true
            case "idle": working = false
            default: return .failure(UsageError())
            }
            var report = ActivityReport(working: working, appBundleID: hostApp)
            do {
                try parseFlags(&args) { flag, value in
                    switch flag {
                    case "--id": report.id = value
                    case "--app": report.appBundleID = value
                    default: throw UsageError()
                    }
                }
            } catch { return .failure(UsageError()) }
            return .success(.activity(report))
        default:
            guard args.count >= 2, args.removeFirst() == "ask" else { return .failure(UsageError()) }
            var request = AskRequest(title: args.removeFirst(), appBundleID: hostApp)
            do {
                try parseFlags(&args) { flag, value in
                    switch flag {
                    case "--body": request.body = value
                    case "--options": request.options = value.split(separator: ",").map(String.init)
                    case "--timeout":
                        guard let seconds = TimeInterval(value) else { throw UsageError() }
                        request.timeout = seconds
                    case "--risk":
                        guard let risk = Risk(rawValue: value) else { throw UsageError() }
                        request.risk = risk
                    case "--app": request.appBundleID = value
                    default: throw UsageError()
                    }
                }
            } catch { return .failure(UsageError()) }
            return .success(.ask(request))
        }
    }

    /// The one `--flag value` loop every command shares; a flag with no value is a usage error.
    private static func parseFlags(_ args: inout [String], _ apply: (String, String) throws -> Void) throws {
        while !args.isEmpty {
            let flag = args.removeFirst()
            guard let value = args.first else { throw UsageError() }
            args.removeFirst()
            try apply(flag, value)
        }
    }

    /// Exit status for an answered `ask`: 0 when the first option was chosen, 3 otherwise.
    public static func askExitStatus(chosenOptionID: String) -> Int32 { chosenOptionID == "1" ? 0 : 3 }
}

/// What `onair claude-hook` does with one hook event.
public enum HookAction: Equatable, Sendable {
    case report(ActivityReport)
    case notify(NotifyRequest)
}

public enum ClaudeHook {
    /// Maps the JSON Claude Code passes on stdin to a request. Bad input or an unknown event is nil
    /// (a hook never fails the agent). The session id must be 1...128 characters, else "claude";
    /// the notification message is capped at 1000 characters.
    public static func action(from input: Data, hostApp: String?) -> HookAction? {
        let json = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any]
        let session = (json?["session_id"] as? String).flatMap { (1...128).contains($0.count) ? $0 : nil } ?? "claude"
        switch json?["hook_event_name"] as? String {
        case "UserPromptSubmit":
            return .report(ActivityReport(id: session, working: true, appBundleID: hostApp))
        case "Stop":
            return .report(ActivityReport(id: session, working: false, appBundleID: hostApp))
        case "Notification":
            let message = (json?["message"] as? String).map { String($0.prefix(1000)) }
            return .notify(NotifyRequest(title: "Claude needs you", body: message, level: .attention, appBundleID: hostApp))
        default:
            return nil
        }
    }
}

/// The pure half of `onair setup-claude`: add our hook to each event, leaving the rest alone.
public enum ClaudeSettingsMerge {
    public static let events = ["UserPromptSubmit", "Stop", "Notification"]

    /// Adds `command` as a hook for every event in `events` that doesn't already have an OnAir
    /// hook (a command ending in " claude-hook"). Returns the new settings and the events added.
    public static func adding(command: String, to settings: [String: Any]) -> (settings: [String: Any], added: [String]) {
        var settings = settings
        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        var added: [String] = []
        for event in events {
            var groups = hooks[event] as? [[String: Any]] ?? []
            let present = groups.contains { group in
                (group["hooks"] as? [[String: Any]] ?? []).contains { ($0["command"] as? String)?.hasSuffix(" claude-hook") == true }
            }
            if present { continue }
            groups.append(["hooks": [["type": "command", "command": command]]])
            hooks[event] = groups
            added.append(event)
        }
        if !added.isEmpty { settings["hooks"] = hooks }
        return (settings, added)
    }
}

/// Finds the absolute path of the running `onair`, for the hook command written to Claude's settings.
public enum ExecutableLocator {
    /// Resolves `argv0` the way a shell would have: a name with a slash is relative to `cwd`; a bare
    /// name (`onair`, launched through PATH) is looked up in the `path` directories. Nil if a bare
    /// name isn't found there.
    public static func resolve(argv0: String, cwd: String, path: String?,
                               isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
        func absolute(_ p: String) -> String {
            URL(filePath: p, relativeTo: URL(filePath: cwd, directoryHint: .isDirectory)).standardizedFileURL.path
        }
        if argv0.contains("/") { return absolute(argv0) }
        guard let path else { return nil }
        for dir in path.split(separator: ":", omittingEmptySubsequences: false) {
            let candidate = absolute((dir.isEmpty ? "." : String(dir)) + "/" + argv0)
            if isExecutable(candidate) { return candidate }
        }
        return nil
    }

    /// The hook command for Claude Code's settings: the executable, quoted, then `claude-hook`.
    public static func hookCommand(executable: String) -> String { "\"\(executable)\" claude-hook" }
}
