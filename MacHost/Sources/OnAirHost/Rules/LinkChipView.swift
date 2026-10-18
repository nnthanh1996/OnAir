import HostCore
import OnAirFlow
import SwiftUI

/// The pill on a link: the rule it carries, or "Choose…" when it has none. Clicking opens the picker.
struct LinkChipView: View {
    @Bindable var model: FlowEditorModel
    let link: OnAirFlow.Link

    var body: some View {
        let kind = link.rule.flatMap { model.draft.catalog[$0.kind] }
        let text = LinkCaption.text(for: link, in: model.flow, catalog: model.draft.catalog)
        let tint: Color? = kind?.tint.color ?? (link.port == "timeout" ? Tint.condition.color : nil)
        Button { model.selectedLink = link.id } label: {
            Text(tint == nil ? "＋ \(text)" : text)
                .font(.system(.caption, design: .rounded, weight: .semibold))
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(tint?.opacity(0.55) ?? Color.white.opacity(0.12), in: .capsule)
                .skyGlass(in: .capsule)
                .overlay(Capsule().strokeBorder(Color.white.opacity(model.selectedLink == link.id ? 1 : 0.4),
                                                style: StrokeStyle(lineWidth: model.selectedLink == link.id ? 2 : 1,
                                                                   dash: tint == nil ? [4, 3] : [])))
        }
        .buttonStyle(.plain)
        .popover(isPresented: Binding(
            get: { model.selectedLink == link.id },
            set: { if !$0, model.selectedLink == link.id { model.selectedLink = nil } }),
                 arrowEdge: .bottom) {
            LinkPickerView(model: model, linkID: link.id)
        }
        .accessibilityLabel("Link rule: \(text)")
    }
}
