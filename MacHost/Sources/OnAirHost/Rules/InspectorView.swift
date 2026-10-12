import HostCore
import OnAirFlow
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The settings form for the selected block, generated from its kind's schema.
struct InspectorView: View {
    @Bindable var model: FlowEditorModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let node = model.selection.flatMap({ model.flow.node($0) }), let kind = model.draft.catalog[node.kind] {
                    Label(kind.title, systemImage: "circle.fill")
                        .font(.system(.headline, design: .rounded)).foregroundStyle(kind.tint.color)
                    if kind.risk == .risky {
                        Label("Acts without asking you", systemImage: "exclamationmark.shield.fill")
                            .font(.caption).foregroundStyle(Tint.risky.color)
                    }
                    ForEach(Inspector.fields(for: kind), id: \.name) { field in
                        fieldRow(node, field, kind)
                    }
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
    private func fieldRow(_ node: Node, _ field: InspectorField, _ kind: NodeKind) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(field.label + (field.required ? "" : " (optional)")).font(.caption).foregroundStyle(.secondary)
            switch field.control {
            case .text:
                TextField(field.label, text: Binding(
                    get: { node.string(field.name) ?? "" },
                    set: { model.setParam(node.id, field.name, $0.isEmpty ? nil : .string($0)) }))
                    .textFieldStyle(.roundedBorder)
                if field.name == "app" {
                    Button("Choose app…") { if let name = Self.pickAppName() { model.setParam(node.id, field.name, .string(name)) } }
                        .buttonStyle(.glass)
                }
            case .number(let range):
                Stepper(value: Binding(
                    get: { node.int(field.name) ?? range?.lowerBound ?? 0 },
                    set: { model.setParam(node.id, field.name, .int($0)) }),
                        in: range ?? Int.min...Int.max) {
                    Text("\(node.int(field.name) ?? range?.lowerBound ?? 0)")
                }
            case .toggle:
                Toggle(field.label, isOn: Binding(
                    get: { if case .bool(true)? = node.params[field.name] { true } else { false } },
                    set: { model.setParam(node.id, field.name, .bool($0)) })).labelsHidden()
            case .picker(let choices):
                Picker(field.label, selection: Binding(
                    get: { node.choice(field.name) ?? choices.first ?? "" },
                    set: { model.setParam(node.id, field.name, .choice($0)) })) {
                    ForEach(choices, id: \.self) { Text($0.capitalized).tag($0) }
                }
                .labelsHidden()
            case .tags:
                TextField("word, word, …", text: Binding(
                    get: { (node.list(field.name) ?? []).joined(separator: ", ") },
                    set: { text in
                        let words = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        model.setParam(node.id, field.name, words.isEmpty ? nil : .list(words))
                    }))
                    .textFieldStyle(.roundedBorder)
            case .duration:
                durationRow(node, field)
            }
        }
    }

    /// Asks for an application and returns the name notifications are labelled with.
    private static func pickAppName() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let info = Bundle(url: url)?.infoDictionary
        return (info?["CFBundleDisplayName"] as? String) ?? (info?["CFBundleName"] as? String)
            ?? url.deletingPathExtension().lastPathComponent
    }

    /// Minutes in the UI, seconds in the flow. An optional duration has a switch to turn it on.
    @ViewBuilder
    private func durationRow(_ node: Node, _ field: InspectorField) -> some View {
        let seconds = node.duration(field.name)
        if !field.required {
            Toggle("Use timeout", isOn: Binding(
                get: { seconds != nil },
                set: { model.setParam(node.id, field.name, $0 ? .duration(300) : nil) }))
        }
        if let seconds {
            Stepper(value: Binding(
                get: { max(1, Int((seconds / 60).rounded())) },
                set: { model.setParam(node.id, field.name, .duration(Double($0) * 60)) }), in: 1...1440) {
                Text("\(max(1, Int((seconds / 60).rounded()))) min")
            }
        }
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
