import Testing
@testable import OnAirKit

/// The phone ↔ watch keys are wire format across app versions: a rename would silently drop
/// queued transfers and stored context, so every value is pinned here.
struct CompanionTests {
    @Test func keysAreTheWireValues() {
        #expect(CompanionKey.pairURL == "pairURL")
        #expect(CompanionKey.received == "received")
        #expect(CompanionKey.theme == "theme")
        #expect(CompanionKey.themes == "themes")
        #expect(CompanionKey.themeID == "themeID")
        #expect(CompanionKey.reconnect == "reconnect")
        #expect(CompanionKey.unpair == "unpair")
        #expect(CompanionKey.snapshot == "snapshot")
    }
}
