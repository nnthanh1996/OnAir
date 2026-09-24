import Foundation
import HostCore
import WatchClawKit

let usage = """
    usage: watchclaw ask <title> [--body <text>] [--options "A,B,…"] [--timeout <seconds>] [--risk low|medium|high]

    Asks the question on your Apple Watch and prints the chosen option.
    Default options are "Approve,Deny"; put the affirmative option first.
    Exit status: 0 first option chosen, 3 another option chosen,
                 2 expired or cancelled, 1 error.
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

var args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 2, args.removeFirst() == "ask" else { fail(usage) }
var request = AskRequest(title: args.removeFirst())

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
