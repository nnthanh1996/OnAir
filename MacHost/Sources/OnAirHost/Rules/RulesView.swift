import HostCore
import OnAirFlow
import SwiftUI

/// The Rules pane: the list of rules, or the editor for one.
struct RulesView: View {
    let host: Host
    @State private var list: FlowListModel
    /// Owned by the main window's state so an open editor outlives a pane switch.
    @Binding var editor: FlowEditorModel?
    @State private var confirming: (id: UUID, summary: FlowListModel.RiskSummary)?
    @State private var message: String?
    @State private var author: FlowAuthoringModel
    @State private var showAI = false

    init(host: Host, editor: Binding<FlowEditorModel?>) {
        self.host = host
        _editor = editor
        _list = State(initialValue: FlowListModel(store: host.flowStore))
        _author = State(initialValue: FlowAuthoringModel(store: host.flowStore, generator: host.flowGenerator))
    }

    var body: some View {
        if let editor {
            FlowEditorView(model: editor, onClose: { self.editor = nil })
        } else {
            listBody
        }
    }

    private var listBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if let problem = list.loadProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                }
                if let message {
                    Label(message, systemImage: "exclamationmark.circle.fill").font(.caption).foregroundStyle(.red)
                }
                if list.isEmpty {
                    EmptyGlass(title: "No rules yet", symbol: "point.3.connected.trianglepath.dotted",
                               message: "Draw how OnAir treats notifications and approvals. Nothing runs until you turn it on.")
                        .frame(minHeight: 280)
                } else {
                    section("On · Approvals", rows: list.enabled(.approval))
                    section("On · Notifications", rows: list.enabled(.feed))
                    section("Drafts", rows: list.drafts)
                }
            }
            .padding(18)
        }
        .sheet(isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
            if let confirming {
                EnableConfirmSheet(summary: confirming.summary,
                                   onConfirm: { enable(confirming.id, confirmingRisk: true); self.confirming = nil },
                                   onCancel: { self.confirming = nil })
            }
        }
        .sheet(isPresented: $showAI) {
            AIDraftSheet(model: author,
                         onOpen: { flow, dryRun in
                             showAI = false
                             open(flow).map { if dryRun { $0.runDryRun() } }
                         },
                         onClose: { showAI = false })
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Rules").font(.system(.largeTitle, design: .rounded, weight: .bold))
                Spacer()
                Button { showAI = true } label: { Label("Create with AI", systemImage: "sparkles") }
                    .buttonStyle(.glass)
                    .disabled(author.unavailableReason != nil)
                    .help(author.unavailableReason ?? "Describe a rule in a sentence")
                Menu {
                    Button("Approvals rule") { open(list.makeNew(scope: .approval)) }
                    Button("Notifications rule") { open(list.makeNew(scope: .feed)) }
                } label: {
                    Label("New rule", systemImage: "plus")
                }
                .buttonStyle(.glass)
                .menuIndicator(.hidden)
            }
            if let reason = author.unavailableReason {
                Text(reason).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, rows: [FlowListModel.Row]) -> some View {
        if !rows.isEmpty {
            SectionTitle(title)
            ForEach(rows) { row in ruleRow(row) }
        }
    }

    private func ruleRow(_ row: FlowListModel.Row) -> some View {
        GlassCard(padding: 12, radius: 22) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(row.name).font(.system(.body, design: .rounded, weight: .semibold))
                        if row.hasRiskyBlocks {
                            Image(systemName: "exclamationmark.shield.fill").foregroundStyle(Tint.risky.color)
                                .help("Can act without asking you")
                        }
                    }
                    Text(row.summary).font(.caption).foregroundStyle(.secondary)
                    if row.status == .draft, let problem = row.problems.first {
                        Text(problem).font(.caption).foregroundStyle(.orange)
                    }
                }
                Spacer()
                if row.status == .enabled {
                    Button { message = list.move(row.id, up: true) } label: { Image(systemName: "chevron.up") }
                        .accessibilityLabel("Move \(row.name) up")
                        .disabled(!list.canMove(row.id, up: true))
                    Button { message = list.move(row.id, up: false) } label: { Image(systemName: "chevron.down") }
                        .accessibilityLabel("Move \(row.name) down")
                        .disabled(!list.canMove(row.id, up: false))
                }
                Toggle("On", isOn: Binding(
                    get: { row.status == .enabled },
                    set: { on in on ? enable(row.id, confirmingRisk: false) : (message = list.disable(row.id)) }))
                    .toggleStyle(.switch).labelsHidden()
                    .accessibilityLabel("Turn on \(row.name)")
                Button("Edit") { edit(row.id) }.buttonStyle(.glass)
                Menu {
                    Button("Delete", role: .destructive) { message = list.delete(row.id) }
                } label: { Image(systemName: "ellipsis") }
                    .menuIndicator(.hidden)
                    .accessibilityLabel("More for \(row.name)")
            }
            .buttonStyle(.borderless)
        }
    }

    private func enable(_ id: UUID, confirmingRisk: Bool) {
        switch list.enable(id, confirmingRisk: confirmingRisk) {
        case .enabled: message = nil
        case .needsConfirmation(let summary): confirming = (id, summary)
        case .invalid(let lines): message = lines.joined(separator: ". ")
        case .failed(let text): message = text
        }
    }

    private func edit(_ id: UUID) {
        guard let flow = host.flowStore.flows.first(where: { $0.id == id }) else { return }
        open(flow)
    }

    @discardableResult
    private func open(_ flow: Flow) -> FlowEditorModel? {
        message = nil
        let model = FlowEditorModel(flow: flow, store: host.flowStore, feedSamples: { host.feed.recentSamples() })
        editor = model
        return model
    }
}

/// The only place a rule that can act on its own is switched on: the user reads what it can do
/// and presses the button on the Mac.
struct EnableConfirmSheet: View {
    let summary: FlowListModel.RiskSummary
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Turn on “\(summary.flowName)”?", systemImage: "exclamationmark.shield.fill")
                .font(.system(.title3, design: .rounded, weight: .semibold))
                .foregroundStyle(Tint.risky.color)
            Text("This rule will act without asking you first:")
            VStack(alignment: .leading, spacing: 6) {
                ForEach(summary.lines, id: \.self) { line in Label(line, systemImage: "bolt.fill") }
            }
            .font(.system(.body, design: .rounded, weight: .medium))
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Turn on", action: onConfirm).buttonStyle(.borderedProminent).tint(Tint.risky.color)
            }
        }
        .padding(22)
        .frame(width: 420)
    }
}
