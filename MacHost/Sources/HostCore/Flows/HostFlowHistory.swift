import Foundation
import OnAirFlow

/// The engine's read-only view over the two history stores.
public struct HostFlowHistory: FlowHistory {
    let counter: RepeatCounter
    let memory: AnswerMemory

    public init(counter: RepeatCounter, memory: AnswerMemory) {
        self.counter = counter
        self.memory = memory
    }

    public func repeats(by: String, event: FlowEvent, within: TimeInterval) -> Int {
        counter.count(by: by, event: event, within: within)
    }

    public func answer(for event: FlowEvent, within: TimeInterval) -> String? {
        guard let command = event.command else { return nil }
        return memory.answer(app: event.app, command: command, within: within)
    }
}
