import SwiftUI
import UIKit
import OnAirKit

/// What happens on the Mac, grouped by priority on the sky. Swipe right to mark an item
/// important, left for not important; tapping one tells the Mac it was opened. The last feed
/// stays visible offline, with the time it arrived.
struct ActivityTab: View {
    let model: PhoneModel
    /// Switches to the Watch tab, where pairing starts.
    let showPairing: () -> Void
    @Environment(\.watchTheme) private var theme

    var body: some View {
        SkyScreen(theme: theme, state: model.isConnected ? .listening : .offline) {
            if !model.isPaired && model.items.isEmpty {
                unpaired
            } else {
                feed
            }
        }
    }

    private var feed: some View {
        List {
            row { header }
            if model.items.isEmpty {
                row {
                    Text("Nothing yet. OnAir will show what happens on your Mac.")
                        .font(.callout)
                        .glassCard()
                }
            }
            ForEach(Bucket.allCases, id: \.self) { bucket in
                let items = model.items.filter { $0.bucket == bucket }
                if !items.isEmpty {
                    Section {
                        ForEach(items) { item in
                            row {
                                Button { model.mark(item, .opened) } label: { FeedRow(item: item) }
                                    .buttonStyle(.plain)
                            }
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                Button { model.mark(item, .important) } label: {
                                    Label("Important", systemImage: "star.fill")
                                }
                                .tint(.orange)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button { model.mark(item, .notImportant) } label: {
                                    Label("Not important", systemImage: "hand.thumbsdown.fill")
                                }
                                .tint(.gray)
                            }
                        }
                    } header: {
                        Text(bucket.title)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.primary)
                            .opacity(0.8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .listRowSpacing(0)
        .refreshable { model.connect() }
    }

    /// "As of 3:41 PM", and whether the Mac is reachable right now.
    private var header: some View {
        HStack(spacing: 8) {
            if let asOf = model.asOf {
                Text("As of \(asOf, format: .dateTime.hour().minute())")
            }
            Spacer(minLength: 0)
            if !model.isConnected {
                Label("Offline", systemImage: "wifi.slash")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .cabinGlass(in: .capsule)
            }
        }
        .font(.footnote)
        .opacity(0.85)
        .padding(.top, 4)
    }

    private var unpaired: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "laptopcomputer.and.iphone").font(.system(size: 44))
            Text("See what happens on your Mac").font(.title2.bold())
            Text("Pair this iPhone with OnAir on your Mac to see its activity here.")
                .opacity(0.85)
            Button(action: showPairing) {
                Label("Pair with your Mac", systemImage: "qrcode.viewfinder")
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            Spacer()
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
    }

    /// A transparent list row with the screen's side margins.
    private func row<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
    }
}

private extension Bucket {
    var title: String {
        switch self {
        case .urgent: "URGENT"
        case .high: "HIGH"
        case .normal: "NORMAL"
        case .low: "LOW"
        }
    }
}

/// One feed item on a pane of glass: the app's icon, title, summary, the "why" chip and its age.
private struct FeedRow: View {
    let item: FeedItem
    @Environment(\.skyStyle) private var style

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            FeedAppIcon(app: item.app, size: 36, tint: style.ink)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(item.title).font(.headline).lineLimit(2)
                    Spacer(minLength: 4)
                    Text(item.date, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                        .font(.caption).opacity(0.7)
                        .lineLimit(1)
                }
                if !item.summary.isEmpty {
                    Text(item.summary).font(.subheadline).opacity(0.85).lineLimit(3)
                }
                if let why = item.why {
                    Text(why)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.white.opacity(0.18), in: .capsule)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .multilineTextAlignment(.leading)
        .padding(14)
        .contentShape(.rect)
        .cabinGlass(in: .rect(cornerRadius: 22))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Swipe right for important, left for not important")
    }
}

/// The icon of the Mac app an item came from, or the theme's Mac symbol when unknown.
struct FeedAppIcon: View {
    let app: SourceApp?
    var size: CGFloat = 36
    let tint: Color
    @Environment(\.watchTheme) private var theme

    var body: some View {
        Group {
            if theme.icons.showAppIcons, let data = app?.icon, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().interpolation(.high)
            } else {
                Image(systemName: theme.icons.mac.systemName)
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.semibold)
                    .foregroundStyle(tint)
                    .padding(size * 0.12)
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(app?.name ?? "Mac")
    }
}
