import Cocoa
import Carbon.HIToolbox.Events
import ShortcutRecorder
import UniformTypeIdentifiers

enum SearchKeyResult {
    case handled
    case passToField
    case passToShortcuts
}

class TilesView {
    static var scrollView: ScrollView!
    static var contentView: EffectView!
    static var currentEffectViewKind: EffectViewKind?
    private static var cachedEffectViews: [EffectViewKind: EffectView] = [:]
    static var searchField = NSSearchField(frame: NSRect(x: 0, y: 0, width: 320, height: 30))
    static var noWindowLabel = NSTextField(labelWithString: NSLocalizedString("No Window", comment: ""))
    private(set) static var searchMode: SearchMode = .off
    static var rows = [[TileView]]()
    static var recycledViews = [TileView]()
    /// One per desktop without windows, pooled like the tiles.
    private static var spaceSlotViews = [SpaceSlotView]()
    /// One per laid-out desktop column: the block that names it and moves it, pooled like the tiles.
    private static var spaceTitleBars = [SpaceTitleBar]()
    /// The narrow column past the last desktop that creates one.
    private static let addSpaceButton = SpaceAddButton()
    private static var addSpaceFrame: CGRect?
    /// Every laid-out desktop column, cards or not, for resolving the Space under a drag.
    private static var columnSpaceIds = [UInt64]()
    private static var columnFrames = [CGRect]()
    private static var blankColumnFrames = [CGRect?]()
    private static var titleBarFrames = [CGRect]()
    /// Desktop names the user set through `yabai -m space --label`. Empty until the first query answers, and for the
    /// many users who never name a Space.
    private static var spaceNames = [UInt64: String]()

    /// A desktop being dragged. Every offset is measured from `frames`, the layout as it stood when the drag began, so
    /// a retarget mid-drag cannot accumulate drift from frames that are already moving.
    private struct SpaceDragPreview {
        let spaceId: UInt64
        let column: Int
        let frames: [CGRect]
        let pointerStartX: CGFloat
        var targetColumn: Int
        /// The offset already applied to each column.
        var applied: [CGFloat]
    }
    private static var spaceDrag: SpaceDragPreview?

    /// A card being dragged towards another desktop. It follows the pointer while the two columns involved rearrange
    /// themselves: the one it came from closes the hole, the one it is over opens a slot. Every offset is measured from
    /// the frames taken when the gesture began, so a retarget mid-drag cannot accumulate drift.
    private struct WindowDrag {
        let view: TileView
        let frame: CGRect
        let grabOffset: CGPoint
        /// The cards of each column in row order, and the frames they had when the drag began.
        let cards: [[TileView]]
        let frames: [[CGRect]]
        /// The distance between two rows, which is what a card moves by to make room.
        let pitch: CGFloat
        let sourceColumn: Int
        let sourceRow: Int
        var targetColumn: Int
        var insertionRow: Int
        /// The offset already applied to each card, by column and row.
        var applied: [[CGFloat]]
    }
    private static var windowDrag: WindowDrag?
    /// A card released over another desktop, waiting for a layout that reflects the move.
    ///
    /// The layout that follows the move has the last word on where a card belongs — the window order decides its row,
    /// not the slot the drag opened — so the tile is animated from where it was released to the frame the layout gives
    /// it. Animating to a guessed slot first is what made a dropped card settle into one row and then jump to another.
    private struct PendingSettle {
        let wid: CGWindowID
        /// Where the pointer let go of the card.
        let releasedAt: CGPoint
        /// Where the card was before the drag, which is where a refused move puts it back.
        let home: CGPoint
        /// The desktop it came from: a layout still showing the card there has not seen the move yet.
        let fromSpaceId: UInt64?
    }
    private static var pendingSettle: PendingSettle?
    static var thumbnailsWidth = CGFloat(0.0)
    static var thumbnailsHeight = CGFloat(0.0)
    static var layoutCache = LayoutCache()
    static var thumbnailUnderLayer = TileUnderLayer()
    static var thumbnailOverView = TileOverView()
    private static var initialized = false

    static func initialize() {
        guard !initialized else { return }
        configureSearchField()
        configureNoWindowLabel()
        updateBackgroundView()
        initialized = true
        growPoolToCoverWindows()
        Self.updateCachedSizes()
    }

    static func growPoolToCoverWindows() {
        let tileCount = gridItems().columns.reduce(0) { $0 + $1.sourceIndexes.count }
        growPoolToCoverTiles(tileCount)
    }

    private static func growPoolToCoverTiles(_ tileCount: Int) {
        let count = TilePool.tilesToAdd(poolSize: recycledViews.count, windowCount: tileCount, uiIsBuilt: initialized)
        (0..<count).forEach { _ in recycledViews.append(TileView()) }
    }

    static var isSearchModeOn: Bool { searchMode != .off }
    static var isSearchEditing: Bool { searchMode == .editing }

    static func startSearchSession(_ startInSearchMode: Bool) {
        Windows.updateSearchQuery("")
        searchMode = SearchModeResolver.startMode(startInSearch: startInSearchMode)
    }

    static func prepareSearchFieldForPresentation(_ session: SwitcherSession) {
        let query = session.searchQuery
        if searchField.stringValue != query { searchField.stringValue = query }
        updateSearchFieldEditability()
    }

    static func endSearchSession() {
        MainThreadStall.step()
        Windows.updateSearchQuery("")
        TilesPanel.shared.resetFrozenPosition()
        searchMode = .off
        // A drop the layout never got to confirm would otherwise animate a card from a stale point on the next summon.
        pendingSettle = nil
        takeTheCaretFromTheField()
    }

    /// The counterpart to `giveTheFieldTheCaret`, and a turn late for the mirror reason: clearing the field
    /// and dropping its editability resigns it as first responder, and AppKit answers that by DEACTIVATING
    /// the system text-input context, a synchronous XPC to the input-method services (`CursorUIViewService`,
    /// `CharacterPalette`). Measured 4-7ms on macOS 26.6.2, but it is unbounded: on one user's machine it
    /// returned only by timing out after 3.0s, and the whole dismissal sat behind it (#5981). Callers run it
    /// last, behind whatever the user is actually waiting for: the panel hiding, or the re-layout that puts
    /// the unfiltered list back.
    /// `focusingSelectedTile` moves the tile focus into the same deferred turn: handing first responder to the
    /// tile resigns the field just the same.
    private static func takeTheCaretFromTheField(focusingSelectedTile: Bool = false) {
        let owner = SwitcherSession.current
        DispatchQueue.main.async { [weak owner] in
            guard SwitcherSession.current === owner, searchMode == .off else { return } // search restarted meanwhile and owns the field now
            if focusingSelectedTile && SwitcherSession.current != nil { focusSelectedTileIfPossible() }
            searchField.stringValue = ""
            updateSearchFieldEditability()
        }
    }

    static func toggleSearchModeFromShortcut() {
        switch SearchModeResolver.toggle(mode: searchMode) {
            case .enterEditing: enableSearchEditing()
            case .disable: disableSearchMode()
        }
    }

    static func disableSearchMode() {
        MainThreadStall.step()
        guard SearchModeResolver.disable(mode: searchMode) == .exitToOff else { return }
        TilesPanel.shared.resetFrozenPosition()
        searchMode = .off
        clearHover()
        Windows.updateSearchQuery("")
        App.refreshUiAfterSearchChange()
        takeTheCaretFromTheField(focusingSelectedTile: true)
    }

    static func enableSearchEditing() {
        MainThreadStall.step()
        switch SearchModeResolver.enableEditing(mode: searchMode, canSearch: ProFeature.searchInSwitcher.attemptUse()) {
            case .placeCaretOnly:
                giveTheFieldTheCaret()
            case .enterEditing:
                SearchDiscoveryHint.shared.cancel()
                searchMode = .editing
                updateSearchFieldEditability()
                SwitcherSession.current?.forceDoNothingOnRelease = true
                clearHover()
                stopKeyRepeatTimers()
                App.refreshUiAfterSearchChange()
                giveTheFieldTheCaret()
            default:
                return
        }
    }

    /// The show-path twin of `endSearchSession`: making the field first responder ACTIVATES the system
    /// text-input context, the same synchronous XPC whose deactivation timed out for 3.0s in #5981. It runs
    /// a runloop turn late so the CoreAnimation transaction that reveals the panel commits first —
    /// `TilesPanel.show()` has only SET alpha at this point, so a stall here would keep the old frame on
    /// screen. Measured under 1ms on macOS 26.6.2; the deferral is for the tail, not the median.
    private static func giveTheFieldTheCaret() {
        DispatchQueue.main.async { [weak session = SwitcherSession.current] in
            guard let session, SwitcherSession.current === session, session.gridIsPresented, searchMode == .editing else { return }
            giveTheFieldTheCaretNow()
        }
    }

    /// Until the deferred pass above runs, the field is not first responder and a typed key would go to the
    /// panel instead. It normally wins that race by a wide margin (measured 5-9ms, and 77ms on the first
    /// summon of a launch where the main thread is still busy discovering windows), but the user is waiting
    /// for this keystroke, so close the window rather than bet on it. A no-op once the field already has it:
    /// past that point the selection belongs to the user, and moving it is what broke ⌘A (#6019). See
    /// `SearchFieldEditing`.
    static func giveTheFieldTheCaretNow() {
        let intent = SearchFieldEditing.caretIntent(mode: searchMode, fieldOwnsCaret: fieldOwnsTheCaret())
        guard intent == .takeCaretAndCollapseToEnd else { return }
        TilesPanel.shared.makeFirstResponder(searchField)
        placeSearchCaretAtEnd()
    }

    private static func fieldOwnsTheCaret() -> Bool {
        guard let editor = searchField.currentEditor() else { return false }
        return TilesPanel.shared.firstResponder === editor
    }

    static func handleSearchEditingKeyDown(_ event: NSEvent) -> SearchKeyResult {
        let isPrintable = eventProducesText(event)
        let decision = SearchModeResolver.routeKey(
            hasMarkedText: hasMarkedText(),
            isMenuOpen: ContextMenuEvents.isMenuOpen,
            arrow: arrowCycleDirection(event.keyCode),
            isTab: Int(event.keyCode) == kVK_Tab,
            matchesShortcut: matchesAnyWhenActiveShortcut(event, isPrintable))
        switch decision {
            case .cycleSelection(let direction):
                App.cycleSelection(cycleToDirection(direction))
                return .handled
            case .handled: return .handled
            case .passToShortcuts: return .passToShortcuts
            case .passToField: return .passToField
        }
    }

    private static func arrowCycleDirection(_ keyCode: UInt16) -> CycleDirection? {
        switch Int(keyCode) {
            case kVK_LeftArrow: return .left
            case kVK_RightArrow: return .right
            case kVK_UpArrow: return .up
            case kVK_DownArrow: return .down
            default: return nil
        }
    }

    static func cycleToDirection(_ direction: CycleDirection) -> Direction {
        switch direction {
            case .left: return .left
            case .right: return .right
            case .up: return .up
            case .down: return .down
        }
    }

    private static func configureNoWindowLabel() {
        noWindowLabel.textColor = .secondaryLabelColor
        noWindowLabel.font = .systemFont(ofSize: 13)
        noWindowLabel.alignment = .center
        noWindowLabel.isHidden = true
    }

    private static func configureSearchField() {
        searchField.applySearchStyle()
        searchField.usesSingleLineMode = true
        searchField.target = Self.self
        searchField.action = #selector(Self.searchFieldChanged(_:))
        NotificationCenter.default.addObserver(forName: NSControl.textDidChangeNotification, object: searchField, queue: .main) { _ in
            updateSearchQuery(searchField.stringValue)
        }
        updateSearchFieldEditability()
    }

    @objc private static func searchFieldChanged(_ sender: NSSearchField) {
        updateSearchQuery(sender.stringValue)
    }

    private static func updateSearchQuery(_ query: String) {
        if (SwitcherSession.current?.searchQuery ?? "") == query { return }
        if !query.isEmpty { UsageStats.recordSearchIfFirst() }
        clearHover()
        Windows.updateSearchQuery(query)
        stopKeyRepeatTimers()
        App.refreshUiAfterSearchChange()
    }

    private static func clearHover() {
        guard let session = SwitcherSession.current, session.hoveredIndex != nil else { return }
        thumbnailOverView.resetHoveredWindow()
    }

    private static func stopKeyRepeatTimers() {
        let shortcutIndex = SwitcherSession.current?.shortcutIndex ?? 0
        KeyRepeatTimer.stopTimerForRepeatingKey(Preferences.indexToName("nextWindowShortcut", shortcutIndex))
        KeyRepeatTimer.stopTimerForRepeatingKey("previousWindowShortcut")
    }

    private static func focusSelectedTileIfPossible() {
        guard let session = SwitcherSession.current,
              let tile = boundTile(session.selectedTarget, session.selectedIndex, spaceId: session.selectedSpaceId),
              tile.window != nil else { return }
        TilesPanel.shared.makeFirstResponder(tile)
    }

    /// AppKit selects the whole content when a text field becomes first responder, so the keystroke that
    /// made us take the caret would REPLACE what is already in the field. Collapse to the end instead.
    /// Only ever runs on the turn we take the caret; see `giveTheFieldTheCaretNow`.
    private static func placeSearchCaretAtEnd() {
        guard let editor = searchField.currentEditor() else { return }
        editor.selectedRange = SearchFieldEditing.endOfText(length: searchField.stringValue.utf16.count)
    }

    static func hasMarkedText() -> Bool {
        (searchField.currentEditor() as? NSTextView)?.hasMarkedText() == true
    }

    /// While editing the search field, any when-active shortcut (close / minimize / quit / fullscreen /
    /// hide / focus / cancel / search) can be triggered by re-pressing the hold modifiers (e.g.
    /// Cmd+Option+W); a bare printable key still types into the field. `Preferences.staticShortcutKeys`
    /// is the single source of truth for the set. See `SearchModeResolver.editingShortcutMatch`.
    private static func matchesAnyWhenActiveShortcut(_ event: NSEvent, _ isPrintable: Bool) -> Bool {
        Preferences.staticShortcutKeys.contains { matchesShortcut(event, $0, isPrintable) }
    }

    private static func matchesShortcut(_ event: NSEvent, _ shortcutId: String, _ isPrintable: Bool) -> Bool {
        guard let shortcut = ControlsTab.shortcuts[shortcutId]?.shortcut else { return false }
        if shortcut.keyCode == .none || shortcut.carbonKeyCode != UInt32(event.keyCode) { return false }
        let shortcutIndex = SwitcherSession.current?.shortcutIndex ?? 0
        let holdModifiers = ControlsTab.shortcuts[Preferences.indexToName("holdShortcut", shortcutIndex)]?.shortcut.carbonModifierFlags.cleaned() ?? 0
        let eventModifiers = cocoaToCarbonFlags(event.modifierFlags).cleaned()
        let shortcutModifiers = shortcut.carbonModifierFlags.cleaned()
        let hasCommandModifier = (shortcutModifiers & (UInt32(cmdKey) | UInt32(controlKey))) != 0
        return SearchModeResolver.editingShortcutMatch(
            eventModifiers: eventModifiers,
            shortcutModifiers: shortcutModifiers,
            holdModifiers: holdModifiers,
            isPrintable: isPrintable,
            shortcutHasCommandModifier: hasCommandModifier)
    }

    /// Whether this key-down inserts text into the field (a letter / digit / punctuation / space) as
    /// opposed to a control key (Escape / Return / Tab / arrows / function keys). Lets a plain typed
    /// key beat a when-active shortcut bound to it. See `SearchModeResolver.editingShortcutMatch`.
    private static func eventProducesText(_ event: NSEvent) -> Bool {
        guard let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first else { return false }
        let v = scalar.value
        if v < 0x20 || v == 0x7F { return false }      // C0 control characters + delete
        if v >= 0xF700 && v <= 0xF8FF { return false } // arrows / function keys (NSEvent reserved range)
        return true
    }

    private static func updateSearchFieldEditability() {
        let editable = SearchModeResolver.isFieldEditable(searchMode)
        searchField.isEditable = editable
        searchField.isSelectable = editable
        if SwitcherSession.isActive {
            MainMenu.toggleEditMenu(editable)
        }
    }

    /// A title label is always drawn on one line, so its height is a property of the FONT and of nothing
    /// else. Measuring it off a tile's own label made it a property of that window's title instead:
    /// `NSCell.cellSize.height` grows by one line height per line break in the string, so a single window
    /// titled with a multi-line string made every tile in the grid that much taller and pushed the
    /// thumbnails down inside them (#6010). `WindowTitle` keeps such a string out of the model; this keeps
    /// the metric out of reach of whatever does get in.
    private static let labelHeightProbe = TileTitleView(font: Appearance.font)

    static func labelLineHeight() -> CGFloat {
        labelHeightProbe.font = Appearance.font
        labelHeightProbe.stringValue = "Ag"
        return labelHeightProbe.cell!.cellSize.height
    }

    private static var textMetrics = [NSFont: (height: CGFloat, readableWidth: CGFloat?)]()
    private static var symbolAppearance: (size: CGFloat, color: NSColor)?

    private static func updateTextMetrics() {
        let font = Appearance.font
        let metrics = textMetrics[font] ?? (labelLineHeight(), TileView.widthOfComfortableReadability())
        textMetrics[font] = metrics
        layoutCache.labelHeight = metrics.0
        layoutCache.comfortableReadabilityWidth = metrics.1
    }

    static func updateCachedSizes() {
        guard let firstView = TilesView.recycledViews.first else { return }
        updateTextMetrics()
        let iconCellSize = firstView.statusIcons.iconCellSize
        layoutCache.iconWidth = iconCellSize.width
        layoutCache.iconHeight = iconCellSize.height
        if let previous = symbolAppearance, previous.size == Appearance.fontHeight, previous.color == Appearance.fontColor { return }
        symbolAppearance = (Appearance.fontHeight, Appearance.fontColor)
        TileFontIconView.symbolCache.removeAll(keepingCapacity: true)
        let spaceNumberStrings = (0...19).map { StatusIconsView.symbolForSpace($0) }
        TileFontIconView.warmCaches(symbols: [.circledPlusSign, .circledMinusSign, .circledSlashSign, .circledStar], extraStrings: spaceNumberStrings, size: Appearance.fontHeight, color: Appearance.fontColor)
    }

    static func updateBackgroundView() {
        let kind = requiredEffectViewKind()
        contentView = cachedEffectView(for: kind)
        currentEffectViewKind = kind
        let host = contentView.hostView
        scrollView?.removeFromSuperview()
        scrollView = ScrollView()
        if searchMode != .off {
            host.addSubview(searchField)
        } else {
            searchField.removeFromSuperview()
        }
        host.addSubview(scrollView)
        host.addSubview(noWindowLabel)
    }

    static func swapBackgroundViewIfNeeded() {
        guard contentView != nil else { return }
        let desired = requiredEffectViewKind()
        guard desired != currentEffectViewKind else { return }
        let newView = cachedEffectView(for: desired)
        currentEffectViewKind = desired
        let host = newView.hostView
        if searchField.superview === contentView.hostView {
            host.addSubview(searchField)
        }
        host.addSubview(scrollView)
        host.addSubview(noWindowLabel)
        contentView = newView
        TilesPanel.shared.contentView = newView
    }

    private static func cachedEffectView(for kind: EffectViewKind) -> EffectView {
        if let cached = cachedEffectViews[kind] {
            cached.updateAppearance()
            return cached
        }
        let view = makeEffectView(for: kind)
        cachedEffectViews[kind] = view
        return view
    }

    static func reset() {
        // it would be nicer to remove this whole "reset" logic, and instead update each component to check Appearance properties before showing
        // Maybe in some Appkit willDraw() function that triggers before drawing it
        textMetrics.removeAll(keepingCapacity: true)
        NSScreen.updatePreferred()
        Appearance.update()
        // thumbnails are captured continuously. They will pick up the new size on the next cycle
        TilesPanel.updateMaxPossibleThumbnailSize()
        // app icons are captured once at launch; we need to manually update them if needed
        let old = TilesPanel.maxPossibleAppIconSize.width
        TilesPanel.updateMaxPossibleAppIconSize()
        if old != TilesPanel.maxPossibleAppIconSize.width {
            Applications.updateAppIcons()
        }
        updateBackgroundView()
        TilesPanel.shared.contentView = contentView
        // Reuse the pooled tiles instead of reallocating them: recreating freed the tooltip-owning
        // subviews while NSToolTipManager still referenced them, crashing when an in-flight tooltip
        // timer fired. reapplyAppearance() refreshes the construction-time appearance state in place.
        for view in TilesView.recycledViews {
            view.reapplyAppearance()
        }
        thumbnailUnderLayer = TileUnderLayer()
        thumbnailOverView = TileOverView()
        thumbnailOverView.scrollView = scrollView
        cachedSearchBarHeight = nil
        Self.updateCachedSizes()
    }

    private static weak var visibleIconLabel: TileView?

    /// The displayed grid can still have the previous order while a structural repaint is pending.
    /// A recycled tile can only receive the scroll, label or first responder for its bound destination.
    private static func boundTile(_ id: String?, _ index: Int?, spaceId: UInt64? = nil) -> TileView? {
        guard let id else { return nil }
        if let spaceId,
           let tile = TilePool.displayedTile(in: recycledViews, document: scrollView?.documentView, at: index,
            matching: { $0.window_?.id == id && $0.spaceId == spaceId }) {
            return tile
        }
        return TilePool.displayedTile(in: recycledViews, document: scrollView?.documentView, at: index) {
            $0.window_?.id == id
        }
    }

    static func tilesDisplaying(_ window: Window) -> [TileView] {
        guard let document = scrollView?.documentView else { return [] }
        return recycledViews.filter { $0.window_ === window && $0.superview === document }
    }

    static func presentSelection(_ session: SwitcherSession, scrollTo: String?) {
        let focused = boundTile(session.selectedTarget, session.selectedIndex, spaceId: session.selectedSpaceId)
        let hovered = boundTile(session.hoveredTarget, session.hoveredIndex, spaceId: session.hoveredSpaceId)
        if Preferences.effectiveAppearanceStyle(session.shortcutIndex) == .appIcons {
            let label = hovered ?? focused
            if visibleIconLabel !== label { visibleIconLabel?.label.isHidden = true }
            label?.showAppIconsLabel()
            visibleIconLabel = label
        } else {
            visibleIconLabel = nil
        }
        thumbnailUnderLayer.updateHighlight(focusedView: focused, hoveredView: hovered !== focused ? hovered : nil)
        if thumbnailOverView.previousTarget !== hovered { thumbnailOverView.previousTarget = nil }
        if let hovered {
            if thumbnailOverView.isShowingWindowControls { thumbnailOverView.showWindowControls(for: hovered) }
        } else if thumbnailOverView.isShowingWindowControls {
            thumbnailOverView.hideWindowControls()
        }
        if let id = scrollTo, let focused, focused.window_?.id == id {
            scrollView.contentView.scrollToVisible(focused.frame)
        }
    }

    static func requestTileResponder(_ id: String?, _ session: SwitcherSession) {
        guard let id else { return }
        session.responderTarget = id
        guard !session.responderScheduled, TilesPanel.shared.isKeyWindow, !isSearchEditing else { return }
        session.responderScheduled = true
        // AppKit can delay showing the panel if a tile takes first responder before it is on screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(10)) { [weak session] in
            guard let session, SwitcherSession.current === session else { return }
            session.responderScheduled = false
            guard session.gridIsPresented, !isSearchEditing, TilesPanel.shared.isKeyWindow, let id = session.responderTarget,
                  id == session.selectedTarget || id == session.hoveredTarget,
                  let tile = boundTile(id, id == session.selectedTarget ? session.selectedIndex : session.hoveredIndex,
                    spaceId: id == session.selectedTarget ? session.selectedSpaceId : session.hoveredSpaceId),
                  tile.window != nil, TilesPanel.shared.firstResponder !== tile else { return }
            TilesPanel.shared.makeFirstResponder(tile)
        }
    }

    private static var lastPlan: TileGridLayout.Plan?
    private static var preparedPlan: TileGridLayout.Plan?

    /// Only value snapshots leave main. Cap the input path; larger lists are planned at reveal.
    /// A late result cannot order a panel, and its inputs are checked again against the live model.
    static func prepareGridDuringDelay(_ session: SwitcherSession) {
        preparedPlan = nil
        guard let lastPlan, Windows.list.count <= 256, session.searchQuery.isEmpty else { return }
        let items = gridItems()
        guard !lastPlan.matches(items.sources, lastPlan.metrics, columns: items.columns) else { return }
        let metrics = lastPlan.metrics
        let shortcut = session.shortcutIndex
        DispatchQueue.global(qos: .utility).async { [weak session] in
            let plan = TileGridLayout.Plan(items.sources, metrics, columns: items.columns)
            DispatchQueue.main.async {
                guard let session, SwitcherSession.current === session, session.shortcutIndex == shortcut, !session.gridIsPresented else { return }
                preparedPlan = plan
            }
        }
    }

    private struct GridItems {
        let sources: [TileGridLayout.Source]
        let windowIndexes: [Int]
        let columns: [TileGridLayout.Column]
    }

    private static func gridItems() -> GridItems {
        var sources = [TileGridLayout.Source]()
        var windowIndexes = [Int]()
        for (index, window) in Windows.list.enumerated() where Windows.shouldDisplay(window) {
            sources.append(TileView.thumbnailSource(window))
            windowIndexes.append(index)
        }
        let shortcutIndex = SwitcherSession.activeShortcutIndex
        let spacesToShow = Preferences.spacesToShow[shortcutIndex]
        let visibleSpaces = Set(Spaces.visibleSpaces)
        var spaces = Spaces.idsAndIndexes.map(\.0)
        if spaces.isEmpty { spaces = [Spaces.currentSpaceId] }
        if Preferences.screensToShow[shortcutIndex] == .showingAltTab,
           let uuid = NSScreen.preferred.cachedUuid(),
           let preferredScreenSpaces = Spaces.screenSpacesMap[uuid] {
            let preferredSpaceIds = Set(preferredScreenSpaces)
            spaces = spaces.filter { preferredSpaceIds.contains($0) }
        }
        spaces = spaces.filter {
            switch spacesToShow {
                case .all: return true
                case .visible: return visibleSpaces.contains($0)
                case .nonVisible: return !visibleSpaces.contains($0)
            }
        }
        var sourceIndexesBySpace = Array(repeating: [Int](), count: spaces.count)
        for sourceIndex in sources.indices {
            let window = Windows.list[windowIndexes[sourceIndex]]
            var belongsToSpace = false
            for index in spaces.indices where window.spaceIds.contains(spaces[index]) {
                sourceIndexesBySpace[index].append(sourceIndex)
                belongsToSpace = true
            }
            if !belongsToSpace, let fallback = spaces.firstIndex(of: Spaces.currentSpaceId) ?? spaces.indices.first {
                sourceIndexesBySpace[fallback].append(sourceIndex)
            }
        }
        // A desktop with no window keeps its column: the grid draws an empty slot for it, which is where a card
        // dragged out of another desktop is dropped.
        let columns = spaces.indices.map { index in
            TileGridLayout.Column(spaceId: spaces[index], sourceIndexes: sourceIndexesBySpace[index])
        }
        return GridItems(sources: sources, windowIndexes: windowIndexes, columns: columns)
    }

    private static func gridPlan(_ items: GridItems, _ widthMax: CGFloat) -> TileGridLayout.Plan {
        let metrics = TileView.gridMetrics(widthMax, TileView.height(layoutCache.labelHeight))
        if let plan = preparedPlan, plan.matches(items.sources, metrics, columns: items.columns) { return plan }
        if let plan = lastPlan, plan.matches(items.sources, metrics, columns: items.columns) { return plan }
        return TileGridLayout.Plan(items.sources, metrics, columns: items.columns)
    }

    static func updateItemsAndLayout(_ preservedScrollOrigin: CGPoint?) {
        let items = gridItems()
        var widthMax = TilesPanel.maxThumbnailsWidth().rounded()
        if Preferences.effectiveAppearanceSize(SwitcherSession.activeShortcutIndex) == .auto {
            resolveAutoSize(widthMax, items)
            Self.updateCachedSizes()
            widthMax = TilesPanel.maxThumbnailsWidth().rounded()
        }
        let plan = gridPlan(items, widthMax)
        preparedPlan = nil
        growPoolToCoverTiles(plan.cellSourceIndexes.count)
        if layoutTileViews(plan, items) {
            lastPlan = plan
            layoutParentViews(plan, layoutCache.labelHeight)
            publishNavigation(plan)
            if let preservedScrollOrigin {
                restoreScrollOrigin(preservedScrollOrigin)
            } else if !plan.metrics.isLeftToRight {
                restoreScrollOrigin(CGPoint(x: plan.layout.maxX - plan.viewportWidth, y: 0))
            }
        }
    }

    static func currentScrollOrigin() -> CGPoint {
        return scrollView.contentView.bounds.origin
    }

    private static func restoreScrollOrigin(_ scrollOrigin: CGPoint) {
        guard let documentView = scrollView.documentView else { return }
        let visibleSize = scrollView.contentView.bounds.size
        let documentSize = documentView.frame.size
        let maxX = max(0, documentSize.width - visibleSize.width)
        let maxY = max(0, documentSize.height - visibleSize.height)
        let clampedOrigin = CGPoint(x: min(max(0, scrollOrigin.x), maxX), y: min(max(0, scrollOrigin.y), maxY))
        scrollView.contentView.scroll(to: clampedOrigin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private static func resolveAutoSize(_ widthMax: CGFloat, _ items: GridItems) {
        let searchReservedHeight: CGFloat = searchMode == .off ? 0 : searchBarHeight() + 10
        let heightMax = max(0, TilesPanel.maxThumbnailsHeight() - searchReservedHeight)
        _ = TileGridLayout.firstSizeThatFits([AppearanceSizePreference.large, .medium, .small], heightMax: heightMax) { size in
            Appearance.applySize(size)
            updateTextMetrics()
            let plan = gridPlan(items, widthMax)
            if plan.layout.maxY <= heightMax || size == .small { preparedPlan = plan }
            return plan.layout.maxY
        }
    }

    /// Binds desktop cells to recycled tiles and releases unused images. If the session ends halfway,
    /// the caller discards the incomplete layout.
    private static func fillTiles(_ plan: TileGridLayout.Plan, _ items: GridItems) -> (tiles: [(index: Int, view: TileView)], aborted: Bool) {
        var tiles = [(index: Int, view: TileView)]()
        for cellIndex in plan.cellSourceIndexes.indices {
            guard SwitcherSession.isActive else { return (tiles, true) }
            guard items.windowIndexes.indices.contains(plan.cellSourceIndexes[cellIndex]),
                  recycledViews.indices.contains(cellIndex) else { return (tiles, true) }
            let windowIndex = items.windowIndexes[plan.cellSourceIndexes[cellIndex]]
            guard Windows.list.indices.contains(windowIndex) else { return (tiles, true) }
            let view = recycledViews[cellIndex]
            let window = Windows.list[windowIndex]
            let frame = CGRect(origin: plan.layout.origins[cellIndex], size: CGSize(width: plan.widths[cellIndex], height: plan.metrics.tileHeight))
            view.updateRecycledCellWithNewContent(window, windowIndex, frame, plan.thumbnailSizes[cellIndex],
                iconPlaceholder: plan.sources[plan.cellSourceIndexes[cellIndex]].isIcon, spaceId: plan.cellSpaceIds[cellIndex])
            holdPendingSettle(for: window, column: plan.cellSpaceIds[cellIndex], view: view, at: frame.origin)
            tiles.append((windowIndex, view))
        }
        for view in recycledViews.dropFirst(plan.cellSourceIndexes.count) {
            view.thumbnail.releaseImage()
            view.appIcon.releaseImage()
            view.window_ = nil
            view.spaceId = nil
            view.frame = .zero
        }
        return (tiles, false)
    }

    /// Keeps a card that was dropped on another desktop where it was released until a layout shows the move, then
    /// animates it into the frame that layout gives it. A layout still showing it on the desktop it came from has not
    /// seen the move yet — laying the tile out there would snap it back before it leaves.
    private static func holdPendingSettle(for window: Window, column spaceId: UInt64?, view: TileView, at origin: CGPoint) {
        guard let pending = pendingSettle, pending.wid == window.cgWindowId else { return }
        view.setFrameOrigin(pending.releasedAt)
        guard spaceId != pending.fromSpaceId else { return }
        pendingSettle = nil
        animate(view, to: origin)
    }

    /// A move that did not happen: the hand-off is dropped and the card slides back to where it came from, so the
    /// release still ends in one movement rather than a snap.
    static func cancelPendingSettle() {
        guard let pending = pendingSettle else { return }
        pendingSettle = nil
        for view in recycledViews where view.window_?.cgWindowId == pending.wid {
            animate(view, to: pending.home)
        }
    }

    private static func layoutTileViews(_ plan: TileGridLayout.Plan, _ items: GridItems) -> Bool {
        let filled = fillTiles(plan, items)
        // A layout that does not contain the card at all means it is gone.
        if let pending = pendingSettle, !filled.tiles.contains(where: { $0.view.window_?.cgWindowId == pending.wid }) {
            pendingSettle = nil
        }
        guard !filled.aborted, filled.tiles.count == plan.cellSourceIndexes.count else { return false }
        let tiles = filled.tiles
        let layout = plan.layout
        rows = layout.rows.map { $0.map { tiles[$0].view } }
        Windows.list.forEach { $0.rowIndex = nil }
        layout.forEachPosition(leftToRight: plan.metrics.isLeftToRight) { position, rowIndex, rowPosition in
            let tile = tiles[position]
            tile.view.rowPosition = rowPosition
            if Windows.list[tile.index].rowIndex == nil { Windows.list[tile.index].rowIndex = rowIndex }
        }
        columnSpaceIds = plan.columnSpaceIds
        columnFrames = plan.layout.columnFrames
        blankColumnFrames = plan.blankColumnFrames
        titleBarFrames = plan.titleBarFrames
        addSpaceFrame = plan.addSpaceFrame
        let document = scrollView.documentView!
        let titleBars = layoutSpaceTitleBars(plan)
        let slots = layoutSpaceSlots(plan)
        thumbnailOverView.setBlankZones(plan.blankColumnFrames.compactMap { $0 })
        let addButton = layoutAddSpaceButton(plan)
        let expected: [NSView] = titleBars + slots + [addButton].compactMap { $0 } + tiles.map { $0.view }
            + [thumbnailOverView]
        let current = document.subviews
        if current.count != expected.count || !zip(current, expected).allSatisfy({ $0.0 === $0.1 }) {
            document.subviews = expected
        }
        thumbnailOverView.scrollView = scrollView
        let docLayer = scrollView.documentView!.layer!
        if thumbnailUnderLayer.superlayer !== docLayer {
            docLayer.insertSublayer(thumbnailUnderLayer, at: 0)
        }
        return true
    }

    /// Binds and places one title bar per desktop column, hiding the pooled ones this layout does not use.
    private static func layoutSpaceTitleBars(_ plan: TileGridLayout.Plan) -> [SpaceTitleBar] {
        while spaceTitleBars.count < plan.titleBarFrames.count { spaceTitleBars.append(SpaceTitleBar()) }
        for (position, view) in spaceTitleBars.enumerated() {
            guard plan.titleBarFrames.indices.contains(position) else {
                view.isHidden = true
                continue
            }
            let spaceId = plan.columnSpaceIds[position]
            view.isHidden = false
            view.frame = plan.titleBarFrames[position]
            view.bind(spaceId: spaceId, name: spaceName(spaceId), isCurrent: spaceId == Spaces.currentSpaceId)
        }
        return Array(spaceTitleBars.prefix(plan.titleBarFrames.count))
    }

    /// Places the add-desktop control, or hides it when the layout reserved no room for it.
    private static func layoutAddSpaceButton(_ plan: TileGridLayout.Plan) -> SpaceAddButton? {
        guard let frame = plan.addSpaceFrame else {
            addSpaceButton.isHidden = true
            return nil
        }
        addSpaceButton.isHidden = false
        addSpaceButton.frame = frame
        addSpaceButton.setAccessibilityLabel(NSLocalizedString("New Space", comment: ""))
        return addSpaceButton
    }

    /// The number macOS gives the Space, which is also the index the tile badges and `Spaces.idsAndIndexes` use.
    private static func spaceNumber(_ spaceId: UInt64) -> Int {
        Spaces.idsAndIndexes.first { $0.0 == spaceId }?.1 ?? 1
    }

    private static func spaceName(_ spaceId: UInt64) -> String {
        spaceNames[spaceId] ?? String(spaceNumber(spaceId))
    }

    /// Re-reads the desktop names and relabels the bars already on screen. Called when a grid is drawn and after a
    /// desktop moves; `YabaiBridge` caches the answer so a summon does not spawn a process every time.
    static func refreshSpaceLabels() {
        guard !spaceTitleBars.isEmpty else { return }
        YabaiBridge.spaceLabels { labels in
            DispatchQueue.main.async {
                guard labels != spaceNames else { return }
                spaceNames = labels
                for view in spaceTitleBars where !view.isHidden {
                    guard let spaceId = view.spaceId else { continue }
                    view.bind(spaceId: spaceId, name: spaceName(spaceId), isCurrent: spaceId == Spaces.currentSpaceId)
                }
            }
        }
    }

    /// Binds and places one slot per desktop column that has no window, hiding the pooled ones this layout does not
    /// use. The slot spans the whole column so it is an easy target to drop a card on.
    private static func layoutSpaceSlots(_ plan: TileGridLayout.Plan) -> [SpaceSlotView] {
        let emptyColumns = plan.layout.columnFrames.indices.filter { plan.emptyColumns.indices.contains($0) && plan.emptyColumns[$0] }
        while spaceSlotViews.count < emptyColumns.count { spaceSlotViews.append(SpaceSlotView()) }
        for (position, view) in spaceSlotViews.enumerated() {
            guard position < emptyColumns.count else {
                view.isHidden = true
                continue
            }
            let column = emptyColumns[position]
            let spaceId = plan.columnSpaceIds[column]
            view.isHidden = false
            view.frame = plan.layout.columnFrames[column]
            view.bind(spaceId: spaceId, number: Spaces.idsAndIndexes.first { $0.0 == spaceId }?.1 ?? column + 1)
        }
        return Array(spaceSlotViews.prefix(emptyColumns.count))
    }

    #if DEBUG
    /// The slots currently on screen, for the `--qa-slots` diagnostic.
    static var spaceSlotsForQa: [(spaceId: UInt64, frame: CGRect)] {
        spaceSlotViews.filter { !$0.isHidden && $0.spaceId != nil }.map { ($0.spaceId!, $0.frame) }
    }

    /// Where the title bars were laid out, for the `--qa-slots` diagnostic.
    static var titleBarFramesForQa: [(spaceId: UInt64, frame: CGRect)] {
        (0..<min(columnSpaceIds.count, titleBarFrames.count)).map { (columnSpaceIds[$0], titleBarFrames[$0]) }
    }

    /// What each title bar currently reads, in the same order.
    static var titleBarNamesForQa: [String] { spaceTitleBars.filter { !$0.isHidden }.map(\.name) }

    /// Every column's card tops, for the `--qa-card-drag` diagnostic: the rearrangement is a change in these numbers.
    static var columnCardTopsForQa: [[CGFloat]] { columnCardViews().map { $0.map(\.frame.minY) } }

    /// The window held by the card being dragged, for the `--qa-card-drop` diagnostic.
    static var draggedWindowIdForQa: CGWindowID? { windowDrag?.view.window_?.cgWindowId }

    /// The frame of the card under a point, for the `--qa-card-drag` diagnostic. The card is looked up by what was
    /// grabbed, not by where it is now, so a card that has moved still reports its own frame.
    static func cardFrameForQa(at location: CGPoint) -> CGRect? {
        guard let drag = windowDrag else { return thumbnailOverView.findTarget(location)?.frame }
        return drag.view.frame
    }

    /// The left edge of each column's handle, for the `--qa-space-drag` diagnostic.
    static var handleOriginsForQa: [CGFloat] {
        spaceTitleBars.filter { !$0.isHidden }.map { $0.frame.minX }
    }

    /// Where the add-desktop control is, and the × of every title bar, for the `--qa-slots` diagnostic.
    static var addSpaceFrameForQa: CGRect? { addSpaceButton.isHidden ? nil : addSpaceFrame }
    static var closeButtonFramesForQa: [(spaceId: UInt64, frame: CGRect)] {
        spaceTitleBars.filter { !$0.isHidden && $0.spaceId != nil }.map {
            ($0.spaceId!, $0.convert($0.closeRect, to: $0.superview))
        }
    }

    /// The blank strip each desktop's column keeps below its cards.
    static var blankZoneFramesForQa: [(spaceId: UInt64, frame: CGRect)] {
        (0..<min(columnSpaceIds.count, blankColumnFrames.count)).compactMap { index in
            guard let blank = blankColumnFrames[index] else { return nil }
            return (columnSpaceIds[index], blank)
        }
    }
    #endif

    /// The Space whose **empty** part the point falls in: the strip below a column's cards, or the whole slot of a
    /// desktop with no window. `nil` over a card, a title bar or the padding between columns, so a click there keeps
    /// whatever meaning it already had. Used to make a click on empty space switch to that desktop.
    static func blankSpaceId(at location: CGPoint) -> UInt64? {
        let columnsWithCards = (0..<min(columnSpaceIds.count, blankColumnFrames.count)).compactMap { index -> UInt64? in
            guard let blank = blankColumnFrames[index], blank.contains(location) else { return nil }
            return columnSpaceIds[index]
        }
        if let spaceId = columnsWithCards.first { return spaceId }
        return spaceSlotViews.first { !$0.isHidden && $0.superview != nil && $0.frame.contains(location) }?.spaceId
    }

    /// The Space the point falls in, in the overlay's coordinates: anywhere in a desktop's column counts, not just on
    /// a card, so the blank space below the cards is as good a target as a card is. The title bar above the column
    /// belongs to the same Space, so a card released there lands on that desktop rather than nowhere.
    static func spaceId(at location: CGPoint) -> UInt64? {
        if let spaceId = columnSpaceIds.indices.first(where: { columnFrames.indices.contains($0) && columnFrames[$0].contains(location) }) {
            return columnSpaceIds[spaceId]
        }
        if let column = titleBarColumn(at: location) { return spaceId(inColumn: column) }
        return spaceSlotViews.first { !$0.isHidden && $0.superview != nil && $0.frame.contains(location) }?.spaceId
    }

    /// The desktop of the column band under the point. A desktop is a column, so its top edge, its cards and the blank
    /// strip below them are all the same desktop, and a card dragged onto any of them lands there.
    static func spaceId(inColumnBandAt location: CGPoint) -> UInt64? {
        DragAndDropResolver.columnUnder(x: location.x, columns: columnFrames).flatMap { spaceId(inColumn: $0) }
    }

    /// The column under the point, cards or title bar. `nil` outside every column, which a title-bar drag reads as
    /// "nowhere to drop".
    static func column(at location: CGPoint) -> Int? {
        if let index = columnFrames.indices.first(where: { columnFrames[$0].contains(location) }) { return index }
        return titleBarColumn(at: location)
    }

    /// `nil` when the point is not on a title bar, so a press there keeps its usual meaning (it picks a card, or
    /// nothing at all).
    static func titleBarColumn(at location: CGPoint) -> Int? {
        titleBarFrames.firstIndex { $0.contains(location) }
    }

    /// Whether the point is across the control that adds a desktop. A click has to land on the control itself, but a
    /// card dropped anywhere across its band asks for a new desktop, exactly as a column's whole band is one desktop.
    static func isAddSpaceBand(at location: CGPoint) -> Bool {
        guard let frame = addSpaceFrame else { return false }
        return location.x >= frame.minX && location.x <= frame.maxX
    }

    static func isAddSpaceControl(at location: CGPoint) -> Bool {
        addSpaceFrame?.contains(location) ?? false
    }

    /// The Space whose × is under the point. `nil` everywhere else on the bar, so the rest of it stays the drag handle.
    static func closeButtonSpaceId(at location: CGPoint) -> UInt64? {
        for view in spaceTitleBars where !view.isHidden {
            let rect = view.convert(view.closeRect, to: view.superview)
            if rect.contains(location) { return view.spaceId }
        }
        return nil
    }

    static var isSpaceDragActive: Bool { spaceDrag != nil }

    /// Starts following the pointer with the whole column of `spaceId`: its handle, its cards and its slot. The dashed
    /// outlines below the cards are put away for the duration — they mark where a *card* can be dropped, which is not
    /// what this gesture is about, and they would be left behind by the columns sliding around.
    static func beginSpaceDrag(spaceId: UInt64, pointerX: CGFloat) {
        guard let column = columnSpaceIds.firstIndex(of: spaceId), columnFrames.count == columnSpaceIds.count,
              columnFrames.indices.contains(column) else { return }
        spaceDrag = SpaceDragPreview(spaceId: spaceId, column: column, frames: columnFrames,
            pointerStartX: pointerX, targetColumn: column, applied: Array(repeating: 0, count: columnFrames.count))
        bringToFront(column)
        thumbnailOverView.setBlankZones([])
        updateSpaceDrag(pointerX: pointerX)
    }

    /// Carries the grabbed column with the pointer and lets the columns it passes slide into the place it left, so the
    /// arrangement on screen is the one the drop will produce.
    static func updateSpaceDrag(pointerX: CGFloat) {
        guard var drag = spaceDrag else { return }
        let offset = pointerX - drag.pointerStartX
        let previousTarget = drag.targetColumn
        drag.targetColumn = DragAndDropResolver.nearestColumn(to: drag.frames[drag.column].midX + offset,
            among: drag.frames.map(\.midX)) ?? drag.column
        spaceDrag = drag
        applySpaceDrag(drag, draggedX: drag.frames[drag.column].minX + offset,
            animateOthers: drag.targetColumn != previousTarget, animateDragged: false)
    }

    /// Puts the grabbed desktop down on the slot it is about to be dropped on, so the layout that follows the move has
    /// nothing left to jump over. Also the way out of a gesture that turns out not to be a move: without a retarget the
    /// column simply goes back where it started.
    static func endSpaceDrag() {
        guard let drag = spaceDrag else { return }
        spaceDrag = nil
        applySpaceDrag(drag, draggedX: nil, animateOthers: false, animateDragged: true)
        thumbnailOverView.setBlankZones(blankColumnFrames.compactMap { $0 })
    }

    private static func applySpaceDrag(_ drag: SpaceDragPreview, draggedX: CGFloat?,
                                       animateOthers: Bool, animateDragged: Bool) {
        guard let origins = TileGridLayout.reorderedColumnOrigins(drag.frames, padding: Appearance.interCellPadding,
            from: drag.column, to: drag.targetColumn,
            isLeftToRight: App.shared.userInterfaceLayoutDirection == .leftToRight) else { return }
        var applied = drag.applied
        for column in drag.frames.indices {
            let x = column == drag.column ? (draggedX ?? origins[column]) : origins[column]
            let offset = x - drag.frames[column].minX
            shiftColumn(column, by: offset - applied[column],
                animated: column == drag.column ? animateDragged : animateOthers)
            applied[column] = offset
        }
        spaceDrag?.applied = applied
    }

    /// Moves every view of one desktop together, which is what makes it read as one block: the handle, the cards and
    /// the slot of a column are separate views that only the Space they belong to ties together.
    private static func shiftColumn(_ column: Int, by dx: CGFloat, animated: Bool) {
        guard columnSpaceIds.indices.contains(column), abs(dx) > 0.5 else { return }
        let views = views(inColumn: column)
        guard !views.isEmpty else { return }
        guard animated else {
            for view in views { shift(view, by: dx) }
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            for view in views { shift(view.animator(), by: dx) }
        }
    }

    /// Lifts the grabbed desktop over the others, just under the overlay that owns the hover controls, so it passes
    /// over the columns it is being dragged across rather than under them.
    private static func bringToFront(_ column: Int) {
        guard let document = scrollView.documentView else { return }
        for view in views(inColumn: column) {
            view.removeFromSuperview()
            document.addSubview(view, positioned: .below, relativeTo: thumbnailOverView)
        }
    }

    private static func views(inColumn column: Int) -> [NSView] {
        let spaceId = columnSpaceIds[column]
        let titleBars = spaceTitleBars.filter { !$0.isHidden && $0.spaceId == spaceId }
        let cards = recycledViews.filter { $0.spaceId == spaceId && $0.superview != nil }
        let slots = spaceSlotViews.filter { !$0.isHidden && $0.spaceId == spaceId }
        return titleBars + cards + slots
    }

    private static func shift(_ view: NSView, by dx: CGFloat) {
        view.frame.origin.x += dx
    }

    static var isWindowDragActive: Bool { windowDrag != nil }

    /// Picks the card up: it moves above the others, from where it was grabbed, so the pointer does not pull its corner
    /// to the cursor. `pointer` is in the grid's coordinates.
    static func beginWindowDrag(_ view: TileView, grabbedAt grabPoint: CGPoint) {
        let cards = columnCardViews()
        guard let spaceId = view.spaceId, let source = columnSpaceIds.firstIndex(of: spaceId),
              let row = cards[source].firstIndex(where: { $0 === view }) else { return }
        let frames = cards.map { $0.map(\.frame) }
        windowDrag = WindowDrag(view: view, frame: view.frame,
            grabOffset: CGPoint(x: grabPoint.x - view.frame.minX, y: grabPoint.y - view.frame.minY),
            cards: cards, frames: frames, pitch: rowPitch(frames), sourceColumn: source, sourceRow: row,
            targetColumn: source, insertionRow: row, applied: cards.map { $0.map { _ in 0 } })
        thumbnailOverView.hideWindowControls()
        if let document = scrollView.documentView {
            document.addSubview(view, positioned: .below, relativeTo: thumbnailOverView)
        }
    }

    static func updateWindowDrag(pointer: CGPoint) {
        guard var drag = windowDrag else { return }
        drag.view.setFrameOrigin(NSPoint(x: pointer.x - drag.grabOffset.x, y: pointer.y - drag.grabOffset.y))
        drag.targetColumn = columnUnderPointer(pointer.x) ?? drag.sourceColumn
        drag.insertionRow = insertionRow(in: drag)
        applyWindowDragOffsets(drag)
    }

    /// The column the pointer is over, or the nearest one when it is in a gap: the rearrangement must not stop each
    /// time the pointer crosses the padding between two columns.
    private static func columnUnderPointer(_ x: CGFloat) -> Int? {
        if let index = columnFrames.firstIndex(where: { x >= $0.minX && x <= $0.maxX }) { return index }
        return DragAndDropResolver.nearestColumn(to: x, among: columnFrames.map(\.midX))
    }

    /// How many of the target column's cards sit above the dragged one.
    private static func insertionRow(in drag: WindowDrag) -> Int {
        guard drag.frames.indices.contains(drag.targetColumn) else { return 0 }
        let rows = drag.frames[drag.targetColumn].indices.filter {
            !(drag.targetColumn == drag.sourceColumn && $0 == drag.sourceRow)
        }
        return DragAndDropResolver.insertionIndex(for: rows.map { drag.frames[drag.targetColumn][$0].midY },
            draggedCenter: drag.view.frame.midY)
    }

    private static func applyWindowDragOffsets(_ drag: WindowDrag) {
        windowDrag = drag
        let offsets = TileGridLayout.cardShiftOffsets(drag.frames, fromColumn: drag.sourceColumn,
            fromRow: drag.sourceRow, toColumn: drag.targetColumn, insertionRow: drag.insertionRow, pitch: drag.pitch)
        var applied = drag.applied
        for column in offsets.indices {
            for row in offsets[column].indices {
                let move = offsets[column][row] - applied[column][row]
                guard abs(move) > 0.5 else { continue }
                animate(drag.cards[column][row], toY: drag.cards[column][row].frame.minY + move)
                applied[column][row] = offsets[column][row]
            }
        }
        windowDrag?.applied = applied
    }

    private static func rowPitch(_ frames: [[CGRect]]) -> CGFloat {
        let fromCards = frames.lazy.compactMap { rows -> CGFloat? in
            rows.count > 1 ? rows[1].minY - rows[0].minY : nil
        }.first
        return fromCards ?? lastPlan.map { $0.metrics.tileHeight + $0.metrics.padding } ?? 0
    }

    /// The cards of each column, in row order.
    private static func columnCardViews() -> [[TileView]] {
        columnSpaceIds.map { spaceId in
            recycledViews.filter { $0.superview != nil && $0.spaceId == spaceId }
                .sorted { $0.frame.minY < $1.frame.minY }
        }
    }

    /// Puts the card down. Dropped anywhere else it goes back to the slot it came from, and the columns that made room
    /// take their cards back.
    ///
    /// `moved` is whether a move to another desktop is under way. When it is, the card stays exactly where it was
    /// released — on top, with the room the columns made — and the next layout animates it from there to where it
    /// actually belongs. Guessing a slot here instead is what made a dropped card settle into one row and then jump to
    /// another: the window order, not the pointer, decides the row.
    @discardableResult
    static func settleWindowDrag(moved: Bool) -> CGPoint? {
        guard let drag = windowDrag else { return nil }
        windowDrag = nil
        guard !moved else {
            if let wid = drag.view.window_?.cgWindowId {
                pendingSettle = PendingSettle(wid: wid, releasedAt: drag.view.frame.origin,
                    home: drag.frame.origin, fromSpaceId: drag.view.spaceId)
            }
            return nil
        }
        // Not a move: the columns that made room take their cards back, and the card goes home.
        let offsets = drag.applied
        for column in offsets.indices {
            for row in offsets[column].indices where abs(offsets[column][row]) > 0.5 {
                animate(drag.cards[column][row], toY: drag.frames[column][row].minY)
            }
        }
        animate(drag.view, to: drag.frame.origin)
        return drag.frame.origin
    }

    private static func animate(_ view: NSView, to origin: CGPoint, duration: TimeInterval = 0.2) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            view.animator().setFrameOrigin(origin)
        }
    }

    private static func animate(_ view: NSView, toY y: CGFloat, duration: TimeInterval = 0.18) {
        animate(view, to: CGPoint(x: view.frame.minX, y: y), duration: duration)
    }

    /// Highlights the desktop a dragged card would land on, on its handle.
    static func setWindowDropTarget(spaceId: UInt64?) {
        for view in spaceTitleBars where !view.isHidden {
            view.setDragState(isSource: false, isTarget: spaceId != nil && view.spaceId == spaceId)
        }
    }

    static func setCloseButtonPressed(_ spaceId: UInt64?) {
        for view in spaceTitleBars where !view.isHidden {
            view.setClosePressed(spaceId != nil && view.spaceId == spaceId)
        }
    }

    static func setAddSpacePressed(_ pressed: Bool) {
        addSpaceButton.setPressed(pressed)
    }

    static func spaceId(inColumn column: Int) -> UInt64? {
        columnSpaceIds.indices.contains(column) ? columnSpaceIds[column] : nil
    }

    /// Marks the grabbed desktop and the one it would land on for the length of a drag. Passing `nil` for the target
    /// is the normal state while the pointer is over no column.
    static func setSpaceDrag(sourceSpaceId: UInt64?, targetSpaceId: UInt64?) {
        for view in spaceTitleBars {
            guard !view.isHidden else { continue }
            view.setDragState(isSource: sourceSpaceId != nil && view.spaceId == sourceSpaceId,
                isTarget: targetSpaceId != nil && view.spaceId == targetSpaceId)
        }
    }

    private static func layoutParentViews(_ plan: TileGridLayout.Plan, _ labelHeight: CGFloat) {
        let maxX = plan.layout.maxX
        let maxY = plan.layout.maxY
        let widthMax = plan.metrics.widthMax
        let searchBarHeight = searchBarHeight()
        let searchBottomPadding = CGFloat(10)
        let searchReservedHeight = searchMode == .off ? 0 : searchBarHeight + searchBottomPadding
        let heightMax = max(0, TilesPanel.maxThumbnailsHeight() - searchReservedHeight)
        let minSearchWidth = min(widthMax, 320)
        TilesView.thumbnailsWidth = plan.viewportWidth
        TilesView.thumbnailsHeight = min(maxY, heightMax)
        let appIconsBottomViewportPadding = appIconsBottomViewportPadding(maxY, heightMax, labelHeight)
        let frameWidth = TilesView.thumbnailsWidth + Appearance.windowPadding * 2
        var frameHeight = TilesView.thumbnailsHeight + Appearance.windowPadding * 2 + searchReservedHeight
        let originX = Appearance.windowPadding
        var originY = Appearance.windowPadding
        if Preferences.effectiveAppearanceStyle(SwitcherSession.activeShortcutIndex) == .appIcons {
            // If there is title under the icon on the last line, the height of the title needs to be subtracted.
            frameHeight = frameHeight - Appearance.intraCellPadding - labelHeight
            originY = originY - Appearance.intraCellPadding - labelHeight
        }
        contentView.frame.size = NSSize(width: frameWidth, height: frameHeight)
        let host = contentView.hostView
        if host !== contentView {
            host.frame = CGRect(origin: .zero, size: NSSize(width: frameWidth, height: frameHeight))
        }
        let scrollHeight = max(0, min(maxY, heightMax) - appIconsBottomViewportPadding * 2)
        scrollView.frame.size = NSSize(width: TilesView.thumbnailsWidth, height: scrollHeight)
        scrollView.frame.origin = CGPoint(x: originX, y: originY + appIconsBottomViewportPadding * 2)
        let documentWidth = max(maxX, TilesView.thumbnailsWidth)
        scrollView.hasHorizontalScroller = documentWidth > TilesView.thumbnailsWidth
        scrollView.contentView.frame.size = scrollView.frame.size
        if searchMode != .off {
            if searchField.superview !== host {
                host.addSubview(searchField)
            }
            let searchWidth = minSearchWidth
            searchField.frame.size = NSSize(width: searchWidth, height: searchBarHeight)
            let searchX = originX + (TilesView.thumbnailsWidth - searchWidth) * 0.5
            searchField.frame.origin = CGPoint(x: searchX, y: frameHeight - Appearance.windowPadding - searchBarHeight)
            searchField.layoutSubtreeIfNeeded()
        } else if searchField.superview != nil {
            searchField.removeFromSuperview()
        }
        scrollView.documentView!.frame.size = NSSize(width: documentWidth, height: maxY)
        let docSize = scrollView.documentView!.frame.size
        thumbnailOverView.frame = CGRect(origin: .zero, size: docSize)
        thumbnailUnderLayer.frame = CGRect(origin: .zero, size: docSize)
        let isEmpty = maxX == 0
        noWindowLabel.isHidden = !isEmpty
        if isEmpty {
            noWindowLabel.sizeToFit()
            let labelX = originX + (TilesView.thumbnailsWidth - noWindowLabel.frame.width) * 0.5
            let labelY = scrollView.frame.origin.y + (scrollView.frame.height - noWindowLabel.frame.height) * 0.5
            noWindowLabel.frame.origin = CGPoint(x: labelX, y: labelY)
        }
    }

    private static var cachedSearchBarHeight: CGFloat?

    private static func searchBarHeight() -> CGFloat {
        if let cached = cachedSearchBarHeight { return cached }
        let fitting = searchField.fittingSize.height
        let height = fitting > 0 ? ceil(fitting) : ceil(searchField.cell?.cellSize.height ?? 30)
        cachedSearchBarHeight = height
        return height
    }

    private static func appIconsBottomViewportPadding(_ maxY: CGFloat, _ heightMax: CGFloat, _ labelHeight: CGFloat) -> CGFloat {
        guard Preferences.effectiveAppearanceStyle(SwitcherSession.activeShortcutIndex) == .appIcons, maxY > heightMax else { return 0 }
        return max(0, Appearance.windowPadding - labelHeight)
    }

    private static func publishNavigation(_ plan: TileGridLayout.Plan) {
        guard let session = SwitcherSession.current else { return }
        let navigationRows = rows.map { row in
            row.compactMap { view -> SwitcherGridNavigation.Cell? in
                guard let id = view.window_?.id else { return nil }
                return SwitcherGridNavigation.Cell(id: id, spaceId: view.spaceId,
                    minX: view.frame.minX, maxX: view.frame.maxX)
            }
        }
        session.navigation = SwitcherGridNavigation(rows: navigationRows, middleX: scrollView.documentVisibleRect.midX, leftToRight: plan.metrics.isLeftToRight)
    }

    static func windowIdsInViewport() -> Set<CGWindowID> {
        guard let scrollView else { return [] }
        let visibleBounds = scrollView.documentVisibleRect
        var ids = Set<CGWindowID>()
        for view in recycledViews {
            let frame = view.frame
            if frame == .zero { continue } // unused tile, not "off-screen"
            if visibleBounds.intersects(frame), let wid = view.window_?.cgWindowId {
                ids.insert(wid)
            }
        }
        return ids
    }

    static func clearNeedsLayout() {
        var views = [NSView]()
        if let contentView { views.append(contentView as NSView) }
        views.append(noWindowLabel)
        if let scrollView {
            views.append(scrollView)
            views.append(scrollView.contentView)
            if let documentView = scrollView.documentView { views.append(documentView) }
        }
        for view in views {
            view.needsLayout = false
            view.needsDisplay = false
            view.needsUpdateConstraints = false
        }
    }

    struct LayoutCache {
        var labelHeight = CGFloat(0)
        var iconWidth = CGFloat(0)
        var iconHeight = CGFloat(0)
        var comfortableReadabilityWidth: CGFloat?
    }

    
}

class ScrollView: NSScrollView {
    // overriding scrollWheel() turns this false; we force it to be true to enable responsive scrolling
    override class var isCompatibleWithResponsiveScrolling: Bool { true }

    var isCurrentlyScrolling = false

    convenience init() {
        self.init(frame: .zero)
        documentView = TilesDocumentView(frame: .zero)
        documentView!.wantsLayer = true
        drawsBackground = false
        hasVerticalScroller = true
        verticalScrollElasticity = .none
        scrollerStyle = .overlay
        scrollerKnobStyle = .light
        horizontalScrollElasticity = .none
        usesPredominantAxisScrolling = true
        observeScrollingEvents()
    }

    private func observeScrollingEvents() {
        NotificationCenter.default.addObserver(self, selector: #selector(scrollingStarted), name: NSScrollView.willStartLiveScrollNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(scrollingEnded), name: NSScrollView.didEndLiveScrollNotification, object: nil)
    }

    @objc private func scrollingStarted() { isCurrentlyScrolling = true }
    @objc private func scrollingEnded() { isCurrentlyScrolling = false }

    /// holding shift and using the scrolling wheel will generate a horizontal movement
    /// shift can be part of shortcuts so we force shift scrolls to be vertical
    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.shift) && event.scrollingDeltaY == 0 {
            let cgEvent = event.cgEvent!
            cgEvent.setDoubleValueField(.scrollWheelEventDeltaAxis1, value: cgEvent.getDoubleValueField(.scrollWheelEventDeltaAxis2))
            cgEvent.setDoubleValueField(.scrollWheelEventDeltaAxis2, value: 0)
            super.scrollWheel(with: NSEvent(cgEvent: cgEvent)!)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

class TilesDocumentView: FlippedView {
    private static let dragAndDropTimerDelay = TimeInterval(2)
    private static let dragAndDropTimerResetDistance = CGFloat(5)

    private weak var dragTarget: TileView?
    private var lastDragLocation: NSPoint?
    private var timerResetLocation: NSPoint?
    private var dragAndDropTimer: Timer?

    // periphery:ignore - AppKit private overrides, found by the ObjC runtime rather than called
    @objc func _windowChangedKeyState() {}
    // periphery:ignore - AppKit private overrides, found by the ObjC runtime rather than called
    @objc func _layoutSubtreeWithOldSize(_ oldSize: NSSize) {}

    override func wantsPeriodicDraggingUpdates() -> Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // we only handle URLs (i.e. not text, image, or other draggable things)
        registerForDraggedTypes([NSPasteboard.PasteboardType(UTType.url.identifier)])
    }

    required init?(coder: NSCoder) {
        fatalError("Class only supports programmatic initialization")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let location = sender.draggingLocation
        lastDragLocation = location
        return dragOperation(location)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let location = sender.draggingLocation
        if location != lastDragLocation { lastDragLocation = location }
        return dragOperation(location)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        resetDraggingState(true)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { resetDraggingState(false) }
        let target = targetView(sender.draggingLocation) ?? dragTarget
        let appUrl = target?.window_?.application.bundleURL
        let urls = (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]) ?? []
        guard DragAndDropResolver.canDrop(hasTarget: target != nil, hasWindow: target?.window_ != nil, hasAppBundleURL: appUrl != nil, urlCount: urls.count),
              let appUrl else { return false }
        // `openApplication` reports the launch outcome on a background queue, long after AppKit
        // needs this return value. So the drop is accepted on the guard above, and a failed launch
        // is only logged.
        NSWorkspace.shared.open(urls, withApplicationAt: appUrl, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { Logger.error { "drag-and-drop failed to open urls: \(error)" } }
        }
        App.hideUi()
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        resetDraggingState(false)
    }

    private func dragOperation(_ location: NSPoint) -> NSDragOperation {
        let target = targetView(location)
        let pastDeadzone = target != nil && (window.map { CursorEvents.movement.allowsDrag(at: $0.convertPoint(toScreen: location)) } ?? false)
        let decision = DragAndDropResolver.dragOver(
            hasTarget: target != nil,
            pastDeadzone: pastDeadzone,
            targetChanged: dragTarget !== target,
            movedBeyondResetRadius: DragAndDropResolver.movedBeyondResetRadius(from: timerResetLocation, to: location, resetRadius: Self.dragAndDropTimerResetDistance))
        switch decision {
        case .noTarget:
            resetDraggingState(true)
            return []
        case .inDeadzone:
            return .link
        case .track(let restartTimer):
            if let target {
                dragTarget = target
                if restartTimer { restartDraggingTimer(location) }
                target.hoverBoundWindow()
            }
            return .link
        }
    }

    private func restartDraggingTimer(_ location: NSPoint) {
        timerResetLocation = location
        dragAndDropTimer?.invalidate()
        dragAndDropTimer = Timer(timeInterval: Self.dragAndDropTimerDelay, repeats: false, block: { [weak self, weak session = SwitcherSession.current, weak destination = dragTarget?.window_] _ in
            guard let session, SwitcherSession.current === session, let destination,
                  let target = self?.dragTarget, target.window_ === destination else { return }
            target.focusBoundWindow()
        })
        dragAndDropTimer?.tolerance = 0.2
        if let dragAndDropTimer { RunLoop.main.add(dragAndDropTimer, forMode: .common) }
    }

    func cancelDraggingTimer() {
        dragAndDropTimer?.invalidate()
        dragAndDropTimer = nil
    }

    private func resetDraggingState(_ resetHoveredWindow: Bool) {
        lastDragLocation = nil
        dragTarget = nil
        timerResetLocation = nil
        dragAndDropTimer?.invalidate()
        dragAndDropTimer = nil
        if resetHoveredWindow { TilesView.thumbnailOverView.resetHoveredWindow() }
    }

    private func targetView(_ location: NSPoint) -> TileView? {
        let overlay = TilesView.thumbnailOverView
        return overlay.findTarget(overlay.convert(location, from: nil))
    }
}

class FlippedView: NSView {
    override var isFlipped: Bool { true }
}


enum Direction {
    case right
    case left
    case leading
    case trailing
    case up
    case down

    func step() -> Int {
        if self == .left {
            return App.shared.userInterfaceLayoutDirection == .leftToRight ? -1 : 1
        } else if self == .right {
            return App.shared.userInterfaceLayoutDirection == .leftToRight ? 1 : -1
        }
        return self == .leading ? 1 : -1
    }
}
