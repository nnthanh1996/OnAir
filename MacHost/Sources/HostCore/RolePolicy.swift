import OnAirKit

/// The watch/phone role policy, in one place: which device may send which message to the Mac,
/// which role each Mac broadcast goes to, and which devices get push wake-ups.
/// Only the Mac enforces it, so it lives in HostCore rather than beside the wire types.
///
/// Every switch here is exhaustive with no `default:`, so a new `Message` case doesn't
/// compile until someone decides who may send it.
public enum RolePolicy {
    /// Who may send a message to the Mac once their session is authenticated.
    public enum Senders: Equatable, Sendable {
        /// Any authenticated device, without looking at its role.
        case anyDevice
        /// Only a device whose registered role is in the set (a key with no role is refused).
        case roles(Set<DeviceRole>)
        /// Not something a device sends on an authenticated session: answered `unexpected`.
        case nobody
    }

    /// The outcome of checking one inbound message against the sender's role.
    public enum Verdict: Equatable, Sendable {
        case allowed
        /// Refused with `wrong_role`.
        case wrongRole
        /// Refused with `unexpected`.
        case unexpected
    }

    /// The roles that receive push wake-ups ("a decision is waiting"). Pushes use the watch's
    /// APNs topic and prompts can only be answered on a watch.
    public static let pushRoles: Set<DeviceRole> = [.watch]

    public static func senders(of message: Message) -> Senders {
        switch message {
        case .sync, .unpair: .anyDevice
        case .choose: .roles([.watch])
        case .pushToken: .roles(pushRoles)
        case .feedback, .watchCodeRequest: .roles([.phone])
        case .ask, .confirm: .roles([.watch, .phone])
        // `register` only opens a session; after that it's out of place.
        case .register: .nobody
        // Mac → device.
        case .registered, .prompt, .promptClosed, .thinking, .answer, .activity, .result, .error,
             .feed, .watchCode: .nobody
        }
    }

    /// Whether a device with `role` (nil: not in the registry) may send `message`.
    public static func check(_ message: Message, from role: DeviceRole?) -> Verdict {
        switch senders(of: message) {
        case .anyDevice: .allowed
        case .roles(let allowed): role.map(allowed.contains) == true ? .allowed : .wrongRole
        case .nobody: .unexpected
        }
    }

    /// Which role a Mac broadcast goes to; nil for messages only ever sent to one session
    /// in reply to it.
    public static func audience(of message: Message) -> DeviceRole? {
        switch message {
        case .prompt, .promptClosed, .activity: .watch
        case .feed: .phone
        case .registered, .thinking, .answer, .result, .error, .watchCode: nil
        // Device → Mac.
        case .register, .ask, .confirm, .choose, .sync, .pushToken, .unpair, .feedback,
             .watchCodeRequest: nil
        }
    }

    /// Whether devices with `role` are woken by push.
    public static func receivesPush(_ role: DeviceRole) -> Bool { pushRoles.contains(role) }
}
