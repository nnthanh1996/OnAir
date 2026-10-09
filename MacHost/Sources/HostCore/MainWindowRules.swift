import Foundation
import OnAirKit

/// The sections of the Mac main window's sidebar.
public enum MainWindowPane: String, CaseIterable, Identifiable, Sendable {
    case approvals, devices, activity, rules, preferences
    public var id: Self { self }

    public var title: String {
        switch self {
        case .approvals: "Approvals"
        case .devices: "Devices"
        case .activity: "Activity"
        case .rules: "Rules"
        case .preferences: "Preferences"
        }
    }

    public var symbol: String {
        switch self {
        case .approvals: "checkmark.seal"
        case .devices: "iphone.radiowaves.left.and.right"
        case .activity: "list.bullet.rectangle"
        case .rules: "point.3.connected.trianglepath.dotted"
        case .preferences: "gearshape"
        }
    }

    /// The key that, with ⌘, selects this pane: ⌘, opens Preferences, as in every Mac app.
    public var keyEquivalent: Character? { self == .preferences ? "," : nil }

    public static func forKeyEquivalent(_ key: Character) -> MainWindowPane? {
        allCases.first { $0.keyEquivalent == key }
    }
}

/// The sidebar's status chip: which kinds of device are connected right now.
public enum ConnectionSummary {
    /// `connected` is `SessionRouter.connected`; `role` looks a device up in the registry
    /// (devices it doesn't know are ignored).
    public static func chip(connected: [String: LinkKind], role: (String) -> DeviceRole?) -> String {
        let roles = Set(connected.keys.compactMap(role))
        switch (roles.contains(.phone), roles.contains(.watch)) {
        case (true, true): return "iPhone and Watch connected"
        case (true, false): return "iPhone connected"
        case (false, true): return "Watch connected"
        case (false, false): return "Nothing connected"
        }
    }

    /// The menu bar panel's status line, e.g. "1 watch connected" or "2 iPhones paired, none
    /// connected". `paired` is every paired device's role; `connected` and `role` as for `chip`.
    /// Watches, iPhones or a mix are named as such, so a lone iPhone is never called a watch.
    public static func menuLine(paired: [DeviceRole], connected: [String: LinkKind],
                                role: (String) -> DeviceRole?) -> String {
        let online = connected.keys.compactMap(role)
        switch (paired.count, online.count) {
        case (0, _): return "No device paired"
        case (1, 0): return "1 \(noun(paired, plural: false)) paired, not connected"
        case (let count, 0): return "\(count) \(noun(paired, plural: true)) paired, none connected"
        case (_, 1): return "1 \(noun(online, plural: false)) connected"
        case (_, let count): return "\(count) \(noun(online, plural: true)) connected"
        }
    }

    private static func noun(_ roles: [DeviceRole], plural: Bool) -> String {
        switch Set(roles) {
        case [.watch]: plural ? "watches" : "watch"
        case [.phone]: plural ? "iPhones" : "iPhone"
        default: plural ? "devices" : "device"
        }
    }

    /// When each device was last seen: a device's time moves to `now` whenever it connects,
    /// changes link or drops. Devices that stay as they were keep their time.
    public static func updatedLastSeen(_ lastSeen: [String: Date], before: [String: LinkKind],
                                       after: [String: LinkKind], now: Date) -> [String: Date] {
        var result = lastSeen
        for keyId in Set(before.keys).union(after.keys) where before[keyId] != after[keyId] {
            result[keyId] = now
        }
        return result
    }
}

/// Whether OnAir shows in the Dock. It's a menu-bar app (`LSUIElement`) that becomes a regular
/// app while its main window is open.
public enum WindowPolicyRules {
    public enum Activation: Equatable, Sendable { case regular, accessory }
    public enum AfterClose: Equatable, Sendable { case accessory, terminate }

    /// At launch, before any window: menu bar only when OnAir keeps running there. Otherwise
    /// nil, leaving it to the main window (presented at launch) to make the app regular.
    public static func atLaunch(keepInMenuBar: Bool) -> Activation? {
        keepInMenuBar ? .accessory : nil
    }

    /// While the main window is open the app has a Dock icon and a menu bar.
    public static let whileWindowOpen = Activation.regular

    /// Closing the main window returns to the menu bar, or quits when OnAir doesn't stay there.
    public static func afterClose(keepInMenuBar: Bool) -> AfterClose {
        keepInMenuBar ? .accessory : .terminate
    }
}

/// Whether the main window is open, from the window's own notifications. Several of them say
/// "shown" (it moved into a window, became key, became visible), so only the change from closed
/// to open counts, and closing counts once: the Dock icon flips once per open/close.
public struct MainWindowLifecycle: Equatable, Sendable {
    public enum Event: Equatable, Sendable {
        /// The window is on screen (or about to be).
        case shown
        /// The window is closing (`NSWindow.willCloseNotification`), not merely hidden.
        case closed
    }

    public private(set) var isOpen = false

    public init() {}

    /// Applies `event`; true when it changed whether the window is open.
    public mutating func handle(_ event: Event) -> Bool {
        let open = event == .shown
        guard open != isOpen else { return false }
        isOpen = open
        return true
    }
}
