import XCTest

/// Pins circular selection and skipping for the switcher's window-cycling path.
final class WindowCyclingResolverTests: XCTestCase {
    // MARK: - A. Circular eligible selection

    /// Forward cycling skips unavailable entries and continues from the end back to the start.
    func testSkipsIneligibleEntriesAndWrapsForward() {
        let eligible = [false, true, false, false]
        XCTAssertEqual(WindowCyclingResolver.nextIndex(count: eligible.count, from: 3, step: 1) { eligible[$0] }, 1)
    }

    /// Backward cycling skips unavailable entries and continues from the start back to the end.
    func testSkipsIneligibleEntriesAndWrapsBackward() {
        let eligible = [true, false, false, false]
        XCTAssertEqual(WindowCyclingResolver.nextIndex(count: eligible.count, from: 1, step: -1) { eligible[$0] }, 0)
    }

    /// An empty list or a full pass with no eligible entry has no next selection.
    func testReturnsNilWhenNoCandidateIsEligible() {
        XCTAssertNil(WindowCyclingResolver.nextIndex(count: 0, from: 0, step: 1) { _ in true })
        XCTAssertNil(WindowCyclingResolver.nextIndex(count: 3, from: 1, step: 1) { _ in false })
    }
}
