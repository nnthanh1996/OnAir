import SwiftUI

/// A row of glass capsules where one is lit: the state choices of Mac is and Watch is.
struct StateChoiceRow: View {
    let options: [(id: String, label: String)]
    let selection: String?
    let onSelect: (String) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(options, id: \.id) { option in
                let on = option.id == selection
                Button { onSelect(option.id) } label: {
                    Text(option.label).font(.callout).padding(.horizontal, 12).padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .glassEffect(on ? .regular.tint(.orange.opacity(0.55)).interactive() : .regular.interactive(), in: .capsule)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}
