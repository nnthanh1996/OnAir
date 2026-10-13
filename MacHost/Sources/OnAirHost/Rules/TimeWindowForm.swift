import HostCore
import OnAirFlow
import SwiftUI

/// The Time window's settings: seven day chips (none lit = every day), an "All day" switch and,
/// when it is off, two hour steppers. Reads and writes only through the editor model.
struct TimeWindowForm: View {
    @Bindable var model: FlowEditorModel
    let node: Node

    private var lit: Set<String> { Set(node.list("days") ?? []) }
    private var allDay: Bool { node.int("from") == nil && node.int("to") == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Days (none lit = every day)").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    ForEach(TimeWindow.dayNames, id: \.self) { chip($0) }
                }
            }
            Toggle("All day", isOn: Binding(get: { allDay }, set: { model.setAllDay(node.id, $0) }))
            if !allDay {
                hourStepper("From", "from")
                hourStepper("To", "to")
            }
            if let window = TimeWindow(node) {
                Text(window.caption).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func chip(_ day: String) -> some View {
        let on = lit.contains(day)
        return Button { model.toggleDay(node.id, day) } label: {
            Text(day.prefix(1).uppercased() + day.dropFirst())
                .font(.system(.caption, design: .rounded, weight: on ? .semibold : .regular))
                .frame(maxWidth: .infinity, minHeight: 26)
        }
        .buttonStyle(.plain)
        .glassEffect(on ? .regular.tint(.orange.opacity(0.55)).interactive() : .regular.interactive(), in: .capsule)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func hourStepper(_ title: String, _ name: String) -> some View {
        let hour = node.int(name) ?? 0
        return Stepper(value: Binding(get: { hour }, set: { model.setParam(node.id, name, .int($0)) }), in: 0...23) {
            Text("\(title) \(String(format: "%02d:00", hour))")
        }
    }
}
