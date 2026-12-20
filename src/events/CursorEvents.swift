import Cocoa
import Carbon.HIToolbox.Events

class CursorEvents {
    static func stopForRecovery() {
        shouldBeEnabled = false
        movement.reset(enabledSince: nil)
        if let moveTap { CFMachPortInvalidate(moveTap) }
        if let eventTap { CFMachPortInvalidate(eventTap) }
    }

    private static var eventTap: CFMachPort!
    private static var moveTap: CFMachPort?
    static let movement = HoverMovement()
    private static var shouldBeEnabled: Bool!
    private static var mouseDownTarget: NSView?
    private static weak var mouseDownWindow: Window?
    private static var mouseDownPoint: CGPoint?
    /// Column of the title bar the press grabbed, if any: a title-bar gesture moves a whole desktop, and is told apart
    /// from a card drag by this rather than by the view under the pointer.
    private static var mouseDownTitleBarColumn: Int?
    /// Whether the press landed on the control that adds a desktop, and the one whose × it landed on.
    private static var mouseDownAddSpace = false
    /// Where the press landed, in the grid's coordinates. A dragged desktop or card follows the pointer measured from
    /// this point, so grabbing near its edge does not pull that edge to the cursor.
    private static var mouseDownOverlayPoint: CGPoint?
    private static var mouseDownCloseSpaceId: UInt64?
    private static var mouseDownInsideSearchField = false
    private static var searchHintClick = SearchDiscoveryPolicy.Click()
    /// true once the tap has observed a leftMouseDown since the switcher showed (reset per gesture and on
    /// each show). A drag from another app started before the switcher showed, so its down was never seen —
    /// that is how `handleLeftMouseUp` recognizes a drop's up and yields it (see `DragAndDropResolver`).
    private static var sawLeftMouseDown = false

    static func toggle(_ enabled: Bool) {
        guard enabled != shouldBeEnabled else { return }
        shouldBeEnabled = enabled
        resetDeadzone()
        if let moveTap { CGEvent.tapEnable(tap: moveTap, enable: enabled) }
        if enabled {
            sawLeftMouseDown = false // fresh session: a drag in flight when we show has no down we saw
            resetWindowDragState()
            searchHintClick = SearchDiscoveryPolicy.Click()
        }
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: enabled)
        }
    }

    static func reEnableTapIfNeeded() {
        _ = CGEvent.reEnableTapIfNeeded(moveTap, wanted: shouldBeEnabled)
        if CGEvent.reEnableTapIfNeeded(eventTap, wanted: shouldBeEnabled) {
            Logger.warning { "" }
        }
    }

    static func observe() {
        let eventMask = [CGEventType.leftMouseDown, CGEventType.leftMouseUp, CGEventType.leftMouseDragged, CGEventType.rightMouseDown, CGEventType.rightMouseUp, CGEventType.otherMouseDown, CGEventType.otherMouseUp].reduce(CGEventMask(0), { $0 | (1 << $1.rawValue) })
        eventTap = CGEvent.createRequiredTap(control: "mouse",
            tap: .cgSessionEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: handleEvent,
            runLoop: CFRunLoopGetMain())
        guard eventTap != nil else { return }
        // Clicks can be swallowed. A passive movement tap lets WindowServer publish the pointer even while AppKit is drawing.
        moveTap = CGEvent.createRequiredTap(control: "mouse", tap: .cgSessionEventTap, options: .listenOnly,
            eventsOfInterest: NSEvent.EventTypeMask.mouseMoved.rawValue, callback: handleMove,
            runLoop: BackgroundWork.keyboardAndMouseAndTrackpadEventsThread.runLoop)
        toggle(false)
    }

    // WindowServer can still publish the previous pointer position while delivering a new event.
    // Use the event's AppKit screen coordinates for every hit test in that gesture.
    private static let handleEvent: CGEventTapCallBack = { _, type, cgEvent, _ in
        switch type {
            case .leftMouseDown: return handleLeftMouseDown(cgEvent)
            case .leftMouseUp: return handleLeftMouseUp(cgEvent)
            case .leftMouseDragged: return handleLeftMouseDragged(cgEvent)
            case .rightMouseDown, .rightMouseUp: return handleRightClick(cgEvent)
            case .otherMouseDown: return handleOtherMouseDown(cgEvent)
            case .otherMouseUp: return handleOtherMouseUp(cgEvent)
            case .tapDisabledByUserInput, .tapDisabledByTimeout:
                if shouldBeEnabled { CGEvent.tapEnable(tap: eventTap!, enable: true) }
                return Unmanaged.passUnretained(cgEvent)
            default: return Unmanaged.passUnretained(cgEvent)
        }
    }

    private static func handleLeftMouseDown(_ cgEvent: CGEvent) -> Unmanaged<CGEvent>? {
        sawLeftMouseDown = true // this gesture's down is ours; its up is a click, not a foreign drop
        let screenPoint = cgEvent.unflippedLocation
        mouseDownPoint = screenPoint
        mouseDownTarget = nil
        mouseDownWindow = nil
        mouseDownTitleBarColumn = nil
        mouseDownAddSpace = false
        mouseDownCloseSpaceId = nil
        if searchHintClick.begin(inside: SearchDiscoveryHint.shared.contains(screenPoint)) {
            mouseDownInsideSearchField = false
            return Unmanaged.passUnretained(cgEvent)
        }
        if TilesView.hasMarkedText() || ContextMenuEvents.isMenuOpen { return Unmanaged.passUnretained(cgEvent) }
        let point = TilesPanel.shared.convertPoint(fromScreen: screenPoint)
        if isPointerInsideSearchField(point) {
            mouseDownInsideSearchField = true
            return Unmanaged.passUnretained(cgEvent)
        }
        mouseDownInsideSearchField = false
        guard isPointerInsideUi(point) else { return nil }
        let overlay = TilesView.thumbnailOverView
        let location = overlay.convert(point, from: nil)
        if movement.takePending() != nil { overlay.updateHover(at: screenPoint) }
        armGesture(at: location)
        return nil
    }

    private static func handleLeftMouseUp(_ cgEvent: CGEvent) -> Unmanaged<CGEvent>? {
        defer { resetWindowDragState() }
        let sawDown = sawLeftMouseDown
        sawLeftMouseDown = false
        let screenPoint = cgEvent.unflippedLocation
        if searchHintClick.end(inside: SearchDiscoveryHint.shared.contains(screenPoint)) {
            mouseDownTarget = nil
            return Unmanaged.passUnretained(cgEvent)
        }
        // a drag from another app ends with a leftMouseUp whose matching down we never saw (it happened
        // before the switcher showed). Don't swallow it, or the drop never concludes and the file stays
        // stuck on the cursor — whether released on a tile, the padding around the tiles, or outside the
        // panel. Let AppKit / the source app conclude the drop (see DragAndDropResolver).
        if DragAndDropResolver.passesThroughMouseUp(mouseDownWasSeen: sawDown) {
            return Unmanaged.passUnretained(cgEvent)
        }
        if TilesView.hasMarkedText() || ContextMenuEvents.isMenuOpen { return Unmanaged.passUnretained(cgEvent) }
        let point = TilesPanel.shared.convertPoint(fromScreen: screenPoint)
        if mouseDownInsideSearchField || isPointerInsideSearchField(point) {
            mouseDownInsideSearchField = false
            return Unmanaged.passUnretained(cgEvent)
        }
        if dismissMouseButton() == .left, dragDistance(screenPoint) < DragAndDropResolver.windowDragThreshold {
            mouseDownTarget = nil
            App.hideUi()
            return nil
        }
        guard isPointerInsideUi(point) else {
            if mouseDownTarget == nil { App.hideUi() }
            mouseDownTarget = nil
            return nil
        }
        if clickAddSpace(at: overlayLocation(screenPoint)) { return nil }
        if clickDestroySpace(at: overlayLocation(screenPoint)) { return nil }
        if reorderSpaceByTitleBar(fromColumn: mouseDownTitleBarColumn, at: overlayLocation(screenPoint),
            dragDistance: dragDistance(screenPoint)) { return nil }
        if switchSpaceFromBlankClick(at: overlayLocation(screenPoint), dragDistance: dragDistance(screenPoint)) {
            mouseDownTarget = nil
            return nil
        }
        if moveWindowToSpace(at: screenPoint) { return nil }
        let downTarget = mouseDownTarget
        mouseDownTarget = nil
        let overlay = TilesView.thumbnailOverView
        let location = overlay.convert(point, from: nil)
        if let button = overlay.findButton(location), button === downTarget, button.window_ === mouseDownWindow {
            button.onClick()
            return nil
        }
        if let target = overlay.findTarget(location), target === downTarget, target.window_ === mouseDownWindow {
            target.focusBoundWindow()
            return nil
        }
        return nil
    }

    /// The mouse button an always-shown switcher's slot chose as its exit, or nil when none is set. A left click
    /// that is really a drag is not an exit — moving a card must still work with the option on.
    private static func dismissMouseButton() -> ExitMousePreference? {
        guard let session = SwitcherSession.current else { return nil }
        let index = session.shortcutIndex
        guard Preferences.triggerMode(index) == .alwaysShown else { return nil }
        let button = Preferences.exitMouse(index)
        return button == .disabled ? nil : button
    }

    /// A tile dragged past `DragAndDropResolver.windowDragThreshold` follows the pointer, so the tile under the cursor
    /// is already highlighted when the button is released.
    private static func handleLeftMouseDragged(_ cgEvent: CGEvent) -> Unmanaged<CGEvent>? {
        guard sawLeftMouseDown else { return Unmanaged.passUnretained(cgEvent) }
        let point = cgEvent.unflippedLocation
        if mouseDownTitleBarColumn != nil { return dragSpaceTitleBar(to: point) }
        guard let tile = mouseDownTarget as? TileView, let window = mouseDownWindow,
              tile.window_ === window else { return Unmanaged.passUnretained(cgEvent) }
        guard dragDistance(point) >= DragAndDropResolver.windowDragThreshold else { return nil }
        // The tap swallowed the tile's down; keep the rest of its gesture out of AppKit as well.
        dragCard(to: overlayLocation(point))
        return nil
    }

    /// Carries the grabbed card with the pointer and marks the desktop it would land on. `location` is in the grid's
    /// coordinates.
    static func dragCard(to location: CGPoint) {
        guard let tile = mouseDownTarget as? TileView, let window = mouseDownWindow,
              tile.window_ === window else { return }
        TilesView.thumbnailOverView.setDraggingWindow(true)
        if !TilesView.isWindowDragActive {
            TilesView.beginWindowDrag(tile, grabbedAt: mouseDownOverlayPoint ?? location)
        }
        TilesView.updateWindowDrag(pointer: location)
        let target = TilesView.spaceId(inColumnBandAt: location)
        TilesView.setWindowDropTarget(spaceId: target == tile.spaceId ? nil : target)
        TilesView.setAddSpacePressed(TilesView.isAddSpaceBand(at: location))
    }

    /// A grabbed title bar carries its desktop sideways: the column under the pointer is where it would land, and the
    /// bar of that Space lights up as the target. Nothing is moved until the button is released.
    private static func dragSpaceTitleBar(to point: CGPoint) -> Unmanaged<CGEvent>? {
        guard dragDistance(point) >= DragAndDropResolver.windowDragThreshold else { return nil }
        dragSpaceTitleBar(toOverlayX: overlayLocation(point).x)
        return nil
    }

    /// Carries the grabbed desktop with the pointer, in the grid's coordinates. The block follows from where it was
    /// grabbed, so it does not jump to the cursor, and the columns it passes slide into the place it left.
    static func dragSpaceTitleBar(toOverlayX pointerX: CGFloat) {
        guard let source = mouseDownTitleBarColumn, let grabX = mouseDownOverlayPoint?.x,
              let spaceId = TilesView.spaceId(inColumn: source) else { return }
        if !TilesView.isSpaceDragActive { TilesView.beginSpaceDrag(spaceId: spaceId, pointerX: grabX) }
        TilesView.updateSpaceDrag(pointerX: pointerX)
    }

    /// The two controls drawn over the grid answer the press themselves; the rest of a title bar is the handle that
    /// carries its desktop, so a press on its × must not also arm a drag.
    /// Arms the gesture with whatever the press landed on: a window-control button, a card, or one of the controls
    /// drawn over the grid. `location` is in the grid's coordinates.
    static func armGesture(at location: CGPoint) {
        mouseDownOverlayPoint = location
        let overlay = TilesView.thumbnailOverView
        let button = overlay.findButton(location)
        mouseDownTarget = button ?? overlay.findTarget(location)
        mouseDownWindow = button?.window_ ?? (mouseDownTarget as? TileView)?.window_
        // A card or a window-control button answers the press itself; anything else may be a title bar or a control.
        guard mouseDownTarget == nil else { return }
        pressControl(at: location)
    }

    static func pressControl(at location: CGPoint) {
        mouseDownAddSpace = TilesView.isAddSpaceControl(at: location)
        mouseDownCloseSpaceId = TilesView.closeButtonSpaceId(at: location)
        TilesView.setCloseButtonPressed(mouseDownCloseSpaceId)
        TilesView.setAddSpacePressed(mouseDownAddSpace)
        if !mouseDownAddSpace && mouseDownCloseSpaceId == nil {
            mouseDownTitleBarColumn = TilesView.titleBarColumn(at: location)
        }
    }

    /// Creates a desktop for the dropped window. The desktop does not exist yet, so there is no column to settle into:
    /// the card stays under the pointer and the grid, once the new desktop is known, shows it in its new column.
    private static func moveToNewSpace(_ wid: CGWindowID, _ window: Window) -> Bool {
        TilesView.settleWindowDrag(moved: true)
        YabaiBridge.createSpace(withWindow: wid) { created, message in
            if !created {
                Logger.error { "could not move \(window.title) to a new Space: \(message)" }
                DispatchQueue.main.async {
                    TilesView.cancelPendingSettle()
                    App.refreshAfterSpaceChange()
                }
                return
            }
            // The topology and the window's membership both changed; this reads them back and repaints when it lands.
            DispatchQueue.main.async { Applications.syncSpacesState() }
        }
        return true
    }

    /// A click on the control past the last desktop adds one. Like every other click in the grid it is answered here,
    /// because the tap swallowed the down that AppKit would have needed. `location` is in the grid's coordinates.
    static func clickAddSpace(at location: CGPoint) -> Bool {
        guard mouseDownAddSpace else { return false }
        guard TilesView.isAddSpaceControl(at: location) else { return true }
        YabaiBridge.createSpace { created, message in
            guard created else {
                Logger.error { "could not create a Space: \(message)" }
                return
            }
            DispatchQueue.main.async { App.refreshAfterSpaceChange() }
        }
        return true
    }

    /// A click on a title bar's × deletes that desktop. The windows on it are kept: macOS moves them to a neighbouring
    /// desktop, so this never closes anything.
    static func clickDestroySpace(at location: CGPoint) -> Bool {
        guard let spaceId = mouseDownCloseSpaceId else { return false }
        guard TilesView.closeButtonSpaceId(at: location) == spaceId else { return true }
        YabaiBridge.destroySpace(spaceId: spaceId) { destroyed, message in
            guard destroyed else {
                Logger.error { "could not delete Space \(spaceId): \(message)" }
                return
            }
            DispatchQueue.main.async { App.refreshAfterSpaceChange() }
        }
        return true
    }

    /// A title-bar release moves the grabbed desktop to the column it was released on. `fromColumn` is what the press
    /// grabbed, and `location` is where the pointer let go, both in the grid's coordinates. Returns false only when the
    /// gesture never grabbed a title bar, so everything else keeps its click meaning.
    static func reorderSpaceByTitleBar(fromColumn: Int?, at location: CGPoint, dragDistance: CGFloat) -> Bool {
        guard let source = fromColumn else { return false }
        guard let target = TilesView.column(at: location),
              let move = DragAndDropResolver.spaceReorder(fromSpaceId: TilesView.spaceId(inColumn: source),
                  toSpaceId: TilesView.spaceId(inColumn: target), dragDistance: dragDistance) else { return true }
        // The columns are already arranged as the drop will leave them; the layout that follows the move only has to
        // confirm it.
        TilesView.endSpaceDrag()
        YabaiBridge.reorderSpace(fromSpaceId: move.from, toSpaceId: move.to) { moved, message in
            if !moved { Logger.error { "could not move the Space \(move.from) next to \(move.to): \(message)" } }
            // Refreshed either way: on success it confirms the arrangement the drag previewed, on failure it takes the
            // preview back off the screen.
            DispatchQueue.main.async { App.refreshAfterSpaceChange() }
        }
        return true
    }

    /// A release over a tile of another Space moves the pressed window there. Returns false for anything that is not a
    /// Space move, so the release keeps its click meaning.
    /// A plain click on a desktop's empty space — the strip below its cards, or the slot of a desktop with no window —
    /// switches to that desktop, or, on the desktop already on screen, just dismisses the switcher without focusing
    /// anything. Nothing was grabbed, so the release is not a drop; the press has to have started on empty space as
    /// well, or a card dragged into the blank area would switch desktop instead of moving its window.
    static func switchSpaceFromBlankClick(at location: CGPoint, dragDistance: CGFloat) -> Bool {
        let pressedOnEmptySpace = mouseDownTarget == nil && mouseDownTitleBarColumn == nil && !mouseDownAddSpace
            && mouseDownCloseSpaceId == nil
        guard let click = DragAndDropResolver.blankClick(pressedOnEmptySpace: pressedOnEmptySpace,
            releasedSpaceId: TilesView.blankSpaceId(at: location), currentSpaceId: Spaces.currentSpaceId,
            dragDistance: dragDistance) else { return false }
        // The panel goes first in both cases: what it lists belongs to the desktop being left, and a dismissal must not
        // wait on a process round trip.
        App.hideUi()
        guard case .switchTo(let spaceId) = click else { return true }
        YabaiBridge.focusSpace(spaceId: spaceId) { focused, message in
            guard !focused else { return }
            Logger.error { "could not switch to the Space \(spaceId): \(message)" }
        }
        return true
    }

    private static func moveWindowToSpace(at screenPoint: CGPoint) -> Bool {
        dropCard(at: overlayLocation(screenPoint), dragDistance: dragDistance(screenPoint))
    }

    /// Releases a dragged card at `location`, in the grid's coordinates: moves its window to that desktop when the
    /// release is a move — over empty space as much as over a card — and settles the card either way. Released on the
    /// control past the last desktop, it asks for a new desktop to be created for the window.
    static func dropCard(at location: CGPoint, dragDistance: CGFloat) -> Bool {
        guard let source = mouseDownTarget as? TileView, let window = source.window_,
              window === mouseDownWindow, let wid = window.cgWindowId,
              dragDistance >= DragAndDropResolver.windowDragThreshold, !window.isFullscreen else {
            TilesView.settleWindowDrag(moved: false)
            return false
        }
        if TilesView.isAddSpaceBand(at: location) { return moveToNewSpace(wid, window) }
        guard let destination = DragAndDropResolver.destinationSpace(sourceSpaceId: source.spaceId,
                  targetSpaceId: TilesView.spaceId(inColumnBandAt: location), dragDistance: dragDistance,
                  canMoveWindow: true),
              let destinationIndex = Spaces.idsAndIndexes.first(where: { $0.0 == destination })?.1 else {
            TilesView.settleWindowDrag(moved: false)
            return false
        }
        // The card settles into the desktop it was dropped on, which is where the grid shows it once the move lands.
        TilesView.settleWindowDrag(moved: true)
        // macOS keeps a tab group on one Space, so moving the drawn window carries its tabs along.
        YabaiBridge.moveWindow(wid, toSpaceIndex: destinationIndex) { moved, message in
            guard !moved else { return }
            Logger.error { "could not move window \(window.title) to Space \(destinationIndex): \(message)" }
            // The columns made room for a move that did not happen: the card slides home and a repaint puts every
            // other card back where it belongs.
            DispatchQueue.main.async {
                TilesView.cancelPendingSettle()
                App.refreshAfterSpaceChange()
            }
        }
        return true
    }

    /// The Space under the pointer, by the column it is in rather than by what is drawn there: the card being dragged
    /// follows the pointer, so asking which card is under it would always answer with the Space it came from.
    private static func spaceIdUnder(_ screenPoint: CGPoint) -> UInt64? {
        TilesView.spaceId(inColumnBandAt: overlayLocation(screenPoint))
    }

    private static func dragDistance(_ point: CGPoint) -> CGFloat {
        guard let mouseDownPoint else { return 0 }
        return hypot(point.x - mouseDownPoint.x, point.y - mouseDownPoint.y)
    }

    static func resetWindowDragState() {
        TilesView.thumbnailOverView.setDraggingWindow(false)
        TilesView.setSpaceDrag(sourceSpaceId: nil, targetSpaceId: nil)
        mouseDownTarget = nil
        mouseDownWindow = nil
        mouseDownPoint = nil
        mouseDownTitleBarColumn = nil
        mouseDownAddSpace = false
        mouseDownCloseSpaceId = nil
        mouseDownOverlayPoint = nil
        TilesView.endSpaceDrag()
        // Safety net: a gesture cut short (the session ends mid-drag) puts the card back where it came from.
        TilesView.settleWindowDrag(moved: false)
        TilesView.setWindowDropTarget(spaceId: nil)
        TilesView.setCloseButtonPressed(nil)
        TilesView.setAddSpacePressed(false)
    }

    /// The point in the overlay's coordinates, which is also the document's: every hit test over the grid (cards,
    /// columns, title bars, slots) is expressed in that space.
    static func overlayLocation(_ screenPoint: CGPoint) -> CGPoint {
        let overlay = TilesView.thumbnailOverView
        return overlay.convert(TilesPanel.shared.convertPoint(fromScreen: screenPoint), from: nil)
    }

    private static func handleRightClick(_ cgEvent: CGEvent) -> Unmanaged<CGEvent>? {
        if ContextMenuEvents.isMenuOpen { return Unmanaged.passUnretained(cgEvent) }
        if dismissMouseButton() == .right {
            if cgEvent.type == .rightMouseUp { App.hideUi() }
            return nil
        }
        if isPointerInsideUi(TilesPanel.shared.convertPoint(fromScreen: cgEvent.unflippedLocation)) {
            return Unmanaged.passUnretained(cgEvent)
        }
        return nil
    }

    /// must stay symmetric with `handleOtherMouseUp`: we always swallow the up (it's our close-window click),
    /// so letting the down through would leave WindowServer thinking the button is still held
    private static func handleOtherMouseDown(_ cgEvent: CGEvent) -> Unmanaged<CGEvent>? {
        if ContextMenuEvents.isMenuOpen { return Unmanaged.passUnretained(cgEvent) }
        return nil
    }

    private static func handleOtherMouseUp(_ cgEvent: CGEvent) -> Unmanaged<CGEvent>? {
        if ContextMenuEvents.isMenuOpen { return Unmanaged.passUnretained(cgEvent) }
        let screenPoint = cgEvent.unflippedLocation
        let point = TilesPanel.shared.convertPoint(fromScreen: screenPoint)
        let overlay = TilesView.thumbnailOverView
        let isMiddleButton = cgEvent.getIntegerValueField(.mouseEventButtonNumber) == 2
        if isMiddleButton, dismissMouseButton() == .middle {
            App.hideUi()
            return nil
        }
        if isPointerInsideUi(point), !SearchDiscoveryHint.shared.contains(screenPoint), isMiddleButton,
           let target = overlay.findTarget(overlay.convert(point, from: nil)),
           let window = target.window_ {
            window.isWindowlessApp ? window.application.quit() : window.close()
        }
        return nil
    }

    private static let handleMove: CGEventTapCallBack = { _, type, event, _ in
        if type == .mouseMoved {
            if movement.record(event.unflippedLocation, at: event.timestamp) {
                DispatchQueue.main.async { applyPendingHover() }
            }
        } else {
            DispatchQueue.main.async { reEnableTapIfNeeded() }
        }
        return Unmanaged.passUnretained(event)
    }

    static func applyPendingHover() {
        guard let point = movement.takePending(), SwitcherSession.isActive else { return }
        TilesView.thumbnailOverView.updateHover(at: point)
    }

    static func resetDeadzone() {
        movement.reset(enabledSince: shouldBeEnabled == true ? DispatchTime.now().uptimeNanoseconds : nil)
    }

    private static func isPointerInsideUi(_ point: CGPoint) -> Bool {
        TilesPanel.shared.contentLayoutRect.contains(point)
    }

    private static func isPointerInsideSearchField(_ point: CGPoint) -> Bool {
        let searchField = TilesView.searchField
        if searchField.isHidden { return false }
        return searchField.bounds.contains(searchField.convert(point, from: nil))
    }

}
