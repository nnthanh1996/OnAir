import Foundation
import OnAirKit

/// What the MCP server needs from OnAir. `onair mcp` wires these to the local socket.
public struct MCPBackend: Sendable {
    public var ask: @Sendable (AskRequest) async throws -> AskResponse
    public var notify: @Sendable (NotifyRequest) async throws -> ActivityAck
    public var report: @Sendable (ActivityReport) async throws -> ActivityAck
    /// Agent activity only; the host never includes the user's own app notifications.
    public var feed: @Sendable () async throws -> [FeedItem]

    public init(
        ask: @escaping @Sendable (AskRequest) async throws -> AskResponse,
        notify: @escaping @Sendable (NotifyRequest) async throws -> ActivityAck,
        report: @escaping @Sendable (ActivityReport) async throws -> ActivityAck,
        feed: @escaping @Sendable () async throws -> [FeedItem]
    ) {
        self.ask = ask
        self.notify = notify
        self.report = report
        self.feed = feed
    }
}

/// OnAir as an MCP server (JSON-RPC 2.0, one message per line over stdio).
///
/// Tools: `ask_user`, `notify`, `set_status`, and `approve`, which is meant for Claude Code's
/// `--permission-prompt-tool mcp__onair__approve`: every permission prompt goes to the watch.
/// `approve` fails closed: no answer, or OnAir not running, means deny.
public struct MCPServer: Sendable {
    public static let feedURI = "onair://feed"
    static let defaultProtocol = "2025-06-18"
    static let approveTimeout: TimeInterval = 300
    static let riskyTools: Set<String> = ["Bash", "Write", "Edit", "MultiEdit", "NotebookEdit"]

    let backend: MCPBackend
    /// Names the app the requests come from, e.g. the terminal Claude Code runs in.
    let appBundleID: String?

    public init(backend: MCPBackend, appBundleID: String?) {
        self.backend = backend
        self.appBundleID = appBundleID
    }

    /// Handles one incoming line; nil when no reply is due (notifications, unreadable input).
    public func handle(line: Data) async -> Data? {
        guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let method = message["method"] as? String else { return nil }
        guard let id = message["id"] else { return nil } // a notification, e.g. notifications/initialized
        let params = message["params"] as? [String: Any] ?? [:]
        let reply: [String: Any]
        do {
            reply = ["result": try await result(for: method, params)]
        } catch let error as MCPError {
            reply = ["error": ["code": error.code, "message": error.message]]
        } catch {
            reply = ["error": ["code": -32603, "message": "\(error)"]]
        }
        var envelope = reply
        envelope["jsonrpc"] = "2.0"
        envelope["id"] = id
        return try? JSONSerialization.data(withJSONObject: envelope, options: [.withoutEscapingSlashes])
    }

    private func result(for method: String, _ params: [String: Any]) async throws -> [String: Any] {
        switch method {
        case "initialize":
            return [
                "protocolVersion": params["protocolVersion"] as? String ?? Self.defaultProtocol,
                "capabilities": ["tools": [String: Any](), "resources": [String: Any]()],
                "serverInfo": ["name": "onair", "version": "1"],
                "instructions": "OnAir reaches the user's Apple Watch, iPhone and Mac. Use ask_user before "
                    + "risky or irreversible actions and notify when something needs their attention.",
            ]
        case "ping": return [:]
        case "tools/list": return ["tools": Self.tools]
        case "tools/call":
            guard let name = params["name"] as? String else { throw MCPError(-32602, "missing tool name") }
            return await call(name, params["arguments"] as? [String: Any] ?? [:])
        case "resources/list":
            return ["resources": [[
                "uri": Self.feedURI, "name": "Agent activity", "mimeType": "application/json",
                "description": "What agents (Claude Code and others) recently reported to OnAir.",
            ]]]
        case "resources/read":
            guard params["uri"] as? String == Self.feedURI else { throw MCPError(-32002, "unknown resource") }
            let items = (try? await backend.feed()) ?? []
            return ["contents": [["uri": Self.feedURI, "mimeType": "application/json", "text": Self.feedJSON(items)]]]
        default: throw MCPError(-32601, "method not found: \(method)")
        }
    }

    // MARK: - Tools

    private func call(_ name: String, _ args: [String: Any]) async -> [String: Any] {
        do {
            switch name {
            case "ask_user": return text(try await askUser(args))
            case "notify": return text(try await notify(args))
            case "set_status": return text(try await setStatus(args))
            case "approve": return text(await approve(args))
            default: return text("unknown tool: \(name)", error: true)
            }
        } catch let error as MCPError {
            return text(error.message, error: true)
        } catch {
            return text("OnAir isn't reachable. Is the app running? (\(error))", error: true)
        }
    }

    private func askUser(_ args: [String: Any]) async throws -> String {
        guard let title = args["title"] as? String else { throw MCPError(-32602, "title is required") }
        var request = AskRequest(title: title, appBundleID: appBundleID)
        request.body = args["body"] as? String
        if let options = args["options"] as? [String] { request.options = options }
        if let timeout = args["timeout"] as? Double { request.timeout = timeout }
        if let risk = (args["risk"] as? String).flatMap(Risk.init(rawValue:)) { request.risk = risk }
        let response = try await backend.ask(request)
        switch response.status {
        case .answered: return response.option?.label ?? ""
        case .expired, .cancelled: throw MCPError(0, "The user did not answer (\(response.status.rawValue)).")
        case .rejected: throw MCPError(0, response.message ?? "request rejected")
        }
    }

    private func notify(_ args: [String: Any]) async throws -> String {
        guard let title = args["title"] as? String else { throw MCPError(-32602, "title is required") }
        let level = (args["level"] as? String).flatMap(NotifyRequest.Level.init(rawValue:)) ?? .info
        let ack = try await backend.notify(
            NotifyRequest(title: title, body: args["body"] as? String, level: level, appBundleID: appBundleID))
        guard ack.ok else { throw MCPError(0, ack.message ?? "notification rejected") }
        return "Sent."
    }

    private func setStatus(_ args: [String: Any]) async throws -> String {
        guard let working = args["working"] as? Bool else { throw MCPError(-32602, "working (true/false) is required") }
        let report = ActivityReport(id: args["id"] as? String ?? "mcp", working: working, appBundleID: appBundleID)
        let ack = try await backend.report(report)
        guard ack.ok else { throw MCPError(0, ack.message ?? "report rejected") }
        return "Status set to \(working ? "working" : "idle")."
    }

    /// Claude Code's permission prompt tool. Replies with the JSON it expects as text.
    private func approve(_ args: [String: Any]) async -> String {
        let tool = args["tool_name"] as? String ?? "a tool"
        let input = args["input"] as? [String: Any] ?? [:]
        var request = AskRequest(
            title: "Allow \(tool.prefix(60))?", body: Self.summary(of: input),
            options: ["Allow", "Deny"], timeout: Self.approveTimeout,
            risk: Self.riskyTools.contains(tool) ? .medium : .low, appBundleID: appBundleID)
        request.body = request.body.map { String($0.prefix(900)) }
        let decision: [String: Any]
        do {
            let response = try await backend.ask(request)
            if response.status == .answered, response.option?.id == "1" {
                decision = ["behavior": "allow", "updatedInput": input]
            } else {
                decision = ["behavior": "deny", "message": response.status == .answered
                    ? "The user denied this on OnAir." : "No answer from OnAir, so this was denied."]
            }
        } catch {
            decision = ["behavior": "deny", "message": "OnAir isn't running, so this was denied. Open OnAir or drop --permission-prompt-tool."]
        }
        let data = (try? JSONSerialization.data(withJSONObject: decision, options: [.withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Helpers

    /// A short, readable description of what the tool will do: the command for Bash, a path
    /// for file tools, otherwise the compact input.
    static func summary(of input: [String: Any]) -> String {
        for key in ["command", "file_path", "path", "url", "pattern"] {
            if let value = input[key] as? String { return value }
        }
        let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    static func feedJSON(_ items: [FeedItem]) -> String {
        let formatter = ISO8601DateFormatter()
        let rows: [[String: Any]] = items.map {
            ["title": $0.title, "summary": $0.summary, "source": $0.source, "app": $0.app?.name ?? "",
             "importance": "\($0.bucket)", "date": formatter.string(from: $0.date)]
        }
        let data = try? JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    private func text(_ string: String, error: Bool = false) -> [String: Any] {
        ["content": [["type": "text", "text": string]], "isError": error]
    }

    static var tools: [[String: Any]] { [
        tool("ask_user", "Ask the user a question on their Apple Watch, iPhone or Mac and wait for the answer. "
             + "Use it before risky or irreversible actions. Returns the chosen option.",
             ["title": str("The question, up to 200 characters"), "body": str("Details, up to 1000 characters"),
              "options": ["type": "array", "items": ["type": "string"], "description": "1–6 choices, affirmative first (default Approve, Deny)"],
              "timeout": ["type": "number", "description": "Seconds to wait, 5–3600 (default 120)"],
              "risk": ["type": "string", "enum": ["low", "medium", "high"]]], required: ["title"]),
        tool("notify", "Send the user a one-way message that shows in OnAir's feed on their devices.",
             ["title": str("Up to 200 characters"), "body": str("Up to 1000 characters"),
              "level": ["type": "string", "enum": ["info", "attention"], "description": "attention: something is waiting on the user"]],
             required: ["title"]),
        tool("set_status", "Tell OnAir whether the agent is working or idle (the watch shows a working screen).",
             ["working": ["type": "boolean"], "id": str("Distinguishes concurrent agents")], required: ["working"]),
        tool("approve", "Permission prompt tool for Claude Code: claude --permission-prompt-tool mcp__onair__approve. "
             + "Sends each permission request to the user's watch; denies when there is no answer.",
             ["tool_name": str("The tool asking for permission"), "input": ["type": "object"],
              "tool_use_id": str("Claude Code's id for this call")], required: ["tool_name", "input"]),
    ] }

    private static func str(_ description: String) -> [String: Any] { ["type": "string", "description": description] }

    private static func tool(_ name: String, _ description: String, _ properties: [String: Any], required: [String]) -> [String: Any] {
        ["name": name, "description": description,
         "inputSchema": ["type": "object", "properties": properties, "required": required]]
    }
}

struct MCPError: Error {
    let code: Int
    let message: String
    init(_ code: Int, _ message: String) { self.code = code; self.message = message }
}
