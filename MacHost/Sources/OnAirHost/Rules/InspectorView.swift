import HostCore
import OnAirFlow
import SwiftUI

/// The right panel for the selected card: its settings, problems and wires. Rules collapsed into a
/// link are edited in the link's picker instead.
struct InspectorView: View {
    @Bindable var model: FlowEditorModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let node = model.links.cards.first(where: { $0.id == model.selection }), let kind = model.draft.catalog[node.kind] {
                    Label(kind.title, systemImage: "circle.fill")
                        .font(.system(.headline, design: .rounded)).foregroundStyle(kind.tint.color)
                    if kind.risk == .risky {
                        Label("Acts without asking you", systemImage: "exclamationmark.shield.fill")
                            .font(.caption).foregroundStyle(Tint.risky.color)
                    }
                    NodeFieldsForm(model: model, node: node, kind: kind)
                    let problems = model.issues(for: node.id)
                    ForEach(Array(problems.enumerated()), id: \.offset) { _, issue in
                        Label(issue.message, systemImage: "exclamationmark.circle.fill").font(.caption).foregroundStyle(.red)
                    }
                    wires(node, kind)
                    if kind.category != .trigger {
                        Button("Delete block", role: .destructive) { model.removeSelected() }.buttonStyle(.glass)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .skyGlass(in: .rect(cornerRadius: 22))
    }

    @ViewBuilder
    private func wires(_ node: Node, _ kind: NodeKind) -> some View {
        let wired = kind.ports.filter { model.flow.edge(from: node.id, port: $0) != nil }
        if !wired.isEmpty {
            SectionTitle("Connections")
            ForEach(wired, id: \.self) { port in
                Button("Disconnect “\(port)”") { model.disconnect(from: node.id, port: port) }.buttonStyle(.glass)
            }
        }
    }
}
