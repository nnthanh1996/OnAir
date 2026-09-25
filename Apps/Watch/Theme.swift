import SwiftUI

/// Flat, bold, full-bleed color screens (after the KakaoBank watch style, in orange).
enum Theme {
    static let orange = Color(red: 1, green: 0.55, blue: 0.1)
    /// Pale orange for the bottom cap on orange screens.
    static let orangeCap = Color(red: 1, green: 0.8, blue: 0.58)
    static let navy = Color(red: 0.2, green: 0.23, blue: 0.34)
    static let navyCap = Color(red: 0.3, green: 0.34, blue: 0.47)
    static let blue = Color(red: 0.34, green: 0.46, blue: 0.84)
    static let purple = Color(red: 0.5, green: 0.36, blue: 0.95)
    static let ink = Color(red: 0.12, green: 0.12, blue: 0.16)
}

/// What the screen expresses. See `WatchModel.mood` for when each applies.
enum Mood: Hashable {
    /// Not connected: navy, still.
    case dormant
    /// Connected, nothing going on: orange.
    case idle
    /// An agent on the Mac is busy: navy with animated color dots.
    case working
    /// A choice was just sent: purple with a check.
    case chosen

    var background: Color {
        switch self {
        case .dormant, .working: Theme.navy
        case .idle: Theme.orange
        case .chosen: Theme.purple
        }
    }

    /// Text and marks drawn on `background`.
    var foreground: Color { self == .idle ? Theme.ink : .white }
}

/// The curved button that closes the bottom of the screen, as in the reference's "확인" cap.
struct CapButton: View {
    let title: String
    var fill: Color = .white
    var foreground: Color = Theme.ink
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(foreground)
                .frame(maxWidth: .infinity)
                .capBackground(fill)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension View {
    /// Pads the view into a bottom cap: a wide ellipse whose top arc follows the screen's curve.
    func capBackground(_ fill: Color) -> some View {
        padding(.top, 6)
            .padding(.bottom, 8)
            .background {
                GeometryReader { proxy in
                    Ellipse()
                        .fill(fill)
                        .frame(width: proxy.size.width * 1.6, height: proxy.size.height * 2.6)
                        .position(x: proxy.size.width / 2, y: proxy.size.height * 1.3)
                }
            }
    }
}
