import CoreGraphics

/// Pure decisions behind the two Space buttons drawn on a window card: where the trailing pair sits beside the window
/// controls, when the buttons apply to a window, and which desktop "the last Space" is.
enum CardSpaceButtons {
    /// Button origins relative to the thumbnail's top-left corner. `leading` is in left-to-right order; `trailing` too,
    /// with the last entry flush with the trailing edge.
    struct Layout: Equatable {
        let leading: [CGPoint]
        let trailing: [CGPoint]
    }

    /// A window can be sent to another Space when it is a real window with a WindowServer id for yabai to address, and
    /// it is not fullscreen: macOS keeps a fullscreen window on a Space of its own.
    static func canMove(isWindowlessApp: Bool, isFullscreen: Bool, hasWindowId: Bool) -> Bool {
        !isWindowlessApp && !isFullscreen && hasWindowId
    }

    /// The window controls sit at the leading edge, wrapping inside the thumbnail when it is too narrow. The Space
    /// buttons sit flush with the trailing edge on the same row; when that row has no room left for them, they move to
    /// the next row below the controls, still flush-right.
    static func layout(thumbnailWidth: CGFloat, leadingCount: Int, trailingCount: Int, buttonSize: CGFloat,
                       spacing: CGFloat, margin: CGFloat, top: CGFloat) -> Layout {
        var leading = [CGPoint]()
        var x = margin
        var y = top
        for _ in 0..<leadingCount {
            leading.append(CGPoint(x: x, y: y))
            x += buttonSize + spacing
            if x + buttonSize > thumbnailWidth {
                x = margin
                y += buttonSize + spacing
            }
        }
        let leadingBottom = leading.map(\.y).max() ?? top
        let leadingRowEnd = leading.filter { $0.y == top }.map { $0.x + buttonSize }.max() ?? (margin - spacing)
        let pairWidth = trailingCount > 0
            ? CGFloat(trailingCount) * buttonSize + CGFloat(trailingCount - 1) * spacing : 0
        let right = thumbnailWidth - margin
        let fitsOnLeadingRow = leadingCount == 0 || right - pairWidth >= leadingRowEnd + spacing
        let trailingY = fitsOnLeadingRow ? top : leadingBottom + buttonSize + spacing
        let trailing = (0..<trailingCount).map { index in
            CGPoint(x: right - CGFloat(trailingCount - index) * buttonSize
                    - CGFloat(trailingCount - 1 - index) * spacing, y: trailingY)
        }
        return Layout(leading: leading, trailing: trailing)
    }

    /// The desktop "move to the last Space" targets: the last desktop of the display the window is on, falling back to
    /// the last desktop overall when the window's display is unknown.
    static func lastSpaceId(screenSpaces: [UInt64], allSpaces: [UInt64]) -> UInt64? {
        screenSpaces.last ?? allSpaces.last
    }
}
