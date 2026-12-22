import XCTest
import CoreGraphics

/// Pins the pure decisions behind the two Space buttons on a window card: when they apply, where the right-aligned
/// pair sits beside the window controls, and which desktop "move to last Space" targets.
final class CardSpaceButtonsTests: XCTestCase {
    private let size = CGFloat(16)
    private let spacing = CGFloat(8)
    private let margin = CGFloat(3)
    private let top = CGFloat(2)

    private func layout(width: CGFloat, leading: Int = 4, trailing: Int = 2) -> CardSpaceButtons.Layout {
        CardSpaceButtons.layout(thumbnailWidth: width, leadingCount: leading, trailingCount: trailing,
            buttonSize: size, spacing: spacing, margin: margin, top: top)
    }

    // MARK: - A. When a window can be sent to another Space

    func testCanMoveNeedsARealWindowWithAnIdThatIsNotFullscreen() {
        XCTAssertTrue(CardSpaceButtons.canMove(isWindowlessApp: false, isFullscreen: false, hasWindowId: true))
        XCTAssertFalse(CardSpaceButtons.canMove(isWindowlessApp: true, isFullscreen: false, hasWindowId: true))
        XCTAssertFalse(CardSpaceButtons.canMove(isWindowlessApp: false, isFullscreen: true, hasWindowId: true))
        XCTAssertFalse(CardSpaceButtons.canMove(isWindowlessApp: false, isFullscreen: false, hasWindowId: false))
    }

    // MARK: - B. Button layout

    func testTrailingPairSitsAtTheRightEdgeOnTheLeadingRow() {
        let result = layout(width: 300)
        XCTAssertEqual(result.leading, [CGPoint(x: 3, y: 2), CGPoint(x: 27, y: 2), CGPoint(x: 51, y: 2), CGPoint(x: 75, y: 2)])
        XCTAssertEqual(result.trailing, [CGPoint(x: 257, y: 2), CGPoint(x: 281, y: 2)])
    }

    func testTrailingPairStaysOnTheRowWhenTheGapIsExactlyOneSpacing() {
        // leading row ends at 75 + 16 = 91; the pair needs 8 of gap plus its own 40: 300 wide is plenty, 142 is exact
        let exact = layout(width: 142)
        XCTAssertEqual(exact.trailing, [CGPoint(x: 99, y: 2), CGPoint(x: 123, y: 2)])
        let oneTooNarrow = layout(width: 141)
        XCTAssertEqual(oneTooNarrow.trailing, [CGPoint(x: 98, y: 26), CGPoint(x: 122, y: 26)])
    }

    func testTrailingPairWrapsRightAlignedWhenTheLeadingRowIsFull() {
        let result = layout(width: 129)
        XCTAssertEqual(result.leading.map(\.y), [2, 2, 2, 2])
        XCTAssertEqual(result.trailing, [CGPoint(x: 86, y: 26), CGPoint(x: 110, y: 26)])
    }

    func testLeadingControlsWrapInsideANarrowThumbnailAndTrailingPairFollowsBelow() {
        let result = layout(width: 60)
        XCTAssertEqual(result.leading, [CGPoint(x: 3, y: 2), CGPoint(x: 27, y: 2), CGPoint(x: 3, y: 26), CGPoint(x: 27, y: 26)])
        XCTAssertEqual(result.trailing, [CGPoint(x: 17, y: 50), CGPoint(x: 41, y: 50)])
    }

    func testNoTrailingButtonsProduceNoTrailingOrigins() {
        let result = layout(width: 300, trailing: 0)
        XCTAssertEqual(result.trailing, [])
    }

    // MARK: - C. Destination of "move to last Space"

    func testLastSpaceIsTheLastDesktopOfTheWindowsDisplay() {
        XCTAssertEqual(CardSpaceButtons.lastSpaceId(screenSpaces: [10, 11, 12], allSpaces: [1, 10, 11, 12, 20, 21]), 12)
    }

    func testLastSpaceFallsBackToTheOverallLastDesktop() {
        XCTAssertEqual(CardSpaceButtons.lastSpaceId(screenSpaces: [], allSpaces: [20, 21]), 21)
        XCTAssertNil(CardSpaceButtons.lastSpaceId(screenSpaces: [], allSpaces: []))
    }
}
