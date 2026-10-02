import Foundation
import Testing
import OnAirKit
@testable import HostCore

struct RankerTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var ranker: Ranker { Ranker(now: { now }) }
    func ev(_ b: String? = nil, source: ActivitySource = .macApp, kind: ActivityEvent.Kind = .notification,
            title: String = "t", body: String = "", age: TimeInterval = 0) -> ActivityEvent {
        ActivityEvent(id: UUID().uuidString, source: source, kind: kind, bundleID: b, appName: nil, sender: nil,
                      title: title, body: body, date: now - age, grouped: 1)
    }

    @Test func approvalsAreAlwaysUrgentWithAnApprovalReason() {
        let r = ranker.rank(ev(source: .terminal, kind: .approval, age: 3_600))
        #expect(r.bucket == .urgent && r.ruleHit && r.why == "Approval")
    }
    @Test func keywordsRaiseAndAgeLowers() {
        let fresh = ranker.rank(ev("com.apple.mail", title: "Build FAILED"))
        let old = ranker.rank(ev("com.apple.mail", title: "Build FAILED", age: 3 * 3_600))
        #expect(fresh.score > old.score && fresh.ruleHit)
        #expect(ranker.rank(ev("com.unknown", title: "hello")).bucket == .low)
    }
    @Test func summaryIsFirstBodyLineCappedAt80OnAGraphemeBoundary() {
        #expect(Ranker.firstLine("line one\nline two") == "line one")
        let s = Ranker.firstLine(String(repeating: "👩‍👩‍👧‍👦", count: 200))
        #expect(s.count == 80)
        #expect(Ranker.firstLine("   \n  ") == "")
    }
    @Test func thresholds() {
        #expect(Ranker.bucket(for: 80) == .urgent && Ranker.bucket(for: 79.9) == .high)
        #expect(Ranker.bucket(for: 55) == .high && Ranker.bucket(for: 25) == .normal && Ranker.bucket(for: 24) == .low)
    }
}
