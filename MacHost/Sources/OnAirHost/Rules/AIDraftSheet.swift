import HostCore
import OnAirFlow
import SwiftUI

/// "Create with AI": a sentence in, a saved draft to review out. Closing the sheet stops a
/// generation in progress, and nothing is saved after that.
/// Text from the model or a failure is untrusted, so it is shown capped to a few lines.
struct AIDraftSheet: View {
    let model: FlowAuthoringModel
    /// Opens the draft on the canvas; `runDryRun` also runs a dry run there.
    let onOpen: (Flow, _ runDryRun: Bool) -> Void
    let onClose: () -> Void

    @State private var running: Task<Void, Never>?

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 14) {
            Label("Create with AI", systemImage: "sparkles")
                .font(.system(.title3, design: .rounded, weight: .semibold))
            switch model.phase {
            case .review(let review):
                reviewBody(review)
            default:
                promptBody(prompt: $model.prompt)
            }
        }
        .padding(22)
        .frame(width: 460)
        .onDisappear { running?.cancel(); model.reset() }
    }

    private func promptBody(prompt: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Describe the rule in a sentence. OnAir draws it as a draft you check before anything runs.")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: prompt)
                .font(.system(.body, design: .rounded))
                .frame(height: 90)
                .scrollContentBackground(.hidden)
                .padding(8)
                .glassEffect(.regular, in: .rect(cornerRadius: 14))
                .accessibilityLabel("Describe the rule")
            Text("For example: mute notifications from Slack. Only this sentence is used, on this Mac. Don't paste messages.")
                .font(.caption).foregroundStyle(.secondary)
            if let reason = model.unavailableReason {
                Label(reason, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            if case .failed(let text) = model.phase {
                Label(text, systemImage: "exclamationmark.circle.fill").font(.caption).foregroundStyle(.red)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if model.phase == .generating {
                    ProgressView().controlSize(.small)
                    Text("Drawing…").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { running?.cancel(); onClose() }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    guard running == nil else { return }
                    running = Task { await model.generate(); running = nil }
                }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canGenerate)
            }
        }
    }

    private func reviewBody(_ review: FlowAuthoringModel.Review) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(review.flow.name).font(.system(.headline, design: .rounded))
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            Text(review.flow.scope == .feed ? "A notifications rule" : "An approvals rule")
                .font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(review.blocks.enumerated()), id: \.offset) { _, line in
                    Label(line, systemImage: "square.on.square")
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.system(.callout, design: .rounded, weight: .medium))
            ForEach(review.warnings, id: \.self) { line in
                Label(line, systemImage: "exclamationmark.shield.fill").font(.callout).foregroundStyle(Tint.risky.color)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            Label("Checked: this rule holds together.", systemImage: "checkmark.seal.fill")
                .font(.caption).foregroundStyle(.secondary)
            Text("Saved as a draft. It stays off until you turn it on in the list.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Keep as draft") { onClose() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Dry run") { onOpen(review.flow, true) }
                Button("Edit on canvas") { onOpen(review.flow, false) }.buttonStyle(.borderedProminent)
            }
        }
    }
}
