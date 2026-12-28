import UIKit

/// Custom `UICollectionViewLayout` positioning plan blocks, plan gaps, actual
/// segments, untracked gaps, hour ticks, column divider, now line, and empty hint.
final class DayTimelineCollectionViewLayout: UICollectionViewLayout {
    enum Section: Int, CaseIterable {
        case planBlocks = 0
        case planGaps = 1
        case actualSegments = 2
        case untrackedGaps = 3
    }

    enum SupplementaryKind {
        static let hourTick = "timeline.hourTick"
        static let nowLine = "timeline.nowLine"
    }

    static let topInset: CGFloat = 14
    static let bottomInset: CGFloat = 36

    var geometry: DayTimelineGeometry? {
        didSet { if oldValue != geometry { invalidateLayout() } }
    }

    var columnMetrics = DayTimelineColumnMetrics(totalWidth: 320, gutterWidth: 52, showsActualColumn: true) {
        didSet { if oldValue != columnMetrics { invalidateLayout() } }
    }

    /// Live override while dragging a plan block's bottom resize handle.
    var resizingOverride: (lineID: UUID, bottomY: CGFloat)? {
        didSet { invalidateLayout() }
    }

    private var itemAttributes: [IndexPath: UICollectionViewLayoutAttributes] = [:]
    private var supplementaryAttributes: [String: [IndexPath: UICollectionViewLayoutAttributes]] = [:]
    private var calculatedContentSize: CGSize = .zero

    override var collectionViewContentSize: CGSize { calculatedContentSize }

    override func prepare() {
        super.prepare()
        itemAttributes.removeAll(keepingCapacity: true)
        supplementaryAttributes.removeAll(keepingCapacity: true)
        guard let collectionView, let geometry else {
            calculatedContentSize = .zero
            return
        }

        let width = collectionView.bounds.width
        let metrics = columnMetrics
        calculatedContentSize = CGSize(
            width: width,
            height: max(Self.topInset + geometry.contentHeight + Self.bottomInset, collectionView.bounds.height)
        )

        // Section 0: Plan blocks
        let planCount = min(collectionView.numberOfItems(inSection: Section.planBlocks.rawValue), geometry.planPlacements.count)
        let planLaneGap: CGFloat = 4
        for index in 0 ..< planCount {
            let p = geometry.planPlacements[index]
            let laneW = (metrics.planWidth - CGFloat(p.laneCount - 1) * planLaneGap) / CGFloat(p.laneCount)
            let topY = Self.topInset + p.span.lowerBound
            var bottomY = Self.topInset + p.span.upperBound
            if let override = resizingOverride, override.lineID == p.id {
                bottomY = max(topY + 44, override.bottomY)
            }
            let ip = IndexPath(item: index, section: Section.planBlocks.rawValue)
            let attrs = UICollectionViewLayoutAttributes(forCellWith: ip)
            attrs.frame = CGRect(
                x: (metrics.planFrameX + CGFloat(p.lane) * (laneW + planLaneGap)).rounded(.toNearestOrAwayFromZero),
                y: topY,
                width: max(44, laneW),
                height: max(44, bottomY - topY)
            )
            attrs.zIndex = (resizingOverride?.lineID == p.id) ? 30 : 10
            itemAttributes[ip] = attrs
        }

        // Section 1: Plan gaps
        addGapAttributes(geometry.planGaps, section: .planGaps, in: collectionView, x: metrics.planFrameX, width: metrics.planWidth, zIndex: 2)

        // Section 2 & 3: Actual segments & untracked gaps
        if let actualX = metrics.actualFrameX, let actualW = metrics.actualWidth {
            let actualCount = min(collectionView.numberOfItems(inSection: Section.actualSegments.rawValue), geometry.actualPlacements.count)
            let gapW: CGFloat = 3
            for index in 0 ..< actualCount {
                let p = geometry.actualPlacements[index]
                let laneW = (actualW - CGFloat(p.laneCount - 1) * gapW) / CGFloat(p.laneCount)
                let ip = IndexPath(item: index, section: Section.actualSegments.rawValue)
                let attrs = UICollectionViewLayoutAttributes(forCellWith: ip)
                attrs.frame = CGRect(
                    x: (actualX + CGFloat(p.lane) * (laneW + gapW)).rounded(.toNearestOrAwayFromZero),
                    y: Self.topInset + p.span.lowerBound + 1,
                    width: max(28, laneW),
                    height: max(42, p.span.upperBound - p.span.lowerBound - 2)
                )
                attrs.zIndex = 10
                itemAttributes[ip] = attrs
            }

            addGapAttributes(geometry.untrackedGaps, section: .untrackedGaps, in: collectionView, x: actualX, width: actualW, zIndex: 1)
        }

        // Supplementaries
        var hourMap: [IndexPath: UICollectionViewLayoutAttributes] = [:]
        for (index, tick) in geometry.hourTicks.enumerated() {
            let ip = IndexPath(item: index, section: 0)
            let attrs = UICollectionViewLayoutAttributes(forSupplementaryViewOfKind: SupplementaryKind.hourTick, with: ip)
            attrs.frame = CGRect(x: 0, y: Self.topInset + tick.y - 12, width: width, height: 24)
            attrs.zIndex = -10
            hourMap[ip] = attrs
        }
        supplementaryAttributes[SupplementaryKind.hourTick] = hourMap

        if let nowY = geometry.nowLineY {
            let ip = IndexPath(item: 0, section: 0)
            let attrs = UICollectionViewLayoutAttributes(forSupplementaryViewOfKind: SupplementaryKind.nowLine, with: ip)
            attrs.frame = CGRect(x: 0, y: Self.topInset + nowY - 14, width: width, height: 28)
            attrs.zIndex = 50
            supplementaryAttributes[SupplementaryKind.nowLine] = [ip: attrs]
        }
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        itemAttributes.values.filter { $0.frame.intersects(rect) }
            + supplementaryAttributes.values.flatMap { $0.values.filter { $0.frame.intersects(rect) } }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        itemAttributes[indexPath]
    }

    override func layoutAttributesForSupplementaryView(ofKind kind: String, at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        supplementaryAttributes[kind]?[indexPath]
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        collectionView.map { abs($0.bounds.width - newBounds.width) > 0.5 } ?? false
    }

    func axisY(fromCollectionY y: CGFloat) -> CGFloat { y - Self.topInset }
    func collectionY(fromAxisY y: CGFloat) -> CGFloat { y + Self.topInset }

    private func addGapAttributes(
        _ gaps: [DayTimelineGeometry.GapPlacement],
        section: Section,
        in collectionView: UICollectionView,
        x: CGFloat,
        width: CGFloat,
        zIndex: Int
    ) {
        let count = min(collectionView.numberOfItems(inSection: section.rawValue), gaps.count)
        for index in 0 ..< count {
            let gap = gaps[index]
            let ip = IndexPath(item: index, section: section.rawValue)
            let attrs = UICollectionViewLayoutAttributes(forCellWith: ip)
            attrs.frame = CGRect(
                x: x,
                y: Self.topInset + gap.span.lowerBound,
                width: width,
                height: max(0, gap.span.upperBound - gap.span.lowerBound)
            )
            attrs.zIndex = zIndex
            itemAttributes[ip] = attrs
        }
    }
}
