// SetMeasurement.swift
// Steady — what a set records besides load: reps, seconds held, or distance.
//
// Load is separate (ExerciseDefinition.isBodyweight), so the combinations are:
//   weight × reps       Bench Press
//   bodyweight × reps   Pull-Ups
//   bodyweight × time   Plank, Dead Hang
//   weight × time       Farmer's Carry (default), Plate Pinch Hold
//   weight × distance   Sled Push, Farmer's Carry (switched)
//
// Storage on WorkoutSet: `reps` only ever holds reps. Timed sets store
// `durationSeconds`, distance sets store `distanceMeters`, and both keep reps = 0.
// That keeps e1RM and tonnage (weight × reps) limited to rep sets automatically.

import Foundation
import SwiftData

// MARK: - Measurement Type

enum MeasurementType: String, CaseIterable, Codable, Identifiable {
    case reps
    case time
    case distance

    var id: String { rawValue }

    var title: String {
        switch self {
        case .reps: return "Reps"
        case .time: return "Time"
        case .distance: return "Distance"
        }
    }

    var icon: String {
        switch self {
        case .reps: return "number"
        case .time: return "timer"
        case .distance: return "arrow.left.and.right"
        }
    }

    /// Stepper step for the amount field, in display units.
    var amountStep: Int {
        switch self {
        case .reps: return 1
        case .time: return 5
        case .distance: return 5
        }
    }
}

// MARK: - Formatting

enum SetFormat {
    /// "45s" under a minute, "1:30" from a minute up.
    static func duration(_ seconds: Int) -> String {
        guard seconds >= 60 else { return "\(max(seconds, 0))s" }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// The amount part of a set in display units: "10", "45s", "40 yd".
    static func amount(_ value: Int, measurement: MeasurementType, unitFormatter: UnitFormatter) -> String {
        switch measurement {
        case .reps: return "\(value)"
        case .time: return duration(value)
        case .distance: return "\(value) \(unitFormatter.shortDistanceUnit)"
        }
    }
}

// MARK: - Short Distance (stored as meters)

extension UnitFormatter {
    /// Carry and sled distances: yards for imperial, meters for metric.
    var shortDistanceUnit: String { system == .imperial ? "yd" : "m" }

    /// Meters → whole yards or meters for display and editing.
    func shortDistanceValue(meters: Double) -> Int {
        switch system {
        case .imperial: return Int((meters / 0.9144).rounded())
        case .metric: return Int(meters.rounded())
        }
    }

    /// Whole yards or meters → meters for storage.
    func metersFromShortDistance(_ value: Int) -> Double {
        switch system {
        case .imperial: return Double(value) * 0.9144
        case .metric: return Double(value)
        }
    }

    func displayShortDistance(meters: Double) -> String {
        "\(shortDistanceValue(meters: meters)) \(shortDistanceUnit)"
    }
}

// MARK: - WorkoutSet Helpers

extension WorkoutSet {
    var measurement: MeasurementType {
        get { MeasurementType(rawValue: measurementRaw) ?? .reps }
        set { measurementRaw = newValue.rawValue }
    }

    var hasLoad: Bool { !isBodyweight && (weight ?? 0) > 0 }

    /// A set that recorded any work, whatever it measures.
    var isWorkingSet: Bool {
        switch measurement {
        case .reps: return reps > 0
        case .time: return durationSeconds > 0
        case .distance: return distanceMeters > 0
        }
    }

    /// The set's amount in display units: reps, seconds, or yards/meters.
    func amount(unitFormatter: UnitFormatter) -> Int {
        switch measurement {
        case .reps: return reps
        case .time: return durationSeconds
        case .distance: return unitFormatter.shortDistanceValue(meters: distanceMeters)
        }
    }

    /// "185×8", "BW×12", "45s", "70×45s", "40 yd", "90×20 yd".
    /// Weight is shown in the display unit.
    func summary(unitFormatter: UnitFormatter, separator: String = "×") -> String {
        let amountText = SetFormat.amount(amount(unitFormatter: unitFormatter), measurement: measurement, unitFormatter: unitFormatter)
        let weightText = hasLoad ? "\(Int(unitFormatter.fromLbs(weight ?? 0).rounded()))" : nil
        switch measurement {
        case .reps:
            return "\(weightText ?? "BW")\(separator)\(amountText)"
        case .time, .distance:
            guard let weightText else { return amountText }
            return "\(weightText)\(separator)\(amountText)"
        }
    }
}

extension Exercise {
    /// The measurement this exercise was logged with (its first set's).
    var loggedMeasurement: MeasurementType {
        sets.sorted { $0.setNumber < $1.setNumber }.first?.measurement ?? .reps
    }
}

// MARK: - Exercise Lookup

extension ExerciseLibrary {
    /// Default measurement for an exercise name (library, then reps).
    static func measurement(forName name: String) -> MeasurementType {
        find(name: name)?.measurement ?? .reps
    }

    /// A planned target with its unit when it's a plain number: "10", "30s", "40 yd".
    static func targetText(_ target: String, forName name: String, unitFormatter: UnitFormatter) -> String {
        guard Int(target.trimmingCharacters(in: .whitespaces)) != nil else { return target }
        return target + targetSuffix(forName: name, unitFormatter: unitFormatter)
    }

    /// Suffix for a planned target: "s" for timed work, "" otherwise.
    /// Plan targets for distance work are written in the user's distance unit.
    static func targetSuffix(forName name: String, unitFormatter: UnitFormatter) -> String {
        switch measurement(forName: name) {
        case .reps: return ""
        case .time: return "s"
        case .distance: return " \(unitFormatter.shortDistanceUnit)"
        }
    }
}

// MARK: - Migration

/// Before measurement types, timed sets stored their seconds in `reps`.
/// Moves those into `durationSeconds` and stamps every legacy set with its type.
/// Runs once; cheap to re-run because it only touches sets with no type yet.
enum SetMeasurementMigration {
    private static let doneKey = "steady_set_measurement_migration_v1"

    static func run(modelContext: ModelContext) {
        guard !UserDefaults.standard.bool(forKey: doneKey) else { return }

        let descriptor = FetchDescriptor<WorkoutSet>(predicate: #Predicate { $0.measurementRaw == "" })
        guard let sets = try? modelContext.fetch(descriptor) else { return }

        let customs = (try? modelContext.fetch(FetchDescriptor<CustomExercise>())) ?? []
        let timedCustomNames = Set(customs.filter { $0.isTimed }.map { $0.name.lowercased() })

        var moved = 0
        for set in sets {
            let name = set.exercise?.name ?? ""
            if ExerciseLibrary.measurement(forName: name) != .reps || timedCustomNames.contains(name.lowercased()) {
                set.durationSeconds = set.reps
                set.reps = 0
                set.measurement = .time
                moved += 1
            } else {
                set.measurement = .reps
            }
        }

        do {
            try modelContext.save()
            UserDefaults.standard.set(true, forKey: doneKey)
            if !sets.isEmpty { print("✅ Set measurement migration: \(sets.count) sets, \(moved) moved to time") }
        } catch {
            print("❌ Set measurement migration failed: \(error)")
        }
    }

}
