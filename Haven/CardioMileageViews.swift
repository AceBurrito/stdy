// CardioMileageViews.swift
// Steady — mileage on the Cardio tab, per-activity history, the full session log,
// and editing a session's activity and distance.

import SwiftUI
import SwiftData

// MARK: - Mileage Section (Cardio tab)

struct CardioMileageSection: View {
    let sessions: [CardioSession]
    let userAge: Int
    let restingHR: Double?
    var onLogSession: () -> Void = {}

    @Environment(\.unitFormatter) private var unitFormatter
    @State private var filter: MileageFilter = .all

    private var options: [MileageFilter] {
        let mods = CardioMileage.modalitiesWithDistance(sessions)
        guard mods.count > 1 else { return [.all] }
        return [.all] + mods.map { MileageFilter.modality($0) }
    }

    private var activeFilter: MileageFilter {
        options.contains(filter) ? filter : .all
    }

    private var selectedModality: CardioModality? {
        if case .modality(let m) = activeFilter { return m }
        return nil
    }

    private var totals: [CardioWeekTotal] {
        CardioMileage.weeklyTotals(sessions: sessions, weeks: 12, filter: activeFilter)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("MILEAGE")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.atlasAccent)
                .tracking(2)

            if sessions.contains(where: \.hasDistance) {
                content
            } else {
                emptyCard
            }
        }
    }

    private var emptyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No distance logged yet.")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.atlasText)
            Text("Import a run or ride from Apple Health, or add distance when you log a session. Weekly \(unitWord.lowercased()) by activity show up here.")
                .font(.system(size: 13))
                .foregroundColor(.atlasTextMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.05))
        .cornerRadius(12)
    }

    private var unitWord: String {
        unitFormatter.system == .imperial ? "Miles" : "Kilometers"
    }

    private var content: some View {
        let weeks = totals
        let thisWeek = weeks.last
        let lastWeek = weeks.count >= 2 ? weeks[weeks.count - 2] : nil
        let average = CardioMileage.averageOfFinishedWeeks(weeks)
        let splits = CardioMileage.splits(sessions: sessions)

        return VStack(alignment: .leading, spacing: 14) {
            if options.count > 1 {
                SteadySegmented(options: options, selection: $filter) { $0.title }
            }

            HStack(alignment: .top, spacing: 0) {
                stat(
                    "This week",
                    unitFormatter.distanceNumber(thisWeek?.miles ?? 0),
                    weekDelta(this: thisWeek?.miles ?? 0, last: lastWeek?.miles ?? 0)
                )
                statDivider
                stat(
                    "Last week",
                    unitFormatter.distanceNumber(lastWeek?.miles ?? 0),
                    "\(lastWeek?.sessions ?? 0) session\(lastWeek?.sessions == 1 ? "" : "s")"
                )
                statDivider
                stat(
                    "4-wk avg",
                    average.map { unitFormatter.distanceNumber($0) } ?? "—",
                    "per week"
                )
            }

            Rectangle().fill(Color.steadyHairline).frame(height: 1)

            MileageRangeChart(sessions: sessions, filter: activeFilter)

            if activeFilter == .all {
                if !splits.isEmpty {
                    Rectangle().fill(Color.steadyHairline).frame(height: 1)
                    VStack(spacing: 0) {
                        ForEach(Array(splits.enumerated()), id: \.element.id) { index, split in
                            if index > 0 { Rectangle().fill(Color.steadyHairline).frame(height: 1) }
                            NavigationLink {
                                CardioActivityDetailView(modality: split.modality, userAge: userAge, restingHR: restingHR)
                            } label: {
                                ModalitySplitRow(split: split)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else if let m = selectedModality {
                NavigationLink {
                    CardioActivityDetailView(modality: m, userAge: userAge, restingHR: restingHR)
                } label: {
                    HStack {
                        Text("\(m.title) history and records")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(.atlasPrimary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.atlasTextMuted.opacity(0.5))
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.05))
        .cornerRadius(12)
    }

    private func weekDelta(this: Double, last: Double) -> String {
        let diff = unitFormatter.distanceDisplay(this) - unitFormatter.distanceDisplay(last)
        if abs(diff) < 0.05 { return "same as last wk" }
        return String(format: "%@%.1f vs last wk", diff > 0 ? "+" : "−", abs(diff))
    }

    private var statDivider: some View {
        Rectangle().fill(Color.steadyHairline).frame(width: 1).padding(.horizontal, 12)
    }

    private func stat(_ label: String, _ value: String, _ footnote: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).steadyLabel(.steadyTextFaint)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(SteadyType.metric(22))
                    .foregroundColor(.atlasText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(unitFormatter.distanceUnit)
                    .font(SteadyType.caption)
                    .foregroundColor(.atlasTextMuted)
            }
            Text(footnote)
                .font(SteadyType.caption)
                .foregroundColor(.atlasTextMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Mileage Range Chart

/// Distance over a chosen window: total for the range up top, bars per day,
/// week or month, and the rolling 4-week average as a line on weekly views.
/// Tap a bar for its exact distance.
struct MileageRangeChart: View {
    let sessions: [CardioSession]
    let filter: MileageFilter

    @Environment(\.unitFormatter) private var unitFormatter
    @State private var range: MileageRange = .sixMonths

    private var unitWord: String {
        unitFormatter.system == .imperial ? "miles" : "kilometers"
    }

    private func distanceText(_ value: Double) -> String {
        String(format: "%.1f %@", value, unitFormatter.distanceUnit)
    }

    private var footnote: String {
        switch range.bucket {
        case .day:
            return "\(unitWord.capitalized) per day. Tap a bar for details."
        case .month:
            return "\(unitWord.capitalized) per month. This month is lighter until it's done. Tap a bar for details."
        default:
            return "\(unitWord.capitalized) per week, Monday to Sunday. The line is your rolling 4-week average. Tap a bar for details."
        }
    }

    var body: some View {
        let periods = CardioMileage.periodTotals(sessions: sessions, filter: filter, range: range)
        let total = periods.reduce(0) { $0 + $1.miles }
        let count = periods.reduce(0) { $0 + $1.sessions }
        let bars = periods.enumerated().map { index, period in
            SteadyBarChart.Bar(
                date: period.start,
                value: unitFormatter.distanceDisplay(period.miles),
                isPartial: range.bucket != .day && index == periods.count - 1,
                detail: "\(period.sessions) session\(period.sessions == 1 ? "" : "s")"
            )
        }
        let rolling: [SteadyChartPoint] = range.bucket == .weekOfYear
            ? CardioMileage.rollingFourWeekAverage(sessions: sessions, filter: filter, weeks: periods.count)
                .map { SteadyChartPoint(date: $0.weekStart, value: unitFormatter.distanceDisplay($0.miles)) }
            : []

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(unitFormatter.distanceNumber(total))
                    .font(SteadyType.metric(22))
                    .foregroundColor(.atlasText)
                Text(unitFormatter.distanceUnit)
                    .font(SteadyType.caption)
                    .foregroundColor(.atlasTextMuted)
                Spacer()
                Text("\(count) session\(count == 1 ? "" : "s") · \(range.phrase)")
                    .font(SteadyType.caption)
                    .foregroundColor(.atlasTextMuted)
            }

            SteadyBarChart(
                bars: bars,
                height: 150,
                unit: range.bucket,
                line: rolling,
                lineLabel: "4-wk avg",
                selectable: true,
                valueFormat: distanceText
            )

            SteadySegmented(options: MileageRange.allCases, selection: $range) { $0.title }

            Text(footnote)
                .font(SteadyType.caption)
                .foregroundColor(.steadyTextFaint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Split Row

struct ModalitySplitRow: View {
    let split: ModalitySplit
    @Environment(\.unitFormatter) private var unitFormatter

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: split.modality.icon)
                .font(.system(size: 14))
                .foregroundColor(.atlasPrimary)
                .frame(width: 28, height: 28)
                .background(Color.atlasPrimary.opacity(0.15))
                .cornerRadius(6)

            VStack(alignment: .leading, spacing: 2) {
                Text(split.modality.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.atlasText)
                Text("\(unitFormatter.distanceShort(split.fourWeekMiles)) in 4 wks · \(split.fourWeekSessions) session\(split.fourWeekSessions == 1 ? "" : "s")")
                    .font(.system(size: 12))
                    .foregroundColor(.atlasTextMuted)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text(unitFormatter.distanceShort(split.thisWeekMiles))
                    .font(SteadyType.metric(15))
                    .foregroundColor(split.thisWeekMiles > 0 ? .atlasText : .steadyTextFaint)
                Text("this wk")
                    .font(.system(size: 11))
                    .foregroundColor(.atlasTextMuted)
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.atlasTextMuted.opacity(0.5))
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

// MARK: - Activity Detail (runs, rides…)

struct CardioActivityDetailView: View {
    let modality: CardioModality
    let userAge: Int
    let restingHR: Double?

    @Environment(\.unitFormatter) private var unitFormatter
    @Query(sort: \CardioSession.date, order: .reverse) private var allSessions: [CardioSession]

    @State private var metric: TrendMetric = .distance
    @State private var range: SteadyChartRange = .quarter
    @State private var selectedSession: CardioSession? = nil

    enum TrendMetric: String, CaseIterable, Identifiable {
        case distance, pace, heartRate, zone2
        var id: String { rawValue }
    }

    private var sessions: [CardioSession] {
        allSessions.filter { $0.modality == modality }
    }

    private var records: CardioRecords {
        CardioRecords(sessions: allSessions, modality: modality)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if sessions.isEmpty {
                    Text("No \(modality.title.lowercased()) sessions logged yet.")
                        .font(SteadyType.body)
                        .foregroundColor(.atlasTextMuted)
                        .steadyPanel()
                } else {
                    heroPanel
                    weeklyPanel
                    trendPanel
                    recordsPanel
                    sessionsPanel
                }
                Spacer(minLength: 24)
            }
            .padding(16)
        }
        .background(Color.atlasBackground.ignoresSafeArea())
        .navigationTitle(modality.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .navigationDestination(item: $selectedSession) { session in
            CardioSessionDetailView(session: session, userAge: userAge, restingHR: restingHR)
        }
    }

    // MARK: Hero

    private var heroPanel: some View {
        let weeks = CardioMileage.weeklyTotals(sessions: allSessions, weeks: 5, filter: .modality(modality))
        let thisWeek = weeks.last?.miles ?? 0
        let lastWeek = weeks.count >= 2 ? weeks[weeks.count - 2].miles : 0
        let average = CardioMileage.averageOfFinishedWeeks(weeks)
        let yearStart = Calendar.current.date(from: Calendar.current.dateComponents([.year], from: Date())) ?? Date()
        let yearMiles = CardioMileage.miles(sessions.filter { $0.date >= yearStart })

        return VStack(alignment: .leading, spacing: 10) {
            Text("This week").steadyLabel()
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(unitFormatter.distanceNumber(thisWeek))
                    .font(SteadyType.display(48))
                    .foregroundColor(.atlasText)
                Text(unitFormatter.distanceUnit)
                    .font(SteadyType.title)
                    .foregroundColor(.atlasTextMuted)
            }
            HStack(spacing: 16) {
                labeled("Last week", unitFormatter.distanceShort(lastWeek))
                labeled("4-wk avg", average.map { unitFormatter.distanceShort($0) } ?? "—")
                labeled("This year", unitFormatter.distanceShort(yearMiles))
            }
        }
        .steadyPanel()
    }

    private func labeled(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).steadyLabel(.steadyTextFaint)
            Text(value)
                .font(SteadyType.metric(15))
                .foregroundColor(.atlasText)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    // MARK: Weekly bars

    private var weeklyPanel: some View {
        let weeks = CardioMileage.weeklyTotals(sessions: allSessions, weeks: 2, filter: .modality(modality))
        let minutes = weeks.last?.minutes ?? 0
        let count = weeks.last?.sessions ?? 0

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Distance").steadySectionHeader()
                Spacer()
                Text("\(count) session\(count == 1 ? "" : "s") · \(CardioFormat.duration(minutes: minutes)) this wk")
                    .font(SteadyType.caption)
                    .foregroundColor(.atlasTextMuted)
            }
            MileageRangeChart(sessions: allSessions, filter: .modality(modality))
        }
        .steadyPanel()
    }

    // MARK: Trend

    private var metricOptions: [TrendMetric] {
        var options: [TrendMetric] = []
        if sessions.contains(where: \.hasDistance) { options += [.distance, .pace] }
        if sessions.contains(where: { $0.avgHeartRate != nil }) { options.append(.heartRate) }
        if sessions.contains(where: { $0.zone2Minutes > 0 }) { options.append(.zone2) }
        return options.isEmpty ? [.distance] : options
    }

    private func title(for metric: TrendMetric) -> String {
        switch metric {
        case .distance: return "Distance"
        case .pace: return modality.usesPace ? "Pace" : "Speed"
        case .heartRate: return "Avg HR"
        case .zone2: return "Zone 2"
        }
    }

    private func points(for metric: TrendMetric) -> [SteadyChartPoint] {
        let raw: [SteadyChartPoint] = sessions.reversed().compactMap { (s: CardioSession) -> SteadyChartPoint? in
            let value: Double?
            switch metric {
            case .distance:
                value = s.hasDistance ? unitFormatter.distanceDisplay(s.miles) : nil
            case .pace:
                if modality.usesPace {
                    value = s.paceMinPerMile.map { unitFormatter.paceDisplay($0) }
                } else {
                    value = s.speedMph.map { unitFormatter.speedDisplay($0) }
                }
            case .heartRate:
                value = s.avgHeartRate
            case .zone2:
                value = s.zone2Minutes > 0 ? s.zone2Minutes : nil
            }
            guard let value else { return nil }
            let highlight = (metric == .distance && s.id == records.longest?.id)
                || (metric == .pace && s.id == records.fastest?.id)
            return SteadyChartPoint(date: s.date, value: value, isHighlighted: highlight)
        }
        return range.filter(raw)
    }

    private func axisFormat(for metric: TrendMetric) -> (Double) -> String {
        switch metric {
        case .pace where modality.usesPace:
            return { CardioFormat.clock(minutes: $0) }
        case .distance, .pace:
            return { String(format: "%.1f", $0) }
        default:
            return { String(format: "%.0f", $0) }
        }
    }

    private var trendFootnote: String {
        switch metric {
        case .distance: return "Distance per session, in \(unitFormatter.distanceUnit)."
        case .pace:
            return modality.usesPace
                ? "Average pace per session, minutes per \(unitFormatter.distanceUnit). Lower is faster."
                : "Average speed per session, in \(unitFormatter.speedUnit)."
        case .heartRate: return "Average heart rate per session. At the same pace, a lower number means a fitter engine."
        case .zone2: return "Minutes spent in Zone 2 per session, from heart rate data when it was imported."
        }
    }

    private var trendPanel: some View {
        let options = metricOptions
        let selected = options.contains(metric) ? metric : options[0]

        return VStack(alignment: .leading, spacing: 14) {
            if options.count > 1 {
                SteadySegmented(options: options, selection: Binding(get: { selected }, set: { metric = $0 })) { title(for: $0) }
            }
            SteadyLineChart(
                points: points(for: selected),
                tint: .atlasPrimary,
                axisFormat: axisFormat(for: selected),
                emptyText: "No sessions in this range."
            )
            SteadySegmented(options: SteadyChartRange.allCases, selection: $range) { $0.title }
            Text(trendFootnote)
                .font(SteadyType.caption)
                .foregroundColor(.steadyTextFaint)
                .fixedSize(horizontal: false, vertical: true)
        }
        .steadyPanel()
    }

    // MARK: Records

    private var recordsPanel: some View {
        let r = records
        return VStack(alignment: .leading, spacing: 0) {
            Text("Records").steadySectionHeader().padding(.bottom, 8)
            if let s = r.longest {
                recordRow("Longest \(modality.noun)", unitFormatter.distanceShort(s.miles), s.date)
            }
            if let s = r.fastest, let text = unitFormatter.paceOrSpeed(s) {
                recordRow(modality.usesPace ? "Fastest pace" : "Fastest speed", text, s.date)
            }
            if let s = r.longestTime {
                recordRow("Longest time", CardioFormat.duration(minutes: Int((s.totalSeconds / 60).rounded())), s.date)
            }
            if let w = r.bestWeek, w.miles > 0 {
                recordRow("Biggest week", unitFormatter.distanceShort(w.miles), w.weekStart)
            }
            HStack {
                Text("All time")
                    .font(SteadyType.body)
                    .foregroundColor(.atlasTextMuted)
                Spacer()
                Text("\(unitFormatter.distanceShort(r.totalMiles)) · \(r.totalSessions) session\(r.totalSessions == 1 ? "" : "s")")
                    .font(SteadyType.metric(15))
                    .foregroundColor(.atlasText)
            }
            .padding(.vertical, 8)
            if modality.usesPace {
                Text("Fastest pace counts \(modality == .run ? "runs" : "sessions") of \(unitFormatter.distanceShort(modality.minimumRecordDistance)) or more.")
                    .font(SteadyType.caption)
                    .foregroundColor(.steadyTextFaint)
                    .padding(.top, 2)
            }
        }
        .steadyPanel()
    }

    private func recordRow(_ label: String, _ value: String, _ date: Date) -> some View {
        HStack {
            Text(label)
                .font(SteadyType.body)
                .foregroundColor(.atlasTextMuted)
            Spacer()
            Text(value)
                .font(SteadyType.metric(15))
                .foregroundColor(.atlasText)
            Text(date.formatted(.dateTime.month(.abbreviated).day()))
                .font(SteadyType.caption)
                .foregroundColor(.steadyTextFaint)
                .frame(width: 54, alignment: .trailing)
        }
        .padding(.vertical, 8)
    }

    // MARK: Sessions

    private var sessionsPanel: some View {
        let recordIDs = records.recordIDs
        return VStack(alignment: .leading, spacing: 0) {
            Text("Sessions").steadySectionHeader().padding(.bottom, 8)
            ForEach(Array(sessions.prefix(40).enumerated()), id: \.element.id) { index, session in
                if index > 0 { Rectangle().fill(Color.steadyHairline).frame(height: 1) }
                Button { selectedSession = session } label: {
                    CardioLogLine(session: session, isRecord: recordIDs.contains(session.id))
                }
                .buttonStyle(.plain)
            }
            if sessions.count > 40 {
                Text("Showing the latest 40 of \(sessions.count).")
                    .font(SteadyType.caption)
                    .foregroundColor(.steadyTextFaint)
                    .padding(.top, 8)
            }
        }
        .steadyPanel()
    }
}

// MARK: - Log Line (compact session row)

struct CardioLogLine: View {
    let session: CardioSession
    var isRecord: Bool = false
    @Environment(\.unitFormatter) private var unitFormatter

    private var detailText: String {
        var parts: [String] = [CardioFormat.duration(minutes: session.duration)]
        if let pace = unitFormatter.paceOrSpeed(session) { parts.append(pace) }
        if let hr = session.avgHeartRate { parts.append("\(Int(hr)) bpm") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(session.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                    .font(SteadyType.bodyEmphasis)
                    .foregroundColor(.atlasText)
                if let effort = session.effortLabel {
                    Text(effort.uppercased())
                        .font(.system(size: 9, weight: .semibold))
                        .tracking(0.8)
                        .foregroundColor(.atlasTextMuted)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.steadyHairline, lineWidth: 1))
                }
                if isRecord {
                    Text("BEST")
                        .font(.system(size: 9, weight: .bold))
                        .tracking(1)
                        .foregroundColor(.atlasBackground)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.atlasAmber)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                }
                Spacer()
                Text(session.hasDistance ? unitFormatter.distanceShort(session.miles) : "—")
                    .font(SteadyType.metric(15))
                    .foregroundColor(session.hasDistance ? .atlasText : .steadyTextFaint)
            }
            Text(detailText)
                .font(SteadyType.metric(13, weight: .regular))
                .foregroundColor(.atlasTextMuted)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

// MARK: - All Sessions

struct AllCardioSessionsView: View {
    let userAge: Int
    let restingHR: Double?

    @Environment(\.modelContext) private var modelContext
    @Environment(\.unitFormatter) private var unitFormatter
    @Query(sort: \CardioSession.date, order: .reverse) private var sessions: [CardioSession]

    @State private var filter: MileageFilter = .all
    @State private var selectedSession: CardioSession? = nil
    @State private var sessionToDelete: CardioSession? = nil

    private var options: [MileageFilter] {
        let mods = CardioMileage.modalitiesLogged(sessions)
        guard mods.count > 1 else { return [.all] }
        return [.all] + mods.map { MileageFilter.modality($0) }
    }

    private var activeFilter: MileageFilter {
        options.contains(filter) ? filter : .all
    }

    private var grouped: [(title: String, sessions: [CardioSession])] {
        let calendar = Calendar.current
        var result: [(title: String, sessions: [CardioSession])] = []
        var currentKey: DateComponents? = nil
        for session in sessions where activeFilter.matches(session) {
            let key = calendar.dateComponents([.year, .month], from: session.date)
            if key != currentKey {
                result.append((title: session.date.formatted(.dateTime.month(.wide).year()), sessions: []))
                currentKey = key
            }
            result[result.count - 1].sessions.append(session)
        }
        return result
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if options.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        SteadySegmented(options: options, selection: $filter) { $0.title }
                            .frame(minWidth: CGFloat(options.count) * 64)
                    }
                }
                ForEach(grouped, id: \.title) { group in
                    HStack {
                        Text(group.title).steadyLabel()
                        Spacer()
                        Text(monthSummary(group.sessions))
                            .font(SteadyType.caption)
                            .foregroundColor(.atlasTextMuted)
                    }
                    .padding(.top, 8)
                    ForEach(group.sessions) { session in
                        Button { selectedSession = session } label: {
                            CardioSessionRow(
                                session: session,
                                userAge: userAge,
                                restingHR: restingHR,
                                onDelete: { sessionToDelete = session }
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                if grouped.isEmpty {
                    Text("No sessions logged yet.")
                        .font(SteadyType.body)
                        .foregroundColor(.atlasTextMuted)
                        .steadyPanel()
                }
            }
            .padding(16)
        }
        .background(Color.atlasBackground.ignoresSafeArea())
        .navigationTitle("Cardio Log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .navigationDestination(item: $selectedSession) { session in
            CardioSessionDetailView(session: session, userAge: userAge, restingHR: restingHR)
        }
        .confirmationDialog(
            "Delete Session?",
            isPresented: Binding(get: { sessionToDelete != nil }, set: { if !$0 { sessionToDelete = nil } }),
            titleVisibility: .visible,
            presenting: sessionToDelete
        ) { session in
            Button("Delete", role: .destructive) {
                modelContext.delete(session)
                try? modelContext.save()
            }
            Button("Cancel", role: .cancel) { }
        } message: { session in
            Text("\(session.displayTitle) on \(session.date.formatted(date: .abbreviated, time: .omitted)) will be permanently deleted.")
        }
    }

    private func monthSummary(_ sessions: [CardioSession]) -> String {
        let miles = CardioMileage.miles(sessions)
        let count = "\(sessions.count) session\(sessions.count == 1 ? "" : "s")"
        return miles > 0 ? "\(unitFormatter.distanceShort(miles)) · \(count)" : count
    }
}

// MARK: - Comparison with the previous session of the same activity

struct CardioComparisonPanel: View {
    let session: CardioSession
    let previous: CardioSession
    @Environment(\.unitFormatter) private var unitFormatter

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("VS LAST \(session.modality.noun.uppercased())")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.atlasAccent)
                    .tracking(2)
                Spacer()
                Text(previous.date.formatted(.dateTime.month(.abbreviated).day()))
                    .font(.system(size: 12))
                    .foregroundColor(.atlasTextMuted)
            }

            VStack(spacing: 0) {
                if session.hasDistance || previous.hasDistance {
                    row("Distance",
                        now: session.hasDistance ? unitFormatter.distanceShort(session.miles) : "—",
                        then: previous.hasDistance ? unitFormatter.distanceShort(previous.miles) : "—",
                        delta: distanceDelta)
                }
                row("Time",
                    now: CardioFormat.duration(minutes: session.duration),
                    then: CardioFormat.duration(minutes: previous.duration),
                    delta: minutesDelta)
                if let now = unitFormatter.paceOrSpeed(session), let then = unitFormatter.paceOrSpeed(previous) {
                    row(session.modality.usesPace ? "Pace" : "Speed", now: now, then: then, delta: paceDelta)
                }
                if let now = session.avgHeartRate, let then = previous.avgHeartRate {
                    let d = Int((now - then).rounded())
                    row("Avg HR", now: "\(Int(now)) bpm", then: "\(Int(then)) bpm",
                        delta: d == 0 ? ("same", Color.atlasTextMuted) : ("\(d > 0 ? "+" : "−")\(abs(d))", Color.atlasTextMuted))
                }
                if session.zone2Minutes > 0 || previous.zone2Minutes > 0 {
                    let d = Int((session.zone2Minutes - previous.zone2Minutes).rounded())
                    row("Zone 2", now: "\(Int(session.zone2Minutes.rounded())) min", then: "\(Int(previous.zone2Minutes.rounded())) min",
                        delta: d == 0 ? ("same", Color.atlasTextMuted) : ("\(d > 0 ? "+" : "−")\(abs(d))", d > 0 ? Color.atlasPrimary : Color.atlasTextMuted))
                }
            }
        }
        .padding(20)
        .background(Color.white.opacity(0.05))
        .cornerRadius(16)
    }

    private var distanceDelta: (String, Color) {
        guard session.hasDistance, previous.hasDistance else { return ("", Color.atlasTextMuted) }
        let d = unitFormatter.distanceDisplay(session.miles) - unitFormatter.distanceDisplay(previous.miles)
        if abs(d) < 0.05 { return ("same", Color.atlasTextMuted) }
        return (String(format: "%@%.1f", d > 0 ? "+" : "−", abs(d)), d > 0 ? Color.atlasPrimary : Color.atlasTextMuted)
    }

    private var minutesDelta: (String, Color) {
        let d = session.duration - previous.duration
        if d == 0 { return ("same", Color.atlasTextMuted) }
        return ("\(d > 0 ? "+" : "−")\(abs(d)) min", Color.atlasTextMuted)
    }

    private var paceDelta: (String, Color) {
        if session.modality.usesPace {
            guard let now = session.paceMinPerMile, let then = previous.paceMinPerMile else { return ("", Color.atlasTextMuted) }
            let secs = Int(((unitFormatter.paceDisplay(now) - unitFormatter.paceDisplay(then)) * 60).rounded())
            if abs(secs) < 1 { return ("same", Color.atlasTextMuted) }
            // Faster = fewer seconds per mile
            return ("\(secs < 0 ? "−" : "+")\(abs(secs))s", secs < 0 ? Color.atlasPrimary : Color.atlasTextMuted)
        } else {
            guard let now = session.speedMph, let then = previous.speedMph else { return ("", Color.atlasTextMuted) }
            let d = unitFormatter.speedDisplay(now) - unitFormatter.speedDisplay(then)
            if abs(d) < 0.05 { return ("same", Color.atlasTextMuted) }
            return (String(format: "%@%.1f", d > 0 ? "+" : "−", abs(d)), d > 0 ? Color.atlasPrimary : Color.atlasTextMuted)
        }
    }

    private func row(_ label: String, now: String, then: String, delta: (String, Color)) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 14))
                .foregroundColor(.atlasTextMuted)
                .frame(width: 70, alignment: .leading)
            Text(now)
                .font(SteadyType.metric(15))
                .foregroundColor(.atlasText)
            Spacer()
            Text(then)
                .font(SteadyType.metric(13, weight: .regular))
                .foregroundColor(.steadyTextFaint)
            Text(delta.0)
                .font(SteadyType.metric(13))
                .foregroundColor(delta.1)
                .frame(width: 58, alignment: .trailing)
        }
        .padding(.vertical, 7)
    }
}

// MARK: - Activity Picker (shared by manual log and edit)

struct CardioModalityPicker: View {
    @Binding var selection: CardioModality

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(CardioModality.allCases) { m in
                    Button { selection = m } label: {
                        HStack(spacing: 6) {
                            Image(systemName: m.icon)
                                .font(.system(size: 12))
                            Text(m.title)
                                .font(.system(size: 13, weight: .medium))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(selection == m ? Color.atlasPrimary : Color.white.opacity(0.08))
                        .foregroundColor(selection == m ? Color.atlasBackground : Color.atlasText)
                        .cornerRadius(8)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - Edit Session (activity, distance, time)

struct CardioSessionEditSheet: View {
    let session: CardioSession

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.unitFormatter) private var unitFormatter

    @State private var modality: CardioModality = .run
    @State private var distanceText = ""
    @State private var durationText = ""
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Activity")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.atlasText)
                        CardioModalityPicker(selection: $modality)
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Distance (\(unitFormatter.distanceUnit))")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.atlasText)
                        TextField("e.g., 3.1", text: $distanceText)
                            .keyboardType(.decimalPad)
                            .textFieldStyle(atlasTextFieldStyle())
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Duration (minutes)")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(.atlasText)
                        TextField("e.g., 45", text: $durationText)
                            .keyboardType(.numberPad)
                            .textFieldStyle(atlasTextFieldStyle())
                    }

                    if session.importedFromHealthKit {
                        Text("Imported from Apple Health. Changes here stay in STDY.")
                            .font(SteadyType.caption)
                            .foregroundColor(.steadyTextFaint)
                    }

                    Button("Save", action: save)
                        .buttonStyle(SteadyPrimaryButtonStyle())
                }
                .padding(24)
            }
            .background(Color.atlasBackground.ignoresSafeArea())
            .navigationTitle("Edit Session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { dismiss() }
                        .foregroundColor(.atlasTextMuted)
                }
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        modality = session.modality
        distanceText = session.hasDistance ? String(format: "%.2f", unitFormatter.distanceDisplay(session.miles)) : ""
        durationText = "\(session.duration)"
    }

    private func save() {
        session.modality = modality

        let cleaned = distanceText.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        if cleaned.isEmpty {
            session.distance = nil
        } else if let value = Double(cleaned), value >= 0 {
            session.distance = value > 0 ? unitFormatter.toMiles(value) : nil
        }

        if let minutes = Int(durationText.trimmingCharacters(in: .whitespaces)), minutes > 0, minutes != session.duration {
            session.duration = minutes
            session.elapsedSeconds = 0 // whole minutes only from here on
        }

        do {
            try modelContext.save()
        } catch {
            print("❌ Failed to save cardio edit: \(error)")
        }
        dismiss()
    }
}
