import Foundation
import HostCore

/// `onair setup-claude`: adds OnAir's hooks to Claude Code's user settings.
enum ClaudeSetup {
    /// `ONAIR_CLAUDE_SETTINGS` points the setup at another file (used to test it safely).
    static let settingsURL = ProcessInfo.processInfo.environment["ONAIR_CLAUDE_SETTINGS"].map { URL(filePath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude/settings.json")

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// The absolute path of this very executable, so the hooks work without `onair` on PATH. The
    /// kernel-reported path is right even when argv[0] is a bare `onair` found through PATH.
    static var executablePath: String {
        let env = ProcessInfo.processInfo.environment
        return Bundle.main.executableURL?.standardizedFileURL.path
            ?? ExecutableLocator.resolve(argv0: CommandLine.arguments[0], cwd: FileManager.default.currentDirectoryPath, path: env["PATH"])
            ?? URL(filePath: CommandLine.arguments[0], relativeTo: URL.currentDirectory()).standardizedFileURL.path
    }

    static var command: String { ExecutableLocator.hookCommand(executable: executablePath) }

    static func run(confirmed: Bool) throws {
        var settings: [String: Any] = [:]
        if let data = try? Data(contentsOf: settingsURL) {
            guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw Failure(description: "\(settingsURL.path) is not a JSON object; fix it first, nothing was changed")
            }
            settings = parsed
        }
        let (merged, added) = ClaudeSettingsMerge.adding(command: command, to: settings)
        guard !added.isEmpty else {
            print("Claude Code is already set up: the OnAir hooks are in \(settingsURL.path).")
            return
        }
        settings = merged

        print("This adds hooks to \(settingsURL.path):")
        for event in added { print("  \(event) → \(command)") }
        if !confirmed {
            print("Write them? [y/N] ", terminator: "")
            guard readLine()?.lowercased().hasPrefix("y") == true else { print("Nothing changed."); return }
        }
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        if FileManager.default.fileExists(atPath: settingsURL.path) {
            let backup = settingsURL.appendingPathExtension("onair-backup")
            try? FileManager.default.removeItem(at: backup)
            try FileManager.default.copyItem(at: settingsURL, to: backup)
            print("Backed up the old file to \(backup.path).")
        }
        try FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: settingsURL, options: .atomic)
        print("Done. New Claude Code sessions will report to OnAir.")
    }

    /// `claude mcp add --scope user onair -- <onair> mcp`, after showing it.
    static func registerMCP(confirmed: Bool) throws {
        let exe = executablePath
        let args = ["mcp", "add", "--scope", "user", "onair", "--", exe, "mcp"]
        print("This runs: claude \(args.joined(separator: " "))")
        if !confirmed {
            print("Run it? [y/N] ", terminator: "")
            guard readLine()?.lowercased().hasPrefix("y") == true else { print("Nothing changed."); return }
        }
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = ["claude"] + args
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure(description: "claude mcp add failed (is the claude CLI on your PATH?)") }
        print("Done. For watch approvals of every permission prompt, start Claude Code with:")
        print("  claude --permission-prompt-tool mcp__onair__approve")
    }
}
