import Foundation
import HostCore
import OnAirKit

let usage = """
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

/// macOS sets this for every process launched from inside an app (Terminal, iTerm, VS Code, …).
let hostApp = ProcessInfo.processInfo.environment["__CFBundleIdentifier"]

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

var args = Array(CommandLine.arguments.dropFirst())
guard !args.isEmpty else { fail(usage) }

/// Serialises replies so two finishing at once never interleave on stdout.
actor LineWriter {
    private let handle: FileHandle
    init(_ handle: FileHandle) { self.handle = handle }
    func write(_ data: Data) { handle.write(data + Data("\n".utf8)) }
}

func unreachable(_ error: Error) -> Never {
    fail("onair: cannot reach OnAir at \(LocalSocket.defaultPath). Is it running? (\(error))")
}

if args[0] == "claude-hook" {
    // Claude Code passes the event as JSON on stdin. Hooks must never block or fail the agent,
    // so every problem here (bad input, OnAir not running) ends quietly with status 0.
    let input = (try? JSONSerialization.jsonObject(with: FileHandle.standardInput.readDataToEndOfFile())) as? [String: Any]
    let session = (input?["session_id"] as? String).flatMap { (1...128).contains($0.count) ? $0 : nil } ?? "claude"
    switch input?["hook_event_name"] as? String {
    case "UserPromptSubmit":
        _ = try? await LocalSocketClient.report(ActivityReport(id: session, working: true, appBundleID: hostApp))
    case "Stop":
        _ = try? await LocalSocketClient.report(ActivityReport(id: session, working: false, appBundleID: hostApp))
    case "Notification":
        let message = (input?["message"] as? String).map { String($0.prefix(1000)) }
        _ = try? await LocalSocketClient.notify(
            NotifyRequest(title: "Claude needs you", body: message, level: .attention, appBundleID: hostApp))
    default: break
    }
    exit(0)
}

if args[0] == "mcp" {
    let server = MCPServer(backend: MCPBackend(
        ask: { try await LocalSocketClient.ask($0) },
        notify: { try await LocalSocketClient.notify($0) },
        report: { try await LocalSocketClient.report($0) },
        feed: { try await LocalSocketClient.feed() }
    ), appBundleID: hostApp)
    // One request at a time would let a pending ask_user hold up everything else, so each line
    // gets its own task and replies are written as they finish.
    let out = FileHandle.standardOutput
    let writer = LineWriter(out)
    await withTaskGroup(of: Void.self) { group in
        while let line = readLine(strippingNewline: true) {
            group.addTask {
                if let reply = await server.handle(line: Data(line.utf8)) { await writer.write(reply) }
            }
        }
    }
    exit(0)
}

if args[0] == "setup-mcp" {
    args.removeFirst()
    guard args.isEmpty || args == ["--yes"] else { fail(usage) }
    do { try ClaudeSetup.registerMCP(confirmed: args == ["--yes"]) } catch { fail("onair: \(error)") }
    exit(0)
}

if args[0] == "setup-claude" {
    args.removeFirst()
    guard args.isEmpty || args == ["--yes"] else { fail(usage) }
    do {
        try ClaudeSetup.run(confirmed: args == ["--yes"])
    } catch {
        fail("onair: \(error)")
    }
    exit(0)
}

if args[0] == "notify" {
    args.removeFirst()
    guard !args.isEmpty else { fail(usage) }
    var request = NotifyRequest(title: args.removeFirst(), appBundleID: hostApp)
    while !args.isEmpty {
        let flag = args.removeFirst()
        guard let value = args.first else { fail(usage) }
        args.removeFirst()
        switch flag {
        case "--body": request.body = value
        case "--level":
            guard let level = NotifyRequest.Level(rawValue: value) else { fail(usage) }
            request.level = level
        case "--app": request.appBundleID = value
        default: fail(usage)
        }
    }
    let ack: ActivityAck
    do { ack = try await LocalSocketClient.notify(request) } catch { unreachable(error) }
    guard ack.ok else { fail("onair: \(ack.message ?? "notification rejected")") }
    exit(0)
}

if args[0] == "activity" {
    args.removeFirst()
    guard !args.isEmpty else { fail(usage) }
    let working: Bool
    switch args.removeFirst() {
    case "working": working = true
    case "idle": working = false
    default: fail(usage)
    }
    var report = ActivityReport(working: working, appBundleID: hostApp)
    while !args.isEmpty {
        let flag = args.removeFirst()
        guard let value = args.first else { fail(usage) }
        args.removeFirst()
        switch flag {
        case "--id": report.id = value
        case "--app": report.appBundleID = value
        default: fail(usage)
        }
    }
    let ack: ActivityAck
    do {
        ack = try await LocalSocketClient.report(report)
    } catch {
        unreachable(error)
    }
    guard ack.ok else { fail("onair: \(ack.message ?? "report rejected")") }
    exit(0)
}

guard args.count >= 2, args.removeFirst() == "ask" else { fail(usage) }
var request = AskRequest(title: args.removeFirst(), appBundleID: hostApp)

while !args.isEmpty {
    let flag = args.removeFirst()
    guard let value = args.first else { fail(usage) }
    args.removeFirst()
    switch flag {
    case "--body": request.body = value
    case "--options": request.options = value.split(separator: ",").map(String.init)
    case "--timeout":
        guard let seconds = TimeInterval(value) else { fail(usage) }
        request.timeout = seconds
    case "--risk":
        guard let risk = Risk(rawValue: value) else { fail(usage) }
        request.risk = risk
    case "--app": request.appBundleID = value
    default: fail(usage)
    }
}

let response: AskResponse
do {
    response = try await LocalSocketClient.ask(request)
} catch {
    unreachable(error)
}

switch response.status {
case .answered:
    guard let option = response.option else { fail("onair: host sent an answer without an option") }
    print(option.label)
    exit(option.id == "1" ? 0 : 3)
case .expired, .cancelled:
    FileHandle.standardError.write(Data("onair: no answer (\(response.status.rawValue))\n".utf8))
    exit(2)
case .rejected:
    fail("onair: \(response.message ?? "request rejected")")
}
