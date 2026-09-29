import SwiftUI
import UniformTypeIdentifiers
import WatchClawKit

/// Choose, share, import and remove watchClaw themes, as a grid of little watches drawn in each
/// theme. The chosen one syncs to the watch. Long-press a card to share it (or remove an
/// installed one).
struct ThemesView: View {
    let library: ThemeLibrary
    @State private var importing = false
    @State private var problem: String?

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Your watch uses the selected theme.").foregroundStyle(.secondary)
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(library.all) { card($0) }
                        addCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .background(Backdrop(glow: library.selected.accent.opacity(0.8), center: UnitPoint(x: 0.85, y: 0.05)))
            .navigationTitle("Themes")
            .toolbar {
                Button("Import", systemImage: "square.and.arrow.down") { importing = true }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.watchClawTheme, .json]) { result in
                guard case .success(let url) = result else { return }
                install(from: url)
            }
            .alert("Couldn't install theme", isPresented: .constant(problem != nil)) {
                Button("OK") { problem = nil }
            } message: {
                Text(problem ?? "")
            }
        }
    }

    private func card(_ theme: WatchTheme) -> some View {
        let selected = theme.id == library.selectedID
        return Button { library.select(theme.id) } label: {
            VStack(spacing: 8) {
                MiniWatch(theme: theme)
                HStack(spacing: 6) {
                    Text(theme.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if selected {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.accent)
                    }
                }
                Text("\(theme.font.rawValue.capitalized) · \(theme.icons.mac.rawValue.capitalized)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .padding(.horizontal, 10)
            .glassEffect(selected ? .regular.tint(theme.accent.opacity(0.15)) : .regular, in: .rect(cornerRadius: 24))
            .overlay {
                if selected { RoundedRectangle(cornerRadius: 24).strokeBorder(theme.accent, lineWidth: 2) }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let file = try? library.exportFile(theme) {
                ShareLink(item: file) { Label("Share", systemImage: "square.and.arrow.up") }
            }
            if !library.isBuiltIn(theme) {
                Button("Remove", systemImage: "trash", role: .destructive) { library.delete(theme.id) }
            }
        }
        .accessibilityLabel(theme.name)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    /// Imports a theme file; themes also install by opening a .watchclawtheme from Files, AirDrop or Messages.
    private var addCard: some View {
        Button { importing = true } label: {
            VStack(spacing: 8) {
                Image(systemName: "plus.circle").font(.title2)
                Text("Add a theme").font(.subheadline.weight(.semibold))
                Text("Open a .watchclawtheme file").font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(.white.opacity(0.7))
            .frame(maxWidth: .infinity, minHeight: 160)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.25),
                                                                       style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
        }
        .buttonStyle(.plain)
    }

    private func install(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let theme = try library.install(Data(contentsOf: url))
            library.select(theme.id)
        } catch {
            problem = error.localizedDescription
        }
    }
}
