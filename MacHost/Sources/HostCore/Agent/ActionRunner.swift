import AppKit
import Foundation

/// Executes validated plan steps. No shell is ever involved: the only AppleScript is a fixed
/// string, apps are opened through NSWorkspace, and shortcuts run via `shortcuts run` with an
/// argument array, only after confirming a shortcut with exactly that name exists.
@MainActor
public struct ActionRunner {
    /// Folders searched for an app by name.
    let appFolders: [URL]

    public init(appFolders: [URL] = ActionRunner.defaultAppFolders) {
        self.appFolders = appFolders
    }

    public static let defaultAppFolders: [URL] = [
        URL(filePath: "/Applications"),
        URL(filePath: "/Applications/Utilities"),
        URL(filePath: "/System/Applications"),
        URL(filePath: "/System/Applications/Utilities"),
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications"),
    ]

    /// Runs steps in order, stopping at the first failure.
    public func run(_ steps: [ActionStep]) async -> (ok: Bool, message: String) {
        var done: [String] = []
        for step in steps {
            do {
                try await run(step)
                done.append(step.summary)
            } catch {
                let prefix = done.isEmpty ? "" : "Did: \(done.joined(separator: ", ")). "
                return (false, "\(prefix)Failed: \(step.summary): \(error.localizedDescription)")
            }
        }
        return (true, "Done: \(done.joined(separator: ", "))")
    }

    private func run(_ step: ActionStep) async throws {
        switch step.action {
        case .musicPlayPause:
            try runAppleScript(#"tell application "Music" to playpause"#)
        case .openApp:
            guard let name = step.argument, let url = findApp(named: name) else {
                throw RunError.notFound("No app named “\(step.argument ?? "")”")
            }
            try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        case .runShortcut:
            guard let name = step.argument, try await Self.shortcutNames().contains(name) else {
                throw RunError.notFound("No shortcut named “\(step.argument ?? "")”")
            }
            let result = try await Self.shortcuts(["run", name])
            guard result.status == 0 else { throw RunError.failed("shortcut exited with \(result.status)") }
        default:
            // Questions, controls and answers are handled by VoiceDesk; they never reach the runner.
            throw RunError.failed("Not a Mac action")
        }
    }

    /// Case-insensitive match of `<name>.app` in the known app folders.
    func findApp(named name: String) -> URL? {
        let target = "\(name).app".lowercased()
        for folder in appFolders {
            let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if let match = entries.first(where: { $0.lastPathComponent.lowercased() == target }) { return match }
        }
        return nil
    }

    private func runAppleScript(_ source: String) throws {
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            throw RunError.failed(error[NSAppleScript.errorMessage] as? String ?? "AppleScript failed")
        }
    }

    /// The user's shortcut names, e.g. for the model's instructions and for validation.
    public static func shortcutNames() async throws -> [String] {
        let result = try await shortcuts(["list"])
        return result.output.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    private static func shortcuts(_ arguments: [String]) async throws -> (status: Int32, output: String) {
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/shortcuts")
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        }.value
    }

    enum RunError: LocalizedError {
        case notFound(String)
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .notFound(let message), .failed(let message): message
            }
        }
    }
}
