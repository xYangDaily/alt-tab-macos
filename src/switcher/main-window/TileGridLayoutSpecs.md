# TileGridLayout — Specs

## Summary

The switcher draws its windows inside a scroll view, grouped into one vertical column per desktop. Each
column follows desktop order; a window assigned to multiple desktops gets a cell in each column. Every cell
is the same height and has its own width (a thumbnail's aspect ratio in **thumbnails** style, the icon plus
the title in **titles**, the icon alone in **appIcons**). A column takes the width of its widest cell.

`TileGridLayout` is that placement as arithmetic, extracted from `TilesView`. `TilesView` keeps the AppKit
half — binding window content, assigning frames, sizing the panel and the document view — and this owns
cell positions, desktop rows, document dimensions, viewport centering, and which appearance size the **auto**
setting settles on. Its generic grid helper remains covered for wrapping and direction-sensitive geometry.

The point of the split is that the grid can now be pinned at any width, any tile size, either writing
direction and any number of tiles, without a screen. Before it, every layout question had to be answered by
looking at a running switcher, which is why #6010 (a multi-line window title inflating the label height and
so every tile's height) shipped in every version from 10 onwards.

With a display delay, a subsequent summon can prepare thumbnail sizes and desktop-column positions while
Option is held. An unchanged layout can reuse its last plan. Preparation uses value snapshots and has no
access to the panel or keyboard. At the deadline the current window filter, order, Space topology,
thumbnail dimensions and viewport govern the first frame. If the prediction is late or its inputs differ,
the layout is computed immediately. A release during preparation keeps the usual dismissal and focus behavior.

### Coordinates

The document view is flipped, so **y grows downward**. A tile's frame always starts at its physical left
edge. Placement advances from the left in LTR. In RTL the same rows are mirrored so their first tile
starts at the right.

## Behavior & edge cases

- **A tile wraps when its far edge would pass `widthMax`**, measured with the padding that follows it. Both
  the projection and the row's y are floored, matching what shipped: a half-pixel of accumulated rounding
  must not push a row that fits onto the next one.
- **`maxY` always counts at least one row**, even with no tiles at all, because the panel reserves a row's
  height before it knows what is in it.
- **The document width includes the widest tile and its surrounding padding on every row.** A wider tile
  can open a later row after a narrow tile. A first oversized tile occupies row zero, with its full width
  in the document. An empty list alone has an empty row and zero content width.
- **Wrapping uses the same advance in both writing directions.** Mirror the completed positions against
  the layout width, or the document width for an oversized tile, so fractional widths wrap identically.
- **Each layout supplies the current physical column and row length to every icon label.** A change of
  width can turn the rightmost tile into the leftmost while all window indices stay the same. A long label
  grows inward from a row edge in either writing direction.
- **A row is centered only when it is narrower than the space it is given.** A full row's offset is zero,
  never negative, so no row is ever pulled backwards off the edge. Half-pixels round away from zero
  (`(22.5).rounded() == 23`), the same as the shipped code.
- **The viewport width sets the center of each row.** When search widens a short grid, its tiles stay
  centered under the search field.
- **RTL origins are translated from the maximum layout width into the final viewport before centering.**
  A short row must remain fully visible when the panel shrinks. The document is at least as wide as the
  viewport, including the search field's minimum width, so centered tiles stay inside its bounds.
  `testShortRtlRowRemainsInsideTheShrunkenViewport` and
  `testRtlSearchMinimumWidthKeepsTheShortRowCenteredAndVisible` pin both cases.
- **The auto size takes the first that fits, and the last one regardless.** `firstSizeThatFits` walks
  large → medium → small and stops at the first whose grid is no taller than the space available; if none
  fit, the smallest is used anyway. The measurement is a closure because the production caller has to apply
  the size to `Appearance` before it can measure it — which means the appearance is left on the size that is
  returned, and the closure is called once per candidate up to and including that one. Candidate layouts
  measure the displayed windows using the same widths as the final tiles, including placeholder geometry.
  Only the chosen size populates the tile views and prepares their drawing resources.

---

## Test scenarios

Coverage spans the grid, tile presentation and the actual AppKit panel.

### A. One row
- **testTilesAdvanceByTheirOwnWidthPlusPadding** — three tiles that fit sit on one row, each one width and
  one padding after the last; `rows` is a single row and `maxY` is one row tall.
- **testEmptyGridStillReservesOneRow** — no tiles → no origins, one empty row, `maxX` 0, `maxY` one row tall.
- **testSingleTileFillsTheGridExactly** — a tile whose far edge lands exactly on `widthMax` does not wrap.

### B. Wrapping
- **testATileThatWouldCrossTheEdgeStartsANewRow** — the third of three 40pt tiles in a 100pt grid drops to
  row 1 at the starting x, and `maxY` grows by one row.
- **testEachRowIsOneTileHeightPlusPaddingBelowTheLast** — four rows of one tile each are evenly spaced.
- **testSingleTileWiderThanTheGrid** — one 200pt tile in a 100pt viewport occupies row zero and makes a 210pt document including padding.

### C. Right to left
- **testRtlPlacesTilesFromTheRightEdge** — the same three tiles mirrored: origins measured from `widthMax`,
  same rows, same `maxX` and `maxY` as the LTR case.
- **testRtlWrapsWhenTheLeadingEdgeWouldPassZero** — the wrap test is the left edge, not the right.

### D. Tile size (the shape of #6010)
- **testATallerTileMovesEveryRowDownByTheDifference** — the grid is a pure function of `tileHeight`: adding
  38pt to it (the two extra line heights a three-line title added to `labelHeight`) moves row 1 down by
  exactly 38 and grows `maxY` by 76. This is how one window's title moved every other window's thumbnail.
- **testANarrowerGridWrapsSooner** — the same tiles at three widths produce 1, 2 and 3 rows.
- **testWiderTilesFitFewerPerRow** — the same grid width with wider tiles.

### E. Centering
- **testAFullRowIsNotMoved** — a row that already spans the width gets a zero offset.
- **testAShortRowIsCentered** — a half-empty last row is offset by half the slack, rounded away from zero.
- **testAnEmptyRowGetsNoOffset** — the empty input has a zero centering offset.
- **testARowWiderThanTheSpaceIsNotPulledBack** — the offset is clamped at zero, never negative.

### F. The auto size
- **testAutoTakesTheFirstSizeThatFits** — large is measured first and kept when its grid fits.
- **testAutoFallsThroughToTheNextSize** — large does not fit, medium does; both are measured, small is not.
- **testAutoKeepsTheSmallestWhenNothingFits** — every candidate is measured and the last one is returned.
- **testAutoMeasuresEachCandidateExactlyOnce** — the measurement has side effects in production
  (`Appearance.applySize`), so the call order and count are part of the contract.

### G. Reflow and the surrounding panel

- `TileGridLayoutTests` checks a live sequence of three widths with the same six slots, inward-facing
  long labels in both directions, a short singleton label, and a later row wider than the first.
  A deterministic matrix varies tile count, fractional widths, oversized tiles and viewport width.
- `PanelGeometryTests` observes actual AppKit setters on plain and titled panels, including when their
  content views have already been resized, after external movement, on offset screens and while search
  keeps its top center fixed.
- `AppearanceTests` covers the tile size bounds in landscape and portrait and fallback geometry when a
  thumbnail, window size or capture permission is missing. `TilePoolTests` covers the pool at launch and
  growth. `CoalescedWorkTests` covers published grid navigation and wrap. AltTab QA U-23 selects a tile
  whose row edge changed after a size switch and checks its displayed label frame. WL-25 compares drawn
  frames after multiline title changes, and DB-06 checks the icon style when switching shortcut slots.

### H. Desktop columns

- **One column per desktop**, in `Spaces.idsAndIndexes` order after the active space/screen preferences filter them.
  Windows retain their current configured order within each column; windows belonging to several desktops are repeated.
  A desktop with no window is kept only when `emptyColumnWidth` reserves room for it — the switcher does that, so an
  empty desktop stays visible and can receive a card dragged from another one; without a reserved width it is omitted.
- Each column stacks cells vertically, centers narrower cells within its widest cell, and contributes one
  cell to each navigation row it reaches. RTL mirrors the desktop columns. Overflow scrolls horizontally,
  and selection/navigation keep the chosen desktop identity when a window is repeated. `columnFrames` reports every
  column's outline and `emptyColumns` which of them has no window, so the shell can draw a slot and resolve the Space
  under any point of a column; `blankColumnFrames` reports the strip below a column's last card, which is the same
  Space and is marked so the user knows a card can be dropped there too. `dropStripHeight` reserves that strip under
  every column, so even the desktop with the most windows keeps a flat area — without it that desktop's column would
  end at its last card and the only drop target would be another card. `titleBarHeight` reserves a block above every
  column (`titleBarFrames`), which is where the desktop is named and grabbed: a Space has no handle of its own, and the
  cards below it are windows, so a title bar is the only place a "move this desktop" gesture can start. The block
  belongs to the column's Space for every other purpose too — a card released on it moves to that desktop — so the two
  areas resolve to the same Space and only the gesture that starts on the block is told apart.
- **One column belongs to no Space: the control that adds one** — a card dropped across its band asks for a new desktop
  for that window, so it takes the whole band rather than the drawn control. It is reported as
  `addSpaceFrame` instead of entering `columnFrames`. It is where a desktop is created, matching where desktops are
  otherwise managed; it is deliberately narrow, since a column-wide outline would read as a desktop with no window.
- **testDesktopColumnsGroupAndRepeatWindows** — source indexes repeat across ordered desktop columns and
  produce vertically stacked cells with horizontal navigation rows; an empty column adds no cells.
- **testDesktopColumnsUseTheirWidestTileAndMirrorInRtl** — each column uses its widest tile, centers narrower
  cells, and mirrors the desktop order in RTL.
- **testEmptyDesktopKeepsItsColumnWhenASlotWidthIsReserved** — with `emptyColumnWidth` set, a desktop with no window
  keeps a full-width column, is flagged in `emptyColumns`, and pushes the following columns right.
- **testEmptyDesktopIsDroppedWithoutASlotWidth** — with the default 0, such a desktop takes no room at all.
- **testBlankStripIsReportedBelowTheCardsOfAShorterColumn** — a column shorter than the tallest reports the strip below
  its last card in `blankColumnFrames`; a column with no card reports nothing, since its whole area is the slot.
- **testEveryColumnKeepsTheReservedDropStrip** — with `dropStripHeight` reserved, the tallest column still reports a
  strip of exactly that height in `blankColumnFrames`, so no desktop is left without a flat drop area.
- **testTitleBarIsReservedAboveEveryColumn** — with `titleBarHeight` reserved, one title-bar frame is reported per
  column, level with the top of the grid and as wide as its column, and the cards start below it.
- **testTitleBarIsReservedAboveAnEmptyColumn** — a desktop with no window gets a handle too, so the empty column can
  still be moved out of the way.
- **testBlankStripStartsUnderTheLastCardBelowTheTitleBar** — the blank part of a column is measured from the column's
  own top edge, so reserving the title bar does not make the strip start over the last card.
- **testAddControlGetsANarrowColumnAfterTheLastDesktop** — with `addSpaceWidth` reserved, `addSpaceFrame` reports the
  control's own narrow column past the last desktop, and the desktop columns keep their alignment with
  `columnSpaceIds`.
- **testAddControlIsOmittedWithoutAWidth** — the default 0 reports no control.
- **testAddControlMirrorsInRtl** — the control follows the desktop order in RTL, staying past the last column.
`reorderedColumnOrigins` answers where every column would sit if one were moved, using the same packing as
`columnFrames` — that is what lets a drag draw the arrangement the drop will produce without laying the grid out again.
`cardShiftOffsets` answers how far every card moves while one is carried to another desktop: the column it came from
closes the hole it left, and the column it is over opens a slot at the row it would be inserted at, so no card stays
covered for the length of the gesture. Both columns answer 0 while the drag is still over its own desktop, because the
order inside a desktop is the switcher's own sort — a slot opened there would promise a rearrangement the drop cannot
keep.

- **testReorderedColumnOriginsPackLikeTheRealLayout** — `reorderedColumnOrigins` repacks the columns exactly as
  `columnFrames` does for the drop (forward, backward, identity), and refuses an index that is not a column.
- **testReorderedColumnOriginsMirrorInRtl** — the same move packs towards the left in RTL.
- **testDraggedCardMakesRoomInTheTargetColumn** — the cards behind the dragged one move up to close the hole while the
  target column's cards from the insertion row move down; past the target's last card nothing moves there, and from the
  source's last row there is no hole to close.
- **testDraggedCardLeavesItsOwnColumnAlone** — a drag that stays over its own desktop moves nothing.
