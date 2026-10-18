import SwiftUI
import WatchKit
import OnAirKit

/// Every waiting question as a vertical page: swipe up for the next request, down for the
/// previous one (or tap the peek card). The Digital Crown stays with the page's options.
struct PromptPager: View {
    let prompts: [Prompt]
    let choose: (Option, Prompt) -> Void
    @State private var selection: UUID?
    /// Which way the last page change went, so the pages slide the matching way.
    @State private var forward = true
    @State private var drag: CGFloat = 0

    private var index: Int { prompts.firstIndex { $0.id == selection } ?? 0 }

    var body: some View {
        let index = index
        let prompt = prompts[index]
        PromptScreen(prompt: prompt, index: index, count: prompts.count,
                     next: prompts.indices.contains(index + 1) ? prompts[index + 1] : nil,
                     choose: { choose($0, prompt) },
                     showNext: { go(by: 1) })
            .id(prompt.id) // each page starts with its first option focused
            .offset(y: drag)
            .transition(.asymmetric(
                insertion: .move(edge: forward ? .bottom : .top),
                removal: .move(edge: forward ? .top : .bottom)))
            .simultaneousGesture(DragGesture(minimumDistance: 12)
                .onChanged { value in
                    // Follow the finger, with resistance past either end of the queue.
                    let atEnd = (value.translation.height < 0 && index == prompts.count - 1)
                        || (value.translation.height > 0 && index == 0)
                    drag = value.translation.height * (atEnd ? 0.15 : 0.5)
                }
                .onEnded { value in
                    let dy = value.predictedEndTranslation.height
                    withAnimation(.snappy) {
                        drag = 0
                        if dy < -30 { go(by: 1) } else if dy > 30 { go(by: -1) }
                    }
                })
            .onChange(of: prompts.map(\.id)) { _, ids in
                // When the question on screen closes, land on the one that took its place.
                if let selection, ids.contains(selection) { return }
                forward = true
                selection = ids.indices.contains(index) ? ids[index] : ids.last
            }
    }

    private func go(by step: Int) {
        let target = index + step
        guard prompts.indices.contains(target) else { return }
        forward = step > 0
        withAnimation(.snappy) { selection = prompts[target].id }
        WKInterfaceDevice.current().play(.click)
    }
}

/// One waiting question on the theme's question color, with glass on top: who asked and the
/// time left, the question, the options (the focused one in a glass pill; tap it to choose),
/// and, when more requests wait, the next one peeking up from the bottom. Tap the question to
/// read it in full.
struct PromptScreen: View {
    let prompt: Prompt
    /// This question's place in the queue, and the queue's length.
    let index: Int
    let count: Int
    /// The request after this one, shown as the peek card.
    let next: Prompt?
    let choose: (Option) -> Void
    let showNext: () -> Void

    @State private var crown = 0.0
    @State private var confirming: Option?
    @State private var readingFull = false
    @Environment(\.skyStyle) private var style

    var body: some View {
        let ink = style.ink
        VStack(spacing: 3) {
            header
            // The question sits right under the header; the body shows as many lines as fit (up to 3).
            Button { readingFull = true } label: {
                VStack(spacing: 2) {
                    Text(prompt.title)
                        .font(.system(size: 14, weight: .bold))
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .layoutPriority(1)
                    if let body = prompt.body {
                        Text(body)
                            .font(.system(size: 11))
                            .opacity(0.65)
                            .lineLimit(3)
                    }
                }
                .multilineTextAlignment(.center)
                .foregroundStyle(ink)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .accessibilityHint("Shows the whole question")

            // Whatever height is left goes to the options, as taller rows.
            OptionWheel(options: prompt.options, crown: $crown) { select($0) }
                .frame(maxHeight: .infinity)

            if let next {
                NextRequestPeek(next: next, position: index + 2, count: count, more: count - index > 2, action: showNext)
            }
        }
        // Full height (the clock is hidden, see `ClockHider`): the header starts near the top
        // edge and the peek card hugs the bottom.
        .padding(.top, 14)
        .padding(.bottom, next == nil ? 12 : 0)
        .ignoresSafeArea()
        .sheet(isPresented: $readingFull) { FullQuestion(prompt: prompt) }
        .sheet(isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
            ConfirmChoice(label: confirming?.label ?? "") {
                if let option = confirming { choose(option) }
                confirming = nil
            }
        }
    }

    private var header: some View {
        let ink = style.ink
        return HStack(spacing: 5) {
            AppIcon(app: prompt.app, size: 14, tint: ink)
            if prompt.risk == .high {
                Text("HIGH RISK")
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(.red))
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

/// The next request, peeking up from the bottom edge as a full-width glass card (with a
/// second card behind it when even more wait). Swipe up, or tap it, to go there.
private struct NextRequestPeek: View {
    let next: Prompt
    /// The next request's place in the queue (1-based) and the queue's length.
    let position: Int
    let count: Int
    let more: Bool
    let action: () -> Void
    @Environment(\.skyStyle) private var style

    private let shape = UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20, style: .continuous)

    var body: some View {
        let ink = style.ink
        Button(action: action) {
            HStack(spacing: 7) {
                AppIcon(app: next.app, size: 16, tint: ink)
                VStack(alignment: .leading, spacing: 0) {
                    Text("NEXT · \(position) OF \(count)").font(.system(size: 8, weight: .bold)).opacity(0.5)
                    Text(next.title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up").font(.system(size: 11, weight: .semibold)).opacity(0.6)
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 26)
            .padding(.top, 9)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity)
            .glassEffect(.clear.tint(style.sky.cardTint), in: shape)
        }
        .buttonStyle(.plain)
        .background(alignment: .top) {
            if more {
                shape.fill(.clear)
                    .glassEffect(.clear.tint(style.sky.cardTint.opacity(0.6)), in: shape)
                    .padding(.horizontal, 12)
                    .offset(y: -5)
                    .opacity(0.7)
            }
        }
        .accessibilityLabel("Next request: \(next.title)")
        .accessibilityHint("Swipe up to see it")
    }
}

/// Options stacked like the reference's radio list: the focused one large and bold in a glass
/// pill with a filled check, the others small and faded. The list is only as tall as its options
/// (up to `visibleRows`) and starts at the top: it scrolls only once the focus passes the second
/// row, always keeping one option visible above the focus. Rows stretch (within limits) to fill
/// the height they're given. The Digital Crown moves the focus one option per detent; tapping
/// another option focuses it, tapping the focused one chooses it. (Vertical swipes belong to the
/// request pager, so there is no drag here.)
struct OptionWheel: View {
    let options: [Option]
    @Binding var crown: Double
    let choose: (Option) -> Void

    @Environment(\.skyStyle) private var style
    /// Keeps the Digital Crown on the options rather than the request pager.
    @FocusState private var crownFocused: Bool
    private let visibleRows = 4
    /// Row height bounds; the actual height divides the available space among the visible rows.
    private let rowHeights = 28.0...40.0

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
                    .scaleEffect(1 - min(abs(distance), 2) * 0.08, anchor: .leading)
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
                    .accessibilityHint(index == focusedIndex ? "Chooses this option" : "")
            }
            if options.count > 1 { CrownIndicator(position: crown / Double(options.count - 1)) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .focusable()
        .focused($crownFocused)
        .focusEffectDisabled()
        // Clamped: a question without options must not hand the crown an inverted range (a trap).
        .digitalCrownRotation($crown, from: 0, through: Double(max(options.count - 1, 0)), by: 1,
                              sensitivity: .low, isContinuous: false, isHapticFeedbackEnabled: true)
        .digitalCrownAccessory(.hidden) // CrownIndicator replaces the system's indicator
        .onAppear { crownFocused = true }
        .sensoryFeedback(.selection, trigger: focusedIndex)
        .animation(.snappy, value: crown)
    }

    private func row(_ option: Option, focused: Bool, height: Double) -> some View {
        let ink = style.ink
        return HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(focused ? ink : .clear)
                    .strokeBorder(ink.opacity(focused ? 1 : 0.85), lineWidth: 2)
                if focused {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .black))
                        .foregroundStyle(style.sky.top.color)
                }
            }
            .frame(width: focused ? 20 : 13, height: focused ? 20 : 13)
            Text(option.label)
                .font(.system(size: focused ? 17 : 13, weight: focused ? .bold : .semibold))
                .foregroundStyle(ink.opacity(focused ? 1 : 0.85))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: focused ? min(height, 38) : height)
        .glassEffect(focused ? .clear.tint(.white.opacity(0.3)) : .identity, in: .capsule)
        .padding(.leading, focused ? 10 : 14)
        .padding(.trailing, 22) // room for the crown indicator
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: height)
        .contentShape(Rectangle())
    }
}

/// The slim glass track on the right edge that shows where the crown is in the list.
private struct CrownIndicator: View {
    let position: Double
    @Environment(\.skyStyle) private var style

    var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height * 0.8
            let top = proxy.size.height * 0.1
            ZStack {
                Capsule().fill(.white.opacity(0.3)).frame(width: 4, height: height)
                    .glassEffect(.clear, in: .capsule)
                Capsule().fill(style.ink).frame(width: 4, height: 16)
                    .offset(y: (position - 0.5) * (height - 16))
            }
            .position(x: proxy.size.width - 10, y: top + height / 2)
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

/// The second, deliberate tap for a high-risk choice: the option on a clear glass pill instead
/// of the system's solid red button. Closing it cancels.
private struct ConfirmChoice: View {
    let label: String
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        VStack(spacing: 14) {
            Text("Confirm “\(label)”?")
                .font(.system(size: 16, weight: .bold))
                .multilineTextAlignment(.center)
            Button(action: confirm) {
                Text(label)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .glassEffect(.clear.tint(.white.opacity(0.18)), in: shape)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } } }
    }
}
