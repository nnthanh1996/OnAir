import Foundation

/// `onair setup-claude`: adds OnAir's hooks to Claude Code's user settings.
enum ClaudeSetup {
    static let events = ["UserPromptSubmit", "Stop", "Notification"]
    /// `ONAIR_CLAUDE_SETTINGS` points the setup at another file (used to test it safely).
    static let settingsURL = ProcessInfo.processInfo.environment["ONAIR_CLAUDE_SETTINGS"].map { URL(filePath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude/settings.json")

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// The hook command: this very executable, so it works without `onair` being on PATH.
    static var command: String {
        let path = URL(filePath: CommandLine.arguments[0], relativeTo: URL.currentDirectory()).standardizedFileURL.path
        return "\"\(path)\" claude-hook"
    }

    static func run(confirmed: Bool) throws {
        var settings: [String: Any] = [:]
        if let data = try? Data(contentsOf: settingsURL) {
            guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw Failure(description: "\(settingsURL.path) is not a JSON object; fix it first, nothing was changed")
            }
            settings = parsed
        }
        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        var added: [String] = []
        for event in events {
            var groups = hooks[event] as? [[String: Any]] ?? []
            let present = groups.contains { group in
                (group["hooks"] as? [[String: Any]] ?? []).contains { ($0["command"] as? String)?.hasSuffix(" claude-hook") == true }
            }
            if present { continue }
            groups.append(["hooks": [["type": "command", "command": command]]])
            hooks[event] = groups
            added.append(event)
        }
        guard !added.isEmpty else {
            print("Claude Code is already set up: the OnAir hooks are in \(settingsURL.path).")
            return
        }
        settings["hooks"] = hooks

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
        let exe = command.replacingOccurrences(of: " claude-hook", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "\""))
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
