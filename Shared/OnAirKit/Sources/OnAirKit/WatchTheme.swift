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

    public init(id: String, name: String, colors: Palette, font: FontStyle = .default, icons: IconStyle = IconStyle()) {
        self.format = Self.formatVersion
        self.id = id
        self.name = name
        self.colors = colors
        self.font = font
        self.icons = icons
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
    /// Clear day: a blue sky while listening, a golden horizon while working, sunset for a
    /// question and a soft dawn once sent. The look the app ships with.
    public static let classic = WatchTheme(
        id: "onair.classic", name: "Classic",
        colors: Palette(
            listening: .init(background: "#1B4DBF", foreground: "#FFFFFF", cap: "#1B4DBF",
                             sky: ["#1B4DBF", "#3F86E0", "#A8D2F5"]),
            working: .init(background: "#2A3FA8", foreground: "#FFFFFF", cap: "#2A3FA8",
                           sky: ["#2A3FA8", "#7C97E8", "#FFD9A6"]),
            sent: .init(background: "#F0B4CB", foreground: "#4A2A5A", cap: "#FFE2C2",
                        sky: ["#6D8DE0", "#F0B4CB", "#FFE2C2"]),
            notConnected: .init(background: "#121A3C", foreground: "#FFFFFF", cap: "#121A3C",
                                sky: ["#060A1C", "#121A3C", "#2A3364"]),
            question: .init(background: "#3B3C8F", foreground: "#FFFFFF", cap: "#3B3C8F",
                            sky: ["#3B3C8F", "#D9668F", "#FFB067"]),
            activity: ["#FF8C1A", "#5775D6", "#805CF2"]
        )
    )

    /// Night flight: deep navy skies with a violet glow on the horizon, rounded type.
    public static let midnight = WatchTheme(
        id: "onair.midnight", name: "Midnight",
        colors: Palette(
            listening: .init(background: "#0B0D14", foreground: "#E8ECFF", cap: "#1E2336",
                             sky: ["#050816", "#0F1633", "#27356B"]),
            working: .init(background: "#10142A", foreground: "#E8ECFF", cap: "#232A4A",
                           sky: ["#080B24", "#1A2160", "#6A5BC8"]),
            sent: .init(background: "#1B1440", foreground: "#F1ECFF", cap: "#2C2360",
                        sky: ["#0E0B2E", "#2B1F6B", "#9B6BD6"]),
            notConnected: .init(background: "#0B0D14", foreground: "#9AA3C7", cap: "#1E2336",
                                sky: ["#04060E", "#0B0D14", "#1E2336"]),
            question: .init(background: "#151A33", foreground: "#F4F6FF", cap: "#2A3260",
                            sky: ["#0B1030", "#2A3270", "#7C86E8"]),
            activity: ["#6C8CFF", "#A26BFF", "#46D3FF"]
        ),
        font: .rounded, icons: IconStyle(mac: .display)
    )

    /// Tropical dawn: teal and mint skies with dark type.
    public static let mint = WatchTheme(
        id: "onair.mint", name: "Mint",
        colors: Palette(
            listening: .init(background: "#63CDB0", foreground: "#0E2A1F", cap: "#D7F7E8",
                             sky: ["#14806E", "#63CDB0", "#D7F7E8"]),
            working: .init(background: "#12463A", foreground: "#E6FFF5", cap: "#1D5E4E",
                           sky: ["#0B3D33", "#14806E", "#F2E6A0"]),
            sent: .init(background: "#0A7A5E", foreground: "#FFFFFF", cap: "#1C8F70",
                        sky: ["#0A5E4A", "#2FB58F", "#CFF5E4"]),
            notConnected: .init(background: "#1F2D29", foreground: "#CFE8DE", cap: "#2F403A",
                                sky: ["#0F1A17", "#1F2D29", "#34473F"]),
            question: .init(background: "#63CDB0", foreground: "#0E2A1F", cap: "#D7F7E8",
                            sky: ["#14806E", "#63CDB0", "#D7F7E8"]),
            activity: ["#3DDC97", "#F5D547", "#FFFFFF"]
        ),
        font: .rounded, icons: IconStyle(mac: .desktop)
    )

    /// Radar green: black skies lit green at the horizon, monospaced, a terminal symbol.
    public static let terminal = WatchTheme(
        id: "onair.terminal", name: "Terminal",
        colors: Palette(
            listening: .init(background: "#000000", foreground: "#33FF66", cap: "#0F2A16",
                             sky: ["#000000", "#03140A", "#0B4A1F"]),
            working: .init(background: "#000000", foreground: "#33FF66", cap: "#0F2A16",
                           sky: ["#000000", "#04200E", "#12692C"]),
            sent: .init(background: "#062B10", foreground: "#B8FFC9", cap: "#0E4420",
                        sky: ["#031A0B", "#0A4A1C", "#1FA044"]),
            notConnected: .init(background: "#000000", foreground: "#1F9E3F", cap: "#0F2A16",
                                sky: ["#000000", "#050A06", "#0F2A16"]),
            question: .init(background: "#0A0F0B", foreground: "#33FF66", cap: "#143A1E",
                            sky: ["#000000", "#062412", "#167A34"]),
            activity: ["#33FF66", "#1F9E3F"]
        ),
        font: .monospaced, icons: IconStyle(mac: .terminal, showAppIcons: false)
    )

    /// Cloud cover: pale, warm grey skies with black type, serif.
    public static let paper = WatchTheme(
        id: "onair.paper", name: "Paper",
        colors: Palette(
            listening: .init(background: "#F0EADC", foreground: "#1A1A1A", cap: "#FBF8F1",
                             sky: ["#D8CDBA", "#F0EADC", "#FBF8F1"]),
            working: .init(background: "#1A1A1A", foreground: "#F7F4EC", cap: "#3A3A3A",
                           sky: ["#1A1A1A", "#3A3A3A", "#8A8474"]),
            sent: .init(background: "#1A1A1A", foreground: "#F7F4EC", cap: "#3A3A3A",
                        sky: ["#1A1A1A", "#3A3A3A", "#8A8474"]),
            notConnected: .init(background: "#D9D4C7", foreground: "#1A1A1A", cap: "#EFEBDD",
                                sky: ["#BDB6A4", "#D9D4C7", "#EFEBDD"]),
            question: .init(background: "#F0EADC", foreground: "#1A1A1A", cap: "#FBF8F1",
                            sky: ["#D8CDBA", "#F0EADC", "#FBF8F1"]),
            activity: ["#1A1A1A", "#8A8474"]
        ),
        font: .serif, icons: IconStyle(mac: .laptop)
    )

    public static let builtIns: [WatchTheme] = [classic, midnight, mint, terminal, paper]
}
