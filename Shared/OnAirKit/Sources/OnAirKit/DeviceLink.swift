import Foundation

public enum LinkKind: String, Sendable {
    case wifi = "Wi‑Fi"
    case bluetooth = "Bluetooth"
}

/// A device's connection to the Mac, whatever carries it. Both links move the same signed
/// Frames, so everything above this layer is transport-agnostic.
///
/// `close()` must fail any in-flight `connect`/`send`/`receive`; callers rely on that to
/// enforce timeouts.
public protocol DeviceLink: AnyObject, Sendable {
    var kind: LinkKind { get }
    func send(_ frame: Frame) async throws
    func receive() async throws -> Frame
    func close()
    /// Keep-alive round trip on links that need one (Wi‑Fi); a no-op elsewhere. Declared here,
    /// not only in the extension, so calls through `any DeviceLink` reach `WiFiLink.ping()`.
    func ping() async throws
}

extension DeviceLink {
    public func ping() async throws {}
}

extension WiFiLink: DeviceLink {
    public var kind: LinkKind { .wifi }
}
