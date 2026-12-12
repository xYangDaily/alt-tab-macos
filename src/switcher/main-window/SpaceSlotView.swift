import Cocoa

/// The slot a desktop with no window occupies in the grid. Without it an empty Space would be invisible, and there
/// would be nowhere to aim when dragging a card into another desktop — the whole point of showing it.
class SpaceSlotView: FlippedView {
    private let label = NSTextField(labelWithString: "")
    private(set) var spaceId: UInt64?

    convenience init() {
        self.init(frame: .zero)
        label.alignment = .center
        label.drawsBackground = false
        label.isBordered = false
        label.isEditable = false
        label.isSelectable = false
        addSubview(label)
    }

    /// The number is the Space's own index, the one `Spaces.idsAndIndexes` and the tile badges both use.
    func bind(spaceId: UInt64, number: Int) {
        self.spaceId = spaceId
        label.stringValue = String(number)
        label.font = NSFont.systemFont(ofSize: (Appearance.fontHeight * 1.6).rounded(), weight: .semibold)
        setAccessibilityLabel(String(format: NSLocalizedString("Window is on Space %d", comment: ""), number))
        needsDisplay = true
        needsLayout = true
    }

    override func layout() {
        super.layout()
        label.sizeToFit()
        label.frame = CGRect(x: 0, y: (bounds.height - label.frame.height) / 2, width: bounds.width, height: label.frame.height)
    }

    /// A dashed outline with nothing behind it: the slot has to read as "an empty desktop", not as a card.
    override func draw(_ dirtyRect: NSRect) {
        let inset: CGFloat = 2
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset),
            xRadius: Appearance.cellCornerRadius, yRadius: Appearance.cellCornerRadius)
        path.lineWidth = 2
        path.setLineDash([6, 5], count: 2, phase: 0)
        Appearance.fontColor.withAlphaComponent(0.35).setStroke()
        path.stroke()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
