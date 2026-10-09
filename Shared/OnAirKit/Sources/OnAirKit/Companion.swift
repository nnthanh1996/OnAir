import Foundation

/// Keys of the iPhone ↔ watch WatchConnectivity messages, user-info transfers and application
/// context. Both apps use these, so neither side can mistype one: WatchConnectivity just drops a
/// key nobody reads. The values are wire format across app versions (queued transfers and stored
/// context outlive an update), so they never change.
public enum CompanionKey {
    /// Phone → watch: a Mac's `onair://pair` link (String) for the watch to pair with.
    public static let pairURL = "pairURL"
    /// Watch → phone, in the reply to a live message: whether the watch took the link (Bool).
    public static let received = "received"
    /// Phone → watch application context: the chosen theme's file data.
    public static let theme = "theme"
    /// Phone → watch application context: every installed theme's file data ([Data]).
    public static let themes = "themes"
    /// Watch → phone: the id of a theme picked on the watch (String).
    public static let themeID = "themeID"
    /// Phone → watch: reconnect to the Mac now (Bool, true).
    public static let reconnect = "reconnect"
    /// Phone → watch: forget the Mac with this fingerprint (String).
    public static let unpair = "unpair"
    /// Watch → phone application context: the encoded `WatchSnapshot`.
    public static let snapshot = "snapshot"
}
