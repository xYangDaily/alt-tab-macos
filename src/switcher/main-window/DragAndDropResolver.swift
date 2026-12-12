import Cocoa

/// Pure decisions for drag-and-drop over the switcher — extracted from `TilesDocumentView` (the
/// `NSDraggingDestination`) and `CursorEvents` (the global mouse tap) so the behavior is unit-testable
/// without AppKit drag sessions, timers, or an event tap (same idea as `AxQueryRouting`). The two call
/// sites turn these decisions into real `NSDragOperation`s, timers, and tap pass-through.
enum DragAndDropResolver {
    /// what a drag-over of the tiles should do for the cursor position handed to us.
    enum DragOver: Equatable {
        /// no tile under the cursor (off the grid) — report no drop and clear any hover.
        case noTarget
        /// a tile is under the cursor, but the pointer hasn't cleared the show-time movement deadzone yet:
        /// report a `.link` drop, but don't select or arm the timer. So a drag already in flight when the
        /// switcher appears doesn't grab a window on the first stray pixel (same deadzone as mouse hover).
        case inDeadzone
        /// a tile is under the cursor and we're past the deadzone — select it (hover highlight) and, when
        /// `restartTimer`, (re)arm the auto-select timer.
        case track(restartTimer: Bool)
    }

    /// Targeting reuses hover's `findTarget` (which expands each tile by 1px so the inter-tile gap still
    /// resolves to a tile) and hover's movement deadzone, so dragging feels exactly like hovering. But
    /// dragging is a stronger intent than hover, so the auto-select timer ALWAYS runs here — hover gates it
    /// on a preference, dragging never does. The timer (re)arms on a target change or once the pointer
    /// leaves the reset radius, and a sub-radius jitter lets the running timer fire.
    static func dragOver(hasTarget: Bool, pastDeadzone: Bool, targetChanged: Bool, movedBeyondResetRadius: Bool) -> DragOver {
        guard hasTarget else { return .noTarget }
        guard pastDeadzone else { return .inDeadzone }
        return .track(restartTimer: targetChanged || movedBeyondResetRadius)
    }

    /// has the pointer moved at least `resetRadius` from `anchor` (where the timer was last armed)? A `nil`
    /// anchor means the timer isn't armed yet, so it counts as "yes" (the first move (re)arms it).
    static func movedBeyondResetRadius(from anchor: CGPoint?, to location: CGPoint, resetRadius: CGFloat) -> Bool {
        guard let anchor else { return true }
        return hypot(location.x - anchor.x, location.y - anchor.y) >= resetRadius
    }

    /// The global mouse tap must NOT consume a `leftMouseUp` ending a gesture it didn't initiate. A file drag
    /// over the switcher can only have started in another app BEFORE the switcher showed (downs outside the
    /// panel are swallowed, and tiles aren't drag sources), so the tap never saw its `leftMouseDown`. Yield
    /// such an up so AppKit / the source app concludes the drop — whether released on a tile, the padding
    /// around the tiles, or outside the panel — otherwise the file stays glued to the cursor. A normal
    /// click's down IS seen, so clicks (select tile, dismiss) route normally and are not yielded.
    static func passesThroughMouseUp(mouseDownWasSeen: Bool) -> Bool {
        !mouseDownWasSeen
    }

    /// A drop opens the dragged URLs with the targeted tile's app, so it needs a target tile, that tile's
    /// window, the app's bundle URL, and at least one URL; otherwise it's rejected (the drag snaps back).
    static func canDrop(hasTarget: Bool, hasWindow: Bool, hasAppBundleURL: Bool, urlCount: Int) -> Bool {
        hasTarget && hasWindow && hasAppBundleURL && urlCount > 0
    }

    /// How far the pointer must travel with the button held on a tile before the gesture is a window drag rather than
    /// a click. Below this, a slightly shaky click still selects the window.
    static let windowDragThreshold = CGFloat(6)

    /// The Space a release moves the pressed window into: the Space of the tile it was released on, when that is a
    /// different Space and the window can be moved at all. `nil` means "not a Space move" and the release falls through
    /// to the usual click handling.
    static func destinationSpace(sourceSpaceId: UInt64?, targetSpaceId: UInt64?, dragDistance: CGFloat,
                                 canMoveWindow: Bool) -> UInt64? {
        guard canMoveWindow, dragDistance >= windowDragThreshold,
              let sourceSpaceId, let targetSpaceId, sourceSpaceId != targetSpaceId else { return nil }
        return targetSpaceId
    }

    /// The column whose slot a dragged desktop should take, given the centre of the block the pointer is carrying and
    /// the columns' original centres. The nearest centre wins, so a desktop swaps with its neighbour as the grabbed
    /// block passes the halfway point between them — the same rule a reorderable list uses.
    static func nearestColumn(to center: CGFloat, among centers: [CGFloat]) -> Int? {
        let closest = centers.enumerated()
            .filter { abs($0.element - center).isFinite }
            .min { abs($0.element - center) < abs($1.element - center) }
        return closest?.offset
    }

    /// The column whose band contains `x` — a desktop is a column, so its top edge and the blank strip below its
    /// cards are the same desktop. A point in the gap between two columns belongs to the nearer one, and a point outside
    /// the columns (the padding around the grid, or the control that adds a desktop) belongs to none.
    static func columnUnder(x: CGFloat, columns: [CGRect]) -> Int? {
        guard let first = columns.first, let last = columns.last,
              x >= first.minX, x <= last.maxX else { return nil }
        if let index = columns.firstIndex(where: { x >= $0.minX && x <= $0.maxX }) { return index }
        return nearestColumn(to: x, among: columns.map(\.midX))
    }

    /// How many of `centers` sit above the dragged card: the index a slot would open at if it were dropped there.
    /// Counting rather than picking the nearest centre is what puts a card dragged past the last one at the end of the
    /// column instead of between the two bottom cards.
    static func insertionIndex(for centers: [CGFloat], draggedCenter: CGFloat) -> Int {
        centers.filter { $0 < draggedCenter }.count
    }

    /// What a click on a desktop's empty space does.
    enum BlankClick: Equatable {
        /// Empty space of another desktop: switch to it, then dismiss.
        case switchTo(UInt64)
        /// Empty space of the desktop already on screen: dismiss without focusing anything, like the cancel key. There is
        /// no desktop to move to, but the click still means "nothing here, so put the switcher away" — leaving the panel
        /// up would read as the click having been ignored.
        case dismiss
    }

    /// What a click on empty space means, given where its press landed and where it was released. `nil` when the click
    /// did not happen on empty space at all, or when the pointer travelled far enough to be a drag.
    ///
    /// The press has to start on empty space as well: a card dragged into another desktop's blank area is a window
    /// move, not a desktop switch.
    static func blankClick(pressedOnEmptySpace: Bool, releasedSpaceId: UInt64?, currentSpaceId: UInt64?,
                           dragDistance: CGFloat) -> BlankClick? {
        guard pressedOnEmptySpace, dragDistance < windowDragThreshold, let releasedSpaceId else { return nil }
        return releasedSpaceId == currentSpaceId ? .dismiss : .switchTo(releasedSpaceId)
    }

    /// The desktop pair a title-bar drag moves: the grabbed Space, and the one whose column it was released on. `nil`
    /// means "not a reorder" — the press did not grab a bar, the pointer never travelled, or it came back to the same
    /// column, which is a click on the handle rather than a move.
    static func spaceReorder(fromSpaceId: UInt64?, toSpaceId: UInt64?,
                             dragDistance: CGFloat) -> (from: UInt64, to: UInt64)? {
        guard dragDistance >= windowDragThreshold, let fromSpaceId, let toSpaceId,
              fromSpaceId != toSpaceId else { return nil }
        return (fromSpaceId, toSpaceId)
    }
}
