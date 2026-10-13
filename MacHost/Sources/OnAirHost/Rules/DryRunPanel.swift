import HostCore
import OnAirFlow
import SwiftUI

/// Dry-run results below the canvas. Selecting a row lights up the blocks the run passed through.
struct DryRunPanel: View {
    @Bindable var model: FlowEditorModel

    var body: some View {
        if let result = model.dryRun {
            GlassCard(padding: 12, radius: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(result.problem ?? "\(result.matchedCount) of \(result.rows.count) would match")
                            .font(.system(.callout, design: .rounded, weight: .semibold))
                        Spacer()
                        if model.flow.scope == .approval {
                            TextField("App name (optional)", text: $model.whatIfApp)
                                .textFieldStyle(.roundedBorder).frame(width: 180)
                                .onSubmit { model.runDryRun() }
                        }
                    }
                    if model.hasTimeWindow { pretendRow }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(result.rows) { row in
                                Button { model.selectedSample = row.id } label: {
                                    HStack {
                                        Image(systemName: row.matched ? "checkmark.circle.fill" : "minus.circle")
                                            .foregroundStyle(row.matched ? Color.green : Color.secondary)
                                        Text(row.label).lineLimit(1)
                                        Spacer()
                                        Text(outcome(row)).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    .padding(.vertical, 3).padding(.horizontal, 6)
                                    .background(model.selectedSample == row.id ? Color.accentColor.opacity(0.18) : .clear,
                                                in: .rect(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 120)
                    Text(footnote).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Lets a Time window rule be tried at another moment. Each change re-runs the dry run so the
    /// rows below never describe a different time than the picker shows.
    private var pretendRow: some View {
        HStack {
            DatePicker("Pretend it's", selection: Binding(
                get: { model.pretendDate ?? Date() },
                set: { model.pretendDate = $0; model.runDryRun() }),
                       displayedComponents: [.date, .hourAndMinute])
                .font(.caption)
            if model.pretendDate != nil {
                Button("Use real time") { model.pretendDate = nil; model.runDryRun() }.buttonStyle(.glass)
            }
        }
    }

    private func outcome(_ row: DryRunRow) -> String {
        if let state = row.movesTo { return ["Moves to state “\(state)”", row.note].compactMap { $0 }.joined(separator: " · ") }
        return row.actions.isEmpty ? "No change" : row.actions.joined(separator: ", ")
    }

    private var footnote: String {
        (model.flow.scope == .feed
            ? "Tried on the notifications OnAir holds now. Items an enabled rule already muted are not shown. Nothing is done."
            : "Tried on made-up requests at each risk level. Nothing is done.")
            + " Repeated, Command contains and Answered before need history, so they show as not matched here."
            + (model.pretendDate == nil ? "" : " Times are set to the pretend date.")
    }
}
