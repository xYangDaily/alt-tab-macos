import XCTest

/// Pins desktop-column placement and the shared grid arithmetic: tile positions, row wrapping, panel
/// dimensions, centering, and the appearance size **auto** settles on. Pure numbers in, numbers out.
///
/// Groups: A one row · B wrapping · C right-to-left · D tile size (the shape of #6010) · E centering ·
/// F the auto size.
final class TileGridLayoutTests: XCTestCase {
    private let padding = CGFloat(5)
    private let tileHeight = CGFloat(100)

    func testPredictionUsesLiveGeometryAndOrder() {
        let photo = TileGridLayout.Source(size: CGSize(width: 3840, height: 2160), isIcon: false)
        let small = TileGridLayout.Source(size: CGSize(width: 30, height: 20), isIcon: false)
        let icon = TileGridLayout.Source(size: small.size, isIcon: true)
        let metrics = TileGridLayout.Metrics(thumbnailLimit: CGSize(width: 160, height: 90), minTileWidth: 40,
            fixedContentWidth: nil, horizontalInsets: 8, tileHeight: 116, widthMax: 210, padding: 1, isLeftToRight: true)
        let plan = TileGridLayout.Plan([photo, small], metrics)
        XCTAssertEqual(plan.thumbnailSizes, [CGSize(width: 160, height: 90), small.size!])
        XCTAssertEqual(plan.widths, [168, 40])
        XCTAssertEqual(plan.layout.rows, [[0], [1]])
        XCTAssertTrue(plan.matches([photo, small], metrics))
        XCTAssertFalse(plan.matches([small, photo], metrics))
        XCTAssertFalse(plan.matches([photo], metrics))
        XCTAssertFalse(plan.matches([photo, icon], metrics))
        let titles = TileGridLayout.Metrics(thumbnailLimit: metrics.thumbnailLimit, minTileWidth: 40,
            fixedContentWidth: 90, horizontalInsets: 8, tileHeight: 40, widthMax: 210, padding: 1, isLeftToRight: false)
        XCTAssertFalse(plan.matches([photo, small], titles))
        let changed = TileGridLayout.Plan([photo, small], titles)
        XCTAssertEqual(changed.widths, [98, 98])
        XCTAssertEqual(changed.viewportWidth, 199)
        XCTAssertEqual(changed.layout.origins.map { $0.x }, [100, 1])
        XCTAssertEqual(plan.layout.origins.map { $0.x }, [1, 65])
        var search = titles
        search.searchVisible = true
        XCTAssertFalse(changed.matches([photo, small], search))
        XCTAssertEqual(TileGridLayout.Plan([photo, small], search).layout.origins.map { $0.x }, [105, 6])
        XCTAssertEqual(TileGridLayout.Plan([], metrics).viewportWidth, 210)
    }

    private func layout(_ widths: [CGFloat], widthMax: CGFloat, tileHeight: CGFloat? = nil,
                        isLeftToRight: Bool = true) -> TileGridLayout.Result {
        TileGridLayout.compute(TileGridLayout.Input(widths: widths, tileHeight: tileHeight ?? self.tileHeight,
            widthMax: widthMax, padding: padding, isLeftToRight: isLeftToRight))
    }

    // MARK: - A. One row

    func testTilesAdvanceByTheirOwnWidthPlusPadding() {
        let result = layout([40, 40], widthMax: 100)
        XCTAssertEqual(result.origins, [CGPoint(x: 5, y: 5), CGPoint(x: 50, y: 5)])
        XCTAssertEqual(result.rows, [[0, 1]])
        XCTAssertEqual(result.maxX, 95)
        XCTAssertEqual(result.maxY, 110)
    }

    func testEmptyGridStillReservesOneRow() {
        let result = layout([], widthMax: 100)
        XCTAssertEqual(result.origins, [])
        XCTAssertEqual(result.rows, [[]])
        XCTAssertEqual(result.maxX, 0)
        XCTAssertEqual(result.maxY, 110)
    }

    func testSingleTileFillsTheGridExactly() {
        let result = layout([90], widthMax: 100)
        XCTAssertEqual(result.rows, [[0]])
        XCTAssertEqual(result.maxX, 100)
    }

    // MARK: - B. Wrapping

    func testATileThatWouldCrossTheEdgeStartsANewRow() {
        let result = layout([40, 40, 40], widthMax: 100)
        XCTAssertEqual(result.origins, [CGPoint(x: 5, y: 5), CGPoint(x: 50, y: 5), CGPoint(x: 5, y: 110)])
        XCTAssertEqual(result.rows, [[0, 1], [2]])
        XCTAssertEqual(result.maxX, 95)
        XCTAssertEqual(result.maxY, 215)
    }

    func testEachRowIsOneTileHeightPlusPaddingBelowTheLast() {
        let result = layout([90, 90, 90, 90], widthMax: 100)
        XCTAssertEqual(result.origins.map { $0.y }, [5, 110, 215, 320])
        XCTAssertEqual(result.rows, [[0], [1], [2], [3]])
        XCTAssertEqual(result.maxY, 425)
    }

    func testSingleTileWiderThanTheGrid() {
        let result = layout([200], widthMax: 100)
        XCTAssertEqual(result.rows, [[0]])
        XCTAssertEqual(result.origins, [CGPoint(x: 5, y: 5)])
        XCTAssertEqual(result.maxX, 210)
        XCTAssertEqual(result.maxY, 110)
    }

    // MARK: - C. Right to left

    func testRtlPlacesTilesFromTheRightEdge() {
        let result = layout([40, 40, 40], widthMax: 100, isLeftToRight: false)
        XCTAssertEqual(result.origins, [CGPoint(x: 55, y: 5), CGPoint(x: 10, y: 5), CGPoint(x: 55, y: 110)])
        XCTAssertEqual(result.rows, [[0, 1], [2]])
        XCTAssertEqual(result.maxX, 95)
        XCTAssertEqual(result.maxY, 215)
    }

    func testRtlWrapsWhenTheLeadingEdgeWouldPassZero() {
        let result = layout([90], widthMax: 100, isLeftToRight: false)
        XCTAssertEqual(result.rows, [[0]])
        XCTAssertEqual(result.origins, [CGPoint(x: 5, y: 5)])
    }

    func testShortRtlRowRemainsInsideTheShrunkenViewport() {
        let widths: [CGFloat] = [200, 200, 200]
        let result = layout(widths, widthMax: 1280, isLeftToRight: false)
        let crop = TileGridLayout.rightToLeftCropOffset(layoutWidth: 1280, viewportWidth: result.maxX)
        let frames = zip(result.origins, widths).map { CGRect(x: $0.x - crop, y: $0.y, width: $1, height: tileHeight) }
        XCTAssertEqual(frames.map(\.minX), [415, 210, 5])
        XCTAssertTrue(frames.allSatisfy { $0.minX >= 0 && $0.maxX <= result.maxX })
    }

    func testRtlSearchMinimumWidthKeepsTheShortRowCenteredAndVisible() {
        let result = layout([40, 40], widthMax: 1280, isLeftToRight: false)
        let viewportWidth = CGFloat(320)
        let crop = TileGridLayout.rightToLeftCropOffset(layoutWidth: 1280, viewportWidth: viewportWidth)
        let centering = TileGridLayout.centeringOffset([40, 40], padding: padding, within: viewportWidth)
        let frames = result.origins.map { CGRect(x: $0.x - crop - centering, y: $0.y, width: 40, height: tileHeight) }
        XCTAssertEqual(frames.map(\.minX), [162, 117])
        XCTAssertTrue(frames.allSatisfy { $0.minX >= 0 && $0.maxX <= viewportWidth })
        XCTAssertEqual(frames[0].maxX, viewportWidth - frames[1].minX, accuracy: 1)
    }

    // MARK: - D. Tile size (the shape of #6010)

    /// A three-line title added two line heights (38pt at the medium appearance) to `labelHeight`, and
    /// `TileView.height` adds `labelHeight` straight into the tile. Every row below the first moved down by
    /// that much, for every window — which is what the report describes as the grid breaking.
    func testATallerTileMovesEveryRowDownByTheDifference() {
        let normal = layout([40, 40, 40], widthMax: 100)
        let inflated = layout([40, 40, 40], widthMax: 100, tileHeight: tileHeight + 38)
        XCTAssertEqual(inflated.origins[2].y - normal.origins[2].y, 38)
        XCTAssertEqual(inflated.maxY - normal.maxY, 76)
        XCTAssertEqual(inflated.rows, normal.rows)
    }

    func testANarrowerGridWrapsSooner() {
        let widths = [40, 40, 40] as [CGFloat]
        XCTAssertEqual(layout(widths, widthMax: 140).rows.count, 1)
        XCTAssertEqual(layout(widths, widthMax: 100).rows.count, 2)
        XCTAssertEqual(layout(widths, widthMax: 50).rows.count, 3)
    }

    func testWiderTilesFitFewerPerRow() {
        XCTAssertEqual(layout([20, 20, 20, 20], widthMax: 120).rows, [[0, 1, 2, 3]])
        XCTAssertEqual(layout([45, 45, 45, 45], widthMax: 120).rows, [[0, 1], [2, 3]])
    }

    // MARK: - E. Centering

    func testAFullRowIsNotMoved() {
        let rows: [[CGFloat]] = [[40, 40]]
        XCTAssertEqual(rows.map { TileGridLayout.centeringOffset($0, padding: padding, within: 95) }, [0])
    }

    func testAShortRowIsCentered() {
        let rows: [[CGFloat]] = [[40, 40], [40]]
        XCTAssertEqual(rows.map { TileGridLayout.centeringOffset($0, padding: padding, within: 95) }, [0, 23])
    }

    func testAnEmptyRowGetsNoOffset() {
        let rows: [[CGFloat]] = [[], [40]]
        XCTAssertEqual(rows.map { TileGridLayout.centeringOffset($0, padding: padding, within: 95) }, [0, 23])
    }

    func testARowWiderThanTheSpaceIsNotPulledBack() {
        let rows: [[CGFloat]] = [[400]]
        XCTAssertEqual(rows.map { TileGridLayout.centeringOffset($0, padding: padding, within: 95) }, [0])
    }

    func testChangingWidthWithTheSameSlotsRebindsLabelEdgesInBothDirections() {
        for rtl in [false, true] {
            var bounds = [Int: (x: CGFloat, width: CGFloat)]()
            for available: CGFloat in [330, 225, 330] {
                let grid = layout(Array(repeating: 100, count: 6), widthMax: available, isLeftToRight: !rtl)
                grid.forEachPosition(leftToRight: !rtl) { index, _, position in
                    bounds[index] = position.labelBounds(tileWidth: 100, titleWidth: 300, viewportWidth: available, inset: 4, edgePadding: 8)
                }
                XCTAssertEqual(grid.rows.count, available == 330 ? 2 : 3)
                let isPhysicalLeft = (available == 225) != rtl
                XCTAssertEqual(bounds[2]?.x, isPhysicalLeft ? 8 : -92)
                XCTAssertEqual(bounds[2]?.width, 184)
            }
        }
    }

    func testIconLabelWithNeighboursCentersAndSingleShortLabelFitsItsTile() {
        for rtl in [false, true] {
            let middle = TileGridLayout.RowPosition(column: 1, count: 3, leftToRight: !rtl)
            let label = middle.labelBounds(tileWidth: 100, titleWidth: 310, viewportWidth: 600, inset: 4, edgePadding: 8)
            XCTAssertEqual(label.x, -46)
            XCTAssertEqual(label.width, 192)
            let single = TileGridLayout.RowPosition(column: 0, count: 1, leftToRight: !rtl)
            let short = single.labelBounds(tileWidth: 100, titleWidth: 40, viewportWidth: 100, inset: 4, edgePadding: 8)
            XCTAssertEqual(short.x, 8)
            XCTAssertEqual(short.width, 84)
        }
    }

    func testAWiderTileStartingALaterRowSetsThePanelWidth() {
        for ltr in [false, true] {
            let grid = layout([40, 80], widthMax: 100, isLeftToRight: ltr)
            XCTAssertEqual(grid.rows, [[0], [1]])
            XCTAssertEqual(grid.maxX, 90)
            XCTAssertEqual(grid.maxY, 215)
        }
    }

    func testGridInvariantsAcrossFractionalAndOversizedTiles() {
        for limit in [CGFloat(65), 99, 145, 210, 480] {
            for count in 0...12 {
                let widths = (0..<count).map { CGFloat(($0 * 37 + count * 11) % 160) + 10.5 }
                let left = layout(widths, widthMax: limit)
                let right = layout(widths, widthMax: limit, isLeftToRight: false)
                XCTAssertEqual(left.rows, right.rows)
                XCTAssertEqual(left.rows.flatMap { $0 }, Array(widths.indices))
                XCTAssertEqual(left.maxX, right.maxX)
                XCTAssertEqual(left.maxY, right.maxY)
                XCTAssertEqual(left.rows.contains(where: { $0.isEmpty }), count == 0)
                for i in widths.indices {
                    XCTAssertEqual(right.origins[i].y, left.origins[i].y)
                    XCTAssertEqual(left.origins[i].x + right.origins[i].x + widths[i], max(limit, left.maxX))
                    XCTAssertLessThanOrEqual(left.origins[i].x + widths[i], left.maxX)
                }
                XCTAssertEqual(left.maxY, CGFloat(left.rows.count) * (tileHeight + padding) + padding)
            }
        }
    }

    // MARK: - F. The auto size

    func testAutoTakesTheFirstSizeThatFits() {
        let heights: [String: CGFloat] = ["large": 200, "medium": 100, "small": 50]
        let picked = TileGridLayout.firstSizeThatFits(["large", "medium", "small"], heightMax: 300) { heights[$0]! }
        XCTAssertEqual(picked, "large")
    }

    func testAutoFallsThroughToTheNextSize() {
        let heights: [String: CGFloat] = ["large": 200, "medium": 100, "small": 50]
        var measured = [String]()
        let picked = TileGridLayout.firstSizeThatFits(["large", "medium", "small"], heightMax: 150) {
            measured.append($0)
            return heights[$0]!
        }
        XCTAssertEqual(picked, "medium")
        XCTAssertEqual(measured, ["large", "medium"])
    }

    func testAutoKeepsTheSmallestWhenNothingFits() {
        let heights: [String: CGFloat] = ["large": 200, "medium": 100, "small": 50]
        let picked = TileGridLayout.firstSizeThatFits(["large", "medium", "small"], heightMax: 10) { heights[$0]! }
        XCTAssertEqual(picked, "small")
    }

    /// In production the measurement applies the size to `Appearance` before laying the grid out, so the
    /// appearance is left on whatever was measured last. It must be the size that is returned.
    func testAutoMeasuresEachCandidateExactlyOnce() {
        var measured = [String]()
        let picked = TileGridLayout.firstSizeThatFits(["large", "medium", "small"], heightMax: 10) {
            measured.append($0)
            return 999
        }
        XCTAssertEqual(measured, ["large", "medium", "small"])
        XCTAssertEqual(picked, measured.last)
    }

    // MARK: - H. Desktop columns

    /// Windows assigned to multiple Spaces get one cell in each column, ordered by the desktop topology.
    func testDesktopColumnsGroupAndRepeatWindows() {
        let sources = (0..<3).map { _ in TileGridLayout.Source(size: CGSize(width: 40, height: 50), isIcon: false) }
        let metrics = TileGridLayout.Metrics(thumbnailLimit: CGSize(width: 100, height: 100), minTileWidth: 40,
            fixedContentWidth: 40, horizontalInsets: 0, tileHeight: 50, widthMax: 200, padding: 5, isLeftToRight: true)
        let columns = [
            TileGridLayout.Column(spaceId: 10, sourceIndexes: [0, 1]),
            TileGridLayout.Column(spaceId: 15, sourceIndexes: []),
            TileGridLayout.Column(spaceId: 20, sourceIndexes: [2, 0]),
        ]
        let plan = TileGridLayout.Plan(sources, metrics, columns: columns)
        XCTAssertEqual(plan.cellSourceIndexes, [0, 1, 2, 0])
        XCTAssertEqual(plan.cellSpaceIds, [10, 10, 20, 20])
        XCTAssertEqual(plan.layout.rows, [[0, 2], [1, 3]])
        XCTAssertEqual(plan.layout.origins, [
            CGPoint(x: 5, y: 5), CGPoint(x: 5, y: 60),
            CGPoint(x: 50, y: 5), CGPoint(x: 50, y: 60),
        ])
        XCTAssertEqual(plan.layout.maxX, 95)
        XCTAssertTrue(plan.matches(sources, metrics, columns: columns))
        XCTAssertFalse(plan.matches(sources, metrics, columns: columns.reversed().map { $0 }))
    }

    /// A desktop with no window keeps its column when a slot width is reserved, so it can be seen (and used as a drop
    /// target) instead of vanishing from the grid.
    func testEmptyDesktopKeepsItsColumnWhenASlotWidthIsReserved() {
        let sources = (0..<2).map { _ in TileGridLayout.Source(size: CGSize(width: 40, height: 50), isIcon: false) }
        var metrics = TileGridLayout.Metrics(thumbnailLimit: CGSize(width: 100, height: 100), minTileWidth: 40,
            fixedContentWidth: 40, horizontalInsets: 0, tileHeight: 50, widthMax: 200, padding: 5, isLeftToRight: true)
        metrics.emptyColumnWidth = 40
        let columns = [
            TileGridLayout.Column(spaceId: 10, sourceIndexes: [0]),
            TileGridLayout.Column(spaceId: 15, sourceIndexes: []),
            TileGridLayout.Column(spaceId: 20, sourceIndexes: [1]),
        ]
        let plan = TileGridLayout.Plan(sources, metrics, columns: columns)
        XCTAssertEqual(plan.columnSpaceIds, [10, 15, 20])
        XCTAssertEqual(plan.emptyColumns, [false, true, false])
        XCTAssertEqual(plan.cellSpaceIds, [10, 20])
        XCTAssertEqual(plan.layout.columnFrames.map(\.origin.x), [5, 50, 95])
        XCTAssertEqual(plan.layout.columnFrames.map(\.width), [40, 40, 40])
        XCTAssertEqual(plan.layout.origins, [CGPoint(x: 5, y: 5), CGPoint(x: 95, y: 5)])
        XCTAssertEqual(plan.layout.maxX, 140)
    }

    /// The slot takes no room unless a width is reserved for it, which is what keeps a windows-only layout unchanged.
    func testEmptyDesktopIsDroppedWithoutASlotWidth() {
        let sources = (0..<2).map { _ in TileGridLayout.Source(size: CGSize(width: 40, height: 50), isIcon: false) }
        let metrics = TileGridLayout.Metrics(thumbnailLimit: CGSize(width: 100, height: 100), minTileWidth: 40,
            fixedContentWidth: 40, horizontalInsets: 0, tileHeight: 50, widthMax: 200, padding: 5, isLeftToRight: true)
        let columns = [
            TileGridLayout.Column(spaceId: 10, sourceIndexes: [0]),
            TileGridLayout.Column(spaceId: 15, sourceIndexes: []),
            TileGridLayout.Column(spaceId: 20, sourceIndexes: [1]),
        ]
        let plan = TileGridLayout.Plan(sources, metrics, columns: columns)
        XCTAssertEqual(plan.columnSpaceIds, [10, 20])
        XCTAssertEqual(plan.emptyColumns, [false, false])
        XCTAssertEqual(plan.layout.origins, [CGPoint(x: 5, y: 5), CGPoint(x: 50, y: 5)])
    }

    /// A shorter column reports the strip below its last card, which is the part of that desktop a card can still be
    /// dropped on. A column with no card reports nothing: its whole area is the slot.
    func testBlankStripIsReportedBelowTheCardsOfAShorterColumn() {
        let sources = (0..<3).map { _ in TileGridLayout.Source(size: CGSize(width: 40, height: 50), isIcon: false) }
        var metrics = TileGridLayout.Metrics(thumbnailLimit: CGSize(width: 100, height: 100), minTileWidth: 40,
            fixedContentWidth: 40, horizontalInsets: 0, tileHeight: 50, widthMax: 200, padding: 5, isLeftToRight: true)
        metrics.emptyColumnWidth = 40
        let columns = [
            TileGridLayout.Column(spaceId: 10, sourceIndexes: [0, 1]),
            TileGridLayout.Column(spaceId: 15, sourceIndexes: []),
            TileGridLayout.Column(spaceId: 20, sourceIndexes: [2]),
        ]
        let plan = TileGridLayout.Plan(sources, metrics, columns: columns)
        XCTAssertEqual(plan.layout.columnFrames, [
            CGRect(x: 5, y: 5, width: 40, height: 105),
            CGRect(x: 50, y: 5, width: 40, height: 105),
            CGRect(x: 95, y: 5, width: 40, height: 105),
        ])
        XCTAssertEqual(plan.blankColumnFrames, [nil, nil, CGRect(x: 95, y: 55, width: 40, height: 55)])
    }

    /// Every column keeps the reserved strip, including the tallest one, so no desktop is ever left without a flat
    /// area a card can be dropped on.
    func testEveryColumnKeepsTheReservedDropStrip() {
        let sources = (0..<4).map { _ in TileGridLayout.Source(size: CGSize(width: 40, height: 50), isIcon: false) }
        var metrics = TileGridLayout.Metrics(thumbnailLimit: CGSize(width: 100, height: 100), minTileWidth: 40,
            fixedContentWidth: 40, horizontalInsets: 0, tileHeight: 50, widthMax: 200, padding: 5, isLeftToRight: true)
        metrics.emptyColumnWidth = 40
        metrics.dropStripHeight = 26
        let columns = [
            TileGridLayout.Column(spaceId: 10, sourceIndexes: [0, 1]),
            TileGridLayout.Column(spaceId: 20, sourceIndexes: [2]),
        ]
        let plan = TileGridLayout.Plan(sources, metrics, columns: columns)
        // 2 rows of 50 + 5 -> the last card's bottom edge is at 110, then the reserved strip.
        XCTAssertEqual(plan.layout.maxY, 141)
        XCTAssertEqual(plan.layout.columnFrames, [
            CGRect(x: 5, y: 5, width: 40, height: 131),
            CGRect(x: 50, y: 5, width: 40, height: 131),
        ])
        // The tallest column keeps exactly the reserved strip; the shorter one also covers its empty row.
        XCTAssertEqual(plan.blankColumnFrames, [
            CGRect(x: 5, y: 110, width: 40, height: 26),
            CGRect(x: 50, y: 55, width: 40, height: 81),
        ])
    }

    /// The block that names and moves each desktop sits above its column, one per column, and pushes the cards down by
    /// its height so the two never overlap: the column under it is the drop area for cards.
    func testTitleBarIsReservedAboveEveryColumn() {
        let sources = (0..<3).map { _ in TileGridLayout.Source(size: CGSize(width: 40, height: 50), isIcon: false) }
        var metrics = TileGridLayout.Metrics(thumbnailLimit: CGSize(width: 100, height: 100), minTileWidth: 40,
            fixedContentWidth: 40, horizontalInsets: 0, tileHeight: 50, widthMax: 200, padding: 5, isLeftToRight: true)
        metrics.emptyColumnWidth = 40
        metrics.titleBarHeight = 30
        let columns = [
            TileGridLayout.Column(spaceId: 10, sourceIndexes: [0, 1]),
            TileGridLayout.Column(spaceId: 15, sourceIndexes: []),
            TileGridLayout.Column(spaceId: 20, sourceIndexes: [2]),
        ]
        let plan = TileGridLayout.Plan(sources, metrics, columns: columns)
        XCTAssertEqual(plan.titleBarFrames, [
            CGRect(x: 5, y: 5, width: 40, height: 30),
            CGRect(x: 50, y: 5, width: 40, height: 30),
            CGRect(x: 95, y: 5, width: 40, height: 30),
        ])
        XCTAssertEqual(plan.layout.origins.first, CGPoint(x: 5, y: 35))
        XCTAssertEqual(plan.layout.columnFrames.map(\.minY), [35, 35, 35])
    }

    /// A desktop with no window gets a handle too, otherwise the empty column would be the one column that cannot be
    /// moved out of the way.
    func testTitleBarIsReservedAboveAnEmptyColumn() {
        let sources = [TileGridLayout.Source(size: CGSize(width: 40, height: 50), isIcon: false)]
        var metrics = TileGridLayout.Metrics(thumbnailLimit: CGSize(width: 100, height: 100), minTileWidth: 40,
            fixedContentWidth: 40, horizontalInsets: 0, tileHeight: 50, widthMax: 200, padding: 5, isLeftToRight: true)
        metrics.emptyColumnWidth = 40
        metrics.titleBarHeight = 30
        let columns = [
            TileGridLayout.Column(spaceId: 10, sourceIndexes: [0]),
            TileGridLayout.Column(spaceId: 15, sourceIndexes: []),
        ]
        let plan = TileGridLayout.Plan(sources, metrics, columns: columns)
        XCTAssertEqual(plan.titleBarFrames.map(\.width), [40, 40])
        XCTAssertEqual(plan.titleBarFrames.map(\.minX), [5, 50])
    }

    /// The blank part of a column is measured from the column's own top edge, so reserving the title bar above it does
    /// not make the strip start above the last card.
    func testBlankStripStartsUnderTheLastCardBelowTheTitleBar() {
        let sources = (0..<2).map { _ in TileGridLayout.Source(size: CGSize(width: 40, height: 50), isIcon: false) }
        var metrics = TileGridLayout.Metrics(thumbnailLimit: CGSize(width: 100, height: 100), minTileWidth: 40,
            fixedContentWidth: 40, horizontalInsets: 0, tileHeight: 50, widthMax: 200, padding: 5, isLeftToRight: true)
        metrics.titleBarHeight = 30
        let columns = [
            TileGridLayout.Column(spaceId: 10, sourceIndexes: [0, 1]),
            TileGridLayout.Column(spaceId: 20, sourceIndexes: [0]),
        ]
        let plan = TileGridLayout.Plan(sources, metrics, columns: columns)
        // Title bar 5..35, then cards 50 tall with 5 between: the short column's card ends at 85, and the strip
        // covers 85..140. Measuring from the top of the document would put it at 55, over the card itself.
        XCTAssertEqual(plan.blankColumnFrames, [nil, CGRect(x: 50, y: 85, width: 40, height: 55)])
    }

    /// The add-desktop control takes a narrow column of its own past the last desktop, and the desktop columns keep
    /// their 1:1 alignment with `columnSpaceIds` — the control belongs to no Space.
    func testAddControlGetsANarrowColumnAfterTheLastDesktop() {
        let sources = (0..<2).map { _ in TileGridLayout.Source(size: CGSize(width: 40, height: 50), isIcon: false) }
        var metrics = TileGridLayout.Metrics(thumbnailLimit: CGSize(width: 100, height: 100), minTileWidth: 40,
            fixedContentWidth: 40, horizontalInsets: 0, tileHeight: 50, widthMax: 300, padding: 5, isLeftToRight: true)
        metrics.addSpaceWidth = 20
        let columns = [
            TileGridLayout.Column(spaceId: 10, sourceIndexes: [0]),
            TileGridLayout.Column(spaceId: 20, sourceIndexes: [1]),
        ]
        let plan = TileGridLayout.Plan(sources, metrics, columns: columns)
        XCTAssertEqual(plan.columnSpaceIds, [10, 20])
        XCTAssertEqual(plan.layout.columnFrames.map(\.minX), [5, 50])
        XCTAssertEqual(plan.addSpaceFrame, CGRect(x: 95, y: 5, width: 20, height: 50))
        XCTAssertEqual(plan.layout.maxX, 120)
    }

    /// Without a reserved width there is no control, which is what a caller that only wants windows asks for.
    func testAddControlIsOmittedWithoutAWidth() {
        let sources = [TileGridLayout.Source(size: CGSize(width: 40, height: 50), isIcon: false)]
        let metrics = TileGridLayout.Metrics(thumbnailLimit: CGSize(width: 100, height: 100), minTileWidth: 40,
            fixedContentWidth: 40, horizontalInsets: 0, tileHeight: 50, widthMax: 300, padding: 5, isLeftToRight: true)
        let plan = TileGridLayout.Plan(sources, metrics,
            columns: [TileGridLayout.Column(spaceId: 10, sourceIndexes: [0])])
        XCTAssertNil(plan.addSpaceFrame)
    }

    /// Mirrored with the reading direction like the desktop columns, so it stays past the last desktop in RTL too.
    func testAddControlMirrorsInRtl() {
        let columns = [[40]] as [[CGFloat]]
        let ltr = TileGridLayout.computeColumns(columns, widths: [40], tileHeight: 50, padding: 5,
            isLeftToRight: true, trailingWidth: 20)
        let rtl = TileGridLayout.computeColumns(columns, widths: [40], tileHeight: 50, padding: 5,
            isLeftToRight: false, trailingWidth: 20)
        XCTAssertEqual(ltr.trailingFrame, CGRect(x: 50, y: 5, width: 20, height: 50))
        XCTAssertEqual(rtl.trailingFrame, CGRect(x: 5, y: 5, width: 20, height: 50))
    }

    /// The preview of a move packs the columns the way the real layout does, so what is drawn during a drag is what the
    /// layout after the move will show.
    func testReorderedColumnOriginsPackLikeTheRealLayout() {
        let frames = [CGRect(x: 5, y: 0, width: 40, height: 50),
                      CGRect(x: 50, y: 0, width: 40, height: 50),
                      CGRect(x: 95, y: 0, width: 40, height: 50)]
        XCTAssertEqual(TileGridLayout.reorderedColumnOrigins(frames, padding: 5, from: 0, to: 2,
            isLeftToRight: true), [95, 5, 50])
        XCTAssertEqual(TileGridLayout.reorderedColumnOrigins(frames, padding: 5, from: 2, to: 0,
            isLeftToRight: true), [50, 95, 5])
        XCTAssertEqual(TileGridLayout.reorderedColumnOrigins(frames, padding: 5, from: 1, to: 1,
            isLeftToRight: true), [5, 50, 95])
        XCTAssertNil(TileGridLayout.reorderedColumnOrigins(frames, padding: 5, from: 0, to: 3,
            isLeftToRight: true))
    }

    /// RTL packs towards the left, so the same move mirrors.
    func testReorderedColumnOriginsMirrorInRtl() {
        let frames = [CGRect(x: 95, y: 0, width: 40, height: 50),
                      CGRect(x: 50, y: 0, width: 40, height: 50),
                      CGRect(x: 5, y: 0, width: 40, height: 50)]
        XCTAssertEqual(TileGridLayout.reorderedColumnOrigins(frames, padding: 5, from: 0, to: 2,
            isLeftToRight: false), [5, 95, 50])
    }

    /// While a card is dragged onto another desktop, the column it came from closes the hole and the column it is over
    /// opens a slot at the row it would be inserted at, so no card is ever covered for the length of the gesture.
    func testDraggedCardMakesRoomInTheTargetColumn() {
        let columns: [[CGRect]] = [
            [CGRect(x: 0, y: 0, width: 40, height: 50), CGRect(x: 0, y: 55, width: 40, height: 50),
             CGRect(x: 0, y: 110, width: 40, height: 50)],
            [CGRect(x: 45, y: 0, width: 40, height: 50), CGRect(x: 45, y: 55, width: 40, height: 50)],
        ]
        // Out of the first column's top card, into the second at row 1: the two cards behind it move up, and the two
        // from row 1 down make the slot.
        XCTAssertEqual(TileGridLayout.cardShiftOffsets(columns, fromColumn: 0, fromRow: 0, toColumn: 1,
            insertionRow: 1, pitch: 55), [[0, -55, -55], [0, 55]])
        // Dropped past the target's last card nothing has to move over there, and the hole still has to close.
        XCTAssertEqual(TileGridLayout.cardShiftOffsets(columns, fromColumn: 0, fromRow: 0, toColumn: 1,
            insertionRow: 2, pitch: 55), [[0, -55, -55], [0, 0]])
        // Out of the last row: nothing behind it to close.
        XCTAssertEqual(TileGridLayout.cardShiftOffsets(columns, fromColumn: 0, fromRow: 2, toColumn: 1,
            insertionRow: 0, pitch: 55), [[0, 0, 0], [55, 55]])
    }

    /// Nothing rearranges while the drag is still over its own desktop: the order inside a desktop is the switcher's
    /// sort, so a slot opened there would promise a rearrangement the drop cannot keep.
    func testDraggedCardLeavesItsOwnColumnAlone() {
        let columns: [[CGRect]] = [[CGRect(x: 0, y: 0, width: 40, height: 50),
                                    CGRect(x: 0, y: 55, width: 40, height: 50)]]
        XCTAssertEqual(TileGridLayout.cardShiftOffsets(columns, fromColumn: 0, fromRow: 0, toColumn: 0,
            insertionRow: 1, pitch: 55), [[0, 0]])
    }

    /// Each desktop column uses its widest tile, centers narrower tiles, and mirrors desktop order in RTL.
    func testDesktopColumnsUseTheirWidestTileAndMirrorInRtl() {
        let columns = [[40, 80], [60]] as [[CGFloat]]
        let ltr = TileGridLayout.computeColumns(columns, tileHeight: 100, padding: 5, isLeftToRight: true)
        let rtl = TileGridLayout.computeColumns(columns, tileHeight: 100, padding: 5, isLeftToRight: false)
        XCTAssertEqual(ltr.rows, [[0, 2], [1]])
        XCTAssertEqual(ltr.origins, [CGPoint(x: 25, y: 5), CGPoint(x: 5, y: 110), CGPoint(x: 90, y: 5)])
        XCTAssertEqual(rtl.origins, [CGPoint(x: 90, y: 5), CGPoint(x: 70, y: 110), CGPoint(x: 5, y: 5)])
        XCTAssertEqual(ltr.maxX, 155)
        XCTAssertEqual(rtl.maxX, ltr.maxX)
        XCTAssertEqual(ltr.maxY, 215)
    }
}
