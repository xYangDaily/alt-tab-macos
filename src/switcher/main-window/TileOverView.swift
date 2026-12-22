import Cocoa

class TileOverView: FlippedView {
    private static let controlsMargin = CGFloat(3)
    private static let controlsTop = CGFloat(2)
    var quitButton = TrafficLightButton(.quit, NSLocalizedString("Quit app", comment: ""))
    var closeButton = TrafficLightButton(.close, NSLocalizedString("Close window", comment: ""))
    var minimizeButton = TrafficLightButton(.miniaturize, NSLocalizedString("Minimize/Deminimize window", comment: ""))
    var maximizeButton = TrafficLightButton(.fullscreen, NSLocalizedString("Fullscreen/Defullscreen window", comment: ""))
    var newSpaceButton = TrafficLightButton(.newSpace, NSLocalizedString("Send to new Space", comment: ""))
    var lastSpaceButton = TrafficLightButton(.lastSpace, NSLocalizedString("Move to last Space", comment: ""))
    var isShowingWindowControls = false
    weak var scrollView: ScrollView?
    var previousTarget: TileView?
    private var previousHoveredButton: TrafficLightButton?
    /// Dashed outlines over the part of each desktop column that holds no card, so it reads as somewhere a card can
    /// be dropped. Faint at rest, brighter for the length of a drag.
    private var blankZoneLayers = [CAShapeLayer]()
    private var isDraggingWindow = false

    private var leadingControlButtons: [TrafficLightButton] { [quitButton, closeButton, minimizeButton, maximizeButton] }
    private var trailingControlButtons: [TrafficLightButton] { [newSpaceButton, lastSpaceButton] }
    var windowControlButtons: [TrafficLightButton] { leadingControlButtons + trailingControlButtons }

    // periphery:ignore - AppKit private overrides, found by the ObjC runtime rather than called
    @objc func _windowChangedKeyState() {}
    // periphery:ignore - AppKit private overrides, found by the ObjC runtime rather than called
    @objc func _layoutSubtreeWithOldSize(_ oldSize: NSSize) {}

    convenience init() {
        self.init(frame: .zero)
        wantsLayer = true
        layer!.masksToBounds = false
        for button in windowControlButtons {
            addSubview(button)
            button.isHidden = true
        }
    }

    /// `frames` are this view's coordinates, one per desktop column that has cards but also has empty space below them.
    func setBlankZones(_ frames: [CGRect]) {
        while blankZoneLayers.count < frames.count {
            let shape = noAnimation { CAShapeLayer() }
            shape.lineDashPattern = [6, 5]
            shape.lineWidth = 2
            shape.fillColor = nil
            layer!.addSublayer(shape)
            blankZoneLayers.append(shape)
        }
        for (index, shape) in blankZoneLayers.enumerated() {
            guard index < frames.count else {
                shape.isHidden = true
                continue
            }
            shape.isHidden = false
            shape.frame = frames[index]
            shape.path = CGPath(roundedRect: CGRect(origin: .zero, size: frames[index].size)
                .insetBy(dx: 1, dy: 1), cornerWidth: Appearance.cellCornerRadius, cornerHeight: Appearance.cellCornerRadius,
                transform: nil)
        }
        updateBlankZoneColor()
    }

    func setDraggingWindow(_ dragging: Bool) {
        guard dragging != isDraggingWindow else { return }
        isDraggingWindow = dragging
        updateBlankZoneColor()
    }

    private func updateBlankZoneColor() {
        let color = Appearance.highlightFocusedBorderColor.withAlphaComponent(isDraggingWindow ? 0.55 : 0.16)
        for shape in blankZoneLayers { shape.strokeColor = color.cgColor }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        for button in windowControlButtons {
            guard !button.isHidden, button.window_?.id == SwitcherSession.current?.hoveredTarget else { continue }
            let buttonPoint = button.convert(point, from: self)
            if button.bounds.contains(buttonPoint) {
                return button.hitTest(button.convert(point, from: self))
            }
        }
        return nil
    }

    // MARK: - Mouse hover management

    func updateHover(at screenPoint: CGPoint) {
        guard let scrollView, !scrollView.isCurrentlyScrolling, !TilesView.hasMarkedText(), !ContextMenuEvents.isMenuOpen else { return }
        let location = convert(TilesPanel.shared.convertPoint(fromScreen: screenPoint), from: nil)
        let newTarget = SearchDiscoveryHint.shared.contains(screenPoint) ? nil : findTarget(location)
        if let target = newTarget ?? previousTarget {
            let statusFrame = target.convert(target.statusIcons.frame, to: superview)
            if statusFrame.contains(location) {
                target.statusIcons.ensureTooltipsInstalled()
            }
        }
        guard newTarget !== previousTarget || newTarget?.window_?.id != SwitcherSession.current?.hoveredTarget else {
            updateButtonHover(location)
            return
        }
        caTransaction {
            if let newTarget {
                newTarget.mouseMoved()
                showWindowControls(for: newTarget)
            } else {
                resetHoveredWindow()
            }
            previousTarget = newTarget
            updateButtonHover(location)
        }
    }

    /// Find the TrafficLightButton at the given point (in TileOverView's coordinate space)
    func findButton(_ location: NSPoint) -> TrafficLightButton? {
        guard isShowingWindowControls else { return nil }
        for button in windowControlButtons where !button.isHidden && button.window_?.id == SwitcherSession.current?.hoveredTarget {
            let buttonPoint = button.convert(location, from: self)
            if button.bounds.contains(buttonPoint) {
                return button
            }
        }
        return nil
    }

    private func updateButtonHover(_ location: NSPoint) {
        let newHoveredButton = findButton(location)
        guard newHoveredButton !== previousHoveredButton else { return }
        if let old = previousHoveredButton {
            old.isMouseOver = false
            old.needsDisplay = true
        }
        if let new = newHoveredButton {
            new.isMouseOver = true
            new.needsDisplay = true
        }
        previousHoveredButton = newHoveredButton
    }

    func findTarget(_ location: NSPoint) -> TileView? {
        guard let documentView = superview else { return nil }
        for case let view as TileView in documentView.subviews {
            let frame = view.frame
            let expandedFrame = CGRect(x: frame.minX - (App.shared.userInterfaceLayoutDirection == .leftToRight ? 0 : 1), y: frame.minY, width: frame.width + 1, height: frame.height + 1)
            if expandedFrame.contains(location) {
                return view
            }
        }
        return nil
    }

    func resetHoveredWindow() {
        previousTarget = nil
        guard let session = SwitcherSession.current, session.hoveredTarget != nil else { return hideWindowControls() }
        session.clearHover()
        App.requestPresentation(.selection, for: session)
        hideWindowControls()
    }

    // MARK: - Window controls

    func showWindowControls(for view: TileView) {
        guard Preferences.effectiveAppearanceStyle(SwitcherSession.activeShortcutIndex) == .thumbnails else { hideWindowControls(); return }
        let shouldShow = !Preferences.hideColoredCircles && !Appearance.hideThumbnails
        guard shouldShow, let window = view.window_ else { hideWindowControls(); return }
        isShowingWindowControls = true
        maximizeButton.showsExitFullscreen = window.isFullscreen
        for button in windowControlButtons { button.window_ = window }
        let thumbnailOrigin = NSPoint(
            x: view.frame.origin.x + view.thumbnail.frame.origin.x,
            y: view.frame.origin.y + view.thumbnail.frame.origin.y
        )
        let layout = CardSpaceButtons.layout(thumbnailWidth: view.thumbnail.frame.width,
            leadingCount: leadingControlButtons.count, trailingCount: trailingControlButtons.count,
            buttonSize: TrafficLightButton.size, spacing: TrafficLightButton.spacing,
            margin: TileOverView.controlsMargin, top: TileOverView.controlsTop)
        let canMove = CardSpaceButtons.canMove(isWindowlessApp: window.isWindowlessApp, isFullscreen: window.isFullscreen,
            hasWindowId: window.cgWindowId != nil)
        for (button, origin) in zip(leadingControlButtons, layout.leading) {
            let shouldHide =
                (button.type == .quit && !window.application.canBeQuit()) ||
                (button.type == .close && !window.canBeClosed()) ||
                ((button.type == .miniaturize || button.type == .fullscreen) && !window.canBeMinDeminOrFullscreened())
            if button.isHidden != shouldHide {
                button.isHidden = shouldHide
            }
            assignIfDifferent(&button.frame.origin, NSPoint(x: thumbnailOrigin.x + origin.x, y: thumbnailOrigin.y + origin.y))
        }
        for (button, origin) in zip(trailingControlButtons, layout.trailing) {
            if button.isHidden != !canMove {
                button.isHidden = !canMove
            }
            assignIfDifferent(&button.frame.origin, NSPoint(x: thumbnailOrigin.x + origin.x, y: thumbnailOrigin.y + origin.y))
        }
    }

    func hideWindowControls() {
        guard isShowingWindowControls else { return }
        isShowingWindowControls = false
        if let old = previousHoveredButton {
            old.isMouseOver = false
            old.needsDisplay = true
            previousHoveredButton = nil
        }
        for button in windowControlButtons {
            button.isHidden = true
        }
    }
}
