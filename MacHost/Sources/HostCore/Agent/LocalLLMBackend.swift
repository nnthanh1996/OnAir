import Foundation

/// Any OpenAI-compatible local server: Ollama, LM Studio, llama.cpp's server, … running GLM,
/// DeepSeek, Qwen, Llama and so on. One backend covers them all; the model is just a name.
///
/// Uses structured output (`response_format: json_schema`) so the answer has `RawProposal`'s
/// shape, then the same trust boundary as every backend (`RawProposal.plan`).
public struct LocalLLMBackend: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public let baseURL: URL
    public let model: String
    private let transport: Transport

    public init(baseURL: URL, model: String, transport: @escaping Transport = { try await URLSession.shared.data(for: $0) }) {
        self.baseURL = baseURL
        self.model = model
        self.transport = transport
    }

    public enum Failure: LocalizedError, Equatable {
        case serverUnreachable(String)
        case server(status: Int, message: String)
        case unreadableAnswer

        public var errorDescription: String? {
            switch self {
            case .serverUnreachable(let url): "No model server is answering at \(url). Start Ollama or LM Studio's server."
            case .server(let status, let message): "The model server said \(status): \(message)"
            case .unreadableAnswer: "The local model didn't answer in the expected format"
            }
        }
    }

    public func propose(_ request: String, shortcuts: [String]) async throws -> Plan {
        var urlRequest = URLRequest(url: baseURL.appending(path: "v1/chat/completions"))
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 60 // first call may load the model into memory
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model,
            "temperature": 0,
            "stream": false,
            "messages": [
                ["role": "system", "content": AgentPrompt.instructions(shortcuts: shortcuts)],
                ["role": "user", "content": request],
            ],
            "response_format": [
                "type": "json_schema",
                "json_schema": ["name": "proposal", "strict": true, "schema": RawProposal.jsonSchema],
            ],
        ] as [String: Any])

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(urlRequest)
        } catch let error as URLError where [.cannotConnectToHost, .cannotFindHost, .timedOut, .networkConnectionLost].contains(error.code) {
            throw Failure.serverUnreachable(baseURL.absoluteString)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let message = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error.message
                ?? String(decoding: data.prefix(200), as: UTF8.self)
            throw Failure.server(status: status, message: message)
        }
        guard let content = try? JSONDecoder().decode(Completion.self, from: data).choices.first?.message.content,
              let proposal = Self.decodeProposal(content)
        else { throw Failure.unreadableAnswer }
        return try proposal.plan(for: request)
    }

    /// Reasoning models (DeepSeek-R1 and friends) may wrap the JSON in a `<think>` block or
    /// prose, so decode the outermost `{…}`.
    static func decodeProposal(_ content: String) -> RawProposal? {
        let answer = content.range(of: "</think>").map { String(content[$0.upperBound...]) } ?? content
        guard let start = answer.firstIndex(of: "{"), let end = answer.lastIndex(of: "}") else { return nil }
        return try? JSONDecoder().decode(RawProposal.self, from: Data(answer[start...end].utf8))
    }

    private struct Completion: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message
        }
        let choices: [Choice]
    }

    private struct ErrorBody: Decodable {
        struct Detail: Decodable { let message: String }
        let error: Detail
    }
}
