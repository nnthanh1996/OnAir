import Foundation

extension WatchTheme {
    /// The themes OnAir shipped with before the weather themes. They are no longer offered, but
    /// stay here so their definitions (and the skies they were tuned with) are not lost; a
    /// `.onairtheme` file made from one still loads as an ordinary custom theme.
    public static let archived: [WatchTheme] = [classic, midnight, mint, terminal, paper]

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
}
