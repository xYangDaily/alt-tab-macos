import Foundation
import CoreGraphics

/// Thumbnail sizes and tile positions depend only on window dimensions and the viewport. The same
/// inputs can be laid out off-main while a summon is pending or reused on a later presentation.
///
/// Coordinates are the document view's: y grows downward (`FlippedView`), origin at the top-left in LTR and
/// at the top-right in RTL.
enum TileGridLayout {
    struct Source: Equatable {
        let size: CGSize?
        let isIcon: Bool
    }

    struct Column: Equatable {
        let spaceId: UInt64
        let sourceIndexes: [Int]
    }

    struct Metrics: Equatable {
        let thumbnailLimit: CGSize
        let minTileWidth: CGFloat
        let fixedContentWidth: CGFloat?
        let horizontalInsets: CGFloat
        let tileHeight: CGFloat
        let widthMax: CGFloat
        let padding: CGFloat
        let isLeftToRight: Bool
        var searchVisible = false
        /// Width a Space with no window takes. 0 drops such Spaces from the grid, which is what a caller that only
        /// wants the windows asks for.
        var emptyColumnWidth: CGFloat = 0
        /// Room reserved under every column, so even the tallest desktop keeps a flat strip a card can be dropped on.
        var dropStripHeight: CGFloat = 0
        /// Room reserved above every column for its `SpaceTitleBar`, the handle that moves the desktop.
        var titleBarHeight: CGFloat = 0
        /// Width of the control that adds a desktop, placed after the last column. 0 leaves it out.
        var addSpaceWidth: CGFloat = 0
    }

    struct Plan {
        let sources: [Source]
        let metrics: Metrics
        let columns: [Column]?
        let cellSourceIndexes: [Int]
        let cellSpaceIds: [UInt64?]
        let thumbnailSizes: [CGSize]
        let widths: [CGFloat]
        let layout: Result
        let viewportWidth: CGFloat
        /// One per laid-out column, in layout order, aligned with `layout.columnFrames`.
        let columnSpaceIds: [UInt64]
        /// Whether that column has no window — a Space the user can still drop one into.
        let emptyColumns: [Bool]
        /// The part of each column below its last tile, aligned with `columnSpaceIds`. `nil` for a column with no tile
        /// at all, which is already marked by its own slot. This blank strip belongs to the same Space: a card dropped
        /// anywhere in the column's outline lands on that desktop, not only on a card.
        let blankColumnFrames: [CGRect?]
        /// The block above each column that names the desktop and moves it, aligned with `columnSpaceIds`. Apart from
        /// `columnFrames`, it is the only place a Space can be grabbed: the column underneath is the drop area for
        /// cards, so the two cannot share a hit test.
        let titleBarFrames: [CGRect]
        /// The narrow column after the last one that creates a desktop. It belongs to no Space, so it is reported
        /// apart from `columnFrames` and the columns keep their 1:1 alignment with `columnSpaceIds`.
        let addSpaceFrame: CGRect?

        init(_ sources: [Source], _ metrics: Metrics, columns: [Column]? = nil) {
            self.sources = sources
            self.metrics = metrics
            self.columns = columns
            let sourceSizes = sources.map { TileGridLayout.thumbnailSize($0, limit: metrics.thumbnailLimit) }
            let sourceWidths = sourceSizes.map {
                max(((metrics.fixedContentWidth ?? $0.width) + metrics.horizontalInsets).rounded(), metrics.minTileWidth).rounded()
            }
            let cellSourceIndexes = columns?.flatMap(\.sourceIndexes) ?? Array(sources.indices)
            self.cellSourceIndexes = cellSourceIndexes
            cellSpaceIds = columns?.flatMap { column in Array(repeating: Optional(column.spaceId), count: column.sourceIndexes.count) }
                ?? Array(repeating: nil, count: sources.count)
            thumbnailSizes = cellSourceIndexes.map { sourceSizes[$0] }
            let cellWidths = cellSourceIndexes.map { sourceWidths[$0] }
            widths = cellWidths
            var grid: Result
            if let columns {
                let rendered = TileGridLayout.renderedColumns(columns, sourceWidths: sourceWidths,
                    emptyColumnWidth: metrics.emptyColumnWidth)
                columnSpaceIds = rendered.map(\.spaceId)
                emptyColumns = rendered.map { $0.cellWidths.isEmpty }
                grid = computeColumns(rendered.map(\.cellWidths), widths: rendered.map(\.width),
                    tileHeight: metrics.tileHeight, padding: metrics.padding, isLeftToRight: metrics.isLeftToRight,
                    bottomInset: metrics.dropStripHeight, topInset: metrics.titleBarHeight,
                    trailingWidth: metrics.addSpaceWidth)
                blankColumnFrames = TileGridLayout.blankColumnFrames(rendered, columnFrames: grid.columnFrames,
                    tileHeight: metrics.tileHeight, padding: metrics.padding)
            } else {
                columnSpaceIds = []
                emptyColumns = []
                blankColumnFrames = []
                grid = compute(Input(widths: sourceWidths, tileHeight: metrics.tileHeight, widthMax: metrics.widthMax,
                    padding: metrics.padding, isLeftToRight: metrics.isLeftToRight))
            }
            let minimum = (metrics.searchVisible || cellWidths.isEmpty) ? min(metrics.widthMax, 320) : 0
            viewportWidth = max(min(grid.maxX, metrics.widthMax), minimum)
            if columns != nil {
                let offset = max(0, ((viewportWidth - grid.maxX) / 2).rounded())
                for index in grid.origins.indices { grid.origins[index].x += offset }
                for index in grid.columnFrames.indices { grid.columnFrames[index].origin.x += offset }
                if let frame = grid.trailingFrame { grid.trailingFrame = frame.offsetBy(dx: offset, dy: 0) }
            } else {
                let crop = metrics.isLeftToRight ? 0 : rightToLeftCropOffset(layoutWidth: metrics.widthMax, viewportWidth: viewportWidth)
                for row in grid.rows {
                    let offset = centeringOffset(row.lazy.map { cellWidths[$0] }, padding: metrics.padding, within: viewportWidth)
                    let shift = metrics.isLeftToRight ? offset : -crop - offset
                    for index in row { grid.origins[index].x += shift }
                }
            }
            layout = grid
            addSpaceFrame = grid.trailingFrame
            titleBarFrames = columns == nil ? [] : grid.columnFrames.map {
                CGRect(x: $0.minX, y: $0.minY - metrics.titleBarHeight, width: $0.width, height: metrics.titleBarHeight)
            }
        }

        func matches(_ sources: [Source], _ metrics: Metrics, columns: [Column]? = nil) -> Bool {
            self.metrics == metrics && self.sources == sources && self.columns == columns
        }
    }

    static func thumbnailSize(_ source: Source, limit: CGSize) -> CGSize {
        guard let size = source.size, size.width > 0, size.height > 0 else { return .zero }
        let imageWidth = size.width
        let imageHeight = size.height
        let thumbnailWidthMax = limit.width
        let thumbnailHeightMax = limit.height
        // don't stretch very small windows; keep them 1:1 in the switcher
        if !source.isIcon && imageWidth < thumbnailWidthMax && imageHeight < thumbnailHeightMax {
            return size
        }
        let thumbnailHeight = min(imageHeight, thumbnailHeightMax)
        let thumbnailWidth = min(imageWidth, thumbnailWidthMax)
        let imageRatio = imageWidth / imageHeight
        let thumbnailRatio = thumbnailWidth / thumbnailHeight
        var width: CGFloat
        var height: CGFloat
        if thumbnailRatio > imageRatio {
            // Keep the height and reduce the width
            width = imageWidth * thumbnailHeight / imageHeight
            height = thumbnailHeight
        } else if thumbnailRatio < imageRatio {
            // Keep the width and reduce the height
            width = thumbnailWidth
            height = imageHeight * thumbnailWidth / imageWidth
        } else {
            // Enlarge the height to the maximum height and enlarge the width
            width = thumbnailHeightMax / imageHeight * imageWidth
            height = thumbnailHeightMax
        }
        return NSSize(width: width.rounded(), height: height.rounded())
    }

    struct Input {
        var widths: [CGFloat]
        var tileHeight: CGFloat
        var widthMax: CGFloat
        var padding: CGFloat
        var isLeftToRight: Bool

        init(widths: [CGFloat], tileHeight: CGFloat, widthMax: CGFloat, padding: CGFloat, isLeftToRight: Bool = true) {
            self.widths = widths
            self.tileHeight = tileHeight
            self.widthMax = widthMax
            self.padding = padding
            self.isLeftToRight = isLeftToRight
        }
    }

    struct Result: Equatable {
        /// One per input width, in the same order.
        var origins: [CGPoint]
        /// One strip per laid-out column, in order, in the same coordinates as `origins`. A column with no window has
        /// no origin of its own, so this is the only way to know where its slot is.
        var columnFrames: [CGRect] = []
        /// Where the add-desktop control went, when one was reserved. It holds no cell, which is why it is not in
        /// `columnFrames`.
        var trailingFrame: CGRect?
        /// Input indexes, grouped by row. Always holds at least one row, empty input included.
        var rows: [[Int]]
        /// What the panel is sized from: the far edge of the widest run of tiles, and the bottom of the
        /// last row. Both include the padding that follows the tile.
        var maxX: CGFloat
        var maxY: CGFloat

        func forEachPosition(leftToRight: Bool, _ apply: (Int, Int, RowPosition) -> Void) {
            for (rowIndex, row) in rows.enumerated() {
                for (column, index) in row.enumerated() {
                    apply(index, rowIndex, RowPosition(column: column, count: row.count, leftToRight: leftToRight))
                }
            }
        }
    }

    struct RowPosition {
        let columnFromLeft: Int
        let count: Int

        init(column: Int, count: Int, leftToRight: Bool) {
            self.count = count
            columnFromLeft = leftToRight ? column : count - 1 - column
        }

        /// The label may extend into a neighbouring icon's space, up to twice its own tile width.
        /// At a physical edge it grows inward, including when the reading direction is RTL.
        func labelBounds(tileWidth: CGFloat, titleWidth: CGFloat, viewportWidth: CGFloat,
                         inset: CGFloat, edgePadding: CGFloat) -> (x: CGFloat, width: CGFloat) {
            let atLeft = columnFromLeft == 0
            let atRight = columnFromLeft == count - 1
            let edges = (atLeft ? 1 : 0) + (atRight ? 1 : 0)
            let padding = CGFloat(edges) * edgePadding
            let maximum = min(tileWidth * CGFloat(min(count, 2)), viewportWidth) - inset * 2
            var width = max(min(titleWidth, maximum), tileWidth) - padding
            if edges == 1 && titleWidth <= width - padding { width -= padding }
            if atLeft { return (edgePadding, width) }
            if atRight { return (tileWidth - width - edgePadding, width) }
            return (-max(0, (width - tileWidth) / 2), width)
        }
    }

    static func compute(_ input: Input) -> Result {
        var advance = input.padding
        var y = input.padding
        var maxX = CGFloat(0)
        var origins = [CGPoint]()
        var rows = [[Int]()]
        for (index, width) in input.widths.enumerated() {
            if !rows[rows.count - 1].isEmpty && (advance + width + input.padding).rounded(.down) > input.widthMax {
                rows.append([])
                advance = input.padding
                y = (y + input.tileHeight + input.padding).rounded(.down)
            }
            origins.append(CGPoint(x: advance, y: y))
            rows[rows.count - 1].append(index)
            advance = (advance + width + input.padding).rounded(.down)
            maxX = max(maxX, advance)
        }
        if !input.isLeftToRight {
            let rightEdge = max(input.widthMax, maxX)
            for i in origins.indices { origins[i].x = rightEdge - origins[i].x - input.widths[i] }
        }
        return Result(origins: origins, rows: rows, maxX: maxX, maxY: y + input.tileHeight + input.padding)
    }

    struct RenderedColumn: Equatable {
        let spaceId: UInt64
        /// Width of every cell in the column, in row order; empty for a Space with no window.
        let cellWidths: [CGFloat]
        let width: CGFloat
    }

    /// Keeps every column that has something to show: its widest cell, or `emptyColumnWidth` for a Space with no
    /// window. A Space with neither is dropped, which is what a caller that is not reserving slots asks for.
    static func renderedColumns(_ columns: [Column], sourceWidths: [CGFloat],
                                emptyColumnWidth: CGFloat) -> [RenderedColumn] {
        columns.compactMap { column in
            let cellWidths = column.sourceIndexes.map { sourceWidths[$0] }
            let width = cellWidths.max() ?? emptyColumnWidth
            guard width > 0 || !cellWidths.isEmpty else { return nil }
            return RenderedColumn(spaceId: column.spaceId, cellWidths: cellWidths, width: width)
        }
    }

    /// Convenience for callers that only have cell widths (tests): empty columns take no room here.
    /// Everything in a column below its last tile, for marking the column as a drop target even where no card is
    /// drawn. With `dropStripHeight` reserved, the tallest column still gets that much room. A column with no cell
    /// returns `nil`: its whole area is the slot, which is already marked.
    static func blankColumnFrames(_ columns: [RenderedColumn], columnFrames: [CGRect], tileHeight: CGFloat,
                                  padding: CGFloat) -> [CGRect?] {
        zip(columns, columnFrames).map { column, frame in
            let rows = column.cellWidths.count
            guard rows > 0 else { return nil }
            // Starts at the last card's bottom edge, so the strip covers the inter-cell gap too. Measured from the
            // frame's own top edge, which is where the first row starts whatever is reserved above it.
            let top = frame.minY + CGFloat(rows - 1) * (tileHeight + padding) + tileHeight
            guard top < frame.maxY else { return nil }
            return CGRect(x: frame.minX, y: top, width: frame.width, height: frame.maxY - top)
        }
    }

    static func computeColumns(_ columns: [[CGFloat]], tileHeight: CGFloat, padding: CGFloat,
                               isLeftToRight: Bool) -> Result {
        let kept = columns.filter { !$0.isEmpty }
        return computeColumns(kept, widths: kept.compactMap { $0.max() }, tileHeight: tileHeight, padding: padding,
            isLeftToRight: isLeftToRight)
    }

    static func computeColumns(_ columns: [[CGFloat]], widths columnWidths: [CGFloat], tileHeight: CGFloat,
                               padding: CGFloat, isLeftToRight: Bool, bottomInset: CGFloat = 0,
                               topInset: CGFloat = 0, trailingWidth: CGFloat = 0) -> Result {
        let rowCount = max(1, columns.map(\.count).max() ?? 0)
        let trailing = trailingWidth > 0 ? trailingWidth + padding : 0
        let maxX = (columnWidths.isEmpty ? 0 : padding + columnWidths.reduce(0) { $0 + $1 + padding }) + trailing
        let firstRowY = padding + topInset
        var origins = [CGPoint]()
        var rows = Array(repeating: [Int](), count: rowCount)
        var columnFrames = [CGRect]()
        var columnX = padding
        for (widths, columnWidth) in zip(columns, columnWidths) {
            let originX = isLeftToRight ? columnX : maxX - columnX - columnWidth
            columnFrames.append(CGRect(x: originX, y: firstRowY, width: columnWidth,
                height: CGFloat(rowCount) * (tileHeight + padding) - padding + bottomInset))
            for (row, width) in widths.enumerated() {
                let x = columnX + (columnWidth - width) / 2
                let cellX = isLeftToRight ? x : maxX - x - width
                origins.append(CGPoint(x: cellX, y: firstRowY + CGFloat(row) * (tileHeight + padding)))
                rows[row].append(origins.count - 1)
            }
            columnX += columnWidth + padding
        }
        var trailingFrame: CGRect?
        if trailingWidth > 0 {
            let height = CGFloat(rowCount) * (tileHeight + padding) - padding + bottomInset
            let x = isLeftToRight ? columnX : maxX - columnX - trailingWidth
            trailingFrame = CGRect(x: x, y: firstRowY, width: trailingWidth, height: height)
        }
        return Result(origins: origins, columnFrames: columnFrames, trailingFrame: trailingFrame, rows: rows, maxX: maxX,
            maxY: firstRowY + CGFloat(rowCount) * (tileHeight + padding) + bottomInset)
    }

    /// The vertical offset every card takes while another one is dragged from one desktop to another: the column being
    /// left closes the hole, and the column being entered opens a slot at `insertionRow`, so nothing is covered for the
    /// length of the gesture. Both columns answer `0` per card when the drag stays over its own desktop — the order
    /// inside a desktop is the switcher's own sort, so opening a slot there would promise a rearrangement the drop
    /// cannot keep.
    static func cardShiftOffsets(_ columns: [[CGRect]], fromColumn: Int, fromRow: Int, toColumn: Int,
                                 insertionRow: Int, pitch: CGFloat) -> [[CGFloat]] {
        guard columns.indices.contains(fromColumn), columns.indices.contains(toColumn),
              fromColumn != toColumn else { return columns.map { $0.map { _ in 0 } } }
        return columns.indices.map { column in
            columns[column].indices.map { row in
                switch column {
                    case fromColumn: return row > fromRow ? -pitch : 0
                    case toColumn: return row >= insertionRow ? pitch : 0
                    default: return 0
                }
            }
        }
    }

    /// Where every column sits when the one at `from` is dropped at `to`, measured the way `columnFrames` is: the
    /// columns pack from the first one's edge with `padding` between them, so a preview of a move can be drawn without
    /// laying the grid out again. `from == to` answers the arrangement as it stands. `nil` only for an index that is
    /// not a column.
    static func reorderedColumnOrigins(_ frames: [CGRect], padding: CGFloat, from: Int, to: Int,
                                       isLeftToRight: Bool) -> [CGFloat]? {
        guard frames.indices.contains(from), frames.indices.contains(to),
              let first = frames.first else { return nil }
        var order = Array(frames.indices)
        order.insert(order.remove(at: from), at: to)
        var origins = [CGFloat](repeating: 0, count: frames.count)
        var advance = isLeftToRight ? first.minX : first.maxX
        for index in order {
            let width = frames[index].width
            origins[index] = isLeftToRight ? advance : advance - width
            advance += (isLeftToRight ? 1 : -1) * (width + padding)
        }
        return origins
    }

    static func centeringOffset<Widths: Collection>(_ widths: Widths, padding: CGFloat, within: CGFloat) -> CGFloat where Widths.Element == CGFloat {
        guard !widths.isEmpty else { return 0 }
        let rowWidth = widths.reduce(padding) { $0 + $1 + padding }
        return max(0, ((within - rowWidth) / 2).rounded())
    }

    /// RTL origins start at the maximum layout width, before the panel shrinks to its content.
    static func rightToLeftCropOffset(layoutWidth: CGFloat, viewportWidth: CGFloat) -> CGFloat {
        max(0, layoutWidth - viewportWidth)
    }

    /// The auto size: the first candidate whose grid fits in `heightMax`, and the last candidate when none
    /// do. `measure` is called once for every candidate up to and including the chosen one, in order — the
    /// production caller applies the size to `Appearance` inside it before laying the grid out, so the
    /// appearance is left on the size this returns.
    static func firstSizeThatFits<Size>(_ candidates: [Size], heightMax: CGFloat, measure: (Size) -> CGFloat) -> Size? {
        for (position, candidate) in candidates.enumerated() {
            if measure(candidate) <= heightMax || position == candidates.count - 1 { return candidate }
        }
        return nil
    }

}
