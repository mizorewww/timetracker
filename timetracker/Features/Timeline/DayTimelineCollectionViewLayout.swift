import UIKit

/// Custom `UICollectionViewLayout` positioning plan blocks, gaps, actual
/// segments, hour ticks, and the current-time line.
final class DayTimelineCollectionViewLayout: UICollectionViewLayout {
    enum Section: Int, CaseIterable { case planBlocks, planGaps, actualSegments, untrackedGaps }

    static let axisLineKind = "timeline.axisLine"
    static let topInset: CGFloat = 24
    static let bottomInset: CGFloat = 44
    static let planLaneGap: CGFloat = 4

    var geometry: DayTimelineGeometry? { didSet { if oldValue != geometry { invalidateLayout() } } }
    var columnMetrics = DayTimelineColumnMetrics(totalWidth: 0, gutterWidth: 52, mode: .both, actualLanes: 1) {
        didSet { if oldValue != columnMetrics { invalidateLayout() } }
    }

    var hourTickHeight: CGFloat = 24
    var nowLineHeight: CGFloat = 28

    private var itemAttrs: [IndexPath: UICollectionViewLayoutAttributes] = [:]
    private var axisAttrs: [IndexPath: UICollectionViewLayoutAttributes] = [:]
    private var contentSize: CGSize = .zero

    override var collectionViewContentSize: CGSize { contentSize }

    override func prepare() {
        super.prepare()
        itemAttrs.removeAll(keepingCapacity: true)
        axisAttrs.removeAll(keepingCapacity: true)
        guard let cv = collectionView, cv.bounds.width > 0, let geometry else {
            contentSize = .zero
            return
        }
        contentSize = CGSize(width: cv.bounds.width, height: max(Self.topInset + geometry.contentHeight + Self.bottomInset, cv.bounds.height))

        if let plan = columnMetrics.plan {
            addLaned(geometry.planPlacements.prefix(cv.numberOfItems(inSection: 0)).map { ($0.span, $0.lane, $0.laneCount) }, .planBlocks, span: plan, gap: Self.planLaneGap, insetY: 0)
            addGaps(geometry.planGaps, .planGaps, in: cv, span: plan, z: 2)
        }
        if let actual = columnMetrics.actual {
            addLaned(geometry.actualPlacements.prefix(cv.numberOfItems(inSection: 2)).map { ($0.span, $0.lane, $0.laneCount) }, .actualSegments, span: actual, gap: 3, insetY: 1)
            addGaps(geometry.untrackedGaps, .untrackedGaps, in: cv, span: actual, z: 1)
        }
        for (i, line) in geometry.axisLines.enumerated() {
            let ip = IndexPath(item: i, section: 0)
            let attrs = UICollectionViewLayoutAttributes(forSupplementaryViewOfKind: Self.axisLineKind, with: ip)
            let h = line.isNow ? nowLineHeight : hourTickHeight
            attrs.frame = CGRect(x: 0, y: Self.topInset + line.y - h / 2, width: cv.bounds.width, height: h)
            attrs.zIndex = line.isNow ? 5 : -10
            axisAttrs[ip] = attrs
        }
    }

    func frameForPlanBlock(lineID: UUID) -> CGRect? {
        geometry?.planPlacements.firstIndex { $0.id == lineID }.flatMap { itemAttrs[IndexPath(item: $0, section: 0)]?.frame }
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

    private func addLaned(_ items: [(span: ClosedRange<CGFloat>, lane: Int, laneCount: Int)], _ section: Section, span: DayTimelineColumnMetrics.Span, gap: CGFloat, insetY: CGFloat) {
        for (i, p) in items.enumerated() {
            let w = (span.width - CGFloat(p.laneCount - 1) * gap) / CGFloat(p.laneCount)
            add(section, i, z: 10, CGRect(x: (span.x + CGFloat(p.lane) * (w + gap)).rounded(.toNearestOrAwayFromZero), y: Self.topInset + p.span.lowerBound + insetY, width: w, height: max(1, p.span.upperBound - p.span.lowerBound - insetY * 2)))
        }
    }

    private func addGaps(_ gaps: [DayTimelineGeometry.GapPlacement], _ section: Section, in cv: UICollectionView, span: DayTimelineColumnMetrics.Span, z: Int) {
        for (i, g) in gaps.prefix(cv.numberOfItems(inSection: section.rawValue)).enumerated() {
            add(section, i, z: z, CGRect(x: span.x, y: Self.topInset + g.span.lowerBound, width: span.width, height: g.span.upperBound - g.span.lowerBound))
        }
    }
}

final class DayTimelineCollectionView: ListCollectionView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let metrics = (collectionViewLayout as? DayTimelineCollectionViewLayout)?.columnMetrics
        return super.hitTest(CGPoint(x: metrics?.nearestX(to: point.x) ?? point.x, y: point.y), with: event)
    }
}
