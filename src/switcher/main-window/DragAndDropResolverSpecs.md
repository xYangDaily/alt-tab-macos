# DragAndDropResolver — Specs

## Summary

`DragAndDropResolver` is the pure decision layer for drag-and-drop over the switcher: what a drag-over of
the tiles should do (`dragOver`), when the auto-select timer (re)arms (`movedBeyondResetRadius`), whether
the global mouse tap must yield the drop's mouse-up (`passesThroughMouseUp`), and whether a drop is valid
(`canDrop`). It holds no state and touches no AppKit drag session, timer, or event tap — `TilesDocumentView`
(the `NSDraggingDestination`) and `CursorEvents` (the global tap) turn its decisions into real
`NSDragOperation`s, timers, and tap pass-through (same pattern as `AxQueryRouting`).

## Behavior & edge cases

- **Two owners, one boundary.** AppKit's `NSDraggingDestination` owns the drag (hover highlight, the `.link`
  operation, the auto-select timer); the global mouse tap owns ordinary clicks. They conflict only on the
  one event that ends a drag — the `leftMouseUp`. A file drag over the switcher can only have started in
  another app BEFORE the switcher showed (the tap swallows any `leftMouseDown` outside the panel, and tiles
  aren't drag sources), so the tap never saw that drag's `leftMouseDown`. `passesThroughMouseUp` keys off
  exactly that: yield any up whose down the tap didn't see, so AppKit / the source app concludes the drop
  instead of the tap swallowing it and leaving the file glued to the cursor. This holds wherever the release
  lands — on a tile, on the padding around the tiles, or outside the panel — because none of those are a
  down the tap saw. A normal click's down IS seen, so clicks route normally. This is the #5350-regression fix.
- **No grab on appear + deadzone.** A drag already in flight when the switcher shows must not select a
  window on the first stray pixel. `dragOver` reports `.inDeadzone` (still a valid `.link` drop, but no
  selection and no timer) until the pointer clears the same movement deadzone mouse hover uses.
- **The inter-tile gap targets like hover.** Targeting reuses hover's `findTarget`, which expands each tile
  by 1px so the 1px gap between tiles still resolves to a tile. The kernel only sees `hasTarget`; it never
  returns `.noTarget` while the cursor is over the grid.
- **The auto-select timer always runs for a drag.** Hover gates the 2s auto-select timer on a preference;
  dragging is a stronger intent, so it always arms the timer when past the deadzone. The timer (re)arms on a
  target change or once the pointer leaves the reset radius (`movedBeyondResetRadius`, inclusive at the
  radius); a sub-radius jitter within the same tile lets the running timer fire. A `nil` anchor (timer not
  armed yet) counts as "re-arm".
- **Dragging a tile onto another Space** moves that window there through yabai (`yabai -m window <id> --space <n>`),
  because macOS refuses every in-process Space move: measured on 26.7.3, `SLSMoveWindowsToManagedSpace` returns without
  moving and `SLSSetWindowListWorkspace` answers `kCGErrorNotImplemented`. yabai is the only implementation that really
  does it, since it runs a helper inside Dock. The gesture must travel at least 6 points and end on a tile of a
  different Space, and a fullscreen window is left alone. A refused move logs yabai's own message and leaves the window
  where it is — it refuses windows it holds no accessibility reference for ("could not locate the window to act on!"),
  and says so when its daemon or scripting addition is missing.
- **Clicking a desktop's empty space switches to it.** The strip below a column's cards, and the slot of a desktop
  with no window, are large flat targets that did nothing; a click there now focuses that desktop (through yabai, since
  macOS exports no API for it) and dismisses the switcher, because what it was listing belongs to the desktop being
  left. The press has to start on empty space as well, so dragging a card into the blank area still moves the window
  rather than switching desktop. **On the desktop already on screen the same click dismisses**, focusing nothing: there
  is no desktop to move to, but the click still means "nothing here, put it away", and leaving the panel up reads as the
  click having been ignored. The dismiss needs no yabai round trip, so it happens even when the desktop list is unknown.
- **A title bar drags its whole Space.** The block above each column is the only handle a Space has: the column under
  it is the drop area for cards, so the two cannot share a hit test. Dragging the block sideways and releasing it on
  another column asks yabai to put that desktop where the pointer let go (`yabai -m space <from> --move <to>`). Those
  numbers are read from yabai's own `query --spaces`, keyed by the CGS Space id both sides agree on, rather than derived
  from `Spaces.idsAndIndexes`: the command that runs the move numbers desktops itself, and with several displays the two
  enumerations are not guaranteed to agree. Reordering desktops has no public API, so
  unlike a window move this one is executed by yabai's scripting addition inside Dock; when that addition is not
  loaded, the refusal is logged with yabai's own message and the desktop order is left alone. Releasing on the
  grabbed column, or travelling less than 6 points, is a click on the handle and moves nothing.
- **A drop opens files with the tile's app**, so it needs a target tile, that tile's window, the app's
  bundle URL, and at least one URL; a non-URL drag (text/image) or any missing piece is rejected (the drag
  snaps back).

## Test scenarios

Mirrors `DragAndDropResolverTests.swift` 1:1.

### A. Drag-over operation (deadzone, targeting, always-on timer)
- **testNoTargetReportsNoDrop** — off the grid (no tile) → `.noTarget`.
- **testTargetInDeadzoneLinksWithoutSelecting** — tile present but deadzone not cleared → `.inDeadzone` (no grab on appear).
- **testTargetChangeArmsTimer** — moving onto a different tile → `.track(restartTimer: true)`, regardless of distance.
- **testSameTargetWithinRadiusKeepsTimerRunning** — same tile, sub-radius jitter → `.track(restartTimer: false)`.
- **testSameTargetBeyondRadiusRearmsTimer** — same tile, left the radius → `.track(restartTimer: true)`.

### B. Auto-select timer reset radius (the 5px rule)
- **testNoAnchorAlwaysRearms** — `nil` anchor → re-arm.
- **testWithinResetRadiusDoesNotRearm** — moved 4px (radius 5) → no re-arm.
- **testAtResetRadiusRearms** — moved exactly 5px, and the 3-4-5 diagonal → re-arm (inclusive boundary).
- **testBeyondResetRadiusRearms** — moved 10px → re-arm.

### C. Mouse-up pass-through (the regression fix)
- **testPassesThroughMouseUpForUnseenDown** — a drag's down was never seen → yield the up (don't swallow the drop).
- **testSwallowsMouseUpForSeenDown** — a click's down was seen → route normally (not yielded).

### D. Drop validity
- **testDropNeedsTargetWindowBundleAndUrls** — target + window + bundle URL + ≥1 URL → drop.
- **testNoTargetRejectsDrop** — no target → reject.
- **testNoWindowRejectsDrop** — target without a window → reject.
- **testNoBundleUrlRejectsDrop** — app without a bundle URL → reject.
- **testNoUrlsRejectsDrop** — non-URL drag / empty pasteboard (0 URLs) → reject.

### E. Use-case integration (the discussed scenarios as decision sequences)
- **testUseCaseDragPresentWhenSwitcherAppears** — drag present on show → `.inDeadzone`; after clearing the deadzone → `.track`.
- **testUseCaseDropOnTileConcludes** — the regression: the tap yields the up (down unseen), and a valid target drops.
- **testUseCaseReleaseOnPaddingEndsDragWithoutOpening** — release on the padding / outside the panel: the up is yielded so the drag ends, but no target means nothing opens.
- **testUseCaseAutoSelectTimerSurvivesJitterButRearmsOnMove** — jitter keeps the timer; a real move re-arms it.

### F. Moving a window to another Space
- **testWindowDragPastThresholdSelectsTargetSpace** — a deliberate drag onto a tile of another Space targets that Space.
- **testWindowDragBelowThresholdStaysAClick** — a shorter gesture keeps its click meaning.
- **testWindowDragWithinTheSameSpaceDoesNotMove** — dropping inside the tile's own Space is not a move.
- **testWindowDragNeedsAMovableWindowAndBothSpaces** — a fullscreen window, or a missing source/target Space, rejects it.

### G. Moving a whole Space by its title bar
Dropped on the control past the last desktop instead of on a column, the card asks for a desktop of its own: yabai
creates one and the window is moved into it, which is why that control is also the way to split a crowded desktop
without going to Mission Control first. There is no column to aim at until it exists, so the card stays where it was
released and the grid shows it in the new column once the topology and the window's membership have been read back.

The desktop a card is dropped on is read from the pointer's column, never from the card under it: the dragged card
follows the pointer, so asking what is under the cursor would always answer with the desktop it came from. A desktop is
a column band, so releasing over its top edge, its cards or the blank strip below them all move the window there.

A dragged card is carried by the pointer, and the desktop it is over makes room: that column's cards from the row it
would be inserted at slide down, and the cards of the desktop it left slide up to close the hole. `insertionIndex`
decides the row — the count of cards whose centre is above the dragged one, which is what puts a card dragged past the
bottom at the end of the column.

While the handle is dragged, the desktop is carried as one block — its handle, its cards and its slot move together —
and the columns it passes slide into the place it left, animated, so the grid shows the arrangement the drop will
produce. Which column it trades with is decided by `nearestColumn`: the grabbed block's centre against the columns'
original centres, so the swap happens at the halfway point and a block dragged back returns the columns it passed.
Releasing on its own column is a click on the handle and puts everything back.

- **testColumnBandAnswersTheWholeDesktop** — a point across a desktop's whole band answers that desktop, so empty
  space below its cards is as good a drop target as a card is.
- **testColumnBandFallsBackToTheNearerColumnInsideTheGrid** — the gap between two columns answers the nearer one;
  outside the columns (including past the last one) nothing does.
- **testDraggedCardInsertsAfterTheCardsAboveIt** — the slot a dragged card opens is the row after however many cards
  sit above it, so dragging past the bottom of a column opens the slot after its last card.
- **testDraggedDesktopTargetsTheNearestColumn** — the grabbed desktop targets the column whose centre is nearest.
- **testDraggedDesktopOnTheBoundaryKeepsTheEarlierColumn** — exactly halfway keeps the earlier column, so it cannot
  flicker between two slots.
- **testDraggedDesktopStopsAtTheEnds** — past either end the outermost column is the target; no columns means none.
- **testTitleBarDragPastThresholdOnAnotherColumnIsAReorder** — a drag from one title bar to another column names both
  Spaces.
- **testTitleBarDragBackOnItsOwnColumnDoesNotReorder** — releasing on the grabbed column is a click, not a move.
- **testTitleBarDragBelowThresholdDoesNotReorder** — a shorter gesture stays a click on the handle.
- **testTitleBarDragNeedsAColumnAtBothEnds** — a release between columns (no target column) is not a reorder.

### H. Clicking a desktop's empty space
- **testClickOnAnotherDesktopsEmptySpaceSwitches** — a click that starts and ends on another desktop's empty space
  answers `.switchTo` that desktop.
- **testCardDraggedIntoBlankSpaceDoesNotSwitch** — a press that grabbed a card is a window move, never a switch.
- **testSwipeAcrossBlankSpaceDoesNotSwitch** — travel past the drag threshold is a drag, not a click.
- **testClickOnTheCurrentDesktopsEmptySpaceDismisses** — clicking where you already are answers `.dismiss`.
- **testClickOnBlankSpaceDismissesWithoutAKnownDesktop** — an unreadable current desktop still leaves the release a
  switch, since only the dismiss case needs the comparison.
- **testClickOffEmptySpaceDoesNothing** — nothing on empty space means no action.
