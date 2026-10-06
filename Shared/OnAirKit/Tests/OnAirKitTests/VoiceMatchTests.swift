import Foundation
import Testing
@testable import OnAirKit

struct VoiceMatchTests {
    let allowDeny = [Option(id: "once", label: "Allow once"), Option(id: "always", label: "Allow always"),
                     Option(id: "deny", label: "Deny")]
    let approveDeny = [Option(id: "approve", label: "Approve"), Option(id: "deny", label: "Deny")]

    @Test func wordsFoldCaseAccentsAndApostrophes() {
        #expect(VoiceMatch.words("Don\u{2019}t open Café-Notes!") == ["dont", "open", "cafe", "notes"])
    }

    @Test(arguments: [
        ("allow once", "once"), ("Allow always.", "always"), ("deny", "deny"),
        ("the second one", "always"), ("2nd", "always"), ("last", "deny"), ("first", "once"),
        ("no", "deny"), ("don't allow", "deny"), ("don\u{2019}t allow", "deny"), ("always", "always"),
    ])
    func picksOneOption(spoken: String, id: String) {
        #expect(VoiceMatch.option(for: spoken, in: allowDeny) == .match(allowDeny.first { $0.id == id }!))
    }

    @Test(arguments: ["allow", "yes", "ok"])
    func sharedWordIsAmbiguous(spoken: String) {
        #expect(VoiceMatch.option(for: spoken, in: allowDeny) == .ambiguous)
    }

    @Test(arguments: [("yes", "approve"), ("yeah sure", "approve"), ("nope", "deny"), ("reject it", "deny")])
    func yesAndNoMapToApproveAndDeny(spoken: String, id: String) {
        #expect(VoiceMatch.option(for: spoken, in: approveDeny) == .match(approveDeny.first { $0.id == id }!))
    }

    @Test func unrelatedWordsMatchNothing() {
        #expect(VoiceMatch.option(for: "banana", in: allowDeny) == nil)
        #expect(VoiceMatch.option(for: "fifth", in: allowDeny) == nil)
        #expect(VoiceMatch.option(for: "", in: allowDeny) == nil)
    }

    @Test func noWithoutADenyOptionMatchesNothing() {
        let options = [Option(id: "a", label: "Run tests"), Option(id: "b", label: "Skip tests")]
        #expect(VoiceMatch.option(for: "no", in: options) == nil)
    }

    @Test func optionListReadsLikeASentence() {
        #expect(VoiceMatch.optionList(allowDeny) == "Allow once, Allow always or Deny")
        #expect(VoiceMatch.optionList(approveDeny) == "Approve or Deny")
        #expect(VoiceMatch.optionList([Option(id: "ok", label: "OK")]) == "OK")
    }

    func item(_ id: String, _ title: String, app: String? = nil) -> FeedItem {
        FeedItem(id: id, bucket: .high, source: "macApp", app: app.map { SourceApp(name: $0, icon: nil) },
                 title: title, summary: "", date: .now, why: nil)
    }

    @Test func feedItemNeedsEveryMeaningfulWord() {
        let items = [item("1", "Xcode build failed", app: "Xcode"), item("2", "Xcode update ready", app: "Xcode"),
                     item("3", "Lunch with Sam", app: "Calendar")]
        #expect(VoiceMatch.feedItems(matching: "the Xcode build", in: items).map(\.id) == ["1"])
        #expect(VoiceMatch.feedItems(matching: "about Xcode", in: items).map(\.id) == ["1", "2"])
        #expect(VoiceMatch.feedItems(matching: "my calendar item", in: items).map(\.id) == ["3"])
        #expect(VoiceMatch.feedItems(matching: "the", in: items).isEmpty)
        #expect(VoiceMatch.feedItems(matching: "dentist", in: items).isEmpty)
    }

    @Test func themeByExactThenUniquePartialName() throws {
        let themes = WatchTheme.builtIns
        let first = try #require(themes.first)
        #expect(VoiceMatch.theme(named: first.name.uppercased(), in: themes)?.id == first.id)
        #expect(VoiceMatch.theme(named: "no such theme", in: themes) == nil)
    }
}
