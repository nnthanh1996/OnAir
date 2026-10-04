import Foundation
import OnAirKit
import Testing
@testable import HostCore

struct MCPTests {
    func server(ask: @escaping @Sendable (AskRequest) async throws -> AskResponse = { _ in throw LocalSocketError.badLine })
        -> MCPServer {
        MCPServer(backend: MCPBackend(
            ask: ask, notify: { _ in ActivityAck(ok: true) }, report: { _ in ActivityAck(ok: true) }, feed: { [] }
        ), appBundleID: nil)
    }

    func call(_ server: MCPServer, _ json: String) async throws -> [String: Any] {
        let data = try #require(await server.handle(line: Data(json.utf8)))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func toolText(_ reply: [String: Any]) throws -> String {
        let result = try #require(reply["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        return try #require(content.first?["text"] as? String)
    }

    @Test func initializeAndToolList() async throws {
        let s = server()
        let hello = try await call(s, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#)
        #expect((hello["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-03-26")
        let list = try await call(s, #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
        let tools = (list["result"] as? [String: Any])?["tools"] as? [[String: Any]]
        #expect(tools?.compactMap { $0["name"] as? String } == ["ask_user", "notify", "set_status", "approve"])
    }

    @Test func notificationsGetNoReply() async {
        let reply = await server().handle(line: Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8))
        #expect(reply == nil)
    }

    @Test func approveAllowsWhenFirstOptionChosen() async throws {
        let s = server { _ in AskResponse(.answered(Option(id: "1", label: "Allow"))) }
        let reply = try await call(s, #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"approve","arguments":{"tool_name":"Bash","input":{"command":"ls"}}}}"#)
        let decision = try #require(JSONSerialization.jsonObject(with: Data(try toolText(reply).utf8)) as? [String: Any])
        #expect(decision["behavior"] as? String == "allow")
        #expect((decision["updatedInput"] as? [String: Any])?["command"] as? String == "ls")
    }

    @Test func approveDeniesWhenDeniedExpiredOrUnreachable() async throws {
        let line = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"approve","arguments":{"tool_name":"Bash","input":{}}}}"#
        let denials: [MCPServer] = [
            server { _ in AskResponse(.answered(Option(id: "2", label: "Deny"))) },
            server { _ in AskResponse(.expired) },
            server(),
        ]
        for s in denials {
            let decision = try #require(JSONSerialization.jsonObject(with: Data(try toolText(try await call(s, line)).utf8)) as? [String: Any])
            #expect(decision["behavior"] as? String == "deny")
        }
    }

    @Test func askUserReportsUnansweredAsToolError() async throws {
        let s = server { _ in AskResponse(.expired) }
        let reply = try await call(s, #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"ask_user","arguments":{"title":"Deploy?"}}}"#)
        #expect((reply["result"] as? [String: Any])?["isError"] as? Bool == true)
    }

    @Test func askUserPassesArgumentsAndReturnsTheChoice() async throws {
        let seen = AskBox<AskRequest>()
        let s = server { request in
            seen.value = request
            return AskResponse(.answered(Option(id: "2", label: "Later")))
        }
        let reply = try await call(s, #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"ask_user","arguments":{"title":"Ship?","body":"v2","options":["Now","Later"],"timeout":30,"risk":"high"}}}"#)
        #expect(try toolText(reply) == "Later")
        #expect(seen.value?.options == ["Now", "Later"])
        #expect(seen.value?.timeout == 30)
        #expect(seen.value?.risk == .high)
    }

    @Test func approveShowsTheCommandAndFlagsRiskyTools() async throws {
        let seen = AskBox<AskRequest>()
        let s = server { request in
            seen.value = request
            return AskResponse(.expired)
        }
        _ = try await call(s, #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"approve","arguments":{"tool_name":"Bash","input":{"command":"rm -rf build"}}}}"#)
        #expect(seen.value?.title == "Allow Bash?")
        #expect(seen.value?.body == "rm -rf build")
        #expect(seen.value?.risk == .medium)
        _ = try await call(s, #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"approve","arguments":{"tool_name":"Read","input":{"file_path":"/a"}}}}"#)
        #expect(seen.value?.risk == .low)
    }

    @Test func hugeInputStaysWithinTheAskLimits() async throws {
        let seen = AskBox<AskRequest>()
        let s = server { request in
            seen.value = request
            return AskResponse(.expired)
        }
        let long = String(repeating: "x", count: 5000)
        _ = try await call(s, #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"approve","arguments":{"tool_name":"\#(String(repeating: "T", count: 500))","input":{"command":"\#(long)"}}}}"#)
        let request = try #require(seen.value)
        #expect(try request.prompt().body?.count == 900)
    }

    @Test func badInputGetsProtocolOrToolErrors() async throws {
        let s = server()
        #expect(await s.handle(line: Data("not json".utf8)) == nil)
        let unknown = try await call(s, #"{"jsonrpc":"2.0","id":1,"method":"nope"}"#)
        #expect((unknown["error"] as? [String: Any])?["code"] as? Int == -32601)
        let tool = try await call(s, #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"nope"}}"#)
        #expect((tool["result"] as? [String: Any])?["isError"] as? Bool == true)
        let missing = try await call(s, #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"notify","arguments":{}}}"#)
        #expect((missing["result"] as? [String: Any])?["isError"] as? Bool == true)
        let resource = try await call(s, #"{"jsonrpc":"2.0","id":4,"method":"resources/read","params":{"uri":"file:///etc/passwd"}}"#)
        #expect(resource["error"] != nil)
    }

    @Test func idsOfAnyTypeAreEchoed() async throws {
        let reply = try await call(server(), #"{"jsonrpc":"2.0","id":"abc","method":"ping"}"#)
        #expect(reply["id"] as? String == "abc")
    }
}

final class AskBox<T>: @unchecked Sendable { var value: T?; init() {} }

/// The whole path a permission prompt takes: MCP → local socket → prompt hub → answer.
@MainActor
struct MCPEndToEndTests {
    let hub = PromptHub()
    let path = FileManager.default.temporaryDirectory
        .appending(path: "wc-\(UUID().uuidString.prefix(8))/host.sock").path(percentEncoded: false)

    func backend() -> MCPBackend {
        let path = path
        return MCPBackend(
            ask: { try await LocalSocketClient.ask($0, path: path) },
            notify: { try await LocalSocketClient.notify($0, path: path) },
            report: { try await LocalSocketClient.report($0, path: path) },
            feed: { try await LocalSocketClient.feed(path: path) })
    }

    func decision(_ text: String) throws -> String {
        let reply = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let result = try #require(reply["result"] as? [String: Any])
        let inner = try #require((result["content"] as? [[String: Any]])?.first?["text"] as? String)
        let decision = try #require(JSONSerialization.jsonObject(with: Data(inner.utf8)) as? [String: Any])
        return try #require(decision["behavior"] as? String)
    }

    @Test func answeringOnTheWatchAllowsOrDenies() async throws {
        let server = LocalSocketServer(hub: hub, activity: AgentActivity(), path: path)
        try await server.start()
        defer { server.stop() }
        let mcp = MCPServer(backend: backend(), appBundleID: nil)
        let line = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"approve","arguments":{"tool_name":"Bash","input":{"command":"ls"}}}}"#.utf8)

        for (option, expected) in [("1", "allow"), ("2", "deny")] {
            let pending = Task.detached { await mcp.handle(line: line) }
            #expect(await eventually { !hub.pending.isEmpty })
            #expect(hub.pending[0].title == "Allow Bash?")
            _ = try hub.answer(promptId: hub.pending[0].id, optionId: option)
            let reply = try #require(await pending.value)
            #expect(try decision(String(decoding: reply, as: UTF8.self)) == expected)
        }
    }

    @Test func hostNotRunningDenies() async throws {
        let mcp = MCPServer(backend: backend(), appBundleID: nil)
        let reply = try #require(await mcp.handle(line: Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"approve","arguments":{"tool_name":"Bash","input":{}}}}"#.utf8)))
        #expect(try decision(String(decoding: reply, as: UTF8.self)) == "deny")
    }

    @Test func feedResourceComesFromTheHost() async throws {
        let item = FeedItem(id: "1", bucket: .high, source: "claudeCode", app: nil, title: "Claude needs you",
                            summary: "Permission", date: .now, why: nil)
        let server = LocalSocketServer(hub: hub, activity: AgentActivity(), path: path, agentFeed: { [item] })
        try await server.start()
        defer { server.stop() }
        let mcp = MCPServer(backend: backend(), appBundleID: nil)
        let reply = try #require(await mcp.handle(line: Data(#"{"jsonrpc":"2.0","id":1,"method":"resources/read","params":{"uri":"onair://feed"}}"#.utf8)))
        #expect(String(decoding: reply, as: UTF8.self).contains("Claude needs you"))
    }
}
