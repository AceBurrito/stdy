// CardioMileage.swift
// Steady — what a cardio session covered: activity (run, bike…), distance, pace.
//
// `CardioSession.sessionType` describes the effort (Zone 2, VO2 Max, Hybrid) and
// sometimes the activity (Walk, Cycle). `activityRaw` is the activity alone, so a
// Zone 2 run and a VO2 Max run both count toward running miles.
//
// Distance is stored in miles (CardioSession.distance) and shown in the user's unit.
// Weeks run Monday to Sunday, the same weeks the Strength tab uses.

import Foundation
import SwiftData
import SwiftUI
import HealthKit

// MARK: - Activity

enum CardioModality: String, CaseIterable, Identifiable, Codable {
    case run, bike, walk, hike, row, swim, elliptical, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .run: return "Run"
        case .bike: return "Bike"
        case .walk: return "Walk"
        case .hike: return "Hike"
        case .row: return "Row"
        case .swim: return "Swim"
        case .elliptical: return "Elliptical"
        case .other: return "Other"
        }
    }

    /// "Longest run", "Longest ride"
    var noun: String {
        switch self {
        case .bike: return "ride"
        case .other: return "session"
        case .elliptical: return "session"
        default: return title.lowercased()
        }
    }

    var icon: String {
        switch self {
        case .run: return "figure.run"
        case .bike: return "figure.outdoor.cycle"
        case .walk: return "figure.walk"
        case .hike: return "figure.hiking"
        case .row: return "figure.rower"
        case .swim: return "figure.pool.swim"
        case .elliptical: return "figure.elliptical"
        case .other: return "heart.circle"
        }
    }

    /// Pace (min per mile/km) reads naturally for these. Bikes use speed instead.
    var usesPace: Bool {
        switch self {
        case .run, .walk, .hike, .row, .swim, .elliptical, .other: return true
        case .bike: return false
        }
    }

    /// Shortest session that counts for a fastest-pace or fastest-speed record, in miles.
    var minimumRecordDistance: Double {
        switch self {
        case .bike: return 3
        case .swim, .row: return 0.25
        default: return 1
        }
    }

    static func from(hkType: HKWorkoutActivityType) -> CardioModality {
        switch hkType {
        case .running: return .run
        case .cycling, .handCycling: return .bike
        case .walking: return .walk
        case .hiking: return .hike
        case .rowing, .paddleSports: return .row
        case .swimming: return .swim
        case .elliptical: return .elliptical
        default: return .other
        }
    }

    /// Best guess from the session type alone, for sessions with no Health workout behind them.
    static func inferred(fromSessionType type: String) -> CardioModality {
        switch CardioActivityType(rawValue: type) {
        case .walk: return .walk
        case .cycle: return .bike
        case .row: return .row
        case .swim: return .swim
        case .hike: return .hike
        default: return .other
        }
    }
}

// MARK: - Session Helpers

extension CardioSession {
    var modality: CardioModality {
        get { CardioModality(rawValue: activityRaw) ?? CardioModality.inferred(fromSessionType: sessionType) }
        set { activityRaw = newValue.rawValue }
    }

    /// Distance in miles, or 0 when none was recorded.
    var miles: Double { max(distance ?? 0, 0) }

    var hasDistance: Bool { miles >= 0.01 }

    /// Exact seconds when known, else whole minutes.
    var totalSeconds: Double { elapsedSeconds > 0 ? elapsedSeconds : Double(duration * 60) }

    /// Minutes per mile. Nil without a usable distance.
    var paceMinPerMile: Double? {
        guard miles >= 0.1, totalSeconds > 0 else { return nil }
        return totalSeconds / 60 / miles
    }

    /// Miles per hour. Nil without a usable distance.
    var speedMph: Double? {
        guard miles >= 0.1, totalSeconds > 0 else { return nil }
        return miles / (totalSeconds / 3600)
    }

    /// Effort label worth showing beside the activity ("Zone 2", "VO2 Max"),
    /// or nil when the session type only repeats the activity.
    var effortLabel: String? {
        switch CardioActivityType(rawValue: sessionType) {
        case .zone2, .vo2max, .hybrid: return sessionType
        default: return nil
        }
    }

    /// "Run", or the old session type when the activity is unknown.
    var displayTitle: String {
        modality == .other ? sessionType : modality.title
    }

    var displayIcon: String {
        modality == .other ? (CardioActivityType(rawValue: sessionType) ?? .generalCardio).icon : modality.icon
    }

    /// Zone 2 minutes from heart rate data, else the whole session if it was a Zone 2 session.
    var zone2Minutes: Double {
        if let z2 = zone2Seconds { return z2 / 60 }
        return sessionType == CardioActivityType.zone2.rawValue ? Double(duration) : 0
    }
}

// MARK: - Units

extension UnitFormatter {
    /// Distance number only, one decimal: "12.4"
    func distanceNumber(_ miles: Double) -> String {
        String(format: "%.1f", distanceValue(miles))
    }

    /// "12.4 mi" / "20.0 km"
    func distanceShort(_ miles: Double) -> String {
        "\(distanceNumber(miles)) \(distanceUnit)"
    }

    /// Exact display value, unrounded, for charts.
    func distanceDisplay(_ miles: Double) -> Double {
        system == .imperial ? miles : miles * 1.60934
    }

    var speedUnit: String { system == .imperial ? "mph" : "km/h" }

    func displaySpeed(_ mph: Double) -> String {
        String(format: "%.1f %@", system == .imperial ? mph : mph * 1.60934, speedUnit)
    }

    /// Minutes per display unit, for charts.
    func paceDisplay(_ minPerMile: Double) -> Double {
        system == .imperial ? minPerMile : minPerMile / 1.60934
    }

    func speedDisplay(_ mph: Double) -> Double {
        system == .imperial ? mph : mph * 1.60934
    }

    /// Pace or speed for a session, whichever fits its activity.
    func paceOrSpeed(_ session: CardioSession) -> String? {
        if session.modality.usesPace {
            return session.paceMinPerMile.map { displayPace($0) }
        }
        return session.speedMph.map { displaySpeed($0) }
    }
}

enum CardioFormat {
    /// "8:15" from minutes
    static func clock(minutes: Double) -> String {
        let total = Int((minutes * 60).rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// "1h 05m" or "42 min"
    static func duration(minutes: Int) -> String {
        guard minutes >= 60 else { return "\(minutes) min" }
        return String(format: "%dh %02dm", minutes / 60, minutes % 60)
    }
}

// MARK: - Filter

enum MileageFilter: Hashable, Identifiable {
    case all
    case modality(CardioModality)

    var id: String {
        switch self {
        case .all: return "all"
        case .modality(let m): return m.rawValue
        }
    }

    var title: String {
        switch self {
        case .all: return "All"
        case .modality(let m): return m.title
        }
    }

    func matches(_ session: CardioSession) -> Bool {
        switch self {
        case .all: return true
        case .modality(let m): return session.modality == m
        }
    }
}

// MARK: - Range

/// Time window for the mileage chart. Short windows show days, medium show
/// weeks, All shows months.
enum MileageRange: String, CaseIterable, Identifiable {
    case week, month, sixMonths, year, all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .week: return "1W"
        case .month: return "1M"
        case .sixMonths: return "6M"
        case .year: return "1Y"
        case .all: return "All"
        }
    }

    /// "last 7 days", "last 6 months", "all time"
    var phrase: String {
        switch self {
        case .week: return "last 7 days"
        case .month: return "last 30 days"
        case .sixMonths: return "last 6 months"
        case .year: return "last 12 months"
        case .all: return "all time"
        }
    }

    var bucket: Calendar.Component {
        switch self {
        case .week, .month: return .day
        case .sixMonths, .year: return .weekOfYear
        case .all: return .month
        }
    }
}

/// Distance in one day, week or month.
struct CardioPeriodTotal: Identifiable {
    var id: Date { start }
    let start: Date
    let miles: Double
    let sessions: Int
}


struct ModalitySplit: Identifiable {
    var id: CardioModality { modality }
    let modality: CardioModality
    let thisWeekMiles: Double
    let fourWeekMiles: Double
    let fourWeekSessions: Int
}

struct CardioWeekTotal: Identifiable {
    var id: Date { weekStart }
    let weekStart: Date
    let miles: Double
    let sessions: Int
    let minutes: Int
}

enum CardioMileage {
    static func weekStart(for date: Date) -> Date {
        MuscleVolume.weekStart(for: date)
    }

    static func miles(_ sessions: [CardioSession]) -> Double {
        sessions.reduce(0) { $0 + $1.miles }
    }

    /// Activities with any distance logged, in a fixed order (run, bike, …).
    static func modalitiesWithDistance(_ sessions: [CardioSession]) -> [CardioModality] {
        let present = Set(sessions.filter(\.hasDistance).map(\.modality))
        return CardioModality.allCases.filter { present.contains($0) }
    }

    /// Activities with any sessions at all.
    static func modalitiesLogged(_ sessions: [CardioSession]) -> [CardioModality] {
        let present = Set(sessions.map(\.modality))
        return CardioModality.allCases.filter { present.contains($0) }
    }

    /// Oldest first, ending with the current (partial) week.
    static func weeklyTotals(sessions: [CardioSession], weeks: Int = 12, filter: MileageFilter = .all, now: Date = Date()) -> [CardioWeekTotal] {
        let calendar = Calendar.current
        let thisWeek = weekStart(for: now)
        let matching = sessions.filter { filter.matches($0) }
        return (0..<weeks).reversed().compactMap { (offset: Int) -> CardioWeekTotal? in
            guard let start = calendar.date(byAdding: .day, value: -7 * offset, to: thisWeek),
                  let end = calendar.date(byAdding: .day, value: 7, to: start) else { return nil }
            let inWeek = matching.filter { $0.date >= start && $0.date < end }
            return CardioWeekTotal(
                weekStart: start,
                miles: miles(inWeek),
                sessions: inWeek.count,
                minutes: inWeek.reduce(0) { $0 + $1.duration }
            )
        }
    }

    /// Totals for each day, week or month in the range, oldest first, ending with
    /// the current (partial) period. All starts at the month of the first session.
    static func periodTotals(sessions: [CardioSession], filter: MileageFilter, range: MileageRange, now: Date = Date()) -> [CardioPeriodTotal] {
        let calendar = Calendar.current
        let matching = sessions.filter { filter.matches($0) }

        var starts: [Date] = []
        switch range {
        case .week, .month:
            let today = calendar.startOfDay(for: now)
            let days = range == .week ? 7 : 30
            starts = (0..<days).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        case .sixMonths, .year:
            let thisWeek = weekStart(for: now)
            let weeks = range == .sixMonths ? 26 : 52
            starts = (0..<weeks).reversed().compactMap { calendar.date(byAdding: .day, value: -7 * $0, to: thisWeek) }
        case .all:
            guard let thisMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) else { return [] }
            let firstDate = matching.filter(\.hasDistance).map(\.date).min() ?? thisMonth
            let firstMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: firstDate)) ?? thisMonth
            // At least six months so a new log still reads as a chart
            let earliest = min(firstMonth, calendar.date(byAdding: .month, value: -5, to: thisMonth) ?? thisMonth)
            var month = earliest
            while month <= thisMonth, starts.count < 240 {
                starts.append(month)
                guard let next = calendar.date(byAdding: .month, value: 1, to: month) else { break }
                month = next
            }
        }

        return starts.compactMap { start -> CardioPeriodTotal? in
            guard let end = calendar.date(byAdding: range.bucket == .weekOfYear ? .day : range.bucket,
                                          value: range.bucket == .weekOfYear ? 7 : 1, to: start) else { return nil }
            let inPeriod = matching.filter { $0.date >= start && $0.date < end }
            return CardioPeriodTotal(start: start, miles: miles(inPeriod), sessions: inPeriod.count)
        }
    }

    /// Rolling 4-week average (miles) for each finished week among the last `weeks`
    /// weeks, oldest first. The current week is left out so a half-done week
    /// doesn't drag the line down.
    static func rollingFourWeekAverage(sessions: [CardioSession], filter: MileageFilter, weeks: Int, now: Date = Date()) -> [(weekStart: Date, miles: Double)] {
        let totals = weeklyTotals(sessions: sessions, weeks: weeks + 3, filter: filter, now: now)
        guard totals.count >= 5 else { return [] }
        return (3..<(totals.count - 1)).map { i in
            let window = totals[(i - 3)...i]
            return (totals[i].weekStart, window.reduce(0) { $0 + $1.miles } / 4)
        }
    }

    /// Average miles over the last `count` finished weeks (skips the current week).
    static func averageOfFinishedWeeks(_ totals: [CardioWeekTotal], count: Int = 4) -> Double? {
        let finished = totals.dropLast().suffix(count)
        guard !finished.isEmpty, finished.contains(where: { $0.miles > 0 }) else { return nil }
        return finished.reduce(0) { $0 + $1.miles } / Double(finished.count)
    }

    /// Per-activity miles this week and over the last four weeks (this week included).
    static func splits(sessions: [CardioSession], now: Date = Date()) -> [ModalitySplit] {
        let calendar = Calendar.current
        let thisWeek = weekStart(for: now)
        let fourWeeksStart = calendar.date(byAdding: .day, value: -21, to: thisWeek) ?? thisWeek
        let recent = sessions.filter { $0.date >= fourWeeksStart }
        return modalitiesWithDistance(recent).map { (m: CardioModality) -> ModalitySplit in
            let ofType = recent.filter { $0.modality == m }
            return ModalitySplit(
                modality: m,
                thisWeekMiles: miles(ofType.filter { $0.date >= thisWeek }),
                fourWeekMiles: miles(ofType),
                fourWeekSessions: ofType.filter(\.hasDistance).count
            )
        }
    }

    /// Biggest week ever for the filter.
    static func bestWeek(sessions: [CardioSession], filter: MileageFilter) -> CardioWeekTotal? {
        var byWeek: [Date: [CardioSession]] = [:]
        for s in sessions where filter.matches(s) && s.hasDistance {
            byWeek[weekStart(for: s.date), default: []].append(s)
        }
        return byWeek
            .map { CardioWeekTotal(weekStart: $0.key, miles: miles($0.value), sessions: $0.value.count, minutes: $0.value.reduce(0) { $0 + $1.duration }) }
            .max { $0.miles < $1.miles }
    }

    /// The last session of the same activity before this one.
    static func previous(of session: CardioSession, in sessions: [CardioSession]) -> CardioSession? {
        let m = session.modality
        return sessions
            .filter { $0.id != session.id && $0.modality == m && $0.date < session.date }
            .max { $0.date < $1.date }
    }
}

// MARK: - Records

struct CardioRecords {
    var longest: CardioSession?
    var longestTime: CardioSession?
    var fastest: CardioSession?
    var bestWeek: CardioWeekTotal?
    var totalMiles: Double = 0
    var totalSessions: Int = 0

    init(sessions: [CardioSession], modality: CardioModality) {
        let ofType = sessions.filter { $0.modality == modality }
        totalSessions = ofType.count
        totalMiles = CardioMileage.miles(ofType)
        longest = ofType.filter(\.hasDistance).max { $0.miles < $1.miles }
        longestTime = ofType.max { $0.totalSeconds < $1.totalSeconds }
        let eligible = ofType.filter { $0.miles >= modality.minimumRecordDistance }
        if modality.usesPace {
            fastest = eligible.filter { $0.paceMinPerMile != nil }.min { ($0.paceMinPerMile ?? .infinity) < ($1.paceMinPerMile ?? .infinity) }
        } else {
            fastest = eligible.filter { $0.speedMph != nil }.max { ($0.speedMph ?? 0) < ($1.speedMph ?? 0) }
        }
        bestWeek = CardioMileage.bestWeek(sessions: sessions, filter: .modality(modality))
    }

    /// IDs of sessions holding a record, for "BEST" tags.
    var recordIDs: Set<UUID> {
        Set([longest?.id, fastest?.id].compactMap { $0 })
    }
}

// MARK: - Backfill

/// Gives older sessions an activity, exact duration, and distance.
/// Health imports look up their workout by UUID; the rest are inferred from the
/// session type. Only touches sessions that still need it, so it's cheap to re-run.
enum CardioMileageBackfill {
    @MainActor
    static func run(modelContext: ModelContext) async {
        let descriptor = FetchDescriptor<CardioSession>()
        guard let sessions = try? modelContext.fetch(descriptor) else { return }

        let needsHealth = sessions.filter {
            $0.healthKitWorkoutID != nil && ($0.activityRaw.isEmpty || $0.elapsedSeconds == 0)
        }
        var workoutsByID: [String: HKWorkout] = [:]
        if !needsHealth.isEmpty {
            let uuids = needsHealth.compactMap { $0.healthKitWorkoutID.flatMap(UUID.init(uuidString:)) }
            let workouts = await HealthKitManager.shared.fetchWorkouts(uuids: uuids)
            for w in workouts { workoutsByID[w.uuid.uuidString] = w }
        }

        var changed = 0
        for session in sessions {
            if let id = session.healthKitWorkoutID, let workout = workoutsByID[id] {
                if session.activityRaw.isEmpty {
                    session.activityRaw = CardioModality.from(hkType: workout.workoutActivityType).rawValue
                    changed += 1
                }
                if session.elapsedSeconds == 0 {
                    session.elapsedSeconds = workout.duration
                    changed += 1
                }
                if session.distance == nil, let d = workout.totalDistance?.doubleValue(for: .mile()), d > 0 {
                    session.distance = d
                    changed += 1
                }
            } else if session.activityRaw.isEmpty {
                session.activityRaw = CardioModality.inferred(fromSessionType: session.sessionType).rawValue
                changed += 1
            }
        }

        guard changed > 0 else { return }
        do {
            try modelContext.save()
            print("✅ Cardio mileage backfill: \(changed) fields updated")
        } catch {
            print("❌ Cardio mileage backfill failed: \(error)")
        }
    }
}

extension HealthKitManager {
    /// Workouts by HealthKit UUID (missing or deleted ones are simply absent).
    func fetchWorkouts(uuids: [UUID]) async -> [HKWorkout] {
        guard !uuids.isEmpty else { return [] }
        let predicate = HKQuery.predicateForObjects(with: Set(uuids))
        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: HKObjectType.workoutType(),
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, results, error in
                if let error { print("❌ Workout lookup failed: \(error.localizedDescription)") }
                continuation.resume(returning: (results as? [HKWorkout]) ?? [])
            }
            healthStore.execute(query)
        }
    }
}
