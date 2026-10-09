import Testing
@testable import HostCore

struct FullDiskAccessRecheckTests {
    let start = ContinuousClock.now

    /// Runs the triggers in order (each at `start` plus its offset) and returns which checked.
    private func run(_ steps: [(FullDiskAccessRecheck.Trigger, Duration)],
                     openedSettingsAfter index: Int? = nil) -> [Bool] {
        var recheck = FullDiskAccessRecheck()
        var results: [Bool] = []
        for (i, (trigger, offset)) in steps.enumerated() {
            results.append(recheck.shouldCheck(trigger, now: start + offset))
            if i == index { recheck.openedSettings() }
        }
        return results
    }

    @Test func explicitRefreshesAlwaysCheck() {
        #expect(run([(.explicit, .zero), (.explicit, .zero)]) == [true, true])
    }

    @Test func firstActivationChecksThenActivationsAreSkippedUntilStale() {
        let age = FullDiskAccessRecheck.maxAge
        #expect(run([(.activated, .zero), (.activated, .seconds(1)), (.activated, age - .seconds(1)),
                     (.activated, age), (.activated, age + .seconds(1))])
            == [true, false, false, true, false])
    }

    @Test func activationAfterOpeningSettingsChecksOnce() {
        #expect(run([(.explicit, .zero), (.activated, .seconds(5)), (.activated, .seconds(6))],
                    openedSettingsAfter: 0) == [true, true, false])
    }

    @Test func anExplicitCheckRestartsTheAge() {
        #expect(run([(.activated, .zero), (.explicit, .seconds(200)), (.activated, .seconds(400)),
                     (.activated, .seconds(500))]) == [true, true, false, true])
    }
}
