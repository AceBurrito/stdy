// WeeklyReviewView.swift
// Steady — the Weekly Review screen. Opens from the Sunday summary notification
// (atlas://weekly-review), the Today card after it goes out, the Strength tab's
// week panel, and More → Training.
//
// Layout: week + verdict → stats → 10-week chart (volume or sessions, reviewed
// week highlighted) → new bests → muscle gaps → body → recovery.

import SwiftUI
import SwiftData

struct WeeklyReviewView: View {
    @Environment(\.unitFormatter) private var unitFormatter
    @Query private var sessions: [WorkoutSession]
    @Query private var cardio: [CardioSession]
    @Query private var metrics: [HealthMetrics]
    @Query private var bodyEntries: [BodyCompEntry]
    @Query private var customExercises: [CustomExercise]
    @Query private var profiles: [UserProfile]
    @Query(filter: #Predicate<TrainingProgram> { $0.isActive == true }) private var activePrograms: [TrainingProgram]

    @State private var chartMetric: ChartMetric = .volume
    /// Built once on appear: it walks all history, so not on every redraw.
    @State private var review: WeeklyReview?
    @State private var hasBuilt = false

    enum ChartMetric: String, CaseIterable {
        case volume, sessions
        var title: String { self == .volume ? "Volume" : "Sessions" }
    }

    private func buildReview() -> WeeklyReview? {
        WeeklyReview.build(WeeklyReview.Inputs(
            sessions: sessions, cardio: cardio, metrics: metrics, bodyEntries: bodyEntries,
            customExercises: customExercises, profile: profiles.first, program: activePrograms.first,
            unitFormatter: unitFormatter
        ))
    }

    var body: some View {
        ScrollView {
            if let review {
                VStack(alignment: .leading, spacing: 14) {
                    header(review)
                    verdictPanel(review)
                    statsPanel(review)
                    chartPanel(review)
                    if !review.newBests.isEmpty { bestsPanel(review) }
                    if review.current.trained { musclePanel(review) }
                    if review.weightChange != nil || review.bodyFatChange != nil { bodyPanel(review) }
                    if review.recoveryState != nil { recoveryPanel(review) }
                    Text("Volume is weight × reps on loaded rep sets. Timed and distance sets count as sessions and sets, not volume.")
                        .font(SteadyType.caption)
                        .foregroundColor(.steadyTextFaint)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                    Spacer(minLength: 24)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            } else if hasBuilt {
                Text("Log a strength session and your first weekly review shows up Sunday at 6 PM.")
                    .font(SteadyType.body)
                    .foregroundColor(.atlasTextMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 80)
                    .padding(.horizontal, 32)
            }
        }
        .background(Color.atlasBackground.ignoresSafeArea())
        .onAppear {
            review = buildReview()
            hasBuilt = true
            if let review { WeeklyReviewStore.markSeen(weekStart: review.weekStart) }
        }
        .navigationTitle("Weekly Review")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Header

    private func header(_ review: WeeklyReview) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(review.isComplete ? "Week in review" : "Week in review · through today").steadyLabel()
            Text(Self.rangeText(start: review.weekStart, end: review.weekEnd))
                .font(SteadyType.display(30))
                .foregroundColor(.atlasText)
        }
        .padding(.top, 4)
    }

    static func rangeText(start: Date, end: Date) -> String {
        let last = Calendar.current.date(byAdding: .day, value: -1, to: end) ?? end
        let sameMonth = Calendar.current.isDate(start, equalTo: last, toGranularity: .month)
        let lastText = sameMonth ? last.formatted(.dateTime.day()) : last.formatted(.dateTime.month(.abbreviated).day())
        return start.formatted(.dateTime.month(.abbreviated).day()) + " – " + lastText
    }

    // MARK: - Verdict

    static func toneColor(_ tone: WeekVerdict.Tone) -> Color {
        switch tone {
        case .strong: return .atlasPrimary
        case .average, .neutral: return .atlasTextMuted
        case .below: return .atlasAmber
        case .wellBelow: return .atlasAccent
        }
    }

    private func verdictPanel(_ review: WeeklyReview) -> some View {
        let verdict = review.verdict
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Rectangle().fill(Self.toneColor(verdict.tone)).frame(width: 3, height: 22)
                Text(verdict.headline)
                    .font(SteadyType.display(24))
                    .foregroundColor(.atlasText)
            }
            Text(verdict.detail)
                .font(SteadyType.body)
                .foregroundColor(.atlasTextMuted)
                .fixedSize(horizontal: false, vertical: true)
            if let nudge = verdict.nudge {
                Rectangle().fill(Color.steadyHairline).frame(height: 1)
                Text(nudge)
                    .font(SteadyType.body)
                    .foregroundColor(.atlasText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .steadyPanel()
    }

    // MARK: - Stats

    private func statsPanel(_ review: WeeklyReview) -> some View {
        let c = review.current
        let p = review.previous
        let sessionsNote: String = {
            if let planned = review.plannedSessions { return "of \(planned) planned" }
            return p.map { intDelta(c.sessions - $0.sessions) } ?? ""
        }()
        return VStack(alignment: .leading, spacing: 14) {
            Text("The week").steadySectionHeader()
            HStack(alignment: .top, spacing: 0) {
                statColumn("Sessions", "\(c.sessions)", "", sessionsNote)
                divider
                statColumn("Sets", "\(c.workingSets)", "", p.map { intDelta(c.workingSets - $0.workingSets) } ?? "")
                divider
                statColumn("Volume", volumeNumber(c.tonnage), unitFormatter.weightUnit, p.map { percentDelta(c.tonnage, $0.tonnage) } ?? "")
            }
            if review.cardioSessions > 0 {
                Text("Plus \(review.cardioSessions) cardio session\(review.cardioSessions == 1 ? "" : "s").")
                    .font(SteadyType.caption)
                    .foregroundColor(.atlasTextMuted)
            }
        }
        .steadyPanel()
    }

    private var divider: some View {
        Rectangle().fill(Color.steadyHairline).frame(width: 1).padding(.horizontal, 12)
    }

    private func statColumn(_ label: String, _ value: String, _ unit: String, _ footnote: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).steadyLabel(.steadyTextFaint)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(SteadyType.metric(22))
                    .foregroundColor(.atlasText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if !unit.isEmpty {
                    Text(unit).font(SteadyType.caption).foregroundColor(.atlasTextMuted)
                }
            }
            Text(footnote)
                .font(SteadyType.caption)
                .foregroundColor(.atlasTextMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func intDelta(_ value: Int) -> String {
        value == 0 ? "same as last wk" : String(format: "%@%d vs last wk", value > 0 ? "+" : "−", abs(value))
    }

    private func percentDelta(_ now: Double, _ before: Double) -> String {
        guard before > 0 else { return now > 0 ? "up from 0" : "same as last wk" }
        let change = (now - before) / before
        if abs(change) < 0.005 { return "same as last wk" }
        return "\(change > 0 ? "+" : "−")\(Int((abs(change) * 100).rounded()))% vs last wk"
    }

    /// Volume in the user's unit, shortened past 10k
    private func volumeNumber(_ lbs: Double) -> String {
        let v = unitFormatter.fromLbs(lbs)
        return v >= 10_000 ? String(format: "%.1fk", v / 1000) : Int(v.rounded()).formatted()
    }

    private func axisVolume(_ value: Double) -> String {
        value >= 1000 ? String(format: "%.0fk", value / 1000) : String(format: "%.0f", value)
    }

    // MARK: - Chart

    private func chartPanel(_ review: WeeklyReview) -> some View {
        let isVolume = chartMetric == .volume
        let bars = review.chartWeeks.map { week in
            SteadyBarChart.Bar(
                date: week.weekStart,
                value: isVolume ? unitFormatter.fromLbs(week.tonnage) : Double(week.sessions),
                isHighlighted: week.weekStart == review.weekStart
            )
        }
        // Dashed line: the average training week (weeks with no sessions left out)
        let trained = review.chartWeeks.filter { $0.trained && $0.weekStart != review.weekStart }
        let average: Double?
        if isVolume {
            average = review.ranking.average.map { unitFormatter.fromLbs($0) }
        } else {
            let totalSessions = trained.reduce(0) { $0 + $1.sessions }
            average = trained.isEmpty ? nil : Double(totalSessions) / Double(trained.count)
        }
        let format: (Double) -> String
        if isVolume {
            format = { value in axisVolume(value) }
        } else {
            format = { value in String(format: "%.0f", value) }
        }

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Last 10 weeks").steadySectionHeader()
                Spacer()
                if review.ranking.isMeaningful && review.current.trained {
                    Text("#\(review.ranking.rank) of \(review.ranking.trainedWeeks) in volume")
                        .font(SteadyType.metric(12, weight: .regular))
                        .foregroundColor(.atlasTextMuted)
                }
            }
            SteadySegmented(options: ChartMetric.allCases, selection: $chartMetric) { $0.title }
            SteadyBarChart(
                bars: bars,
                target: average,
                height: 150,
                axisFormat: format
            )
            Text(isVolume
                 ? "\(unitFormatter.weightUnit) lifted per week. Highlighted bar is the week in review; dashed line is your average training week."
                 : "Strength sessions per week. Highlighted bar is the week in review; dashed line is your average training week.")
                .font(SteadyType.caption)
                .foregroundColor(.steadyTextFaint)
                .fixedSize(horizontal: false, vertical: true)
        }
        .steadyPanel()
    }

    // MARK: - New Bests

    private func bestsPanel(_ review: WeeklyReview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("New bests").steadySectionHeader()
                Spacer()
                Text("\(review.newBests.count)")
                    .font(SteadyType.metric(14))
                    .foregroundColor(.atlasAmber)
            }
            ForEach(review.newBests.prefix(6)) { best in
                HStack(alignment: .firstTextBaseline) {
                    Text(best.name)
                        .font(SteadyType.body)
                        .foregroundColor(.atlasText)
                        .lineLimit(1)
                    Spacer()
                    Text(best.valueText)
                        .font(SteadyType.metric(15))
                        .foregroundColor(.atlasText)
                    Text(best.label)
                        .font(SteadyType.caption)
                        .foregroundColor(.atlasTextMuted)
                }
            }
            if review.newBests.count > 6 {
                Text("+\(review.newBests.count - 6) more")
                    .font(SteadyType.caption)
                    .foregroundColor(.atlasTextMuted)
            }
        }
        .steadyPanel()
    }

    // MARK: - Muscle Gaps

    private func musclePanel(_ review: WeeklyReview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sets per muscle").steadySectionHeader()
            if review.gaps.isEmpty {
                Text(review.usesPlanTargets ? "Every muscle group hit its planned sets." : "Every muscle group hit its minimum.")
                    .font(SteadyType.body)
                    .foregroundColor(.atlasTextMuted)
            } else {
                Text(review.usesPlanTargets ? "Short of planned sets:" : "Short of the weekly minimum:")
                    .font(SteadyType.caption)
                    .foregroundColor(.atlasTextMuted)
                ForEach(review.gaps) { row in
                    HStack(alignment: .firstTextBaseline) {
                        Text(row.group.rawValue)
                            .font(SteadyType.body)
                            .foregroundColor(.atlasText)
                        Spacer()
                        Text("\(Self.setsText(row.sets)) / \(row.target)")
                            .font(SteadyType.metric(15))
                            .foregroundColor(row.sets <= 0 ? .atlasAccent : .atlasAmber)
                    }
                }
            }
        }
        .steadyPanel()
    }

    static func setsText(_ sets: Double) -> String {
        sets == sets.rounded() ? "\(Int(sets))" : String(format: "%.1f", sets)
    }

    // MARK: - Body

    private func bodyPanel(_ review: WeeklyReview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Body").steadySectionHeader()
            if let change = review.weightChange {
                let value = unitFormatter.fromLbs(abs(change))
                row("Weight trend", value < 0.05 ? "holding" : String(format: "%@%.1f %@", change > 0 ? "+" : "−", value, unitFormatter.weightUnit))
            }
            if let change = review.bodyFatChange {
                let points = abs(change * 100)
                row("Body fat", points < 0.05 ? "holding" : String(format: "%@%.1f pts", change > 0 ? "+" : "−", points))
            }
        }
        .steadyPanel()
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(SteadyType.body)
                .foregroundColor(.atlasText)
            Spacer()
            Text(value)
                .font(SteadyType.metric(15))
                .foregroundColor(.atlasText)
        }
    }

    // MARK: - Recovery

    private func recoveryPanel(_ review: WeeklyReview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recovery").steadySectionHeader()
            if let state = review.recoveryState {
                HStack(alignment: .firstTextBaseline) {
                    Text(state.title)
                        .font(SteadyType.display(22))
                        .foregroundColor(state.color)
                    Spacer()
                    Text("avg of \(review.recoveryDays) day\(review.recoveryDays == 1 ? "" : "s")")
                        .font(SteadyType.caption)
                        .foregroundColor(.atlasTextMuted)
                }
            }
            if review.lowRecoveryDays > 0 {
                Text("\(review.lowRecoveryDays) day\(review.lowRecoveryDays == 1 ? "" : "s") at Manage It or Recover.")
                    .font(SteadyType.caption)
                    .foregroundColor(.atlasTextMuted)
            }
            if let previous = review.previousRecoveryState {
                Text("Last week: \(previous.title)")
                    .font(SteadyType.caption)
                    .foregroundColor(.atlasTextMuted)
            }
        }
        .steadyPanel()
    }
}

// MARK: - Sheet Wrapper

/// The review presented on its own (notification tap, Today card).
struct WeeklyReviewSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            WeeklyReviewView()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                            .foregroundColor(.atlasPrimary)
                    }
                }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Today Card

/// Shown on Today for a few days after the Sunday summary, until the review is opened.
struct WeeklyReviewTodayCard: View {
    let review: WeeklyReview
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(alignment: .center, spacing: 12) {
                Rectangle()
                    .fill(WeeklyReviewView.toneColor(review.verdict.tone))
                    .frame(width: 3, height: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Week in review · " + WeeklyReviewView.rangeText(start: review.weekStart, end: review.weekEnd))
                        .steadySectionHeader()
                    Text(review.verdict.headline)
                        .font(SteadyType.bodyEmphasis)
                        .foregroundColor(.atlasText)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.atlasTextMuted)
            }
            .steadyPanel(padding: 14)
        }
        .buttonStyle(.plain)
    }
}
