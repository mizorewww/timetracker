import UIKit

/// The evidence behind one question of the Analytics page.
final class AnalyticsCategoryViewController: AnalyticsPageController {
    private static let maximumFocusRounds = 20
    private static let maximumForecasts = 6

    private let category: AnalyticsCategory

    init(_ category: AnalyticsCategory, context: SceneContext, session: AnalyticsSession) {
        self.category = category
        super.init(context: context, session: session)
        title = category.destinationTitle
        navigationItem.largeTitleDisplayMode = .never
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.accessibilityIdentifier = "analytics.categoryDetail.\(category.rawValue)"
    }

    override var loadingIdentifier: String {
        "analytics.detail.initialLoading"
    }

    override func contentSections(for loaded: AnalyticsLoadedSnapshot) -> [ListSection] {
        let snapshot = loaded.snapshot
        let request = loaded.request
        switch category {
        case .overview:
            return [metrics(snapshot), glossary]
        case .time:
            return request.range == .today
                ? [
                    hourDistribution(snapshot.todayActivity, request), rhythm(snapshot.rhythm),
                    timeline(snapshot.timeline, request),
                ]
                : [dailyTrend(snapshot.daily, request), rhythm(snapshot.rhythm)]
        case .tasks:
            return [
                group(
                    snapshot.categoryBreakdown, request, name: "categoryUsage",
                    identifier: "analytics.categoryUsage.header"
                ),
                taskUsage(snapshot, request),
                group(snapshot.rootBreakdown, request, name: "rootUsage"),
            ]
        case .pomodoro:
            return [focusRounds(snapshot.completedFocusRoundSegmentIDs, showsDate: request.range != .today)]
        case .decisions:
            let isCurrent = request.range.isCurrentPeriod(
                request.evaluationKey.interval.start, liveNow: session.now
            )
            return [insights(snapshot.insights)] + (isCurrent ? [forecasts] : [])
        case .quality:
            return [quality(snapshot.quality), overlaps(snapshot.overlaps)]
        }
    }

    /// `name` selects the section's title and subtitle.
    private func section(
        _ name: String,
        identifier: String? = nil,
        info: InformationPage? = nil,
        rows: [ListRow]
    ) -> ListSection {
        ListSection(
            id: name,
            headerConfiguration: SectionHeaderView.configuration(
                title: AppStrings.localized("analytics.\(name).title"),
                subtitle: AppStrings.localized("analytics.\(name).subtitle"),
                identifier: identifier,
                info: info,
                presenter: self
            ),
            rows: rows
        )
    }

    // MARK: - Overview

    private func metrics(_ snapshot: AnalyticsSnapshot) -> ListSection {
        func metric(
            _ name: String, title: String, value: String, amount: Int, footnote: String?, symbol: String, tint: UIColor
        ) -> ListRow {
            .detail(
                id: "metric.\(name)",
                DetailRow(
                    icon: .init(symbol: symbol, tint: tint),
                    title: title,
                    lines: footnote.map { [.caption($0)] } ?? [],
                    value: value,
                    amount: amount,
                    isValueProminent: true
                ),
                identifier: "analytics.metric.\(name)"
            )
        }
        let overview = snapshot.overview
        let comparison = snapshot.comparison
        let deltaFormat = AppStrings.localized(comparison.window.basis == .matchedProgress
            ? "analytics.metric.deltaMatchedFootnoteFormat"
            : "analytics.metric.deltaCompleteFootnoteFormat")
        // Against a period without records the difference is the total again.
        func delta(_ seconds: Int) -> String? {
            guard comparison.previousGrossSeconds > 0 else { return nil }
            let sign = seconds == 0 ? "" : (seconds > 0 ? "+" : "-")
            return String(format: deltaFormat, "\(sign)\(DurationFormatter.compact(abs(seconds)))")
        }
        return ListSection(
            id: "summary",
            headerConfiguration: SectionHeaderView.configuration(
                title: AppStrings.localized("analytics.summary.title"),
                subtitle: AppStrings.localized("analytics.category.overview.subtitle")
            ),
            rows: [
                metric(
                    "wall", title: AppStrings.wallTime, value: DurationFormatter.compact(overview.wallSeconds),
                    amount: overview.wallSeconds,
                    footnote: delta(comparison.wallDeltaSeconds), symbol: "timeline.selection", tint: Theme.wallTime
                ),
                metric(
                    "gross", title: AppStrings.grossTime, value: DurationFormatter.compact(overview.grossSeconds),
                    amount: overview.grossSeconds,
                    footnote: delta(comparison.grossDeltaSeconds), symbol: "square.stack.3d.up", tint: Theme.grossTime
                ),
                metric(
                    "overlap", title: AppStrings.localized("analytics.metric.overlap"),
                    value: DurationFormatter.compact(overview.overlapSeconds),
                    amount: overview.overlapSeconds,
                    footnote: AppStrings.localized("analytics.overlap.footnote"),
                    symbol: "rectangle.2.swap", tint: .systemOrange
                ),
                metric(
                    "pomodoros", title: AppStrings.localized("analytics.metric.pomodoros"),
                    value: "\(overview.pomodoroCount)",
                    amount: overview.pomodoroCount,
                    footnote: AppStrings.localized("analytics.pomodoros.footnote"),
                    symbol: "timer", tint: Theme.focus
                ),
                metric(
                    "dailyPace", title: AppStrings.localized("analytics.summary.dailyAverage"),
                    value: DurationFormatter.compact(snapshot.rhythm.dailyAverageGrossSeconds),
                    amount: snapshot.rhythm.dailyAverageGrossSeconds,
                    footnote: String(
                        format: AppStrings.localized("analytics.metric.activeDaysFormat"),
                        snapshot.rhythm.activeDayCount
                    ),
                    symbol: "calendar", tint: .systemPurple
                ),
            ]
        )
    }

    private var glossary: ListSection {
        func definition(_ name: String, title: String) -> ListRow {
            .detail(
                id: "definition.\(name)",
                DetailRow(title: title, lines: [
                    .body(AppStrings.localized("analytics.glossary.\(name)")),
                    .caption(AppStrings.localized("analytics.glossary.\(name).calculation")),
                ]),
                identifier: "analytics.definition.\(name)"
            )
        }
        return ListSection(id: "glossary", header: AppStrings.localized("analytics.glossary.title"), rows: [
            .text(
                id: "definition.introduction",
                title: AppStrings.localized("analytics.glossary.subtitle"),
                titleColor: .secondaryLabel,
                identifier: "analytics.definition.introduction"
            ),
            definition("gross", title: AppStrings.grossTime),
            definition("wall", title: AppStrings.wallTime),
            definition("overlap", title: AppStrings.localized("analytics.metric.overlap")),
            .detail(
                id: "definition.example",
                DetailRow(
                    title: AppStrings.localized("analytics.glossary.example.title"),
                    lines: [.body(AppStrings.localized("analytics.glossary.example.body"))]
                ),
                identifier: "analytics.definition.example"
            ),
        ])
    }

    // MARK: - Time

    private func hourDistribution(
        _ activity: [HourTaskActivity],
        _ request: AnalyticsSnapshotRequest
    ) -> ListSection {
        let totalSeconds = activity.reduce(0) { $0 + $1.totalSeconds }
        guard totalSeconds > 0 else {
            return section("hourDistribution", rows: [
                .empty(id: "hours.empty", key: "analytics.empty.todayTaskTime", symbol: "chart.bar"),
            ])
        }
        return section("hourDistribution", rows: [
            .detail(id: "hours.total", DetailRow(
                title: AppStrings.localized("analytics.hourDistribution.total"),
                lines: [.caption(AppStrings.localized("analytics.hourDistribution.taskColorHint"))],
                value: DurationFormatter.compact(totalSeconds),
                amount: totalSeconds,
                isValueProminent: true
            )),
            ListRow(
                id: "hours.chart",
                content: request,
                configuration: { _ in
                    ViewConfiguration<HourlyActivityChartView>(make: { HourlyActivityChartView() }) {
                        $0.configure(activity)
                    }
                },
                identifier: "analytics.hourDistribution.content"
            ),
        ])
    }

    private func timeline(
        _ timeline: AnalyticsTimelineSnapshot,
        _ request: AnalyticsSnapshotRequest
    ) -> ListSection {
        guard timeline.entries.isEmpty == false else {
            return section("timeline", identifier: "analytics.timeline.section", rows: [
                .empty(id: "timeline.empty", key: "analytics.timeline.empty", symbol: "timeline.selection"),
            ])
        }
        let context = context
        let chart = ListRow(id: "timeline.chart", content: request, configuration: { _ in
            ViewConfiguration<TimelineChartView> {
                $0.configure(timeline, verticalHeight: 520) {
                    context.presentationRouter.presentEditSegment($0, using: context.store)
                }
            }
        })
        let entries = timeline.entries.map { entry in
            // An archived task has no page to open.
            let hasPage = context.store.isTaskDetailRouteValid(entry.taskID)
            return ListRow.detail(
                id: entry.id.uuidString,
                DetailRow(
                    icon: .init(
                        symbol: entry.visual.symbolName,
                        tint: UIColor.task(hex: entry.visual.colorHex) ?? .systemBlue,
                        style: .soft
                    ),
                    title: entry.title,
                    lines: entry.path.isEmpty ? [] : [.caption(entry.path)],
                    value: entry.isRunning
                        ? DurationFormatter.compact(entry.durationSeconds)
                        : DurationFormatter.chart(entry.durationSeconds),
                    valueCaption: entry.timeRange
                ),
                identifier: "analytics.timeline.entry.\(entry.id.uuidString)",
                hint: hasPage ? AppStrings.localized("tasks.openDetail") : nil,
                onSelect: hasPage ? { context.store.openTaskDetail(entry.taskID) } : nil
            )
            .recordMenu(for: entry.id, taskID: entry.taskID, context: context, presenter: self)
        }
        return section("timeline", identifier: "analytics.timeline.section", rows: [chart] + entries)
    }

    private func dailyTrend(_ daily: [DailyAnalyticsPoint], _ request: AnalyticsSnapshotRequest) -> ListSection {
        guard daily.contains(where: { $0.wallSeconds > 0 || $0.grossSeconds > 0 }) else {
            return section("dailyTrend", rows: [
                .empty(id: "daily.empty", key: "analytics.empty.rangeTaskTime", symbol: "chart.xyaxis.line"),
            ])
        }
        return section("dailyTrend", rows: [ListRow(
            id: "daily.chart",
            content: request,
            configuration: { _ in
                ViewConfiguration<DailyTimeSeriesChartView>(make: { DailyTimeSeriesChartView() }) {
                    $0.configure(
                        points: daily,
                        mode: .wallBarsAndGrossLine,
                        height: 230,
                        accessibilityTitle: AppStrings.localized("analytics.dailyTrend.title")
                    )
                }
            },
            identifier: "analytics.dailyTrend.chart"
        )])
    }

    // MARK: - Tasks

    private func group(
        _ points: [AnalyticsGroupBreakdownPoint],
        _ request: AnalyticsSnapshotRequest,
        name: String,
        identifier: String? = nil
    ) -> ListSection {
        let distribution = AnalyticsDistribution(
            items: points.map { point in
                .init(
                    id: point.id, title: point.title, subtitle: point.subtitle,
                    iconName: point.iconName, colorHex: point.colorHex, grossSeconds: point.grossSeconds
                )
            },
            reportedTotalSeconds: 0,
            maximumItemCount: 6,
            otherTitle: AppStrings.localized("analytics.group.other.title"),
            otherSubtitle: AppStrings.localized("analytics.group.other.subtitle")
        )
        guard distribution.items.isEmpty == false else {
            return section(name, identifier: identifier, rows: [
                .empty(id: "\(name).empty", key: "analytics.empty.rangeTaskTime", symbol: "chart.pie"),
            ])
        }
        let bar = ListRow(id: "\(name).bar", content: request, configuration: { _ in
            ViewConfiguration<StackedBarView>(make: { StackedBarView() }) { bar in
                bar.configure(distribution.items.map { item in
                    .init(id: item.id, color: UIColor.task(hex: item.colorHex) ?? .systemBlue, value: item.grossSeconds)
                })
            }
        })
        return section(name, identifier: identifier, rows: [bar] + rows(for: distribution, prefix: name))
    }

    private func taskUsage(_ snapshot: AnalyticsSnapshot, _ request: AnalyticsSnapshotRequest) -> ListSection {
        let distribution = AnalyticsDistribution(
            items: snapshot.taskBreakdown.map { task in
                let visual = TaskVisualPresentation(iconName: task.iconName, colorHex: task.colorHex)
                return .init(
                    id: task.taskID.uuidString, title: task.title, subtitle: task.path,
                    iconName: visual.symbolName, colorHex: visual.colorHex, grossSeconds: task.grossSeconds
                )
            },
            reportedTotalSeconds: snapshot.overview.grossSeconds,
            maximumItemCount: 8,
            otherTitle: AppStrings.localized("analytics.taskUsage.other")
        )
        guard distribution.items.isEmpty == false else {
            return section("taskUsage", rows: [
                .empty(id: "taskUsage.empty", key: "analytics.empty.rangeTaskTime", symbol: "chart.pie"),
            ])
        }
        let donut = ListRow(id: "taskUsage.donut", content: request, configuration: { _ in
            ViewConfiguration<DonutChartView>(make: { DonutChartView() }) { donut in
                donut.configure(
                    slices: distribution.items.map { item in
                        .init(
                            id: item.id,
                            title: item.title,
                            color: UIColor.task(hex: item.colorHex) ?? .systemBlue,
                            value: item.grossSeconds,
                            valueText: DurationFormatter.compact(item.grossSeconds)
                        )
                    },
                    total: DurationFormatter.compact(distribution.totalSeconds),
                    caption: AppStrings.localized("analytics.total"),
                    accessibilityTitle: AppStrings.localized("analytics.taskUsage.title")
                )
            }
        })
        return section("taskUsage", rows: [donut] + rows(for: distribution, prefix: "taskUsage"))
    }

    private func rows(for distribution: AnalyticsDistribution, prefix: String) -> [ListRow] {
        distribution.items.map { item in
            .detail(id: "\(prefix).\(item.id)", DetailRow(
                icon: .init(symbol: item.iconName, tint: UIColor.task(hex: item.colorHex) ?? .systemBlue, style: .plain),
                title: item.title,
                lines: item.subtitle.isEmpty ? [] : [.caption(item.subtitle)],
                value: DurationFormatter.compact(item.grossSeconds),
                amount: item.grossSeconds,
                valueCaption: distribution.percentage(of: item)
            ))
        }
    }

    // MARK: - Pomodoro

    private func focusRounds(_ segmentIDs: [UUID], showsDate: Bool) -> ListSection {
        let store = context.store
        let segments = store.completedFocusRoundSegments(
            segmentIDs: Array(segmentIDs.prefix(Self.maximumFocusRounds))
        )
        guard segments.isEmpty == false else {
            return section("category.pomodoro", rows: [
                .empty(id: "focus.empty", key: "analytics.focusRounds.empty", symbol: "timer"),
            ])
        }
        let format = AppStrings.localized(segmentIDs.count == 1
            ? "analytics.focusRounds.showingSingularFormat"
            : "analytics.focusRounds.showingFormat")
        let summary = ListRow.text(
            id: "focus.summary",
            title: String(format: format, segments.count, segmentIDs.count),
            titleColor: .secondaryLabel,
            identifier: "analytics.focusRounds.summary"
        )
        return section("category.pomodoro", rows: [summary] + segments.map { segment in
            .segmentRecord(
                id: segment.id.uuidString, segment: segment, showsDate: showsDate, context: context, presenter: self,
                openTask: store.openTaskDetail
            )
        })
    }

    // MARK: - Decisions

    private func insights(_ insights: [AnalyticsInsight]) -> ListSection {
        var decisions = section("decisions", identifier: "analytics.decisionSummary", rows: insights.map { insight in
            let (symbol, tint): (String, UIColor) = switch insight.severity {
            case .neutral: (insight.id == "comparison" ? "plusminus" : "target", .systemBlue)
            case .warning: ("exclamationmark.triangle", .systemOrange)
            case .critical: ("exclamationmark.octagon", .systemRed)
            }
            return .detail(id: insight.id, DetailRow(
                icon: .init(symbol: symbol, tint: tint),
                title: insight.title,
                lines: [.strong(insight.value), .body(insight.body)]
            ))
        })
        if insights.isEmpty {
            decisions.rows = [
                .empty(id: "insights.empty", key: "analytics.insight.noData.title", symbol: "lightbulb"),
            ]
        }
        return decisions
    }

    private var forecasts: ListSection {
        let store = context.store
        let rows = store.forecastDisplayItems(limit: Self.maximumForecasts).compactMap { item -> ListRow? in
            guard let task = store.task(for: item.taskID) else { return nil }
            let visual = TaskVisualPresentation(iconName: task.iconName, colorHex: task.colorHex)
            let tint = UIColor.task(hex: visual.colorHex) ?? .systemBlue
            return .detail(
                id: "forecast.\(item.taskID.uuidString)",
                DetailRow(
                    icon: .init(symbol: visual.symbolName, tint: tint, style: .soft),
                    title: task.title,
                    progress: .init(fraction: item.rollup.completionFraction, tint: tint),
                    value: item.rollup.remainingDisplayText,
                    valueCaption: item.rollup.projectedDays == nil
                        ? item.rollup.forecastState.displayName
                        : item.rollup.projectedDaysDisplayText
                ),
                showsDisclosure: true,
                hint: AppStrings.localized("tasks.openDetail")
            ) {
                store.openTaskDetail(item.taskID)
            }
        }
        guard rows.isEmpty == false else {
            return section("forecasts", rows: [
                .empty(id: "forecasts.empty", key: "analytics.forecasts.empty", symbol: "checklist"),
            ])
        }
        return section("forecasts", info: .forecast, rows: rows)
    }

    // MARK: - Quality

    private func rhythm(_ rhythm: AnalyticsRhythm) -> ListSection {
        let peak = rhythm.peakHour.map { hour in
            String(
                format: AppStrings.localized("analytics.rhythm.peakHourFormat"),
                hour,
                DurationFormatter.compact(rhythm.peakHourSeconds)
            )
        }
        return section("rhythm", rows: [
            fact("rhythm.peakHour", peak ?? AppStrings.localized("analytics.none")),
            fact("rhythm.activeDays", "\(rhythm.activeDayCount)"),
            fact("rhythm.longest", DurationFormatter.compact(rhythm.longestContinuousSeconds)),
            fact("rhythm.averageSegment", DurationFormatter.compact(rhythm.averageSegmentSeconds)),
        ])
    }

    private func quality(_ quality: AnalyticsQuality) -> ListSection {
        func percent(_ value: Double) -> String {
            "\(Int((value * 100).rounded()))%"
        }
        return section("quality", rows: [
            fact("quality.overlapRatio", percent(quality.overlapRatio)),
            fact("quality.switches", "\(quality.switchCount)"),
            fact("quality.shortSegments", String(
                format: AppStrings.localized("analytics.quality.shortSegmentsFormat"),
                quality.shortSegmentCount,
                percent(quality.shortSegmentRatio)
            )),
        ])
    }

    private func fact(_ name: String, _ value: String) -> ListRow {
        .text(id: name, title: AppStrings.localized("analytics.\(name)"), value: value)
    }

    private func overlaps(_ overlaps: [OverlapAnalyticsPoint]) -> ListSection {
        let presentation = AnalyticsOverlapPresentation(overlaps: overlaps)
        guard presentation.visibleWindows.isEmpty == false else {
            return section("overlap", rows: [
                .empty(id: "overlap.empty", key: "analytics.empty.overlap", symbol: "rectangle.2.swap"),
            ])
        }
        var rows = presentation.visibleWindows.enumerated().map { index, overlap in
            ListRow.detail(
                id: "overlap.\(index)",
                DetailRow(
                    icon: .init(symbol: "rectangle.2.swap", tint: .systemOrange, style: .plain),
                    title: overlap.participantText,
                    lines: [.caption(overlap.timeRangeText), .caption(overlap.concurrencyText)],
                    value: AnalyticsOverlapPresentation.duration(overlap.excessDurationSeconds),
                    valueCaption: AppStrings.localized("analytics.overlap.excess.label"),
                    spoken: .init(label: overlap.participantText, value: overlap.spokenValue)
                ),
                identifier: "analytics.overlap.window"
            )
        }
        if presentation.hiddenWindowCount > 0 {
            rows.append(.message(
                id: "overlap.hidden",
                text: presentation.hiddenSummary,
                symbol: nil,
                color: .secondaryLabel,
                identifier: "analytics.overlap.hiddenSummary"
            ))
        }
        return section("overlap", rows: rows)
    }
}
