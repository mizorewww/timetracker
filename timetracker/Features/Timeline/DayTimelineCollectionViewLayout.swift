import UIKit

/// Custom `UICollectionViewLayout` positioning plan blocks, gaps, actual
/// segments, hour ticks, and the current-time line.
final class DayTimelineCollectionViewLayout: UICollectionViewLayout {
    enum Section: Int, CaseIterable {
        case planBlocks, planGaps, actualSegments, untrackedGaps
    }

    static let axisLineKind = "timeline.axisLine"
    static let topInset: CGFloat = 14
    static let bottomInset: CGFloat = 36

    var geometry: DayTimelineGeometry? { didSet { if oldValue != geometry { invalidateLayout() } } }
    var columnMetrics = DayTimelineColumnMetrics(totalWidth: 320, gutterWidth: 52, mode: .both) {
        didSet { if oldValue != columnMetrics { invalidateLayout() } }
    }

    var hourTickHeight: CGFloat = 24
    var nowLineHeight: CGFloat = 28
    var resizingOverride: (lineID: UUID, bottomY: CGFloat)? { didSet { invalidateLayout() } }

    private var itemAttrs: [IndexPath: UICollectionViewLayoutAttributes] = [:]
    private var axisAttrs: [IndexPath: UICollectionViewLayoutAttributes] = [:]
    private var contentSize: CGSize = .zero

    override var collectionViewContentSize: CGSize { contentSize }

    override func prepare() {
        super.prepare()
        itemAttrs.removeAll(keepingCapacity: true)
        axisAttrs.removeAll(keepingCapacity: true)
        guard let cv = collectionView, let geometry else {
            contentSize = .zero
            return
        }
        let width = cv.bounds.width
        contentSize = CGSize(width: width, height: max(Self.topInset + geometry.contentHeight + Self.bottomInset, cv.bounds.height))

        if let plan = columnMetrics.plan {
            for (i, p) in geometry.planPlacements.prefix(cv.numberOfItems(inSection: Section.planBlocks.rawValue)).enumerated() {
                let laneW = (plan.width - CGFloat(p.laneCount - 1) * 4) / CGFloat(p.laneCount)
                let topY = Self.topInset + p.span.lowerBound
                let isResizing = resizingOverride?.lineID == p.id
                let bottomY = isResizing ? max(topY + Theme.minimumTarget, resizingOverride!.bottomY) : (Self.topInset + p.span.upperBound)
                add(.planBlocks, i, z: isResizing ? 30 : 10, CGRect(x: (plan.x + CGFloat(p.lane) * (laneW + 4)).rounded(.toNearestOrAwayFromZero), y: topY, width: laneW, height: bottomY - topY))
            }
            addGaps(geometry.planGaps, .planGaps, in: cv, span: plan, z: 2)
        }

        if let actual = columnMetrics.actual {
            for (i, p) in geometry.actualPlacements.prefix(cv.numberOfItems(inSection: Section.actualSegments.rawValue)).enumerated() {
                let laneW = (actual.width - CGFloat(p.laneCount - 1) * 3) / CGFloat(p.laneCount)
                add(.actualSegments, i, z: 10, CGRect(x: (actual.x + CGFloat(p.lane) * (laneW + 3)).rounded(.toNearestOrAwayFromZero), y: Self.topInset + p.span.lowerBound + 1, width: laneW, height: max(1, p.span.upperBound - p.span.lowerBound - 2)))
            }
            addGaps(geometry.untrackedGaps, .untrackedGaps, in: cv, span: actual, z: 1)
        }

        for (i, line) in geometry.axisLines.enumerated() {
            let ip = IndexPath(item: i, section: 0)
            let attrs = UICollectionViewLayoutAttributes(forSupplementaryViewOfKind: Self.axisLineKind, with: ip)
            let h = line.isNow ? nowLineHeight : hourTickHeight
            attrs.frame = CGRect(x: 0, y: Self.topInset + line.y - h / 2, width: width, height: h)
            attrs.zIndex = line.isNow ? 50 : -10
            axisAttrs[ip] = attrs
        }
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        itemAttrs.values.filter { $0.frame.intersects(rect) } + axisAttrs.values.filter { $0.frame.intersects(rect) }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? { itemAttrs[indexPath] }
    override func layoutAttributesForSupplementaryView(ofKind kind: String, at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? { kind == Self.axisLineKind ? axisAttrs[indexPath] : nil }
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { collectionView.map { abs($0.bounds.width - newBounds.width) > 0.5 } ?? false }

    func axisY(fromCollectionY y: CGFloat) -> CGFloat { y - Self.topInset }
    func collectionY(fromAxisY y: CGFloat) -> CGFloat { y + Self.topInset }

    private func add(_ section: Section, _ item: Int, z: Int, _ frame: CGRect) {
        let ip = IndexPath(item: item, section: section.rawValue)
        let attrs = UICollectionViewLayoutAttributes(forCellWith: ip)
        attrs.frame = frame
        attrs.zIndex = z
        itemAttrs[ip] = attrs
    }

    private func addGaps(_ gaps: [DayTimelineGeometry.GapPlacement], _ section: Section, in cv: UICollectionView, span: DayTimelineColumnMetrics.Span, z: Int) {
        for (i, g) in gaps.prefix(cv.numberOfItems(inSection: section.rawValue)).enumerated() {
            add(section, i, z: z, CGRect(x: span.x, y: Self.topInset + g.span.lowerBound, width: span.width, height: g.span.upperBound - g.span.lowerBound))
        }
    }
}
