import SwiftUI
import UniformTypeIdentifiers
import OnAirKit

/// Choose, share, import and remove OnAir themes. Each theme is a little airplane window on its
/// own sky (its time of day). The chosen one syncs to the watch. Long-press a card to share it
/// (or remove an installed one).
struct ThemesView: View {
    let library: ThemeLibrary
    @State private var importing = false
    @State private var problem: String?

    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        SkyScreen(theme: library.selected, state: .listening) {
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 6) {
                        Text("Themes").font(.largeTitle.bold())
                        Text("Pick the sky your watch flies through.").opacity(0.85)
                    }
                    .multilineTextAlignment(.center)
                    .padding(.top, 28)

                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(library.all) { card($0) }
                        addCard
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 28)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.onAirTheme, .json]) { result in
            guard case .success(let url) = result else { return }
            install(from: url)
        }
        .alert("Couldn't install theme", isPresented: .constant(problem != nil)) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
    }

    private func card(_ theme: WatchTheme) -> some View {
        let selected = theme.id == library.selectedID
        let preview = SkyStyle(theme: theme, state: .listening)
        return Button { library.select(theme.id) } label: {
            VStack(spacing: 12) {
                Porthole(width: 60) {
                    Image(systemName: theme.icons.mac.systemName)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(preview.ink)
                }
                .environment(\.skyStyle, preview) // the window shows the theme's own sky
                // Only the chosen window moves: a grid of live skies under glass costs a frame budget.
                .environment(\.weatherPaused, !selected)
                VStack(spacing: 3) {
                    HStack(spacing: 6) {
                        Text(theme.name).font(.headline).lineLimit(1)
                        if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.accent) }
                    }
                    Text("\(theme.font.rawValue.capitalized) · \(theme.icons.mac.rawValue.capitalized)")
                        .font(.caption).opacity(0.8).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .padding(.horizontal, 10)
            .cabinGlass(in: .rect(cornerRadius: 28))
            .overlay {
                if selected { RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(.white.opacity(0.95), lineWidth: 2) }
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

    /// Imports a theme file; themes also install by opening a .onairtheme from Files, AirDrop or Messages.
    private var addCard: some View {
        Button { importing = true } label: {
            // Laid out like a theme card (an empty window, then two lines), so the row lines up.
            VStack(spacing: 12) {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(width: 60, height: 80) // Porthole(width: 60)
                    .overlay(Capsule().strokeBorder(.white.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                VStack(spacing: 3) {
                    Text("Add a theme").font(.headline).lineLimit(1)
                    Text("Open an .onairtheme file").font(.caption).opacity(0.8)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .padding(.horizontal, 10)
            .background(RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(.white.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
            .inkShade() // no glass behind it, and it often sits on the pale cloud bank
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
