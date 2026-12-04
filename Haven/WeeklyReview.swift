// WeeklyReview.swift
// Steady — the numbers behind the Weekly Review screen. Pure logic, no UI.
//
// The review covers one Monday–Sunday week. It opens with the Sunday 6 PM
// summary notification: from then on the review is for that week, before then
// it's for last week. Only the latest review is ever shown; it's rebuilt from
// workout history every time, so edits to past sessions show up and nothing
// extra is stored in SwiftData. The 10-week chart is always computable.
//
// Volume (tonnage) is Σ weight × reps over loaded rep sets, in lbs. Timed and
// distance sets count toward sessions and working sets, never tonnage.

import Foundation
import SwiftData

// MARK: - Week Volume

struct WeekVolume: Identifiable {
    var id: Date { weekStart }
    let weekStart: Date
    let sessions: Int
    let workingSets: Int
    /// lbs
    let tonnage: Double

    var trained: Bool { sessions > 0 }
}

enum WeeklyVolume {
    /// Σ weight × reps over loaded rep sets.
    static func tonnage(of session: WorkoutSession) -> Double {
        session.exercises.reduce(0) { total, exercise in
            total + exercise.sets.reduce(0) { sum, set in
                guard set.measurement == .reps, set.reps > 0, set.hasLoad else { return sum }
                return sum + (set.weight ?? 0) * Double(set.reps)
            }
        }
    }

    /// One entry per week from the week of `start` through the week of `end`, oldest first.
    /// Weeks with no sessions are included as zeros.
    static func weeks(sessions: [WorkoutSession], from start: Date, through end: Date, calendar: Calendar = .current) -> [WeekVolume] {
        let first = MuscleVolume.weekStart(for: start, calendar: calendar)
        let last = MuscleVolume.weekStart(for: end, calendar: calendar)

        var buckets: [Date: (sessions: Int, sets: Int, tonnage: Double)] = [:]
        for session in sessions {
            let week = MuscleVolume.weekStart(for: session.date, calendar: calendar)
            guard week >= first && week <= last else { continue }
            var bucket = buckets[week] ?? (0, 0, 0)
            bucket.sessions += 1
            bucket.sets += session.exercises.reduce(0) { $0 + $1.sets.filter { $0.isWorkingSet }.count }
            bucket.tonnage += tonnage(of: session)
            buckets[week] = bucket
        }

        var result: [WeekVolume] = []
        var cursor = first
        // Ten years of weeks is plenty; the cap only guards against a bad date.
        while cursor <= last && result.count < 520 {
            let bucket = buckets[cursor] ?? (0, 0, 0)
            result.append(WeekVolume(weekStart: cursor, sessions: bucket.sessions, workingSets: bucket.sets, tonnage: bucket.tonnage))
            guard let next = calendar.date(byAdding: .day, value: 7, to: cursor) else { break }
            cursor = MuscleVolume.weekStart(for: next, calendar: calendar)
        }
        return result
    }
}

// MARK: - Ranking

struct WeekRanking {
    /// 1 = biggest volume week on record
    let rank: Int
    /// Weeks with at least one session, including the reviewed one
    let trainedWeeks: Int
    /// Mean tonnage of the trained weeks among the 10 before the reviewed one
    let average: Double?

    /// Fractional difference from the average: 0.18 = 18% above
    func versusAverage(_ tonnage: Double) -> Double? {
        guard let average, average > 0 else { return nil }
        return (tonnage - average) / average
    }

    /// Rankings need a few weeks of history to mean anything.
    var isMeaningful: Bool { trainedWeeks >= 4 }

    static func compute(history: [WeekVolume], reviewed: WeekVolume) -> WeekRanking {
        let prior = history.filter { $0.weekStart < reviewed.weekStart && $0.trained }
        let rank = 1 + prior.filter { $0.tonnage > reviewed.tonnage }.count
        let recent = prior.suffix(10)
        let average: Double? = recent.isEmpty ? nil : recent.reduce(0) { $0 + $1.tonnage } / Double(recent.count)
        return WeekRanking(rank: rank, trainedWeeks: prior.count + (reviewed.trained ? 1 : 0), average: average)
    }
}

// MARK: - Verdict

struct WeekVerdict {
    enum Tone { case strong, average, below, wellBelow, neutral }

    let tone: Tone
    let headline: String
    let detail: String
    let nudge: String?
}

// MARK: - Review

struct WeeklyReview {
    struct NewBest: Identifiable {
        var id: String { name }
        let name: String
        let valueText: String
        let label: String
    }

    let weekStart: Date
    /// Exclusive: the next Monday
    let weekEnd: Date
    /// False while the reviewed week is still running (Sunday evening)
    let isComplete: Bool

    let current: WeekVolume
    let previous: WeekVolume?
    /// Last 10 weeks ending with the reviewed one, oldest first
    let chartWeeks: [WeekVolume]
    let ranking: WeekRanking
    let verdict: WeekVerdict

    let plannedSessions: Int?
    let cardioSessions: Int
    let newBests: [NewBest]
    /// Groups short of their target, plan-based when there's an active plan
    let gaps: [MuscleVolumeRow]
    let usesPlanTargets: Bool

    /// lbs over the week, from the 7-day trend
    let weightChange: Double?
    /// Fraction, e.g. -0.004 = down 0.4 points
    let bodyFatChange: Double?

    let recoveryState: RecoveryState?
    let recoveryDays: Int
    let lowRecoveryDays: Int
    let previousRecoveryState: RecoveryState?

    // MARK: Week selection

    /// Sunday 6 PM of the week starting `weekStart`: when its summary goes out.
    static func releaseDate(forWeekStarting weekStart: Date, calendar: Calendar = .current) -> Date {
        let sunday = calendar.date(byAdding: .day, value: 6, to: weekStart) ?? weekStart
        return calendar.date(bySettingHour: WeeklySummary.hour, minute: 0, second: 0, of: sunday) ?? sunday
    }

    /// The week the latest review covers.
    static func reviewWeekStart(now: Date = Date(), calendar: Calendar = .current) -> Date {
        let thisWeek = MuscleVolume.weekStart(for: now, calendar: calendar)
        if now >= releaseDate(forWeekStarting: thisWeek, calendar: calendar) { return thisWeek }
        let previous = calendar.date(byAdding: .day, value: -7, to: thisWeek) ?? thisWeek
        return MuscleVolume.weekStart(for: previous, calendar: calendar)
    }

    // MARK: Build

    struct Inputs {
        var sessions: [WorkoutSession]
        var cardio: [CardioSession] = []
        var metrics: [HealthMetrics] = []
        var bodyEntries: [BodyCompEntry] = []
        var customExercises: [CustomExercise] = []
        var profile: UserProfile? = nil
        var program: TrainingProgram? = nil
        var unitFormatter: UnitFormatter
    }

    /// Nil when no strength session has ever been logged.
    static func build(_ input: Inputs, weekStart requested: Date? = nil, now: Date = Date(), calendar: Calendar = .current) -> WeeklyReview? {
        guard let firstSession = input.sessions.map(\.date).min() else { return nil }

        let weekStart = requested ?? reviewWeekStart(now: now, calendar: calendar)
        let weekEnd = calendar.date(byAdding: .day, value: 7, to: weekStart) ?? now
        let upToReview = input.sessions.filter { $0.date < weekEnd }

        let history = WeeklyVolume.weeks(sessions: upToReview, from: min(firstSession, weekStart), through: weekStart, calendar: calendar)
        guard let current = history.last else { return nil }
        let previous: WeekVolume? = history.count >= 2 ? history[history.count - 2] : nil
        let chartStart = calendar.date(byAdding: .day, value: -63, to: weekStart) ?? weekStart
        let chartWeeks = WeeklyVolume.weeks(sessions: upToReview, from: chartStart, through: weekStart, calendar: calendar)
        let ranking = WeekRanking.compute(history: history, reviewed: current)

        // Plan
        let resolver = MuscleGroupResolver(customExercises: input.customExercises)
        let strengthDays = input.program?.workoutDays.filter { $0.dayType == "strength" } ?? []
        let plannedSessions: Int? = strengthDays.isEmpty ? nil : strengthDays.count
        let plan = PlanVolume.weeklySets(program: input.program, resolver: resolver)

        // Muscle gaps for the reviewed week
        let midWeek = calendar.date(byAdding: .day, value: 3, to: weekStart) ?? weekStart
        let rows = MuscleVolume.rows(sessions: upToReview.filter { $0.date >= weekStart },
                                     window: .thisWeek, experience: input.profile?.experienceLevel,
                                     resolver: resolver, plan: plan, now: midWeek, calendar: calendar)
        let gaps = current.trained ? rows.filter { $0.target > 0 && $0.sets < Double($0.target) } : []

        // New bests set during the week
        let newBests: [NewBest] = LiftAnalytics.histories(sessions: upToReview, resolver: resolver).compactMap { lift in
            guard let point = lift.points.last(where: { $0.isPR && $0.date >= weekStart && $0.date < weekEnd }),
                  let value = point.value(for: lift.primaryMetric) else { return nil }
            return NewBest(name: lift.name, valueText: lift.formatPrimary(value, unitFormatter: input.unitFormatter), label: lift.primaryLabel)
        }

        // Body
        let state = BodyState.from(entries: input.bodyEntries, profile: input.profile)
        let weightChange = trendChange(points: state.weightPoints, weekStart: weekStart, weekEnd: weekEnd, calendar: calendar)
        let bodyFatChange = bodyFatDelta(entries: input.bodyEntries, weekStart: weekStart, weekEnd: weekEnd)

        // Recovery
        let thisRecovery = recovery(metrics: input.metrics, weekStart: weekStart, now: now, calendar: calendar)
        let previousStart = calendar.date(byAdding: .day, value: -7, to: weekStart) ?? weekStart
        let lastRecovery = recovery(metrics: input.metrics, weekStart: previousStart, now: now, calendar: calendar)

        let cardio = input.cardio.filter { $0.date >= weekStart && $0.date < weekEnd }.count

        let verdict = makeVerdict(
            current: current, ranking: ranking, plannedSessions: plannedSessions,
            recoveryDays: thisRecovery.days, lowRecoveryDays: thisRecovery.low,
            trainedWeeksBefore: history.filter { $0.weekStart < weekStart && $0.trained }.count
        )

        return WeeklyReview(
            weekStart: weekStart, weekEnd: weekEnd, isComplete: now >= weekEnd,
            current: current, previous: previous, chartWeeks: chartWeeks, ranking: ranking, verdict: verdict,
            plannedSessions: plannedSessions, cardioSessions: cardio,
            newBests: newBests, gaps: gaps, usesPlanTargets: plan != nil,
            weightChange: weightChange, bodyFatChange: bodyFatChange,
            recoveryState: thisRecovery.state, recoveryDays: thisRecovery.days, lowRecoveryDays: thisRecovery.low,
            previousRecoveryState: lastRecovery.state
        )
    }

    /// Fetches everything `build` needs. Used by the notification, which has no @Query.
    @MainActor
    static func build(modelContext: ModelContext, unitFormatter: UnitFormatter, weekStart: Date? = nil, now: Date = Date()) -> WeeklyReview? {
        let input = Inputs(
            sessions: (try? modelContext.fetch(FetchDescriptor<WorkoutSession>())) ?? [],
            cardio: (try? modelContext.fetch(FetchDescriptor<CardioSession>())) ?? [],
            metrics: (try? modelContext.fetch(FetchDescriptor<HealthMetrics>())) ?? [],
            bodyEntries: (try? modelContext.fetch(FetchDescriptor<BodyCompEntry>())) ?? [],
            customExercises: (try? modelContext.fetch(FetchDescriptor<CustomExercise>())) ?? [],
            profile: (try? modelContext.fetch(FetchDescriptor<UserProfile>()))?.first,
            program: (try? modelContext.fetch(FetchDescriptor<TrainingProgram>(predicate: #Predicate { $0.isActive == true })))?.first,
            unitFormatter: unitFormatter
        )
        return build(input, weekStart: weekStart, now: now)
    }

    // MARK: Helpers

    /// Trend weight at the end of the week minus trend weight going in.
    private static func trendChange(points: [BodyDayPoint], weekStart: Date, weekEnd: Date, calendar: Calendar) -> Double? {
        guard let end = points.last(where: { $0.date < weekEnd && $0.date >= weekStart }),
              let start = points.last(where: { $0.date < weekStart }),
              let earliest = calendar.date(byAdding: .day, value: -14, to: weekStart),
              start.date >= earliest else { return nil }
        return end.trend - start.trend
    }

    private static func bodyFatDelta(entries: [BodyCompEntry], weekStart: Date, weekEnd: Date) -> Double? {
        let withBF = entries.filter { ($0.bodyFat ?? 0) > 0 }.sorted { $0.date < $1.date }
        guard let end = withBF.last(where: { $0.date >= weekStart && $0.date < weekEnd })?.bodyFat,
              let start = withBF.last(where: { $0.date < weekStart })?.bodyFat else { return nil }
        return end - start
    }

    /// Average recovery state over the days of the week that had data. Missing days are skipped.
    private static func recovery(metrics: [HealthMetrics], weekStart: Date, now: Date, calendar: Calendar) -> (state: RecoveryState?, days: Int, low: Int) {
        var scores: [Int] = []
        var low = 0
        for offset in 0..<7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: weekStart), day <= now else { continue }
            guard let assessment = RecoveryScoreCalculator.assess(metrics: metrics, on: day, calendar: calendar) else { continue }
            scores.append(assessment.score)
            if assessment.state == .manageIt || assessment.state == .recover { low += 1 }
        }
        guard !scores.isEmpty else { return (nil, 0, 0) }
        let avg = Double(scores.reduce(0, +)) / Double(scores.count)
        return (RecoveryState.from(score: Int(avg.rounded())), scores.count, low)
    }

    private static func percent(_ fraction: Double) -> String {
        "\(Int((abs(fraction) * 100).rounded()))%"
    }

    private static func makeVerdict(current: WeekVolume, ranking: WeekRanking, plannedSessions: Int?,
                                    recoveryDays: Int, lowRecoveryDays: Int, trainedWeeksBefore: Int) -> WeekVerdict {
        let recoveryWasLow = recoveryDays >= 3 && Double(lowRecoveryDays) / Double(recoveryDays) >= 0.5
        let rankText = "#\(ranking.rank) of \(ranking.trainedWeeks) weeks logged."

        func shortfallNudge() -> String {
            if recoveryWasLow {
                return "Recovery ran low on \(lowRecoveryDays) of \(recoveryDays) days. Pulling back was the right call. Build back up this week."
            }
            if let planned = plannedSessions, current.sessions < planned {
                let missed = planned - current.sessions
                return "\(current.sessions) of \(planned) planned sessions done. The gap is missed days, not light days. Put your \(missed == 1 ? "next session" : "training days") on the calendar now and treat \(missed == 1 ? "it" : "them") as fixed."
            }
            return "The sessions happened but carried less work. Add a set to your main lifts before adding weight."
        }

        // No lifting at all
        if !current.trained {
            let nudge: String
            if recoveryWasLow {
                nudge = "Recovery was low most of the week, so the rest may have been needed. Get back under the bar this week."
            } else {
                nudge = "One week off costs little. Two in a row starts to cost strength. Book two sessions for this week."
            }
            return WeekVerdict(tone: .wellBelow, headline: "No lifting this week", detail: "Zero strength sessions logged.", nudge: nudge)
        }

        // Not enough history to rank
        guard ranking.isMeaningful else {
            let weeks = trainedWeeksBefore + 1
            return WeekVerdict(
                tone: .neutral,
                headline: "Building a baseline",
                detail: "\(weeks) week\(weeks == 1 ? "" : "s") logged. Rankings start at four.",
                nudge: nil
            )
        }

        let vs = ranking.versusAverage(current.tonnage)
        let vsText: String? = vs.map { v in
            abs(v) < 0.005 ? "Right on your 10-week average." : "\(percent(v)) \(v > 0 ? "above" : "below") your 10-week average."
        }

        if ranking.rank == 1 {
            return WeekVerdict(tone: .strong, headline: "Biggest week on record",
                               detail: [vsText, "Out of \(ranking.trainedWeeks) weeks logged."].compactMap { $0 }.joined(separator: " "),
                               nudge: recoveryWasLow ? "Recovery ran low on \(lowRecoveryDays) of \(recoveryDays) days. Hold this volume before adding more." : nil)
        }
        if ranking.rank <= 3 {
            return WeekVerdict(tone: .strong, headline: "#\(ranking.rank) week all time",
                               detail: [vsText, "Out of \(ranking.trainedWeeks) weeks logged."].compactMap { $0 }.joined(separator: " "),
                               nudge: nil)
        }

        guard let v = vs else {
            return WeekVerdict(tone: .neutral, headline: "#\(ranking.rank) week all time", detail: rankText, nudge: nil)
        }

        switch v {
        case 0.10...:
            return WeekVerdict(tone: .strong, headline: "Above average",
                               detail: "\(percent(v)) over your 10-week average. \(rankText)", nudge: nil)
        case -0.10..<0.10:
            return WeekVerdict(tone: .average, headline: "An average week",
                               detail: "Within \(percent(v)) of your 10-week average. \(rankText)", nudge: nil)
        case -0.35 ..< -0.10:
            return WeekVerdict(tone: .below, headline: "Below average",
                               detail: "\(percent(v)) under your 10-week average. \(rankText)", nudge: shortfallNudge())
        default:
            return WeekVerdict(tone: .wellBelow, headline: "Well below average",
                               detail: "\(percent(v)) under your 10-week average. \(rankText)", nudge: shortfallNudge())
        }
    }

    // MARK: Notification

    /// One short sentence for the Sunday notification: "#2 volume week on record."
    var notificationLine: String? {
        guard current.trained, ranking.isMeaningful else { return nil }
        if ranking.rank == 1 { return "Biggest volume week on record." }
        if ranking.rank <= 3 { return "#\(ranking.rank) volume week on record." }
        guard let v = ranking.versusAverage(current.tonnage) else { return nil }
        if abs(v) < 0.10 { return "Volume on your 10-week average." }
        return "Volume \(Int((abs(v) * 100).rounded()))% \(v > 0 ? "above" : "below") your 10-week average."
    }
}

// MARK: - Seen State

/// Tracks whether the latest review has been opened, for the Today card.
/// Only the latest week is kept: a new review replaces the old one.
enum WeeklyReviewStore {
    private static let seenKey = "weeklyReviewSeenWeekStart"
    /// The Today card stays up this long after the summary goes out, until opened.
    static let todayCardDays = 3

    static func markSeen(weekStart: Date) {
        UserDefaults.standard.set(weekStart.timeIntervalSince1970, forKey: seenKey)
    }

    static func hasSeen(weekStart: Date) -> Bool {
        let seen = UserDefaults.standard.double(forKey: seenKey)
        return seen > 0 && abs(seen - weekStart.timeIntervalSince1970) < 1
    }

    /// True from Sunday 6 PM for a few days, until the review is opened.
    static func showsOnToday(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        let week = WeeklyReview.reviewWeekStart(now: now, calendar: calendar)
        let release = WeeklyReview.releaseDate(forWeekStarting: week, calendar: calendar)
        guard let until = calendar.date(byAdding: .day, value: todayCardDays, to: release) else { return false }
        return now >= release && now < until && !hasSeen(weekStart: week)
    }
}
