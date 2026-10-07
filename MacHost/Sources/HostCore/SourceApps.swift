import AppKit
import OnAirKit

/// Turns the app a local request came from into the name and small icon the watch shows.
@MainActor
public enum SourceApps {
    /// Icon size in pixels: the watch shows it at up to 72 pt on a 2× Retina screen, so 144 px
    /// stays sharp. Still small enough (a few KB of PNG) to ride along with each question.
    static let iconSide = 144

    private static var cache: [String: SourceApp] = [:]

    /// `bundleID` names the requester's app (the CLI sends `__CFBundleIdentifier` or `--app`).
    /// Returns nil when it's missing or no such app is installed.
    public static func resolve(bundleID: String?) -> SourceApp? {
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
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        return bitmap.representation(using: .png, properties: [:])
    }
}
