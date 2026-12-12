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

    func setDragState(isSource: Bool, isTarget: Bool) {
        guard isSource != isDragSource || isTarget != isDropTarget else { return }
        isDragSource = isSource
        isDropTarget = isTarget
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        label.sizeToFit()
        label.frame = CGRect(x: Appearance.interCellPadding * 4, y: (bounds.height - label.frame.height) / 2,
            width: max(0, bounds.width - Appearance.interCellPadding * 8), height: label.frame.height)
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
