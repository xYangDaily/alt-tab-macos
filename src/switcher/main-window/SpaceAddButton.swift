import Cocoa

/// The narrow column past the last desktop that creates a new one. Without it the only way to add a Space is Mission
/// Control or a shell, which is a different place than the one the desktops are managed from here.
class SpaceAddButton: FlippedView {
    private let plus = NSTextField(labelWithString: "+")
    private var isPressed = false

    convenience init() {
        self.init(frame: .zero)
        plus.alignment = .center
        plus.drawsBackground = false
        plus.isBordered = false
        plus.isEditable = false
        plus.isSelectable = false
        plus.font = NSFont.systemFont(ofSize: (Appearance.fontHeight * 1.8).rounded(), weight: .medium)
        addSubview(plus)
        setAccessibilityRole(.button)
    }

    func setPressed(_ pressed: Bool) {
        guard pressed != isPressed else { return }
        isPressed = pressed
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        plus.sizeToFit()
        plus.frame = CGRect(x: 0, y: (bounds.height - plus.frame.height) / 2, width: bounds.width,
            height: plus.frame.height)
    }

    /// Dashed like the slot of a desktop with no window, because it is the same kind of thing: a place in the grid that
    /// is not a desktop yet. It fills in on press so the click is answered before the panel closes.
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: Appearance.cellCornerRadius,
            yRadius: Appearance.cellCornerRadius)
        if isPressed {
            Appearance.highlightFocusedBorderColor.withAlphaComponent(0.25).setFill()
            path.fill()
        }
        path.lineWidth = 2
        path.setLineDash([6, 5], count: 2, phase: 0)
        Appearance.fontColor.withAlphaComponent(isPressed ? 0.7 : 0.35).setStroke()
        path.stroke()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
