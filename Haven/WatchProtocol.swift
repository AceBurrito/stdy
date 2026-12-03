// WatchProtocol.swift
//
// What the iPhone and the Apple Watch say to each other over WatchConnectivity.
// The phone owns the workout. It sends a snapshot of what to show; the watch
// sends back commands, which the phone runs through the same App Intents as the
// lock screen buttons.
//
// ⚠️ Target Membership: BOTH Haven AND Strata Watch Watch App

import Foundation

/// What the watch shows. Mirrors the Live Activity's state.
/// Weights are in lbs (the app's storage unit); the watch converts for display.
nonisolated struct WatchWorkoutSnapshot: Codable, Equatable, Sendable {
    var workoutName: String
    var exerciseName: String
    /// 1-based set the user is about to do.
    var currentSet: Int
    var totalSets: Int
    var weight: Double?
    /// Reps, or seconds / yards / meters for timed and distance sets.
    var amount: Int
    /// nil = reps. "s" = timed, " yd" / " m" = distance.
    var amountSuffix: String?
    var isBodyweight: Bool
    var restEnd: Date?
    /// Timed set: the hold counts down from holdStart to holdEnd
    /// (holdStart is a few seconds out, to get into position).
    var holdStart: Date?
    var holdEnd: Date?
    var completedExercises: Int
    var totalExercises: Int
    var isComplete: Bool
    var workoutStart: Date?
    var usesMetric: Bool
    /// Weight change per − / + press, in lbs (same as the lock screen).
    var weightStep: Double? = nil
    
    /// Amount change per − / + press: 1 rep, or 5 seconds / yards / meters.
    var amountStep: Int { amountSuffix == nil ? 1 : 5 }

    var isTimedSet: Bool { amountSuffix == "s" }
    var isRepBased: Bool { amountSuffix == nil }

    func isResting(at now: Date = Date()) -> Bool {
        guard let restEnd else { return false }
        return restEnd > now
    }

    func isHolding(at now: Date = Date()) -> Bool {
        guard let holdEnd else { return false }
        return holdEnd > now
    }
}

/// Watch → phone.
nonisolated enum WatchCommand: String, Sendable {
    case sync              // just send me the current state
    case logSet
    case skipRest
    case addWeight
    case subtractWeight
    case addAmount         // +1 rep, or +5 s / +5 yd
    case subtractAmount
    case startHold         // start the countdown for a timed set
    case cancelHold        // stop without logging (during the get-ready lead-in)
    case stopHold          // stop now and log the seconds held, like the phone's Stop
    case finishHold        // countdown hit zero on the watch: log it if the phone hasn't
}

/// Phone → watch: start, save or throw away the Apple Health workout on the watch.
nonisolated enum WatchSessionAction: String, Sendable {
    case end
    case discard
}

/// Dictionary keys and coding. WatchConnectivity only carries property-list
/// values, so the snapshot travels as JSON data.
nonisolated enum WatchMessage {
    static let snapshotKey = "snapshot"
    static let activeKey = "active"
    static let commandKey = "command"
    static let sessionKey = "session"
    /// Makes every application context unique, so a re-send is never dropped as a duplicate.
    static let sentAtKey = "sentAt"

    static func payload(for snapshot: WatchWorkoutSnapshot?) -> [String: Any] {
        var dict: [String: Any] = [
            activeKey: snapshot != nil,
            sentAtKey: Date().timeIntervalSince1970
        ]
        if let snapshot, let data = try? JSONEncoder().encode(snapshot) {
            dict[snapshotKey] = data
        }
        return dict
    }

    /// nil = this message isn't a snapshot. .some(nil) = no workout running.
    static func snapshot(from dict: [String: Any]) -> WatchWorkoutSnapshot?? {
        guard let active = dict[activeKey] as? Bool else { return nil }
        guard active,
              let data = dict[snapshotKey] as? Data,
              let snapshot = try? JSONDecoder().decode(WatchWorkoutSnapshot.self, from: data) else {
            return .some(nil)
        }
        return .some(snapshot)
    }
}
