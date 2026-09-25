import SwiftUI
import UniformTypeIdentifiers
import WatchClawKit

/// Choose, share, import and remove watchClaw themes. The chosen one syncs to the watch.
struct ThemesView: View {
    let library: ThemeLibrary
    @State private var importing = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            List {
                Section("Built in") {
                    ForEach(WatchTheme.builtIns) { row($0) }
                }
                Section {
                    ForEach(library.installed) { row($0) }
                        .onDelete { offsets in
                            offsets.map { library.installed[$0].id }.forEach(library.delete)
                        }
                } header: {
                    Text("Installed")
                } footer: {
                    Text("Open a .watchclawtheme file from Files, AirDrop or Messages to install it. Share any theme with the share button.")
                }
            }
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

    private func row(_ theme: WatchTheme) -> some View {
        HStack(spacing: 14) {
            ThemePreview(theme: theme)
            VStack(alignment: .leading, spacing: 2) {
                Text(theme.name).font(.headline)
                Text("\(theme.font.rawValue.capitalized) type · \(theme.icons.mac.rawValue) icon")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if theme.id == library.selectedID {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.orange).font(.title3)
                    .accessibilityLabel("In use")
            }
            if let file = try? library.exportFile(theme) {
                ShareLink(item: file) { Image(systemName: "square.and.arrow.up") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Share \(theme.name)")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { library.select(theme.id) }
        .accessibilityAddTraits(theme.id == library.selectedID ? [.isButton, .isSelected] : .isButton)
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

/// A small picture of the watch's Listening screen in `theme`.
struct ThemePreview: View {
    let theme: WatchTheme

    var body: some View {
        let screen = theme.colors.listening
        RoundedRectangle(cornerRadius: 14)
            .fill(screen.background.color)
            .overlay {
                VStack(spacing: 3) {
                    Image(systemName: theme.icons.mac.systemName)
                        .font(.system(size: 16, weight: .bold))
                    Text("Listening")
                        .font(.system(size: 9, weight: .bold, design: theme.font.design))
                }
                .foregroundStyle(screen.foreground.color)
                .offset(y: -5)
            }
            .overlay(alignment: .bottom) {
                Ellipse().fill(screen.cap.color).frame(width: 80, height: 22).offset(y: 11)
            }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 2) {
                    ForEach(Array(theme.colors.activity.enumerated()), id: \.offset) { _, color in
                        Circle().fill(color.color).frame(width: 5, height: 5)
                    }
                }
                .padding(5)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .frame(width: 54, height: 64)
            .accessibilityHidden(true)
    }
}
