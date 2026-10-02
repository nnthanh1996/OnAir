import AppKit
import OnAirKit
import SwiftUI

/// "Apple Watch wants to pair with this Mac", in Liquid Glass like the watch and iPhone apps:
/// a glass disc with the watch, who's asking, a warning, a countdown, and the choice.
/// It knows nothing about pairing itself, so it can be drawn (and previewed) on its own.
struct PairRequestView: View {
    /// The window's sky: the default theme's question sky.
    static let style = SkyStyle(theme: .cloudy, state: .question)

    let deviceName: String
    /// What the device says it is; names it in the prompt.
    var role: DeviceRole = .watch
    /// When the request is denied automatically; nil shows no countdown.
    let deadline: Date?
    /// How long the Mac waits in all, for the countdown bar.
    var timeout: TimeInterval = 60
    let decide: (Bool) -> Void

    var body: some View {
        VStack(spacing: 22) {
            disc

            VStack(spacing: 8) {
                Text(role == .phone ? "IPHONE PAIRING REQUEST" : "APPLE WATCH PAIRING REQUEST")
                    .font(.caption.weight(.semibold))
                    .tracking(1.4)
                    .foregroundStyle(Color(red: 1, green: 0.72, blue: 0.42))
                Text("Pair “\(deviceName)”?")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text(role == .phone
                     ? "This iPhone will see what happens on your Mac and can rate it. Only approve an iPhone you are pairing right now."
                     : "This watch will get your Mac's questions and can answer them. Only approve a watch you are pairing right now.")
                    .font(.callout)
                    .opacity(0.85)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let deadline {
                Countdown(deadline: deadline, timeout: timeout)
            }

            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 12) {
                    Button(role: .cancel) {
                        decide(false)
                    } label: {
                        Text("Deny").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)

                    Button {
                        decide(true)
                    } label: {
                        Text("Approve").fontWeight(.semibold).foregroundStyle(.white).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(.orange)
                    .keyboardShortcut(.defaultAction)
                }
                .controlSize(.large)
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 40)
        .padding(.bottom, 26)
        .frame(width: 380)
        .foregroundStyle(Self.style.ink)
        .environment(\.skyStyle, Self.style)
    }

    /// The watch in the airplane window, against the dusk sky.
    private var disc: some View {
        Porthole(width: 66) {
            Image(systemName: role == .phone ? "iphone" : "applewatch")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(.white)
                .shadow(color: .orange.opacity(0.7), radius: 8)
        }
        .accessibilityHidden(true)
    }
}

/// "Denied automatically in 42 s" on a glass pill, with a bar that drains as time runs out.
private struct Countdown: View {
    let deadline: Date
    let timeout: TimeInterval

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            let remaining = max(0, deadline.timeIntervalSince(context.date))
            VStack(spacing: 9) {
                Label("Denied automatically in \(Int(remaining.rounded(.up))) s", systemImage: "timer")
                    .font(.caption)
                    .opacity(0.85)
                    .monospacedDigit()
                Capsule()
                    .fill(.white.opacity(0.16))
                    .frame(height: 4)
                    .overlay(alignment: .leading) {
                        GeometryReader { proxy in
                            Capsule()
                                .fill(.orange.gradient)
                                .frame(width: proxy.size.width * min(1, remaining / timeout))
                        }
                    }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .cabinGlass(in: .rect(cornerRadius: 18))
        }
    }
}

/// The window around the design: a floating, clear panel whose content sits on Liquid Glass.
enum PairRequestPanel {
    @MainActor
    static func make<Content: View>(_ content: Content) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 420),
            // Non-activating: the panel can be the key window (so its glass and buttons look
            // alive and Return/Esc work) without OnAir having to become the active app.
            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        // The app usually isn't active when a watch asks (macOS won't let a background app
        // take focus), and panels hide while their app is inactive by default.
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // Only Close stays (it means Deny); Minimize and Zoom have no use on a question.
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true

        let hosting = NSHostingView(rootView: content)
        // The window is sized here once, from the design's own size. Left to itself the hosting
        // view keeps re-measuring against the glass's rounded corners and AppKit aborts on the
        // endless layout loop.
        let size = hosting.fittingSize
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        let glass = NSGlassEffectView()
        glass.cornerRadius = 30
        glass.tintColor = NSColor(PairRequestView.style.sky.glassTint)
        glass.contentView = hosting
        panel.contentView = glass
        panel.setContentSize(size)
        return panel
    }
}
