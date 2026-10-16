import Foundation
import OnAirFlow
import OnAirKit

/// What the Mac and the watch are doing right now, read once per decision. Nil = unknown.
public struct FlowPresence: Equatable, Sendable {
    public var mac: MacPresence?
    public var watchConnected: Bool?

    public init(mac: MacPresence? = nil, watchConnected: Bool? = nil) {
        self.mac = mac; self.watchConnected = watchConnected
    }

    /// True when at least one paired watch has a live session. Phones don't count.
    public static func watchOnline(devices: [Device], isConnected: (String) -> Bool) -> Bool {
        devices.contains { $0.role == .watch && isConnected($0.keyId) }
    }
}
