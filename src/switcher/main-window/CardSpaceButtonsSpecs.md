# CardSpaceButtons — Specs

## Summary

`CardSpaceButtons` is the pure decision layer behind the two Space buttons drawn on a window card: whether a window
can be sent to another Space, where the right-aligned pair sits next to the window controls, and which desktop
"move to last Space" targets. It holds no state and touches no AppKit view, yabai process, or Space topology; the
card overlay and `Window` turn its decisions into frames and yabai commands.

## Behavior & edge cases

- **Two Space buttons on every movable card.** A window card's hover controls include "Send to new Space" and
  "Move to last Space". They share the row with the four window controls (quit, close, minimize, fullscreen), but sit
  flush with the thumbnail's trailing edge. The new-Space button is to the left of the last-Space button.
- **Only real, non-fullscreen windows.** A windowless app has no window for yabai to move; a fullscreen window owns its
  Space and macOS refuses to move it between desktops. The buttons are hidden for those cards.
- **Right alignment with a graceful wrap.** The window controls keep starting at the leading edge (wrapping inside a
  very narrow thumbnail as before). The trailing pair is placed from the trailing edge inward on the same row. When
  the leading row has no room left for the pair with at least one button spacing between the groups, the pair moves to
  the row below the controls and stays right-aligned. An exact gap of one spacing still fits on the leading row.
- **Send to new Space** asks yabai to create a desktop at the end of the window's display and move the window into it
  (`yabai -m space --create`, then `yabai -m window <id> --space <new index>`), the same operation as dropping the card
  past the last desktop. After yabai succeeds the Space topology and the window's membership are read back so the open
  switcher shows the new column.
- **Move to last Space** sends the window to the last desktop of its display (the display comes from the window's
  Space membership). When that display is unknown it falls back to the last desktop overall. A window already on that
  desktop is left alone. The destination is addressed by the Space's yabai index, like every other window move.
- **Failures are logged, not hidden.** yabai's own message is logged when it refuses (missing executable, daemon or
  scripting addition, or a window it holds no accessibility reference for); the window stays where it was.

## Test scenarios

Mirrors `CardSpaceButtonsTests.swift` 1:1.

### A. When a window can be sent to another Space
- **testCanMoveNeedsARealWindowWithAnIdThatIsNotFullscreen** — only a real, non-fullscreen window with a WindowServer id is movable; each missing piece hides the buttons.

### B. Button layout
- **testTrailingPairSitsAtTheRightEdgeOnTheLeadingRow** — the four controls start at the leading edge and the Space pair ends flush with the trailing edge on the same row.
- **testTrailingPairStaysOnTheRowWhenTheGapIsExactlyOneSpacing** — the exact one-spacing gap keeps the pair on the leading row; one point narrower wraps it below.
- **testTrailingPairWrapsRightAlignedWhenTheLeadingRowIsFull** — a thumbnail too narrow for both groups moves the pair to the next row, still right-aligned.
- **testLeadingControlsWrapInsideANarrowThumbnailAndTrailingPairFollowsBelow** — when the leading controls themselves wrap, the trailing pair goes below their last row.
- **testNoTrailingButtonsProduceNoTrailingOrigins** — no trailing count yields an empty trailing list.

### C. Destination of "move to last Space"
- **testLastSpaceIsTheLastDesktopOfTheWindowsDisplay** — the destination is the last desktop of the window's display, not the last desktop of another display.
- **testLastSpaceFallsBackToTheOverallLastDesktop** — an unknown display falls back to the last desktop overall; no desktops at all yields no destination.
