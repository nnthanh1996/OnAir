import HostCore
import OnAirFlow
import SwiftUI

/// Watch is: Connected / Away, with a line underneath restating the rule in words.
struct WatchStateForm: View {
    @Bindable var model: FlowEditorModel
    let node: Node

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            StateChoiceRow(
                options: WatchCondition.State.allCases.map { ($0.rawValue, $0.rawValue.capitalized) },
                selection: node.choice("state"),
                onSelect: { model.setParam(node.id, "state", .choice($0)) })
            Text(WatchCondition(node)?.caption ?? "Pick a state")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
