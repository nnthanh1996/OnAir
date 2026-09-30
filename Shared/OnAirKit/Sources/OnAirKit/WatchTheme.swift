import Foundation

/// A OnAir look: colors for each watch screen, a font style and an icon style.
///
/// Themes are shareable `.onairtheme` files (JSON). Because they come from anywhere,
/// `WatchTheme.load` validates every one: size, names, colors, and a minimum contrast for
/// each text-on-background pair, so no theme can make the watch unreadable.
public struct WatchTheme: Codable, Sendable, Equatable, Identifiable {
    /// File format version this build reads.
    public static let formatVersion = 1

    public var format: Int
    /// Stable id, e.g. "onair.classic" or "me.sunset". Installing a theme with the same id updates it.
    public var id: String
    public var name: String
    public var colors: Palette
    public var font: FontStyle
    public var icons: IconStyle
    /// Weather that moves across the sky on every screen but "not connected"; nil is a still sky.
    public var weather: Weather?

    public init(id: String, name: String, colors: Palette, font: FontStyle = .default, icons: IconStyle = IconStyle(),
                weather: Weather? = nil) {
        self.format = Self.formatVersion
        self.id = id
        self.name = name
        self.colors = colors
        self.font = font
        self.icons = icons
        self.weather = weather
    }

    /// The weather a theme animates in its sky. The colors still come from the theme's skies.
    public enum Weather: String, Codable, Sendable, CaseIterable {
        /// Drifting clouds and a sun that rises and sets from the corners.
        case cloudy
        /// Twinkling stars, a moon in the corner, shooting stars.
        case night
        /// A storm cloud lit from inside, and lightning.
        case thunder
        /// Rain in three depths, ripples, and drops that slide down the window.
        case rain

        /// Unknown values (from a newer theme format) fall back to clouds.
        public init(from decoder: Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .cloudy
        }
    }

    /// Colors for one screen: its background, the text and marks on it, and its bottom cap.
    /// `sky` is the screen's backdrop as three colors from the top of the sky down to the
    /// horizon; without it the sky is derived from `background`.
    public struct ScreenColors: Codable, Sendable, Equatable {
        public var background: HexColor
        public var foreground: HexColor
        public var cap: HexColor
        public var sky: [HexColor]?

        public init(background: HexColor, foreground: HexColor, cap: HexColor, sky: [HexColor]? = nil) {
            self.background = background
            self.foreground = foreground
            self.cap = cap
            self.sky = sky
        }
    }

    public struct Palette: Codable, Sendable, Equatable {
        /// Connected, nothing going on.
        public var listening: ScreenColors
        /// An agent on the Mac is busy.
        public var working: ScreenColors
        /// A choice was just sent.
        public var sent: ScreenColors
        /// Not paired, pairing, or not connected.
        public var notConnected: ScreenColors
        /// A question waiting for an answer.
        public var question: ScreenColors
        /// The travelling lights on the Working screen, in turn (1–4 colors).
        public var activity: [HexColor]

        public init(listening: ScreenColors, working: ScreenColors, sent: ScreenColors,
                    notConnected: ScreenColors, question: ScreenColors, activity: [HexColor]) {
            self.listening = listening
            self.working = working
            self.sent = sent
            self.notConnected = notConnected
            self.question = question
            self.activity = activity
        }
    }

    public enum FontStyle: String, Codable, Sendable, CaseIterable {
        case `default`, rounded, monospaced, serif

        /// Unknown values (from a newer theme format) fall back to the default look.
        public init(from decoder: Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .default
        }
    }

    public struct IconStyle: Codable, Sendable, Equatable {
        public enum MacSymbol: String, Codable, Sendable, CaseIterable {
            case laptop, desktop, display, terminal, sparkles

            public init(from decoder: Decoder) throws {
                self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .laptop
            }

            /// SF Symbol shown for the Mac when no app icon applies.
            public var systemName: String {
                switch self {
                case .laptop: "laptopcomputer"
                case .desktop: "desktopcomputer"
                case .display: "display"
                case .terminal: "apple.terminal"
                case .sparkles: "sparkles"
                }
            }
        }

        public var mac: MacSymbol
        /// Show the icon of the Mac app that asked (Claude, Terminal, …) instead of `mac`.
        public var showAppIcons: Bool

        public init(mac: MacSymbol = .laptop, showAppIcons: Bool = true) {
            self.mac = mac
            self.showAppIcons = showAppIcons
        }
    }
}

/// "#RRGGBB" color, as stored in theme files.
public struct HexColor: Codable, Sendable, Equatable, ExpressibleByStringLiteral {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init?(hex text: String) {
        let hex = text.hasPrefix("#") ? String(text.dropFirst()) : text
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        red = Double((value >> 16) & 0xFF) / 255
        green = Double((value >> 8) & 0xFF) / 255
        blue = Double(value & 0xFF) / 255
    }

    public init(stringLiteral value: String) {
        self = HexColor(hex: value)!
    }

    public init(red: Double, green: Double, blue: Double) {
        self.red = min(1, max(0, red))
        self.green = min(1, max(0, green))
        self.blue = min(1, max(0, blue))
    }

    /// This color moved `amount` (0…1) of the way toward `other`.
    public func mixed(with other: HexColor, by amount: Double) -> HexColor {
        HexColor(red: red + (other.red - red) * amount,
                 green: green + (other.green - green) * amount,
                 blue: blue + (other.blue - blue) * amount)
    }

    public func lightened(_ amount: Double) -> HexColor { mixed(with: "#FFFFFF", by: amount) }
    public func darkened(_ amount: Double) -> HexColor { mixed(with: "#000000", by: amount) }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let color = HexColor(hex: text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "“\(text)” isn't a #RRGGBB color"))
        }
        self = color
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(hex)
    }

    public var hex: String {
        String(format: "#%02X%02X%02X", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }

    /// WCAG relative luminance.
    var luminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG contrast ratio, 1…21.
    public func contrast(with other: HexColor) -> Double {
        let (light, dark) = luminance > other.luminance ? (luminance, other.luminance) : (other.luminance, luminance)
        return (light + 0.05) / (dark + 0.05)
    }
}

public enum ThemeError: LocalizedError, Equatable {
    case tooLarge
    case unreadable(String)
    case newerFormat(Int)
    case badId
    case badName
    case badActivityColors
    case badSky(screen: String)
    case lowContrast(screen: String, ratio: Double)
    case reservedId

    public var errorDescription: String? {
        switch self {
        case .tooLarge: "That theme file is too large"
        case .unreadable(let detail): "That isn't a OnAir theme (\(detail))"
        case .newerFormat(let version): "This theme needs a newer OnAir (format \(version))"
        case .badId: "The theme's id must be 1–64 characters of a–z, 0–9, “.” and “-”"
        case .badName: "The theme's name must be 1–40 characters"
        case .badActivityColors: "A theme needs 1–4 activity colors"
        case .badSky(let screen): "The sky on the \(screen) screen needs exactly 3 colors"
        case .lowContrast(let screen, let ratio):
            "Text on the \(screen) screen would be hard to read (contrast \(String(format: "%.1f", ratio)):1, needs 3:1)"
        case .reservedId: "That id belongs to a built-in theme"
        }
    }
}

extension WatchTheme {
    public static let maxFileSize = 16 * 1024
    /// WCAG's minimum for large/bold text and UI marks, which is what the watch screens show.
    public static let minimumContrast = 3.0

    /// Decodes and validates an untrusted theme file.
    public static func load(_ data: Data) throws(ThemeError) -> WatchTheme {
        guard data.count <= maxFileSize else { throw .tooLarge }
        let theme: WatchTheme
        do {
            theme = try JSONDecoder().decode(WatchTheme.self, from: data)
        } catch {
            throw .unreadable(Self.describe(error))
        }
        try theme.validate()
        return theme
    }

    public func validate() throws(ThemeError) {
        guard format <= Self.formatVersion else { throw .newerFormat(format) }
        let idCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
        guard (1...64).contains(id.count), id.unicodeScalars.allSatisfy(idCharacters.contains) else { throw .badId }
        guard (1...40).contains(name.trimmingCharacters(in: .whitespacesAndNewlines).count) else { throw .badName }
        guard (1...4).contains(colors.activity.count) else { throw .badActivityColors }
        let screens: [(String, ScreenColors)] = [
            ("Listening", colors.listening), ("Working", colors.working), ("Sent", colors.sent),
            ("Not connected", colors.notConnected), ("question", colors.question),
        ]
        for (name, screen) in screens {
            if let sky = screen.sky, sky.count != 3 { throw .badSky(screen: name) }
            for surface in [screen.background, screen.cap] {
                let ratio = screen.foreground.contrast(with: surface)
                guard ratio >= Self.minimumContrast else { throw .lowContrast(screen: name, ratio: ratio) }
            }
        }
    }

    /// Pretty JSON, as written to `.onairtheme` files.
    public func fileData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// `onair://theme?d=<base64url JSON>`, for sharing a theme as a link.
    public var link: URL {
        var components = URLComponents()
        components.scheme = PairingInfo.scheme
        components.host = "theme"
        components.queryItems = [URLQueryItem(name: "d", value: (try? JSONEncoder().encode(self))?.base64URL)]
        return components.url!
    }

    /// The theme data inside a `onair://theme` link (still to be validated with `load`).
    public static func data(fromLink url: URL) -> Data? {
        guard url.scheme == PairingInfo.scheme, url.host == "theme",
              let d = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "d" })?.value
        else { return nil }
        return Data(base64URL: d)
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case DecodingError.keyNotFound(let key, _): "missing “\(key.stringValue)”"
        case DecodingError.dataCorrupted(let context):
            context.underlyingError != nil ? "not valid JSON" : context.debugDescription
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context):
            "wrong value at “\(context.codingPath.map(\.stringValue).joined(separator: "."))”"
        default: "not valid JSON"
        }
    }
}

// MARK: - Built-in themes

extension WatchTheme {
    /// Overcast: grey-blue skies with slow clouds, and a sun that rises and sets in the corners.
    public static let cloudy = WatchTheme(
        id: "onair.cloudy", name: "Cloudy",
        colors: Palette(
            listening: .init(background: "#5F7189", foreground: "#FFFFFF", cap: "#56687F",
                             sky: ["#5F7189", "#8FA0B5", "#D5DCE6"]),
            working: .init(background: "#56687F", foreground: "#FFFFFF", cap: "#4A5B71",
                           sky: ["#56687F", "#8497AD", "#CDD6E2"]),
            sent: .init(background: "#B4C3D6", foreground: "#1F2A3A", cap: "#EEF2F7",
                        sky: ["#7E93AE", "#B4C3D6", "#EEF2F7"]),
            notConnected: .init(background: "#45505E", foreground: "#FFFFFF", cap: "#45505E",
                                sky: ["#45505E", "#6A7684", "#9A8C92"]),
            question: .init(background: "#5F7189", foreground: "#FFFFFF", cap: "#56687F",
                            sky: ["#5F7189", "#8FA0B5", "#D5DCE6"]),
            activity: ["#BCD0EA", "#FFFFFF", "#8FA0B5"]
        ),
        font: .rounded, icons: IconStyle(mac: .laptop), weather: .cloudy
    )

    /// Deep navy with stars, a moon in the corner and now and then a shooting star, serif type.
    public static let midNight = WatchTheme(
        id: "onair.mid-night", name: "Mid night",
        colors: Palette(
            listening: .init(background: "#0E1B47", foreground: "#E8ECFF", cap: "#0E1B47",
                             sky: ["#050A1F", "#0E1B47", "#24397A"]),
            working: .init(background: "#0C1840", foreground: "#E8ECFF", cap: "#0C1840",
                           sky: ["#040818", "#0C1840", "#213676"]),
            sent: .init(background: "#213A80", foreground: "#FFFFFF", cap: "#213A80",
                        sky: ["#0A1236", "#213A80", "#6C7FB8"]),
            notConnected: .init(background: "#1A2033", foreground: "#9AA3C7", cap: "#1A2033",
                                sky: ["#0A0C16", "#1A2033", "#33293A"]),
            question: .init(background: "#0E1B47", foreground: "#F4F6FF", cap: "#0E1B47",
                            sky: ["#050A1F", "#0E1B47", "#2A4188"]),
            activity: ["#AFC3FF", "#6C8CFF", "#FFFFFF"]
        ),
        font: .serif, icons: IconStyle(mac: .display), weather: .night
    )

    /// A storm cell over violet skies: it glows from inside, then lightning, yellow accents.
    public static let thunder = WatchTheme(
        id: "onair.thunder", name: "Thunder",
        colors: Palette(
            listening: .init(background: "#33264F", foreground: "#FFFFFF", cap: "#33264F",
                             sky: ["#1A1230", "#33264F", "#54447A"]),
            working: .init(background: "#5B4A8C", foreground: "#FFFFFF", cap: "#5B4A8C",
                           sky: ["#2A1E48", "#5B4A8C", "#9A88CC"]),
            sent: .init(background: "#4A3A78", foreground: "#FFFFFF", cap: "#4A3A78",
                        sky: ["#4A3A78", "#8A78B8", "#E4C4C4"]),
            notConnected: .init(background: "#2A2432", foreground: "#FFFFFF", cap: "#2A2432",
                                sky: ["#141018", "#2A2432", "#43303A"]),
            question: .init(background: "#33264F", foreground: "#FFFFFF", cap: "#33264F",
                            sky: ["#1A1230", "#33264F", "#54447A"]),
            activity: ["#FFD84A", "#B49BFF", "#FFFFFF"]
        ),
        font: .default, icons: IconStyle(mac: .terminal), weather: .thunder
    )

    /// Blue-grey rain with ripples and drops sliding down the window, teal accents.
    public static let rain = WatchTheme(
        id: "onair.rain", name: "Raining",
        colors: Palette(
            listening: .init(background: "#456378", foreground: "#FFFFFF", cap: "#22384A",
                             sky: ["#22384A", "#456378", "#8FAAB8"]),
            working: .init(background: "#3A566A", foreground: "#FFFFFF", cap: "#1C2E3E",
                           sky: ["#1C2E3E", "#3A566A", "#7E9AAA"]),
            sent: .init(background: "#4A6A80", foreground: "#FFFFFF", cap: "#4A6A80",
                        sky: ["#4A6A80", "#88AABA", "#E2EEEC"]),
            notConnected: .init(background: "#2C404E", foreground: "#FFFFFF", cap: "#2C404E",
                                sky: ["#141F28", "#2C404E", "#4E3F48"]),
            question: .init(background: "#456378", foreground: "#FFFFFF", cap: "#22384A",
                            sky: ["#22384A", "#456378", "#8FAAB8"]),
            activity: ["#4FD1C5", "#FFFFFF", "#88AABA"]
        ),
        font: .rounded, icons: IconStyle(mac: .laptop), weather: .rain
    )

    /// The themes OnAir ships with: the four weather themes. Cloudy is the default.
    public static let builtIns: [WatchTheme] = [cloudy, midNight, thunder, rain]
}
