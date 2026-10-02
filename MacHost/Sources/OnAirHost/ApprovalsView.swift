import HostCore
import OnAirKit
import SwiftUI

/// Questions waiting for an answer, answerable here as well as on the watch.
struct ApprovalsView: View {
    let host: Host
    @State private var answerError: String?

    var body: some View {
        if host.hub.pending.isEmpty {
            ContentUnavailableView(
                "No approvals waiting", systemImage: "checkmark.seal",
                description: Text("When an agent or the command line asks you something, it shows here and on your watch.")
            )
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let answerError {
                        Label(answerError, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    ForEach(host.hub.pending) { prompt in
                        PromptRow(prompt: prompt) { option in
                            do {
                                _ = try host.hub.answer(promptId: prompt.id, optionId: option.id)
                                answerError = nil
                            } catch {
                                answerError = "Answer not accepted: \(error)"
                            }
                        }
                        .background(.regularMaterial, in: .rect(cornerRadius: 10))
                    }
                }
                .padding(20)
            }
        }
    }
}
