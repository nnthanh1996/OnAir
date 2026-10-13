import AppKit
import HostCore
import OnAirKit
import SwiftUI

/// The ranked feed the iPhone gets, grouped by bucket, with why each item ranks where it does.
struct ActivityView: View {
    let host: Host

    var body: some View {
        let feed = host.feed
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if feed.readerProblem == .noAccess {
                    GlassCard(padding: 12, radius: 28) {
                        HStack(spacing: 12) {
                            Image(systemName: "lock.shield.fill").font(.title2).foregroundStyle(.orange)
                            Text("OnAir needs Full Disk Access to read notifications")
                                .font(.system(.body, design: .rounded, weight: .medium))
                            Spacer()
                            Button("Open Settings…") {
                                Task { await host.permissions.request(.fullDiskAccess) }
                            }
                            .buttonStyle(.glass)
                        }
                    }
                } else if feed.readerProblem != nil {
                    Label("Can't read notifications right now; OnAir keeps trying.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Label(feed.modelStatus, systemImage: "sparkles")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if feed.items.isEmpty {
                    EmptyGlass(title: "No activity yet", symbol: "cloud",
                               message: "Notifications, approvals and agent activity show here, ranked.")
                        .frame(minHeight: 280)
                }
                ForEach(Bucket.allCases, id: \.self) { bucket in
                    let items = feed.items.filter { $0.bucket == bucket }
                    if !items.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionTitle(bucket.title)
                            ForEach(items) { FeedRow(item: $0) }
                        }
                    }
                }
            }
            .padding(20)
        }
    }
}

private extension Bucket {
    var title: String {
        switch self {
        case .urgent: "Urgent"
        case .high: "High"
        case .normal: "Normal"
        case .low: "Low"
        }
    }
}

private struct FeedRow: View {
    let item: FeedItem

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            icon.frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(item.title).bold().lineLimit(1)
                    Spacer()
                    Text(item.date, style: .relative).font(.caption).foregroundStyle(.secondary)
                }
                if !item.summary.isEmpty { Text(item.summary).font(.callout).lineLimit(2) }
                HStack(spacing: 6) {
                    if let app = item.app { Text(app.name).font(.caption).foregroundStyle(.secondary) }
                    if let why = item.why {
                        Text(why)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.orange.opacity(0.18), in: .capsule)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .skyGlass(in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var icon: some View {
        if let data = item.app?.icon, let image = NSImage(data: data) {
            Image(nsImage: image).resizable().interpolation(.high)
        } else {
            Image(systemName: "app.badge").font(.title3).foregroundStyle(.secondary)
        }
    }
}
