import Foundation
import Testing
@testable import OnAirKit

struct VoiceMessageTests {
    @Test(arguments: [
        Message.confirm(askId: UUID(), approve: true),
        Message.confirm(askId: UUID(), approve: false),
        Message.answer(askId: UUID(), reply: VoiceReply(speech: "Nothing is waiting.")),
        Message.answer(askId: UUID(), reply: VoiceReply(speech: "Open Notes?", next: .confirm)),
        Message.answer(askId: UUID(), reply: VoiceReply(speech: "That one's risky. Approve it on your watch.",
                                                        next: .approveOnWatch(promptId: UUID()))),
        Message.answer(askId: UUID(), reply: VoiceReply(speech: "That one's risky. Approve it on your watch.",
                                                        next: .approveOnWatch(promptId: nil))),
        Message.answer(askId: UUID(), reply: VoiceReply(speech: "Switched to Rain.", next: .directive(.setTheme(name: "Rain")))),
        Message.answer(askId: UUID(), reply: VoiceReply(speech: "Reconnecting your watch.", next: .directive(.reconnectWatch))),
    ])
    func survivesJSON(_ message: Message) throws {
        let data = try JSONEncoder().encode(message)
        #expect(try JSONDecoder().decode(Message.self, from: data) == message)
    }

    @Test func linesWithANameReadNaturally() {
        #expect(VoiceLines.switched(to: "Rain") == "Switched to Rain.")
        #expect(VoiceLines.noTheme("Lava") == "I couldn't find a theme called Lava.")
    }
}
