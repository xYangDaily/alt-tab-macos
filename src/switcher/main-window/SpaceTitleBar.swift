import Cocoa

/// The block above a Space column. It names the desktop and is the handle that moves it: macOS gives a Space no
/// handle of its own, and the cards below it are windows, so without this block there is no way to say "move this
/// desktop one place to the left" with the mouse.
class SpaceTitleBar: FlippedView {
    private let label = NSTextField(labelWithString: "")
    private(set) var spaceId: UInt64?
    /// What the bar shows: the desktop's yabai label, or its number when it has none.
    private(set) var name = ""
    private var isCurrentSpace = false
    private var isDragSource = false
    private var isDropTarget = false
    private var isClosePressed = false

    convenience init() {
        self.init(frame: .zero)
        label.alignment = .center
        label.drawsBackground = false
        label.isBordered = false
        label.isEditable = false
        label.isSelectable = false
        addSubview(label)
    }

    /// `name` is the desktop's yabai label when it has one; macOS itself has no name for a user Space, so the
    /// fallback is its number — the same index the tile badges and `Spaces.idsAndIndexes` use.
    func bind(spaceId: UInt64, name: String, isCurrent: Bool) {
        self.spaceId = spaceId
        self.name = name
        isCurrentSpace = isCurrent
        label.stringValue = name
        label.font = NSFont.systemFont(ofSize: (Appearance.fontHeight * 0.95).rounded(), weight: .semibold)
        setAccessibilityLabel(name)
        setAccessibilityRole(.button)
        needsDisplay = true
        needsLayout = true
    }

    /// The × that deletes the desktop, at the trailing end of the bar and kept clear of the title. It is drawn rather
    /// than made a subview because the bar is not a control: the global mouse tap answers clicks over the grid, not
    /// AppKit's hit testing. `leftToRight` mirrors it with the reading direction, like the rest of the grid.
    var closeRect: CGRect {
        let size = min(bounds.height - 8, 16)
        let x = App.shared.userInterfaceLayoutDirection == .leftToRight
            ? bounds.maxX - size - 5 : 5
        return CGRect(x: x, y: (bounds.height - size) / 2, width: size, height: size)
    }

    func setClosePressed(_ pressed: Bool) {
        guard pressed != isClosePressed else { return }
        isClosePressed = pressed
        needsDisplay = true
    }

    func setDragState(isSource: Bool, isTarget: Bool) {
        guard isSource != isDragSource || isTarget != isDropTarget else { return }
        isDragSource = isSource
        isDropTarget = isTarget
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        label.sizeToFit()
        let margin = Appearance.interCellPadding * 4
        label.frame = CGRect(x: margin, y: (bounds.height - label.frame.height) / 2,
            width: max(0, bounds.width - margin * 2 - closeRect.width - 2), height: label.frame.height)
    }

    /// A filled block rather than an outline: the outline style already means "empty desktop" on `SpaceSlotView`, and
    /// a handle has to read as something solid to grab. The current desktop is tinted at all times, so which column
    /// the user is on is legible before they touch anything; a drag then brightens the two ends of the move.
    override func draw(_ dirtyRect: NSRect) {
        let block = bounds.insetBy(dx: 1, dy: 3)
        let path = NSBezierPath(roundedRect: block, xRadius: Appearance.cellCornerRadius / 2,
            yRadius: Appearance.cellCornerRadius / 2)
        fillColor().setFill()
        path.fill()
        if isDragSource || isDropTarget {
            Appearance.highlightFocusedBorderColor.setStroke()
            path.lineWidth = 2
            path.stroke()
        }
        drawCloseButton()
    }

    private func drawCloseButton() {
        let rect = closeRect.insetBy(dx: 2, dy: 2)
        let cross = NSBezierPath()
        cross.move(to: CGPoint(x: rect.minX, y: rect.minY))
        cross.line(to: CGPoint(x: rect.maxX, y: rect.maxY))
        cross.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        cross.line(to: CGPoint(x: rect.minX, y: rect.maxY))
        cross.lineWidth = 2
        cross.lineCapStyle = .round
        Appearance.fontColor.withAlphaComponent(isClosePressed ? 1 : 0.55).setStroke()
        cross.stroke()
    }

    private func fillColor() -> NSColor {
        let accent = Appearance.highlightFocusedBorderColor
        if isDragSource { return accent.withAlphaComponent(0.55) }
        if isDropTarget { return accent.withAlphaComponent(0.3) }
        return isCurrentSpace ? accent.withAlphaComponent(0.25) : Appearance.fontColor.withAlphaComponent(0.1)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
