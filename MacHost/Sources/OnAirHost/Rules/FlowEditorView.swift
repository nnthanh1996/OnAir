import HostCore
import OnAirFlow
import SwiftUI

/// Toolbar, palette, canvas, inspector and dry-run panel for one rule.
struct FlowEditorView: View {
    @Bindable var model: FlowEditorModel
    let onClose: () -> Void
    @State private var confirmDiscard = false

    var body: some View {
        VStack(spacing: 10) {
            toolbar
            if model.willDisableOnSave {
                Label("Saving turns this rule off until you turn it on again.", systemImage: "info.circle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
            if model.returnedToDraft {
                Label("Saved. This rule is off until you turn it on.", systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(model.report.issues.filter { $0.node == nil }.enumerated()), id: \.offset) { _, issue in
                Label(issue.message, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
            }
            if let error = model.saveError {
                Label(error, systemImage: "exclamationmark.circle.fill").font(.caption).foregroundStyle(.red)
            }
            HStack(alignment: .top, spacing: 10) {
                palette.frame(width: 190)
                FlowCanvasView(model: model).skyGlass(in: .rect(cornerRadius: 22))
                // Cards and states have an inspector: a rule on a link is edited in the link's picker.
                if let id = model.selection,
                   model.links.cards.contains(where: { $0.id == id }) || model.flow.node(id)?.kind == KindID.state {
                    Group {
                        if model.flow.node(id)?.kind == KindID.state { StateInspectorView(model: model, id: id) }
                        else { InspectorView(model: model) }
                    }
                    .frame(width: 250).transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.smooth(duration: 0.2), value: model.selection)
            DryRunPanel(model: model)
        }
        .padding(14)
        .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard) {
            Button("Discard", role: .destructive, action: onClose)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button {
                if model.isDirty { confirmDiscard = true } else { onClose() }
            } label: { Label("Rules", systemImage: "chevron.left") }
                .buttonStyle(.glass)
            TextField("Rule name", text: Binding(get: { model.flow.name }, set: { model.rename($0) }))
                .textFieldStyle(.plain)
                .font(.system(.title3, design: .rounded, weight: .semibold))
            Text(model.flow.scope == .approval ? "Approvals" : "Notifications")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Dry run") { model.runDryRun() }.buttonStyle(.glass)
            Button("Save") { if model.save() { onClose() } }
                .buttonStyle(.glass).keyboardShortcut("s", modifiers: .command)
        }
    }

    private var palette: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                // Places only: the trigger comes with the rule, and conditions and actions are
                // picked on a link.
                ForEach(Palette.sections(for: model.flow.scope, catalog: model.draft.catalog)
                    .filter { $0.category == .state }, id: \.title) { section in
                    SectionTitle(section.title)
                    ForEach(section.kinds, id: \.id) { kind in
                        Button { model.addNode(kind.id) } label: {
                            HStack {
                                Circle().fill(kind.tint.color).frame(width: 10, height: 10)
                                Text(kind.title).font(.system(.callout, design: .rounded, weight: .medium))
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .skyGlass(in: .rect(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Text("Drag from the dot on a block to another block to link them. Click the link to pick a condition or action.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(12)
        }
        .skyGlass(in: .rect(cornerRadius: 22))
    }
}
