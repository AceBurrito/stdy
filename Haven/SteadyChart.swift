// SteadyChart.swift
// Steady — the one chart style used across the app (Sprint 3 chart overhaul).
//
// - SteadyLineChart: raw readings as faint dots, a solid line (through the trend
//   when there is one), PRs as solid markers, an optional dashed goal rule.
//   The y-axis fits the readings in view so small moves stay visible. Tap a
//   point for its exact value and date.
// - SteadyBarChart: bars per day, week or month with an optional dashed target
//   and an optional overlay line (e.g. a rolling average). Bars start at zero.
//   When selectable, tap a bar for its exact value.
// - SteadySparkline: axis-free line for list rows.
//
// Flat color, hairline grid, tabular axis labels. No gradients or area fills.

import SwiftUI
import Charts

// MARK: - Data

struct SteadyChartPoint: Identifiable {
    var id: Date { date }
    let date: Date
    let value: Double
    /// Smoothed value; when present the line follows this and the raw value shows as a dot
    var trend: Double? = nil
    /// Drawn as a solid marker (e.g. a PR)
    var isHighlighted: Bool = false
}

enum SteadyChartRange: Int, CaseIterable, Identifiable {
    case month = 30, quarter = 90, year = 365, all = 0

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .month: return "30D"
        case .quarter: return "90D"
        case .year: return "1Y"
        case .all: return "All"
        }
    }

    func cutoff(now: Date = Date()) -> Date? {
        guard self != .all else { return nil }
        return Calendar.current.date(byAdding: .day, value: -rawValue, to: now)
    }

    func filter(_ points: [SteadyChartPoint], now: Date = Date()) -> [SteadyChartPoint] {
        guard let cutoff = cutoff(now: now) else { return points }
        return points.filter { $0.date >= cutoff }
    }

    /// The full time window, so 30D and 90D look different even when readings
    /// only started recently. nil for All (fit to the data).
    func domain(now: Date = Date()) -> ClosedRange<Date>? {
        guard let cutoff = cutoff(now: now) else { return nil }
        return cutoff...now
    }
}

// MARK: - Axis Helpers

enum SteadyAxis {
    /// A round tick step (1, 2 or 5 × 10ⁿ) giving about `count` ticks over `span`.
    static func niceStep(span: Double, count: Int = 4) -> Double {
        guard span > 0, span.isFinite else { return 1 }
        let raw = span / Double(max(count, 1))
        let magnitude = pow(10, floor(log10(raw)))
        let fraction = raw / magnitude
        let nice: Double = fraction <= 1 ? 1 : fraction <= 2 ? 2 : fraction <= 5 ? 5 : 10
        return nice * magnitude
    }

    /// Decimal places needed to label ticks `step` apart.
    static func decimals(for step: Double) -> Int {
        guard step > 0, step.isFinite else { return 0 }
        return max(0, min(3, Int(-floor(log10(step) + 1e-9))))
    }

    static func ticks(in domain: ClosedRange<Double>, step: Double) -> [Double] {
        guard step > 0 else { return [] }
        var ticks: [Double] = []
        var v = (domain.lowerBound / step).rounded(.up) * step
        while v <= domain.upperBound + step * 1e-6, ticks.count < 12 {
            ticks.append(v)
            v += step
        }
        return ticks
    }
}

// MARK: - Line Chart

struct SteadyLineChart: View {
    let points: [SteadyChartPoint]
    var tint: Color = .atlasPrimary
    var goal: Double? = nil
    var height: CGFloat = 180
    /// Format for y-axis labels. nil picks decimals from the tick spacing.
    var axisFormat: ((Double) -> String)? = nil
    /// Format for the tapped point's value (include the unit). nil falls back to the axis format.
    var valueFormat: ((Double) -> String)? = nil
    /// Name of the smoothed line in the tapped readout
    var trendLabel: String = "7-day avg"
    /// Fixed time window for the x-axis; nil fits the readings
    var xDomain: ClosedRange<Date>? = nil
    var emptyText: String = "Not enough data yet."

    @State private var selectedDate: Date?

    private var hasTrend: Bool { points.contains { $0.trend != nil } }

    private var xRange: ClosedRange<Date> {
        if let xDomain { return xDomain }
        guard let first = points.first?.date, let last = points.last?.date, first < last else {
            let d = points.first?.date ?? Date()
            return d.addingTimeInterval(-86_400)...d.addingTimeInterval(86_400)
        }
        return first...last
    }

    private var span: TimeInterval {
        xRange.upperBound.timeIntervalSince(xRange.lowerBound)
    }

    /// Fits the readings in view (not the goal) with a little headroom, so a
    /// 0.3% body fat move or a 0.5 lb weight move still shows as a slope.
    private var yDomain: ClosedRange<Double> {
        let values = points.flatMap { [$0.value, $0.trend].compactMap { $0 } }
        guard let lo = values.min(), let hi = values.max() else { return 0...1 }
        let minSpan = max(abs(hi) * 0.004, 0.2)
        let spanned = max((hi - lo) * 1.25, minSpan)
        let mid = (lo + hi) / 2
        return (mid - spanned / 2)...(mid + spanned / 2)
    }

    private var yStep: Double {
        let d = yDomain
        return SteadyAxis.niceStep(span: d.upperBound - d.lowerBound)
    }

    /// Ticks at a round step; widened when a caller's format would print the same label twice
    private var yTicks: [Double] {
        var step = yStep
        for _ in 0..<6 {
            let ticks = SteadyAxis.ticks(in: yDomain, step: step)
            let labels = ticks.map(axisLabel)
            if Set(labels).count == labels.count { return ticks }
            step = SteadyAxis.niceStep(span: step * 1.5, count: 1)
        }
        return SteadyAxis.ticks(in: yDomain, step: step)
    }

    private func axisLabel(_ v: Double) -> String {
        if let axisFormat { return axisFormat(v) }
        return String(format: "%.\(SteadyAxis.decimals(for: yStep))f", v)
    }

    private func valueLabel(_ v: Double) -> String {
        if let valueFormat { return valueFormat(v) }
        if let axisFormat { return axisFormat(v) }
        return String(format: "%.\(max(1, SteadyAxis.decimals(for: yStep)))f", v)
    }

    private var selected: SteadyChartPoint? {
        guard let selectedDate else { return nil }
        return points.first { $0.date == selectedDate }
    }

    /// Goal is drawn only when it falls inside the fitted range; otherwise a
    /// small note says which way it is.
    private var goalInView: Bool {
        guard let goal else { return false }
        return yDomain.contains(goal)
    }

    var body: some View {
        if points.count < 2 {
            Text(points.isEmpty ? emptyText : "One reading so far. The line starts with the second.")
                .font(SteadyType.caption)
                .foregroundColor(.atlasTextMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: height)
        } else {
            chart
                .overlay(alignment: (goal ?? 0) > yDomain.upperBound ? .topLeading : .bottomLeading) {
                    if let goal, !goalInView {
                        Text("GOAL \(valueLabel(goal)) \(goal > yDomain.upperBound ? "↑" : "↓")")
                            .font(.system(size: 9, weight: .semibold))
                            .tracking(1)
                            .foregroundColor(.atlasTextMuted)
                            .padding(.vertical, 2)
                            .allowsHitTesting(false)
                    }
                }
                .onChange(of: points.map(\.date)) { _, _ in selectedDate = nil }
        }
    }

    private var chart: some View {
        Chart {
            if hasTrend {
                ForEach(points) { p in
                    PointMark(x: .value("Date", p.date), y: .value("Value", p.value))
                        .symbolSize(14)
                        .foregroundStyle(tint.opacity(0.35))
                }
            }

            ForEach(points) { p in
                LineMark(x: .value("Date", p.date), y: .value("Line", p.trend ?? p.value))
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                    .foregroundStyle(tint)
            }

            ForEach(points.filter(\.isHighlighted)) { p in
                PointMark(x: .value("Date", p.date), y: .value("Value", p.value))
                    .symbol(.diamond)
                    .symbolSize(48)
                    .foregroundStyle(Color.atlasAmber)
            }

            if !hasTrend, selected == nil, let last = points.last {
                PointMark(x: .value("Date", last.date), y: .value("Value", last.value))
                    .symbolSize(36)
                    .foregroundStyle(tint)
            }

            if let goal, goalInView {
                RuleMark(y: .value("Goal", goal))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .foregroundStyle(Color.atlasTextMuted)
                    .annotation(position: .top, alignment: .trailing) {
                        Text("GOAL")
                            .font(.system(size: 9, weight: .semibold))
                            .tracking(1)
                            .foregroundColor(.atlasTextMuted)
                    }
            }

            if let s = selected {
                RuleMark(x: .value("Selected", s.date))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .foregroundStyle(Color.atlasTextMuted.opacity(0.5))
                PointMark(x: .value("Selected", s.date), y: .value("Value", s.value))
                    .symbolSize(70)
                    .foregroundStyle(tint)
                    .annotation(
                        position: .top,
                        spacing: 8,
                        overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                    ) {
                        SteadyChartReadout(
                            title: s.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year()),
                            value: valueLabel(s.value),
                            detail: s.trend.map { "\(trendLabel) \(valueLabel($0))" }
                        )
                    }
            }
        }
        .chartXScale(domain: xRange)
        .chartYScale(domain: yDomain)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(Color.steadyHairline)
                AxisValueLabel(format: span > 200 * 86_400 ? .dateTime.month(.abbreviated) : .dateTime.month(.abbreviated).day())
                    .foregroundStyle(Color.atlasTextMuted)
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: yTicks) { value in
                AxisGridLine().foregroundStyle(Color.steadyHairline)
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(axisLabel(v))
                            .font(SteadyType.metric(10, weight: .regular))
                            .foregroundColor(.atlasTextMuted)
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        guard let plot = proxy.plotFrame else { return }
                        let x = location.x - geo[plot].origin.x
                        guard let date = proxy.value(atX: x, as: Date.self) else { return }
                        let nearest = points.min {
                            abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date))
                        }
                        selectedDate = (nearest?.date == selectedDate) ? nil : nearest?.date
                    }
            }
        }
        .frame(height: height)
    }
}

// MARK: - Readout (tap tooltip)

struct SteadyChartReadout: View {
    let title: String
    let value: String
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .textCase(.uppercase)
                .foregroundColor(.atlasTextMuted)
            Text(value)
                .font(SteadyType.metric(15))
                .foregroundColor(.atlasText)
            if let detail {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundColor(.atlasTextMuted)
            }
        }
        .fixedSize()
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.steadyRaised)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.steadyHairline, lineWidth: 1))
    }
}

// MARK: - Bar Chart

struct SteadyBarChart: View {
    struct Bar: Identifiable {
        var id: Date { date }
        let date: Date
        let value: Double
        /// Current, unfinished period: drawn lighter
        var isPartial: Bool = false
        /// The one bar to call out: drawn in the tint with its value on top, the rest go gray
        var isHighlighted: Bool = false
        /// Extra line in the tap readout (e.g. "3 sessions")
        var detail: String? = nil
    }

    let bars: [Bar]
    var tint: Color = .atlasPrimary
    var target: Double? = nil
    var height: CGFloat = 120
    /// Format for y-axis labels and the highlighted bar's value
    var axisFormat: (Double) -> String = { $0 == $0.rounded() ? String(format: "%.0f", $0) : String(format: "%.1f", $0) }
    /// Width of each bar's period: .day, .weekOfYear or .month
    var unit: Calendar.Component = .weekOfYear
    /// Optional overlay line, one point per bar date (e.g. a rolling average)
    var line: [SteadyChartPoint] = []
    var lineLabel: String = "Avg"
    /// Tap a bar to see its exact value
    var selectable: Bool = false
    /// Format for the tapped bar's value (include the unit)
    var valueFormat: ((Double) -> String)? = nil

    @State private var selectedDate: Date?

    private var selected: Bar? {
        guard let selectedDate else { return nil }
        return bars.first { $0.date == selectedDate }
    }

    private var hasHighlight: Bool { selected != nil || bars.contains { $0.isHighlighted } }

    private func isCalledOut(_ bar: Bar) -> Bool {
        if let selected { return selected.date == bar.date }
        return bar.isHighlighted
    }

    private func color(for bar: Bar) -> Color {
        if hasHighlight { return isCalledOut(bar) ? tint : Color.steadyTextFaint }
        return bar.isPartial ? tint.opacity(0.4) : tint
    }

    private var periodLength: TimeInterval {
        switch unit {
        case .day: return 86_400
        case .month: return 30 * 86_400
        default: return 7 * 86_400
        }
    }

    private func periodTitle(_ date: Date) -> String {
        switch unit {
        case .day: return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        case .month: return date.formatted(.dateTime.month(.wide).year())
        default: return "Week of " + date.formatted(.dateTime.month(.abbreviated).day())
        }
    }

    private var xAxisValues: AxisMarkValues {
        switch unit {
        case .day:
            return bars.count <= 7 ? .stride(by: .day, count: 1) : .stride(by: .day, count: 7)
        case .month:
            return .stride(by: .month, count: max(1, Int((Double(bars.count) / 6).rounded(.up))))
        default:
            return .stride(by: .weekOfYear, count: max(2, Int((Double(bars.count) / 6).rounded(.up))))
        }
    }

    private var xAxisFormat: Date.FormatStyle {
        switch unit {
        case .day: return bars.count <= 7 ? .dateTime.weekday(.narrow) : .dateTime.month(.abbreviated).day()
        case .month: return .dateTime.month(.abbreviated)
        default: return .dateTime.month(.abbreviated).day()
        }
    }

    private func readoutDetail(for bar: Bar) -> String? {
        var parts: [String] = []
        if let detail = bar.detail { parts.append(detail) }
        if let avg = line.first(where: { $0.date == bar.date }) {
            parts.append("\(lineLabel) \((valueFormat ?? axisFormat)(avg.value))")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        Chart {
            ForEach(bars) { bar in
                BarMark(x: .value("Period", bar.date, unit: unit), y: .value("Value", bar.value), width: .ratio(0.6))
                    .foregroundStyle(color(for: bar))
                    .cornerRadius(2)
                    .annotation(position: .top, spacing: 3) {
                        Text(selected == nil && bar.isHighlighted ? axisFormat(bar.value) : "")
                            .font(SteadyType.metric(10))
                            .foregroundColor(.atlasText)
                    }
            }

            ForEach(line) { p in
                LineMark(x: .value("Period", p.date, unit: unit), y: .value(lineLabel, p.value))
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
                    .foregroundStyle(Color.atlasText.opacity(0.85))
            }

            if let target {
                RuleMark(y: .value("Target", target))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .foregroundStyle(Color.atlasTextMuted)
            }

            if let s = selected {
                RuleMark(x: .value("Selected", s.date, unit: unit))
                    .foregroundStyle(Color.clear)
                    .annotation(
                        position: .top,
                        spacing: 0,
                        overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                    ) {
                        SteadyChartReadout(
                            title: periodTitle(s.date),
                            value: (valueFormat ?? axisFormat)(s.value),
                            detail: readoutDetail(for: s)
                        )
                    }
            }
        }
        .chartXAxis {
            AxisMarks(values: xAxisValues) { _ in
                AxisValueLabel(format: xAxisFormat)
                    .foregroundStyle(Color.atlasTextMuted)
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(Color.steadyHairline)
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(axisFormat(v))
                            .font(SteadyType.metric(10, weight: .regular))
                            .foregroundColor(.atlasTextMuted)
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                    Rectangle()
                        .fill(Color.clear)
                        .contentShape(Rectangle())
                        .onTapGesture { location in
                            guard let plot = proxy.plotFrame else { return }
                            let x = location.x - geo[plot].origin.x
                            guard let date = proxy.value(atX: x, as: Date.self) else { return }
                            // Bars are plotted across their period; compare against each period's middle
                            let nearest = bars.min {
                                abs($0.date.addingTimeInterval(periodLength / 2).timeIntervalSince(date)) <
                                abs($1.date.addingTimeInterval(periodLength / 2).timeIntervalSince(date))
                            }
                            selectedDate = (nearest?.date == selectedDate) ? nil : nearest?.date
                        }
                        .allowsHitTesting(selectable)
            }
        }
        .onChange(of: bars.map(\.date)) { _, _ in selectedDate = nil }
        .frame(height: height)
    }
}

// MARK: - Sparkline

struct SteadySparkline: View {
    let values: [Double]
    var tint: Color = .atlasPrimary

    var body: some View {
        if values.count >= 2, let lo = values.min(), let hi = values.max() {
            let pad = max((hi - lo) * 0.1, 0.5)
            Chart {
                ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                    LineMark(x: .value("i", index), y: .value("v", value))
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                        .foregroundStyle(tint)
                }
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartYScale(domain: (lo - pad)...(hi + pad))
        } else {
            Rectangle().fill(Color.clear)
        }
    }
}
