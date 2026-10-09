import Foundation
import Testing
import OnAirKit
@testable import HostCore

@Suite struct CLIParseTests {
    private func parse(_ args: [String], app: String? = "com.test.host") -> CLICommand? {
        if case .success(let command) = CLI.parse(args, hostApp: app) { return command }
        return nil
    }

    @Test func emptyAndUnknownAreUsageErrors() {
        #expect(parse([]) == nil)
        #expect(parse(["bogus"]) == nil)
        #expect(parse(["bogus", "title"]) == nil)
        #expect(parse(["ask"]) == nil)
    }

    @Test func simpleCommands() {
        #expect(parse(["claude-hook"]) == .claudeHook)
        #expect(parse(["mcp"]) == .mcp)
        #expect(parse(["setup-claude"]) == .setupClaude(confirmed: false))
        #expect(parse(["setup-claude", "--yes"]) == .setupClaude(confirmed: true))
        #expect(parse(["setup-mcp", "--yes"]) == .setupMCP(confirmed: true))
        #expect(parse(["setup-mcp", "--no"]) == nil)
        #expect(parse(["setup-claude", "--yes", "x"]) == nil)
    }

    @Test func askFlags() {
        guard case .ask(let r)? = parse(["ask", "Deploy?", "--body", "now", "--options", "Go,Stop,Wait",
                                         "--timeout", "30", "--risk", "high", "--app", "com.x"]) else {
            Issue.record("did not parse"); return
        }
        #expect(r.title == "Deploy?")
        #expect(r.body == "now")
        #expect(r.options == ["Go", "Stop", "Wait"])
        #expect(r.timeout == 30)
        #expect(r.risk == .high)
        #expect(r.appBundleID == "com.x")
    }

    @Test func askDefaultsToHostApp() {
        guard case .ask(let r)? = parse(["ask", "Q"]) else { Issue.record("did not parse"); return }
        #expect(r.appBundleID == "com.test.host")
        #expect(r == AskRequest(title: "Q", appBundleID: "com.test.host"))
    }

    @Test func askRejectsBadInput() {
        #expect(parse(["ask", "Q", "--body"]) == nil)             // missing value
        #expect(parse(["ask", "Q", "--bogus", "x"]) == nil)       // unknown flag
        #expect(parse(["ask", "Q", "--risk", "extreme"]) == nil)  // bad enum
        #expect(parse(["ask", "Q", "--timeout", "soon"]) == nil)  // bad number
    }

    @Test func notifyFlags() {
        guard case .notify(let r)? = parse(["notify", "Done", "--body", "ok", "--level", "attention", "--app", "a.b"]) else {
            Issue.record("did not parse"); return
        }
        #expect(r.title == "Done" && r.body == "ok" && r.level == .attention && r.appBundleID == "a.b")
        #expect(parse(["notify"]) == nil)
        #expect(parse(["notify", "T", "--level", "loud"]) == nil)
        #expect(parse(["notify", "T", "--risk", "low"]) == nil)
        #expect(parse(["notify", "T", "--body"]) == nil)
    }

    @Test func activityFlags() {
        #expect(parse(["activity", "working", "--id", "k1"]) == .activity(ActivityReport(id: "k1", working: true, appBundleID: "com.test.host")))
        #expect(parse(["activity", "idle", "--app", "z"]) == .activity(ActivityReport(working: false, appBundleID: "z")))
        #expect(parse(["activity"]) == nil)
        #expect(parse(["activity", "sleeping"]) == nil)
        #expect(parse(["activity", "idle", "--id"]) == nil)
        #expect(parse(["activity", "idle", "--body", "x"]) == nil)
    }

    @Test func askExitStatus() {
        #expect(CLI.askExitStatus(chosenOptionID: "1") == 0)
        #expect(CLI.askExitStatus(chosenOptionID: "2") == 3)
    }

    @Test func usageMentionsEveryCommand() {
        for word in ["onair ask", "onair activity", "onair notify", "onair setup-claude", "onair mcp", "onair setup-mcp"] {
            #expect(CLI.usage.contains(word))
        }
    }
}

@Suite struct ClaudeHookTests {
    private func action(_ json: String) -> HookAction? {
        ClaudeHook.action(from: Data(json.utf8), hostApp: "h")
    }

    @Test func promptAndStopMapToActivity() {
        #expect(action(#"{"hook_event_name":"UserPromptSubmit","session_id":"s1"}"#)
                == .report(ActivityReport(id: "s1", working: true, appBundleID: "h")))
        #expect(action(#"{"hook_event_name":"Stop","session_id":"s1"}"#)
                == .report(ActivityReport(id: "s1", working: false, appBundleID: "h")))
    }

    @Test func sessionIdFallsBackToClaude() {
        let long = String(repeating: "x", count: 129)
        #expect(action(#"{"hook_event_name":"Stop","session_id":"\#(long)"}"#)
                == .report(ActivityReport(id: "claude", working: false, appBundleID: "h")))
        #expect(action(#"{"hook_event_name":"Stop","session_id":""}"#)
                == .report(ActivityReport(id: "claude", working: false, appBundleID: "h")))
        #expect(action(#"{"hook_event_name":"Stop"}"#)
                == .report(ActivityReport(id: "claude", working: false, appBundleID: "h")))
        let max = String(repeating: "y", count: 128)
        #expect(action(#"{"hook_event_name":"Stop","session_id":"\#(max)"}"#)
                == .report(ActivityReport(id: max, working: false, appBundleID: "h")))
    }

    @Test func notificationCapsMessage() {
        let long = String(repeating: "m", count: 1500)
        guard case .notify(let r)? = action(#"{"hook_event_name":"Notification","message":"\#(long)"}"#) else {
            Issue.record("no notify"); return
        }
        #expect(r.title == "Claude needs you" && r.level == .attention)
        #expect(r.body?.count == 1000)
    }

    @Test func badInputIsIgnored() {
        #expect(action("not json") == nil)
        #expect(action("") == nil)
        #expect(action(#"[1,2]"#) == nil)
        #expect(action(#"{"hook_event_name":"SessionStart"}"#) == nil)
        #expect(action(#"{}"#) == nil)
    }
}

@Suite struct ClaudeSettingsMergeTests {
    private let cmd = "\"/opt/onair\" claude-hook"

    @Test func addsAllEventsAndKeepsUnrelatedKeys() throws {
        let (out, added) = ClaudeSettingsMerge.adding(command: cmd, to: ["model": "opus"])
        #expect(added == ["UserPromptSubmit", "Stop", "Notification"])
        #expect(out["model"] as? String == "opus")
        let hooks = try #require(out["hooks"] as? [String: Any])
        #expect(hooks.count == 3)
    }

    @Test func idempotent() {
        let (once, _) = ClaudeSettingsMerge.adding(command: cmd, to: [:])
        let (twice, added) = ClaudeSettingsMerge.adding(command: cmd, to: once)
        #expect(added.isEmpty)
        #expect(NSDictionary(dictionary: once).isEqual(to: twice))
    }

    @Test func preservesOtherHooksAndAddsOnlyMissing() throws {
        let existing: [String: Any] = ["hooks": [
            "Stop": [["hooks": [["type": "command", "command": "echo mine"]]]],
            "Notification": [["hooks": [["type": "command", "command": "\"/old/onair\" claude-hook"]]]],
        ]]
        let (out, added) = ClaudeSettingsMerge.adding(command: cmd, to: existing)
        #expect(added == ["UserPromptSubmit", "Stop"])
        let hooks = try #require(out["hooks"] as? [String: Any])
        #expect((hooks["Stop"] as? [[String: Any]])?.count == 2)
        #expect((hooks["Notification"] as? [[String: Any]])?.count == 1)
    }
}

@Suite struct ExecutableLocatorTests {
    @Test func bareNameIsFoundOnPathNotInCwd() {
        let found = ExecutableLocator.resolve(argv0: "onair", cwd: "/work/project", path: "/usr/bin:/opt/bin") { $0 == "/opt/bin/onair" }
        #expect(found == "/opt/bin/onair")
    }

    @Test func bareNameNotOnPathIsNil() {
        #expect(ExecutableLocator.resolve(argv0: "onair", cwd: "/work", path: "/usr/bin", isExecutable: { _ in false }) == nil)
        #expect(ExecutableLocator.resolve(argv0: "onair", cwd: "/work", path: nil, isExecutable: { _ in true }) == nil)
    }

    @Test func relativePathsResolveAgainstCwd() {
        #expect(ExecutableLocator.resolve(argv0: "./build/onair", cwd: "/work/project", path: nil) == "/work/project/build/onair")
        #expect(ExecutableLocator.resolve(argv0: "../bin/onair", cwd: "/work/project", path: nil) == "/work/bin/onair")
    }

    @Test func absolutePathIsKept() {
        #expect(ExecutableLocator.resolve(argv0: "/usr/local/bin/onair", cwd: "/elsewhere", path: nil) == "/usr/local/bin/onair")
    }

    @Test func hookCommandQuotesTheExecutable() {
        #expect(ExecutableLocator.hookCommand(executable: "/a b/onair") == "\"/a b/onair\" claude-hook")
    }
}
