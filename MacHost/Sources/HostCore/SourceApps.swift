import AppKit
import WatchClawKit

/// Turns the app a local request came from into the name and small icon the watch shows.
@MainActor
enum SourceApps {
    /// Watch-side icon size, in pixels. Small enough to ride along in every frame.
    static let iconSide = 64

    private static var cache: [String: SourceApp] = [:]

    /// `bundleID` names the requester's app (the CLI sends `__CFBundleIdentifier` or `--app`).
    /// Returns nil when it's missing or no such app is installed.
    static func resolve(bundleID: String?) -> SourceApp? {
        guard let bundleID, (1...255).contains(bundleID.count) else { return nil }
        if let cached = cache[bundleID] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let info = Bundle(url: url)?.infoDictionary
        let name = info?["CFBundleDisplayName"] as? String ?? info?["CFBundleName"] as? String
            ?? url.deletingPathExtension().lastPathComponent
        let app = SourceApp(name: name, icon: png(NSWorkspace.shared.icon(forFile: url.path), side: iconSide))
        cache[bundleID] = app
        return app
    }

    static func png(_ image: NSImage, side: Int) -> Data? {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        return bitmap.representation(using: .png, properties: [:])
    }
}
