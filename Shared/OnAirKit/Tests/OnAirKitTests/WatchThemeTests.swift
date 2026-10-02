import Foundation
import Testing
@testable import OnAirKit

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

    @Test func onlyTheFourWeatherThemesShipAndCloudyLeads() {
        #expect(WatchTheme.builtIns.map(\.id) == ["onair.cloudy", "onair.mid-night", "onair.thunder", "onair.rain"])
        #expect(WatchTheme.builtIns.allSatisfy { $0.weather != nil })
        #expect(WatchTheme.builtIns.first == .cloudy)
    }

    @Test(arguments: WatchTheme.archived)
    func archivedThemesStillValidateButAreNotOffered(theme: WatchTheme) throws {
        #expect(throws: Never.self) { try theme.validate() }
        #expect(!WatchTheme.builtIns.contains { $0.id == theme.id })
    }

    @Test func builtInIdsAreUnique() {
        #expect(Set(WatchTheme.builtIns.map(\.id)).count == WatchTheme.builtIns.count)
    }

    @Test func linkRoundTrips() throws {
        let link = WatchTheme.midnight.link
        #expect(link.absoluteString.hasPrefix("onair://theme?d="))
        #expect(try WatchTheme.load(#require(WatchTheme.data(fromLink: link))) == .midnight)
        #expect(WatchTheme.data(fromLink: URL(string: "onair://pair?d=abc")!) == nil)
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

    @Test func everyBuiltInScreenHasAThreeColorSky() {
        for theme in WatchTheme.builtIns {
            for state in SkyState.allCases {
                #expect(theme.screenColors(state).sky?.count == 3, "\(theme.name) \(state)")
            }
        }
    }

    @Test func skyComesFromTheThemeOrIsDerivedFromTheScreenColor() {
        let classic = WatchTheme.classic.sky(.listening)
        #expect(classic.top == "#1B4DBF" && classic.mid == "#3F86E0" && classic.horizon == "#A8D2F5")

        // A theme file without skies (every file made before them) still gets one: darker above, lighter below.
        var plain = WatchTheme.classic
        plain.colors.listening.sky = nil
        let derived = plain.sky(.listening)
        #expect(derived.mid == plain.colors.listening.background)
        #expect(derived.top.luminance < derived.mid.luminance && derived.mid.luminance < derived.horizon.luminance)
    }

    @Test func oldThemeFilesWithoutSkiesStillLoad() throws {
        var object = try json(.classic)
        var colors = try #require(object["colors"] as? [String: Any])
        for key in ["listening", "working", "sent", "notConnected", "question"] {
            var screen = try #require(colors[key] as? [String: Any])
            screen["sky"] = nil
            colors[key] = screen
        }
        object["colors"] = colors
        let theme = try WatchTheme.load(data(object))
        #expect(theme.colors.listening.sky == nil)
    }

    @Test func aSkyNeedsExactlyThreeColors() {
        var theme = WatchTheme.classic
        theme.colors.working.sky = ["#000000", "#111111"]
        #expect(throws: ThemeError.badSky(screen: "Working")) { try theme.validate() }
    }

    @Test func darkTextSkiesGetLightGlassAndOnlyOfflineHasStars() {
        #expect(WatchTheme.paper.sky(.listening).darkText)
        #expect(!WatchTheme.classic.sky(.listening).darkText)
        #expect(WatchTheme.classic.sky(.offline).scene == .stars)
        #expect(WatchTheme.classic.sky(.question).scene == .clouds)
    }

    @Test func unreadableTextOnACapIsRejected() {
        var theme = WatchTheme.classic
        theme.colors.question.cap = "#EEEEF4" // white text on a near-white cap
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

    @Test func weatherIsOptionalAndUnknownWeatherFallsBackToClouds() throws {
        // Every theme file made before weather has no "weather" key and stays still.
        let object = try json(.classic)
        #expect(object["weather"] == nil)
        #expect(try WatchTheme.load(data(object)).weather == nil)

        var stormy = try json(.thunder)
        #expect(stormy["weather"] as? String == "thunder")
        stormy["weather"] = "hail"
        #expect(try WatchTheme.load(data(stormy)).weather == .cloudy)
    }

    @Test func weatherReachesEveryScreenExceptNotConnected() {
        for theme in WatchTheme.builtIns where theme.weather != nil {
            for state in SkyState.allCases {
                let sky = theme.sky(state)
                #expect(sky.weather == (state == .offline ? nil : theme.weather), "\(theme.name) \(state)")
                #expect(sky.state == state)
            }
        }
        #expect(Set(WatchTheme.builtIns.compactMap(\.weather)) == Set(WatchTheme.Weather.allCases))
    }

    @Test func contrastMatchesWCAG() {
        #expect(abs(HexColor(hex: "#FFFFFF")!.contrast(with: "#000000") - 21) < 0.01)
        #expect(abs(HexColor(hex: "#777777")!.contrast(with: "#777777") - 1) < 0.01)
        #expect(HexColor(hex: "#fff") == nil && HexColor(hex: "#GGGGGG") == nil)
        #expect(HexColor(hex: "#ff8c1a")?.hex == "#FF8C1A")
    }
}
