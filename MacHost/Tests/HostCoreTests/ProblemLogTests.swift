import Testing
@testable import HostCore

struct ProblemLogTests {
    @Test func setAddsInOrder() {
        var log = ProblemLog()
        log.set(.wifi, "port moved")
        log.set(.openClawURL, "bad url")
        #expect(log.messages == ["port moved", "bad url"])
    }

    @Test func repeatingASourceReplacesItsLineInPlace() {
        var log = ProblemLog()
        log.set(.openClawURL, "bad url")
        log.set(.wifi, "port moved")
        log.set(.openClawURL, "bad url")
        log.set(.openClawURL, "still bad")
        #expect(log.messages == ["still bad", "port moved"])
    }

    @Test func nilClearsOnlyThatSource() {
        var log = ProblemLog()
        log.set(.revoke, "could not remove")
        log.set(.wifi, "port moved")
        log.set(.revoke, nil)
        log.set(.localSocket, nil)
        #expect(log.messages == ["port moved"])
    }

    @Test func flowsLineShowsOnceAndClears() {
        var log = ProblemLog()
        log.set(.flows, "x")
        log.set(.flows, "x")
        #expect(log.messages == ["x"])
        log.set(.flows, nil)
        #expect(log.messages.isEmpty)
    }

    @Test func mergedAppendsOthersSkippingNilsAndRepeats() {
        var log = ProblemLog()
        log.set(.wifi, "a")
        log.set(.revoke, "b")
        #expect(log.merged(with: [nil, "c", "a", "c", nil]) == ["a", "b", "c"])
        #expect(ProblemLog().merged(with: [nil]).isEmpty)
    }
}
