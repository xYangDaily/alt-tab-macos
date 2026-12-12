import XCTest
import CoreGraphics

/// Pins drag-and-drop over the switcher as pure, deterministic decisions — no AppKit drag session, timers,
/// or event tap. Covers the four refinements from issue #5350 (no grab on appear, the movement deadzone,
/// the inter-tile gap targeting like hover, the always-on auto-select timer with its reset radius), the
/// drop's validity, and the regression fix: the mouse tap must yield the drop's mouseUp. Future refactors
/// of the drag pipeline must keep this green.
final class DragAndDropResolverTests: XCTestCase {

    // MARK: - A. Drag-over operation (deadzone, targeting, always-on timer)

    func testNoTargetReportsNoDrop() {
        // off the grid: no tile under the cursor → report no drop and clear hover
        XCTAssertEqual(DragAndDropResolver.dragOver(hasTarget: false, pastDeadzone: true, targetChanged: true, movedBeyondResetRadius: true), .noTarget)
    }

    func testTargetInDeadzoneLinksWithoutSelecting() {
        // a drag already in flight when the switcher appears must NOT grab a window on the first stray pixel
        XCTAssertEqual(DragAndDropResolver.dragOver(hasTarget: true, pastDeadzone: false, targetChanged: true, movedBeyondResetRadius: true), .inDeadzone)
    }

    func testTargetChangeArmsTimer() {
        // moving onto a different tile (re)arms the auto-select timer regardless of distance
        XCTAssertEqual(DragAndDropResolver.dragOver(hasTarget: true, pastDeadzone: true, targetChanged: true, movedBeyondResetRadius: false), .track(restartTimer: true))
    }

    func testSameTargetWithinRadiusKeepsTimerRunning() {
        // sub-radius jitter within the same tile lets the running timer fire (does not re-arm)
        XCTAssertEqual(DragAndDropResolver.dragOver(hasTarget: true, pastDeadzone: true, targetChanged: false, movedBeyondResetRadius: false), .track(restartTimer: false))
    }

    func testSameTargetBeyondRadiusRearmsTimer() {
        // leaving the reset radius within the same tile re-arms the timer
        XCTAssertEqual(DragAndDropResolver.dragOver(hasTarget: true, pastDeadzone: true, targetChanged: false, movedBeyondResetRadius: true), .track(restartTimer: true))
    }

    // MARK: - B. Auto-select timer reset radius (the 5px rule)

    func testNoAnchorAlwaysRearms() {
        // no anchor yet (timer not armed) → the first move arms it
        XCTAssertTrue(DragAndDropResolver.movedBeyondResetRadius(from: nil, to: CGPoint(x: 0, y: 0), resetRadius: 5))
    }

    func testWithinResetRadiusDoesNotRearm() {
        XCTAssertFalse(DragAndDropResolver.movedBeyondResetRadius(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 4, y: 0), resetRadius: 5))
    }

    func testAtResetRadiusRearms() {
        // boundary is inclusive (>=): exactly the radius re-arms
        XCTAssertTrue(DragAndDropResolver.movedBeyondResetRadius(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 5, y: 0), resetRadius: 5))
        // diagonal: 3-4-5 triangle is exactly the radius
        XCTAssertTrue(DragAndDropResolver.movedBeyondResetRadius(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 3, y: 4), resetRadius: 5))
    }

    func testBeyondResetRadiusRearms() {
        XCTAssertTrue(DragAndDropResolver.movedBeyondResetRadius(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 20, y: 10), resetRadius: 5))
    }

    // MARK: - C. Mouse-up pass-through (the regression fix)

    func testPassesThroughMouseUpForUnseenDown() {
        // the fix: a drag's down was never seen (it started in another app before the switcher showed), so
        // the tap yields the drop's up — AppKit / the source app concludes it instead of the tap swallowing it
        XCTAssertTrue(DragAndDropResolver.passesThroughMouseUp(mouseDownWasSeen: false))
    }

    func testSwallowsMouseUpForSeenDown() {
        // a normal click's down WAS seen, so its up routes normally (select tile / dismiss), not yielded
        XCTAssertFalse(DragAndDropResolver.passesThroughMouseUp(mouseDownWasSeen: true))
    }

    // MARK: - D. Drop validity

    func testDropNeedsTargetWindowBundleAndUrls() {
        XCTAssertTrue(DragAndDropResolver.canDrop(hasTarget: true, hasWindow: true, hasAppBundleURL: true, urlCount: 1))
    }

    func testNoTargetRejectsDrop() {
        XCTAssertFalse(DragAndDropResolver.canDrop(hasTarget: false, hasWindow: true, hasAppBundleURL: true, urlCount: 1))
    }

    func testNoWindowRejectsDrop() {
        XCTAssertFalse(DragAndDropResolver.canDrop(hasTarget: true, hasWindow: false, hasAppBundleURL: true, urlCount: 1))
    }

    func testNoBundleUrlRejectsDrop() {
        XCTAssertFalse(DragAndDropResolver.canDrop(hasTarget: true, hasWindow: true, hasAppBundleURL: false, urlCount: 1))
    }

    func testNoUrlsRejectsDrop() {
        // a non-URL drag (text, image) or an empty pasteboard is rejected
        XCTAssertFalse(DragAndDropResolver.canDrop(hasTarget: true, hasWindow: true, hasAppBundleURL: true, urlCount: 0))
    }

    // MARK: - E. Use-case integration (the discussed scenarios as decision sequences)

    func testUseCaseDragPresentWhenSwitcherAppears() {
        // frame 1: cursor already over a tile when the switcher shows → no grab (deadzone not cleared)
        XCTAssertEqual(DragAndDropResolver.dragOver(hasTarget: true, pastDeadzone: false, targetChanged: true, movedBeyondResetRadius: true), .inDeadzone)
        // frame 2: after a few pixels the deadzone clears → now we select and arm the timer
        XCTAssertEqual(DragAndDropResolver.dragOver(hasTarget: true, pastDeadzone: true, targetChanged: true, movedBeyondResetRadius: true), .track(restartTimer: true))
    }

    func testUseCaseDropOnTileConcludes() {
        // dropping a file on a tile: the down wasn't seen → the tap yields the up, and the valid target drops
        XCTAssertTrue(DragAndDropResolver.passesThroughMouseUp(mouseDownWasSeen: false))
        XCTAssertTrue(DragAndDropResolver.canDrop(hasTarget: true, hasWindow: true, hasAppBundleURL: true, urlCount: 1))
    }

    func testUseCaseReleaseOnPaddingEndsDragWithoutOpening() {
        // releasing on the padding around the tiles (or outside the panel): the up is still yielded so the
        // drag concludes (no file left stuck on the cursor), but there's no tile target so nothing opens
        XCTAssertTrue(DragAndDropResolver.passesThroughMouseUp(mouseDownWasSeen: false))
        XCTAssertFalse(DragAndDropResolver.canDrop(hasTarget: false, hasWindow: false, hasAppBundleURL: false, urlCount: 1))
    }

    // MARK: - F. Moving a window to another Space

    func testWindowDragPastThresholdSelectsTargetSpace() {
        XCTAssertEqual(DragAndDropResolver.destinationSpace(sourceSpaceId: 1, targetSpaceId: 2,
            dragDistance: DragAndDropResolver.windowDragThreshold, canMoveWindow: true), 2)
    }

    func testWindowDragBelowThresholdStaysAClick() {
        XCTAssertNil(DragAndDropResolver.destinationSpace(sourceSpaceId: 1, targetSpaceId: 2,
            dragDistance: DragAndDropResolver.windowDragThreshold - 1, canMoveWindow: true))
    }

    func testWindowDragWithinTheSameSpaceDoesNotMove() {
        XCTAssertNil(DragAndDropResolver.destinationSpace(sourceSpaceId: 1, targetSpaceId: 1,
            dragDistance: DragAndDropResolver.windowDragThreshold, canMoveWindow: true))
    }

    func testWindowDragNeedsAMovableWindowAndBothSpaces() {
        XCTAssertNil(DragAndDropResolver.destinationSpace(sourceSpaceId: 1, targetSpaceId: 2,
            dragDistance: DragAndDropResolver.windowDragThreshold, canMoveWindow: false))
        XCTAssertNil(DragAndDropResolver.destinationSpace(sourceSpaceId: nil, targetSpaceId: 2,
            dragDistance: DragAndDropResolver.windowDragThreshold, canMoveWindow: true))
        XCTAssertNil(DragAndDropResolver.destinationSpace(sourceSpaceId: 1, targetSpaceId: nil,
            dragDistance: DragAndDropResolver.windowDragThreshold, canMoveWindow: true))
    }

    // MARK: - G. Moving a whole Space by its title bar

    /// A deliberate sideways drag from one title bar to another desktop's column is a reorder, and it names both ends
    /// so the caller can resolve each Space to the number yabai expects.
    func testTitleBarDragPastThresholdOnAnotherColumnIsAReorder() {
        let move = DragAndDropResolver.spaceReorder(fromSpaceId: 7, toSpaceId: 9,
            dragDistance: DragAndDropResolver.windowDragThreshold)
        XCTAssertEqual(move?.from, 7)
        XCTAssertEqual(move?.to, 9)
    }

    /// Releasing on the grabbed column is a click on the handle, not a move: nothing must be reordered.
    func testTitleBarDragBackOnItsOwnColumnDoesNotReorder() {
        XCTAssertNil(DragAndDropResolver.spaceReorder(fromSpaceId: 7, toSpaceId: 7,
            dragDistance: DragAndDropResolver.windowDragThreshold))
    }

    /// Below the threshold the press is still a click on the title bar; above it the desktop moves.
    func testTitleBarDragBelowThresholdDoesNotReorder() {
        XCTAssertNil(DragAndDropResolver.spaceReorder(fromSpaceId: 7, toSpaceId: 9,
            dragDistance: DragAndDropResolver.windowDragThreshold - 1))
    }

    /// Without a column at either end — released in the padding between columns — there is nowhere to put the desktop.
    func testTitleBarDragNeedsAColumnAtBothEnds() {
        XCTAssertNil(DragAndDropResolver.spaceReorder(fromSpaceId: nil, toSpaceId: 9,
            dragDistance: DragAndDropResolver.windowDragThreshold))
        XCTAssertNil(DragAndDropResolver.spaceReorder(fromSpaceId: 7, toSpaceId: nil,
            dragDistance: DragAndDropResolver.windowDragThreshold))
    }

    /// While a desktop is carried, the column it should trade places with is the nearest one: the swap happens as the
    /// grabbed block passes the halfway point, the rule every reorderable list uses.
    func testDraggedDesktopTargetsTheNearestColumn() {
        let centers = [CGFloat(104), 312, 520]
        XCTAssertEqual(DragAndDropResolver.nearestColumn(to: 90, among: centers), 0)
        XCTAssertEqual(DragAndDropResolver.nearestColumn(to: 330, among: centers), 1)
        XCTAssertEqual(DragAndDropResolver.nearestColumn(to: 500, among: centers), 2)
    }

    /// Exactly halfway the further column wins by `min`'s tie-break staying put, so a desktop cannot flicker between two
    /// slots while the pointer rests on the boundary.
    func testDraggedDesktopOnTheBoundaryKeepsTheEarlierColumn() {
        XCTAssertEqual(DragAndDropResolver.nearestColumn(to: 208, among: [104, 312]), 0)
    }

    /// Dragged past either end, the outermost column is the target rather than an index that does not exist.
    func testDraggedDesktopStopsAtTheEnds() {
        XCTAssertEqual(DragAndDropResolver.nearestColumn(to: -900, among: [104, 312, 520]), 0)
        XCTAssertEqual(DragAndDropResolver.nearestColumn(to: 5000, among: [104, 312, 520]), 2)
        XCTAssertNil(DragAndDropResolver.nearestColumn(to: 10, among: []))
    }

    /// A desktop is a column: a point anywhere across its band — its top edge, its cards, the blank strip below them —
    /// is that desktop, which is what lets a card be dropped on empty space instead of only on a card.
    func testColumnBandAnswersTheWholeDesktop() {
        let columns = [CGRect(x: 0, y: 31, width: 100, height: 300),
                       CGRect(x: 101, y: 31, width: 100, height: 300)]
        XCTAssertEqual(DragAndDropResolver.columnUnder(x: 0, columns: columns), 0)
        XCTAssertEqual(DragAndDropResolver.columnUnder(x: 50, columns: columns), 0)
        XCTAssertEqual(DragAndDropResolver.columnUnder(x: 150, columns: columns), 1)
        XCTAssertEqual(DragAndDropResolver.columnUnder(x: 200, columns: columns), 1)
    }

    /// The one-point gap between two columns still answers one of them, and nothing outside the columns does — the
    /// control that adds a desktop sits past the last column and must not swallow a drop.
    func testColumnBandFallsBackToTheNearerColumnInsideTheGrid() {
        let columns = [CGRect(x: 0, y: 31, width: 100, height: 300),
                       CGRect(x: 101, y: 31, width: 100, height: 300)]
        XCTAssertEqual(DragAndDropResolver.columnUnder(x: 100.5, columns: columns), 0)
        XCTAssertNil(DragAndDropResolver.columnUnder(x: -10, columns: columns))
        XCTAssertNil(DragAndDropResolver.columnUnder(x: 260, columns: columns))
        XCTAssertNil(DragAndDropResolver.columnUnder(x: 40, columns: []))
    }

    /// The slot a dragged card opens is the row after however many cards sit above it, so a card dragged past the
    /// bottom of a column opens the slot after its last one instead of one between the two bottom cards.
    func testDraggedCardInsertsAfterTheCardsAboveIt() {
        let centers = [CGFloat(40), 95, 150]
        XCTAssertEqual(DragAndDropResolver.insertionIndex(for: centers, draggedCenter: 10), 0)
        XCTAssertEqual(DragAndDropResolver.insertionIndex(for: centers, draggedCenter: 100), 2)
        XCTAssertEqual(DragAndDropResolver.insertionIndex(for: centers, draggedCenter: 400), 3)
        XCTAssertEqual(DragAndDropResolver.insertionIndex(for: [], draggedCenter: 100), 0)
    }

    func testUseCaseAutoSelectTimerSurvivesJitterButRearmsOnMove() {
        // dragging always runs the timer (no preference gate, unlike hover); jitter keeps it, a real move re-arms
        XCTAssertEqual(DragAndDropResolver.dragOver(hasTarget: true, pastDeadzone: true, targetChanged: false, movedBeyondResetRadius: false), .track(restartTimer: false))
        XCTAssertEqual(DragAndDropResolver.dragOver(hasTarget: true, pastDeadzone: true, targetChanged: false, movedBeyondResetRadius: true), .track(restartTimer: true))
    }

    // MARK: - H. Clicking a desktop's empty space

    /// A click that starts and ends on empty space of another desktop switches to it.
    func testClickOnAnotherDesktopsEmptySpaceSwitches() {
        XCTAssertEqual(DragAndDropResolver.blankClick(pressedOnEmptySpace: true, releasedSpaceId: 9,
            currentSpaceId: 3, dragDistance: 0), .switchTo(9))
    }

    /// The press has to start on empty space too: a card dragged out of its column and released in another one's blank
    /// area is a window move, and must not also switch desktop.
    func testCardDraggedIntoBlankSpaceDoesNotSwitch() {
        XCTAssertNil(DragAndDropResolver.blankClick(pressedOnEmptySpace: false, releasedSpaceId: 9,
            currentSpaceId: 3, dragDistance: 0))
    }

    /// Travel past the drag threshold is a drag, not a click.
    func testSwipeAcrossBlankSpaceDoesNotSwitch() {
        XCTAssertNil(DragAndDropResolver.blankClick(pressedOnEmptySpace: true, releasedSpaceId: 9,
            currentSpaceId: 3, dragDistance: DragAndDropResolver.windowDragThreshold))
    }

    /// Clicking the desktop already on screen dismisses the switcher: there is nowhere to move to, and the click still
    /// means "nothing here, put it away". Leaving the panel up read as the click having been ignored.
    func testClickOnTheCurrentDesktopsEmptySpaceDismisses() {
        XCTAssertEqual(DragAndDropResolver.blankClick(pressedOnEmptySpace: true, releasedSpaceId: 3,
            currentSpaceId: 3, dragDistance: 0), .dismiss)
    }

    /// A dismiss needs no destination, so it survives a desktop list the app could not read — the release is local.
    func testClickOnBlankSpaceDismissesWithoutAKnownDesktop() {
        XCTAssertEqual(DragAndDropResolver.blankClick(pressedOnEmptySpace: true, releasedSpaceId: 3,
            currentSpaceId: nil, dragDistance: 0), .switchTo(3))
    }

    /// Off empty space entirely — a card, a title bar, the padding between columns — there is no desktop to act on.
    func testClickOffEmptySpaceDoesNothing() {
        XCTAssertNil(DragAndDropResolver.blankClick(pressedOnEmptySpace: true, releasedSpaceId: nil,
            currentSpaceId: 3, dragDistance: 0))
    }
}
