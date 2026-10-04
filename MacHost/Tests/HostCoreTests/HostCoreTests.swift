import Foundation
import Network
import Testing
import OnAirKit
@testable import HostCore

@MainActor
func eventually(_ condition: @MainActor () -> Bool, timeout: Duration = .seconds(2)) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}

func makePrompt(expiresIn: TimeInterval = 60) -> Prompt {
    Prompt(
        source: "test", title: "Deploy?",
        options: [Option(id: "1", label: "Deploy"), Option(id: "2", label: "Cancel")],
        // Whole seconds survive the JSON millisecond round-trip exactly, so decoded prompts compare equal.
        expiresAt: Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 + expiresIn).rounded(.up))
    )
}

@MainActor
struct PromptHubTests {
    let hub = PromptHub()

    /// Posts `prompt` in the background and returns the task that yields its outcome.
    func post(_ prompt: Prompt) async -> Task<PromptHub.Outcome, Never> {
        let task = Task { await hub.post(prompt) }
        _ = await eventually { hub.pending.contains { $0.id == prompt.id } }
        return task
    }

    // MARK: answer(promptId:optionId:)

    @Test func answerResolvesTheWaiter() async throws {
        let prompt = makePrompt()
        let outcome = await post(prompt)
        let chosen = try hub.answer(promptId: prompt.id, optionId: "2")
        #expect(chosen.label == "Cancel")
        #expect(await outcome.value == .answered(chosen))
        #expect(hub.pending.isEmpty)
    }

    @Test func secondAnswerIsRejected() async throws {
        let prompt = makePrompt()
        _ = await post(prompt)
        _ = try hub.answer(promptId: prompt.id, optionId: "1")
        #expect(throws: PromptHub.AnswerError.unknownPrompt) { try hub.answer(promptId: prompt.id, optionId: "2") }
    }

    @Test func invalidOptionLeavesPromptPending() async throws {
        let prompt = makePrompt()
        let outcome = await post(prompt)
        #expect(throws: PromptHub.AnswerError.invalidOption) { try hub.answer(promptId: prompt.id, optionId: "9") }
        #expect(hub.pending.map(\.id) == [prompt.id])
        hub.cancel(prompt.id)
        #expect(await outcome.value == .cancelled)
    }

    @Test func lateAnswerCountsAsExpired() async throws {
        let prompt = makePrompt()
        let outcome = await post(prompt)
        #expect(throws: PromptHub.AnswerError.expired) {
            try hub.answer(promptId: prompt.id, optionId: "1", now: prompt.expiresAt)
        }
        #expect(await outcome.value == .expired)
        #expect(hub.pending.isEmpty)
    }

    // MARK: expiry and cancellation

    @Test func expiryTimerResolvesAsExpired() async {
        let outcome = await post(makePrompt(expiresIn: 0.1))
        #expect(await outcome.value == .expired)
        #expect(hub.pending.isEmpty)
    }

    @Test func cancelResolvesOnce() async {
        let prompt = makePrompt()
        let outcome = await post(prompt)
        hub.cancel(prompt.id)
        hub.cancel(prompt.id)
        #expect(await outcome.value == .cancelled)
        #expect(!hub.resolve(prompt.id, .expired))
    }
}

struct AskRequestTests {
    @Test func validRequestBecomesPromptWithNumberedOptions() throws {
        let now = Date.now
        let prompt = try AskRequest(title: " Ship it? ", options: ["Yes", "No"], timeout: 30).prompt(now: now)
        #expect(prompt.title == "Ship it?")
        #expect(prompt.options == [Option(id: "1", label: "Yes"), Option(id: "2", label: "No")])
        #expect(prompt.expiresAt == now + 30)
    }

    @Test(arguments: [
        AskRequest(title: ""),
        AskRequest(title: "x", options: []),
        AskRequest(title: "x", options: Array(repeating: "o", count: 7)),
        AskRequest(title: "x", options: ["ok", ""]),
        AskRequest(title: "x", timeout: 1),
        AskRequest(title: "x", timeout: 7200),
    ])
    func invalidRequestsRejected(request: AskRequest) {
        #expect(throws: AskRequestError.self) { try request.prompt() }
    }
}

@MainActor
struct LocalSocketTests {
    let hub = PromptHub()
    let activity = AgentActivity()
    let path = FileManager.default.temporaryDirectory
        .appending(path: "wc-\(UUID().uuidString.prefix(8))/host.sock").path(percentEncoded: false)

    final class Recorder { var requests: [NotifyRequest] = [] }
    let recorder = Recorder()

    func withServer(_ body: (LocalSocketServer) async throws -> Void) async throws {
        let server = LocalSocketServer(hub: hub, activity: activity, path: path) { [recorder] request, _ in
            recorder.requests.append(request)
        }
        try await server.start()
        defer { server.stop() }
        try await body(server)
    }

    @Test func notifyIsDelivered() async throws {
        try await withServer { _ in
            let ack = try await LocalSocketClient.notify(
                NotifyRequest(title: "Claude needs you", body: "Permission", level: .attention), path: path)
            #expect(ack.ok)
            #expect(recorder.requests.map(\.title) == ["Claude needs you"])
            #expect(recorder.requests.first?.level == .attention)
        }
    }

    @Test func invalidNotifyIsRejected() async throws {
        try await withServer { _ in
            let ack = try await LocalSocketClient.notify(NotifyRequest(title: "  "), path: path)
            #expect(!ack.ok)
            #expect(recorder.requests.isEmpty)
        }
    }

    @Test func socketIsOwnerOnly() async throws {
        try await withServer { _ in
            let attrs = try FileManager.default.attributesOfItem(atPath: path)
            #expect(attrs[.posixPermissions] as? Int == 0o600)
        }
    }

    @Test func answerTravelsBackToClient() async throws {
        try await withServer { _ in
            let path = self.path
            let client = Task.detached { try await LocalSocketClient.ask(AskRequest(title: "Deploy?"), path: path) }
            #expect(await eventually { !hub.pending.isEmpty })
            _ = try hub.answer(promptId: hub.pending[0].id, optionId: "1")
            let response = try await client.value
            #expect(response.status == .answered)
            #expect(response.option?.label == "Approve")
        }
    }

    @Test func cancelTravelsBackToClient() async throws {
        try await withServer { _ in
            let path = self.path
            let client = Task.detached { try await LocalSocketClient.ask(AskRequest(title: "Deploy?"), path: path) }
            #expect(await eventually { !hub.pending.isEmpty })
            hub.cancel(hub.pending[0].id)
            let response = try await client.value
            #expect(response.status == .cancelled)
        }
    }

    @Test func invalidRequestIsRejectedWithReason() async throws {
        try await withServer { _ in
            let path = self.path
            let response = try await Task.detached {
                try await LocalSocketClient.ask(AskRequest(title: "x", timeout: 1), path: path)
            }.value
            #expect(response.status == .rejected)
            #expect(response.message?.contains("timeout") == true)
            #expect(hub.pending.isEmpty)
        }
    }

    @Test func clientDisconnectCancelsPrompt() async throws {
        try await withServer { _ in
            let connection = NWConnection(to: .unix(path: path), using: .tcp)
            try await connection.ready()
            try await connection.sendLine(LocalRequest.ask(AskRequest(title: "Deploy?")))
            #expect(await eventually { !hub.pending.isEmpty })
            connection.cancel()
            #expect(await eventually { hub.pending.isEmpty })
        }
    }

    @Test func activityReportReachesTheHost() async throws {
        try await withServer { _ in
            let path = self.path
            let ack = try await Task.detached {
                try await LocalSocketClient.report(ActivityReport(id: "s1", working: true), path: path)
            }.value
            #expect(ack.ok)
            #expect(activity.isWorking)
        }
    }

    @Test func activityReportWithoutIdIsRejected() async throws {
        try await withServer { _ in
            let path = self.path
            let ack = try await Task.detached {
                try await LocalSocketClient.report(ActivityReport(id: "", working: true), path: path)
            }.value
            #expect(!ack.ok)
            #expect(!activity.isWorking)
        }
    }

    @Test func missingHostFailsFast() async throws {
        let path = self.path
        await #expect(throws: LocalSocketError.self) {
            try await Task.detached { try await LocalSocketClient.ask(AskRequest(title: "x"), path: path) }.value
        }
    }
}
