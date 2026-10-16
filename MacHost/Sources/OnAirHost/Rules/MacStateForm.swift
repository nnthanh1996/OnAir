import HostCore
import OnAirFlow
import SwiftUI

/// Mac is: Active / Idle / Locked, plus a minutes stepper (not for Locked). A line underneath
/// restates the rule in words. Writes only through the editor model.
struct MacStateForm: View {
    @Bindable var model: FlowEditorModel
    let node: Node

    private var state: String? { node.choice("state") }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            StateChoiceRow(
                options: MacCondition.State.allCases.map { ($0.rawValue, $0.rawValue.capitalized) },
                selection: state,
                onSelect: { model.setParam(node.id, "state", .choice($0)) })
            if state != MacCondition.State.locked.rawValue {
                Stepper(value: Binding(
                    get: { node.int("minutes") ?? MacCondition.defaultMinutes },
                    set: { model.setParam(node.id, "minutes", .int($0)) }),
                        in: MacCondition.minutesRange) {
                    Text("\(node.int("minutes") ?? MacCondition.defaultMinutes) min").monospacedDigit()
                }
            }
            Text(MacCondition(node)?.caption ?? "Pick a state")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
