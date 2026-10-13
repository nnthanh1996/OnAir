import HostCore
import OnAirFlow
import SwiftUI

/// The right panel for a state: name, what happens when an item arrives, and its timing.
struct StateInspectorView: View {
    @Bindable var model: FlowEditorModel
    let id: UUID

    var body: some View {
        if let node = model.flow.node(id) {
            let behavior = StateBehavior.of(node)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("State").font(.system(.headline, design: .rounded))
                    labelled("Name") {
                        TextField("Name", text: Binding(
                            get: { node.string("name") ?? "" },
                            set: { model.setParam(id, "name", $0.isEmpty ? nil : .string($0)) }))
                            .textFieldStyle(.roundedBorder)
                    }
                    labelled("When an item arrives") {
                        Menu {
                            ForEach(BehaviorText.options(for: model.flow.scope), id: \.self) { option in
                                Button(BehaviorText.title(option)) { model.setBehavior(id, option) }
                            }
                        } label: {
                            Label(BehaviorText.title(behavior), systemImage: "chevron.up.chevron.down")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.glass)
                        Text(BehaviorText.explanation(behavior)).font(.caption).foregroundStyle(.secondary)
                    }
                    if behavior == .hold { minutes("Release after", "after", node) }
                    if [.remember, .remindLater, .escalate].contains(behavior) {
                        minutes(behavior == .remember ? "Remember for" : "Wait", "delay", node,
                                cap: behavior == .remember ? 120 : nil)
                    }
                    if behavior == .escalate { sendTo(node) }
                    ForEach(Array(model.issues(for: id).enumerated()), id: \.offset) { _, issue in
                        Label(issue.message, systemImage: "exclamationmark.circle.fill").font(.caption).foregroundStyle(.red)
                    }
                    Button("Delete", role: .destructive) { model.removeSelected() }.buttonStyle(.glass)
                }
                .padding(12)
            }
            .skyGlass(in: .rect(cornerRadius: 22))
        }
    }

    private func labelled<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            content()
        }
    }

    /// Minutes in the UI, seconds in the flow; 1 min…24 h.
    private func minutes(_ title: String, _ name: String, _ node: Node, cap: Int? = nil) -> some View {
        let value = max(1, Int(((node.duration(name) ?? 60) / 60).rounded()))
        let range = model.draft.catalog[KindID.state]?.params.first { $0.name == name }?.durationRange
        let minMinutes = max(1, Int((range?.lowerBound ?? 60) / 60)), maxMinutes = min(cap ?? .max, Int((range?.upperBound ?? 86_400) / 60))
        return labelled(title) {
            Stepper(value: Binding(get: { value },
                                   set: { model.setParam(id, name, .duration(Double($0) * 60)) }), in: minMinutes...maxMinutes) {
                Text("\(value) min")
            }
        }
    }

    private func sendTo(_ node: Node) -> some View {
        labelled("Send to") {
            Picker("Send to", selection: Binding(
                get: { node.choice("escalateTo") ?? "watch" },
                set: { if $0 == "watch" { model.setParam(id, "escalateTo", nil) } })) {
                Text("Watch").tag("watch")
                Text("iPhone").tag("iphone").disabled(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            Text("iPhone: Needs push setup").font(.caption).foregroundStyle(.secondary)
        }
    }
}
