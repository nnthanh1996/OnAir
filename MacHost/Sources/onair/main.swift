import Foundation
import HostCore
import OnAirKit

/// macOS sets this for every process launched from inside an app (Terminal, iTerm, VS Code, …).
let hostApp = ProcessInfo.processInfo.environment["__CFBundleIdentifier"]

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

/// Serialises replies so two finishing at once never interleave on stdout.
actor LineWriter {
    private let handle: FileHandle
    init(_ handle: FileHandle) { self.handle = handle }
    func write(_ data: Data) { handle.write(data + Data("\n".utf8)) }
}

func unreachable(_ error: Error) -> Never {
    fail("onair: cannot reach OnAir at \(LocalSocket.defaultPath). Is it running? (\(error))")
}

let command: CLICommand
switch CLI.parse(Array(CommandLine.arguments.dropFirst()), hostApp: hostApp) {
case .success(let parsed): command = parsed
case .failure: fail(CLI.usage)
}

switch command {
case .claudeHook:
    // Claude Code passes the event as JSON on stdin. Hooks must never block or fail the agent,
    // so every problem here (bad input, OnAir not running) ends quietly with status 0.
    switch ClaudeHook.action(from: FileHandle.standardInput.readDataToEndOfFile(), hostApp: hostApp) {
    case .report(let report)?: _ = try? await LocalSocketClient.report(report)
    case .notify(let request)?: _ = try? await LocalSocketClient.notify(request)
    case nil: break
    }
    exit(0)

case .mcp:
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

case .setupMCP(let confirmed):
    do { try ClaudeSetup.registerMCP(confirmed: confirmed) } catch { fail("onair: \(error)") }
    exit(0)

case .setupClaude(let confirmed):
    do { try ClaudeSetup.run(confirmed: confirmed) } catch { fail("onair: \(error)") }
    exit(0)

case .notify(let request):
    let ack: ActivityAck
    do { ack = try await LocalSocketClient.notify(request) } catch { unreachable(error) }
    guard ack.ok else { fail("onair: \(ack.message ?? "notification rejected")") }
    exit(0)

case .activity(let report):
    let ack: ActivityAck
    do { ack = try await LocalSocketClient.report(report) } catch { unreachable(error) }
    guard ack.ok else { fail("onair: \(ack.message ?? "report rejected")") }
    exit(0)

case .ask(let request):
    let response: AskResponse
    do { response = try await LocalSocketClient.ask(request) } catch { unreachable(error) }
    switch response.status {
    case .answered:
        guard let option = response.option else { fail("onair: host sent an answer without an option") }
        print(option.label)
        exit(CLI.askExitStatus(chosenOptionID: option.id))
    case .expired, .cancelled:
        FileHandle.standardError.write(Data("onair: no answer (\(response.status.rawValue))\n".utf8))
        exit(2)
    case .rejected:
        fail("onair: \(response.message ?? "request rejected")")
    }
}
