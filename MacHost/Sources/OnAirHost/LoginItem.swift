import ServiceManagement

/// Whether OnAir opens when the user logs in, through macOS's login items.
enum LoginItem {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// Throws when macOS refuses (for example an unsigned build); callers show the error.
    static func set(_ on: Bool) throws {
        if on {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
