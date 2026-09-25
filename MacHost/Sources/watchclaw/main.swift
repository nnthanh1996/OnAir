import Foundation
import HostCore
import WatchClawKit

let usage = """
    usage: watchclaw ask <title> [--body <text>] [--options "A,B,…"] [--timeout <seconds>] [--risk low|medium|high] [--app <bundle id>]
           watchclaw activity working|idle [--id <key>] [--app <bundle id>]

    ask: asks the question on your Apple Watch and prints the chosen option.
      Default options are "Approve,Deny"; put the affirmative option first.
      Exit status: 0 first option chosen, 3 another option chosen,
                   2 expired or cancelled, 1 error.

    activity: tells the watch an agent started or finished working (it shows the
      working screen while any agent is working). Give each concurrent agent its own --id. A
      "working" report lapses after 10 minutes unless repeated. For Claude Code,
      call it from hooks: UserPromptSubmit → working, Stop → idle.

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
guard args.count >= 2 else { fail(usage) }

if args[0] == "activity" {
    args.removeFirst()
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
        fail("watchclaw: cannot reach watchClaw Host at \(LocalSocket.defaultPath). Is it running? (\(error))")
    }
    guard ack.ok else { fail("watchclaw: \(ack.message ?? "report rejected")") }
    exit(0)
}

guard args.removeFirst() == "ask" else { fail(usage) }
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
    fail("watchclaw: cannot reach watchClaw Host at \(LocalSocket.defaultPath). Is it running? (\(error))")
}

switch response.status {
case .answered:
    guard let option = response.option else { fail("watchclaw: host sent an answer without an option") }
    print(option.label)
    exit(option.id == "1" ? 0 : 3)
case .expired, .cancelled:
    FileHandle.standardError.write(Data("watchclaw: no answer (\(response.status.rawValue))\n".utf8))
    exit(2)
case .rejected:
    fail("watchclaw: \(response.message ?? "request rejected")")
}
