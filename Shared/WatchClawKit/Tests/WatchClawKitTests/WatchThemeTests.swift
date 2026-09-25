import Foundation
import Testing
@testable import WatchClawKit

struct WatchThemeTests {
    func json(_ theme: WatchTheme) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: theme.fileData()) as? [String: Any])
    }

    func data(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    @Test(arguments: WatchTheme.builtIns)
    func builtInThemesAreValidAndRoundTrip(theme: WatchTheme) throws {
        #expect(throws: Never.self) { try theme.validate() }
        #expect(try WatchTheme.load(theme.fileData()) == theme)
    }

    @Test func builtInIdsAreUnique() {
        #expect(Set(WatchTheme.builtIns.map(\.id)).count == WatchTheme.builtIns.count)
    }

    @Test func linkRoundTrips() throws {
        let link = WatchTheme.midnight.link
        #expect(link.absoluteString.hasPrefix("watchclaw://theme?d="))
        #expect(try WatchTheme.load(#require(WatchTheme.data(fromLink: link))) == .midnight)
        #expect(WatchTheme.data(fromLink: URL(string: "watchclaw://pair?d=abc")!) == nil)
    }

    @Test func unreadableTextOnABackgroundIsRejected() throws {
        var theme = WatchTheme.classic
        theme.id = "me.low"
        theme.colors.sent.foreground = "#7E5BEF" // almost the background itself
        #expect(throws: ThemeError.self) { try theme.validate() }
        do {
            try theme.validate()
        } catch {
            guard case .lowContrast(let screen, let ratio) = error else { Issue.record("wrong error \(error)"); return }
            #expect(screen == "Sent" && ratio < 3)
        }
    }

    @Test func unreadableTextOnACapIsRejected() {
        var theme = WatchTheme.classic
        theme.colors.question.cap = "#1F1F2A"
        #expect(throws: ThemeError.self) { try theme.validate() }
    }

    @Test(arguments: ["", "Has Space", "UPPER", "ok/slash", String(repeating: "a", count: 65)])
    func badIdsAreRejected(id: String) {
        var theme = WatchTheme.classic
        theme.id = id
        #expect(throws: ThemeError.badId) { try theme.validate() }
    }

    @Test func badNamesAndActivityColorsAreRejected() {
        var theme = WatchTheme.classic
        theme.name = "  "
        #expect(throws: ThemeError.badName) { try theme.validate() }
        theme = .classic
        theme.colors.activity = []
        #expect(throws: ThemeError.badActivityColors) { try theme.validate() }
    }

    @Test func malformedFilesAreExplained() throws {
        #expect(throws: ThemeError.unreadable("not valid JSON")) { try WatchTheme.load(Data("{nope".utf8)) }

        var object = try json(.classic)
        object.removeValue(forKey: "colors")
        #expect(throws: ThemeError.unreadable("missing “colors”")) { try WatchTheme.load(data(object)) }

        object = try json(.classic)
        var colors = object["colors"] as! [String: Any]
        var listening = colors["listening"] as! [String: Any]
        listening["background"] = "orange"
        colors["listening"] = listening
        object["colors"] = colors
        #expect(throws: ThemeError.self) { try WatchTheme.load(data(object)) }
    }

    @Test func newerFormatsAndHugeFilesAreRejected() throws {
        var object = try json(.classic)
        object["format"] = 2
        #expect(throws: ThemeError.newerFormat(2)) { try WatchTheme.load(data(object)) }
        #expect(throws: ThemeError.tooLarge) { try WatchTheme.load(Data(count: WatchTheme.maxFileSize + 1)) }
    }

    @Test func unknownFontAndIconValuesFallBack() throws {
        var object = try json(.classic)
        object["font"] = "comic"
        object["icons"] = ["mac": "hologram", "showAppIcons": true]
        let theme = try WatchTheme.load(data(object))
        #expect(theme.font == .default && theme.icons.mac == .laptop)
    }

    @Test func contrastMatchesWCAG() {
        #expect(abs(HexColor(hex: "#FFFFFF")!.contrast(with: "#000000") - 21) < 0.01)
        #expect(abs(HexColor(hex: "#777777")!.contrast(with: "#777777") - 1) < 0.01)
        #expect(HexColor(hex: "#fff") == nil && HexColor(hex: "#GGGGGG") == nil)
        #expect(HexColor(hex: "#ff8c1a")?.hex == "#FF8C1A")
    }
}
