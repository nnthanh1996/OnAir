import HostCore
import OnAirFlow
import SwiftUI

/// The list on a link: Conditions and Actions from the catalog, plus "Time passed…" for a state.
struct LinkPickerView: View {
    @Bindable var model: FlowEditorModel
    let linkID: String
    @State private var tab: OnAirFlow.Category = .condition

    private var link: OnAirFlow.Link? { model.links.links.first { $0.id == linkID } }

    var body: some View {
        if let link {
            VStack(alignment: .leading, spacing: 10) {
                header(link)
                Picker("", selection: $tab) {
                    Text("Conditions").tag(OnAirFlow.Category.condition)
                    Text("Actions").tag(OnAirFlow.Category.action)
                }
                .pickerStyle(.segmented).labelsHidden()
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        if tab == .condition, model.flow.node(link.from)?.kind == KindID.state { timeRow(link) }
                        ForEach(kinds(), id: \.id) { kind in row(kind, link) }
                    }
                }
                .frame(maxHeight: 220)
                settings(link)
                HStack {
                    Button("No rule") { model.clearRule(linkID) }.buttonStyle(.glass)
                    Spacer()
                    Button("Delete link", role: .destructive) { model.removeLink(linkID) }.buttonStyle(.glass)
                }
            }
            .padding(14).frame(width: 290)
            .skyGlass(in: .rect(cornerRadius: 18))
            .onAppear { tab = link.rule.flatMap { model.draft.catalog[$0.kind]?.category } == .action ? .action : .condition }
        }
    }

    private func header(_ link: OnAirFlow.Link) -> some View {
        let from = name(link.from), to = name(link.to)
        return Text("LINK · \(from) → \(to)").font(.system(.caption, design: .rounded, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private func name(_ id: UUID) -> String {
        guard let node = model.flow.node(id), let kind = model.draft.catalog[node.kind] else { return "?" }
        return node.string("name") ?? kind.title
    }

    private func kinds() -> [NodeKind] {
        Palette.sections(for: model.flow.scope, catalog: model.draft.catalog)
            .filter { $0.category == tab }.flatMap(\.kinds)
    }

    private func row(_ kind: NodeKind, _ link: OnAirFlow.Link) -> some View {
        Button { model.setRule(linkID, kind: kind.id) } label: {
            HStack {
                Circle().fill(kind.tint.color).frame(width: 10, height: 10)
                Text(kind.title).font(.system(.callout, design: .rounded, weight: .medium))
                if Catalog.newKindIDs.contains(kind.id) {
                    Text("NEW").font(.system(size: 9, weight: .bold, design: .rounded))
                        .padding(.horizontal, 6).padding(.vertical, 2).skyGlass(in: .capsule)
                }
                Spacer(minLength: 0)
                if link.rule?.kind == kind.id { Image(systemName: "checkmark") }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.1), in: .rect(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func timeRow(_ link: OnAirFlow.Link) -> some View {
        Button { model.setTimer(linkID) } label: {
            HStack {
                Circle().fill(Tint.condition.color).frame(width: 10, height: 10)
                Text("Time passed…").font(.system(.callout, design: .rounded, weight: .medium))
                Spacer(minLength: 0)
                if link.port == "timeout" { Image(systemName: "checkmark") }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.1), in: .rect(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func settings(_ link: OnAirFlow.Link) -> some View {
        if let rule = link.rule, let kind = model.draft.catalog[rule.kind] {
            if kind.risk == .risky {
                Label("Acts without asking you", systemImage: "exclamationmark.shield.fill")
                    .font(.caption).foregroundStyle(Tint.risky.color)
            }
            if !kind.params.isEmpty { Divider(); NodeFieldsForm(model: model, node: rule, kind: kind) }
            ForEach(Array(model.issues(for: rule.id).enumerated()), id: \.offset) { _, issue in
                Label(issue.message, systemImage: "exclamationmark.circle.fill").font(.caption).foregroundStyle(.red)
            }
        } else if link.port == "timeout", let after = model.flow.node(link.from)?.duration("after") {
            Divider()
            Stepper(value: Binding(
                get: { max(1, Int((after / 60).rounded())) },
                set: { model.setParam(link.from, "after", .duration(Double($0) * 60)) }), in: 1...1440) {
                Text("After \(max(1, Int((after / 60).rounded()))) min")
            }
        }
    }
}
