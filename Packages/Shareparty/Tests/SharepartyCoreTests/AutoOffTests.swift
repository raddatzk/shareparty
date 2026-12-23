import Foundation
import Testing
@testable import SharepartyCore

@Suite struct AutoOffTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aDurationGivesADeadlineNeverGivesNone() {
        #expect(AutoOff.deadline(minutes: 30, from: now) == now.addingTimeInterval(30 * 60))
        #expect(AutoOff.deadline(minutes: 0, from: now) == nil)
        #expect(AutoOff.deadline(minutes: -5, from: now) == nil)
    }

    @Test func resumingDropsAWishWhoseDeadlinePassedWhileQuit() {
        let resumed = AutoOff.resume(wanted: true, offAt: now.addingTimeInterval(-1), minutes: 60, now: now)
        #expect(resumed.wanted == false)
        #expect(resumed.offAt == nil)
    }

    @Test func resumingKeepsAPendingDeadline() {
        let offAt = now.addingTimeInterval(600)
        let resumed = AutoOff.resume(wanted: true, offAt: offAt, minutes: 60, now: now)
        #expect(resumed.wanted == true)
        #expect(resumed.offAt == offAt)
    }

    @Test func resumingAWishWithoutDeadlineStartsAFreshOne() {
        // E.g. the internet path was on before auto-off existed.
        let resumed = AutoOff.resume(wanted: true, offAt: nil, minutes: 60, now: now)
        #expect(resumed.wanted == true)
        #expect(resumed.offAt == now.addingTimeInterval(3600))
        // With "Never" it stays on without a deadline.
        #expect(AutoOff.resume(wanted: true, offAt: nil, minutes: 0, now: now).offAt == nil)
    }

    @Test func resumingNothingWantedClearsAStaleDeadline() {
        let resumed = AutoOff.resume(wanted: false, offAt: now.addingTimeInterval(600), minutes: 60, now: now)
        #expect(resumed.wanted == false)
        #expect(resumed.offAt == nil)
    }

    @Test func choicesStartWithNever() {
        #expect(AutoOff.choices.first == 0)
        #expect(AutoOff.choices.allSatisfy { $0 >= 0 })
    }
}
