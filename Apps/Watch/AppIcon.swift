import SwiftUI
import UIKit
import WatchClawKit

/// The icon of the Mac app a question or activity came from, or a Mac symbol when unknown.
struct AppIcon: View {
    let app: SourceApp?
    var size: CGFloat = 64
    /// Tint for the fallback symbol.
    var tint: Color = Theme.ink

    var body: some View {
        Group {
            if let data = app?.icon, let image = UIImage(data: data) {
                // macOS icons carry their own rounded shape and shadow.
                Image(uiImage: image).resizable().interpolation(.high)
            } else {
                Image(systemName: "laptopcomputer")
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.bold)
                    .foregroundStyle(tint)
                    .padding(size * 0.08)
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(app?.name ?? "Mac")
    }
}
