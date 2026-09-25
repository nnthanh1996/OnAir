import SwiftUI
import WatchClawKit

/// A waiting question, on orange: who asked and the time left, the question, the options as a
/// Digital Crown wheel, and the "Choose" cap. Tap the question to read it in full.
struct PromptScreen: View {
    let prompt: Prompt
    /// How many questions are waiting in total (this one included), for the page dots.
    let count: Int
    let choose: (Option) -> Void

    @State private var crown = 0.0
    @State private var confirming: Option?
    @State private var readingFull = false
    @Environment(\.watchTheme) private var theme

    private var focused: Option { prompt.options[min(prompt.options.count - 1, max(0, Int(crown.rounded())))] }

    var body: some View {
        VStack(spacing: 4) {
            header
            // The question sits right under the header; the body shows as many lines as fit (up to 4).
            Button { readingFull = true } label: {
                VStack(spacing: 2) {
                    Text(prompt.title)
                        .font(.system(size: 16, weight: .bold))
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .layoutPriority(1)
                    if let body = prompt.body {
                        Text(body)
                            .font(.system(size: 12, weight: .medium))
                            .opacity(0.7)
                            .lineLimit(4)
                    }
                }
                .multilineTextAlignment(.center)
                .foregroundStyle(theme.colors.question.foreground.color)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .accessibilityHint("Shows the whole question")

            // Whatever height is left goes to the options, as taller rows.
            OptionWheel(options: prompt.options, crown: $crown) { select($0) }
                .frame(maxHeight: .infinity)

            // Deliberately no double-tap (hand gesture) shortcut: focus starts on the affirmative
            // option, so an accidental gesture would approve without the user looking.
            CapButton(title: prompt.risk == .high ? "Choose…" : "Choose", fill: theme.colors.question.cap.color,
                      foreground: theme.colors.question.foreground.color) { select(focused) }
                .accessibilityLabel("Choose \(focused.label)")
        }
        // Full height (the clock is hidden, see `ClockHider`): the header starts near the top
        // edge and the cap hugs the bottom.
        .padding(.top, 14)
        .ignoresSafeArea()
        .sheet(isPresented: $readingFull) { FullQuestion(prompt: prompt) }
        .confirmationDialog(
            "Confirm “\(confirming?.label ?? "")”?", isPresented: .constant(confirming != nil), titleVisibility: .visible
        ) {
            Button(confirming?.label ?? "", role: .destructive) {
                if let option = confirming { choose(option) }
                confirming = nil
            }
            Button("Cancel", role: .cancel) { confirming = nil }
        }
    }

    private var header: some View {
        let ink = theme.colors.question.foreground.color
        return HStack(spacing: 5) {
            AppIcon(app: prompt.app, size: 16, tint: ink)
            if count > 1 {
                HStack(spacing: 3) {
                    ForEach(0..<min(count, 5), id: \.self) { index in
                        Circle().fill(ink.opacity(index == 0 ? 0.9 : 0.3)).frame(width: 4, height: 4)
                    }
                }
            }
            if prompt.risk == .high {
                Text("HIGH RISK")
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(theme.colors.working.foreground.color)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(theme.colors.working.background.color))
            }
            Text("\(prompt.app?.name ?? prompt.source) · \(Text(prompt.expiresAt, style: .timer))")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(ink.opacity(0.6))
        }
    }

    /// High-risk questions need a second, deliberate confirmation.
    private func select(_ option: Option) {
        if prompt.risk == .high { confirming = option } else { choose(option) }
    }
}

/// Options stacked like the reference's radio list: the focused one large and bold with a filled
/// check, the others small and faded. The list is only as tall as its options (up to `visibleRows`)
/// and starts at the top: it scrolls only once the focus passes the second row, always keeping one
/// option visible above the focus. Rows stretch (within limits) to fill the height they're given. The Digital Crown (or a drag) moves the focus one option per
/// detent; tapping another option focuses it, tapping the focused one chooses it.
struct OptionWheel: View {
    let options: [Option]
    @Binding var crown: Double
    let choose: (Option) -> Void

    @Environment(\.watchTheme) private var theme
    private let visibleRows = 4
    /// Row height bounds; the actual height divides the available space among the visible rows.
    private let rowHeights = 28.0...40.0
    @State private var dragStart: Double?

    /// Rows the list has scrolled by: the focus stays in the second row, except at either end.
    private var scrolled: Double {
        min(max(0, crown - 1), Double(max(0, options.count - visibleRows)))
    }

    var body: some View {
        let rows = min(options.count, visibleRows)
        GeometryReader { proxy in
            let spacing = min(rowHeights.upperBound, max(rowHeights.lowerBound, proxy.size.height / Double(rows)))
            list(rows: rows, spacing: spacing)
                .frame(height: Double(rows) * spacing)
                .frame(maxHeight: .infinity) // centered when rows hit their maximum height
        }
        .frame(minHeight: Double(rows) * rowHeights.lowerBound)
    }

    private func list(rows: Int, spacing: Double) -> some View {
        let focusedIndex = Int(crown.rounded())
        return ZStack(alignment: .top) {
            ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                let distance = Double(index) - crown
                let slot = Double(index) - scrolled
                row(option, focused: index == focusedIndex, height: spacing)
                    .scaleEffect(1 - min(abs(distance), 2) * 0.1, anchor: .leading)
                    .opacity(slot < -0.5 || slot > Double(rows) - 0.5 ? 0 : 1 - min(abs(distance), 2) * 0.3)
                    .offset(y: slot * spacing)
                    .onTapGesture {
                        if index == focusedIndex {
                            choose(option)
                        } else {
                            withAnimation(.snappy) { crown = Double(index) }
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(index == focusedIndex ? [.isButton, .isSelected] : .isButton)
            }
            if options.count > 1 { CrownIndicator(position: crown / Double(options.count - 1)) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .contentShape(Rectangle())
        .focusable()
        .focusEffectDisabled()
        .digitalCrownRotation($crown, from: 0, through: Double(options.count - 1), by: 1,
                              sensitivity: .low, isContinuous: false, isHapticFeedbackEnabled: true)
        .digitalCrownAccessory(.hidden) // CrownIndicator replaces the system's indicator
        .gesture(DragGesture(minimumDistance: 8)
            .onChanged { value in
                let start = dragStart ?? crown
                dragStart = start
                crown = min(Double(options.count - 1), max(0, start - value.translation.height / spacing))
            }
            .onEnded { _ in
                dragStart = nil
                withAnimation(.snappy) { crown = crown.rounded() }
            })
        .sensoryFeedback(.selection, trigger: focusedIndex)
        .animation(.snappy, value: crown)
    }

    private func row(_ option: Option, focused: Bool, height: Double) -> some View {
        let ink = theme.colors.question.foreground.color
        return HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(focused ? ink : .clear)
                    .strokeBorder(ink.opacity(focused ? 1 : 0.45), lineWidth: 2)
                if focused {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .black))
                        .foregroundStyle(theme.colors.question.background.color)
                }
            }
            .frame(width: focused ? 22 : 14, height: focused ? 22 : 14)
            Text(option.label)
                .font(.system(size: focused ? 20 : 15, weight: focused ? .heavy : .semibold))
                .foregroundStyle(ink.opacity(focused ? 1 : 0.6))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: height)
        .contentShape(Rectangle())
    }
}

/// The thin arc on the right edge that shows where the crown is in the list.
private struct CrownIndicator: View {
    let position: Double
    @Environment(\.watchTheme) private var theme

    var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height * 0.8
            let top = proxy.size.height * 0.1
            ZStack {
                Capsule().fill(theme.colors.question.foreground.color.opacity(0.2)).frame(width: 3, height: height)
                Capsule().fill(theme.colors.question.foreground.color).frame(width: 3, height: 14)
                    .offset(y: (position - 0.5) * (height - 14))
            }
            .position(x: proxy.size.width - 8, y: top + height / 2)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The whole question, for when the title or body is cut off on the main screen.
private struct FullQuestion: View {
    let prompt: Prompt

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(prompt.title).font(.system(size: 17, weight: .bold))
                if let body = prompt.body { Text(body).font(.system(size: 14)) }
                Text(prompt.source).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
