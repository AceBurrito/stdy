// WatchBridge.swift
// Haven (main app target ONLY)
//
// The iPhone side of the Apple Watch app. The phone owns the workout:
// - Whatever the Live Activity shows, the watch shows. Every Live Activity
//   change is pushed to the watch as a WatchWorkoutSnapshot.
// - Buttons on the watch arrive here as WatchCommands and run through the same
//   App Intents as the lock screen buttons, so the workout log, the lock screen
//   and the watch all stay on one set of numbers.
//
// WatchConnectivity wakes the app in the background when the watch sends a
// command, so the watch works with the phone locked in a pocket.

import ActivityKit
import Foundation
import WatchConnectivity

@MainActor
final class WatchBridge: NSObject {

    static let shared = WatchBridge()

    /// Set from the user's profile so the watch shows kg or lbs to match.
    var usesMetric = false

    private var session: WCSession? { WCSession.isSupported() ? WCSession.default : nil }
    private var lastSent: WatchWorkoutSnapshot??
    private var observing = false

    private override init() { super.init() }

    /// Call once at launch.
    func activate() {
        guard let session else { return }
        session.delegate = self
        session.activate()
        observeLiveActivities()
    }

    // MARK: - Phone → watch

    /// Sends the given Live Activity state, or "no workout" for nil.
    func push(_ state: WorkoutActivityAttributes.ContentState?) {
        send(state.map(snapshot(from:)))
    }

    /// Sends whatever the Live Activity shows right now.
    func pushCurrent() {
        send(currentSnapshot())
    }

    /// Ask the watch to save (end) or throw away its Apple Health workout.
    func sendSessionAction(_ action: WatchSessionAction) {
        guard let session, session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        let message: [String: Any] = [WatchMessage.sessionKey: action.rawValue]
        if session.isReachable {
            let fallback: @Sendable (Error) -> Void = { _ in
                // Not reachable after all: queue it so it arrives when the watch wakes
                WCSession.default.transferUserInfo([WatchMessage.sessionKey: action.rawValue])
            }
            session.sendMessage(message, replyHandler: nil, errorHandler: fallback)
        } else {
            session.transferUserInfo(message)
        }
    }

    private func send(_ snapshot: WatchWorkoutSnapshot?) {
        guard let session, session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        if let lastSent, lastSent == snapshot { return }
        lastSent = .some(snapshot)

        let payload = WatchMessage.payload(for: snapshot)
        // Latest state, delivered whenever the watch app next runs
        try? session.updateApplicationContext(payload)
        // And right away if it's running now
        if session.isReachable {
            session.sendMessage(payload, replyHandler: nil, errorHandler: nil)
        }
    }

    // MARK: - Snapshots

    private var liveActivity: Activity<WorkoutActivityAttributes>? {
        Activity<WorkoutActivityAttributes>.activities.first { activity in
            switch activity.activityState {
            case .active, .stale: return true
            default: return false
            }
        }
    }

    private func currentSnapshot() -> WatchWorkoutSnapshot? {
        guard let state = liveActivity?.content.state else { return nil }
        return snapshot(from: state)
    }

    private func snapshot(from state: WorkoutActivityAttributes.ContentState) -> WatchWorkoutSnapshot {
        WatchWorkoutSnapshot(
            workoutName: state.workoutName,
            exerciseName: state.exerciseName,
            currentSet: state.currentSet,
            totalSets: state.totalSets,
            weight: state.nextWeight,
            amount: state.nextReps,
            amountSuffix: state.amountSuffix,
            isBodyweight: state.isBodyweight,
            restEnd: state.isResting ? state.restTimerEnd : nil,
            holdStart: state.setTimerStart,
            holdEnd: state.setTimerEnd,
            completedExercises: state.completedExercises,
            totalExercises: state.totalExercises,
            isComplete: state.isWorkoutComplete,
            workoutStart: state.workoutStartTime,
            usesMetric: usesMetric,
            weightStep: SharedWorkoutStore.load()?.currentExercise?.weightIncrement
        )
    }

    /// Lock screen buttons update the Live Activity directly. Follow those
    /// updates so the watch moves too.
    private func observeLiveActivities() {
        guard !observing else { return }
        observing = true

        for activity in Activity<WorkoutActivityAttributes>.activities {
            follow(activity)
        }
        Task {
            for await activity in Activity<WorkoutActivityAttributes>.activityUpdates {
                follow(activity)
            }
        }
    }

    private func follow(_ activity: Activity<WorkoutActivityAttributes>) {
        Task {
            for await content in activity.contentUpdates {
                push(content.state)
            }
        }
    }

    // MARK: - Watch → phone

    /// Stop on the watch works like Stop in the app: log the seconds actually
    /// held. Stopped during the get-ready lead-in, nothing was held: just cancel.
    private func stopHoldAndLog() async {
        guard let state = liveActivity?.content.state,
              let holdStart = state.setTimerStart,
              let holdEnd = state.setTimerEnd else { return }
        let target = Int(holdEnd.timeIntervalSince(holdStart).rounded())
        let held = min(Int(Date().timeIntervalSince(holdStart)), target)
        guard held >= 1 else {
            _ = try? await CancelTimedSetIntent().perform()
            return
        }
        // Write the seconds held into the set, then log it the lock screen's way
        if var shared = SharedWorkoutStore.load(),
           shared.exercises.indices.contains(shared.currentExerciseIndex) {
            let exIndex = shared.currentExerciseIndex
            let setIndex = shared.exercises[exIndex].nextSetIndex
            if setIndex < shared.exercises[exIndex].sets.count {
                shared.exercises[exIndex].sets[setIndex].reps = held
                SharedWorkoutStore.save(shared)
            }
        }
        _ = try? await LogSetIntent().perform()
    }
    
    private func handle(_ command: WatchCommand) async {
        print("⌚️ Watch command: \(command.rawValue)")
        switch command {
        case .sync:
            break
        case .logSet:
            _ = try? await LogSetIntent().perform()
        case .skipRest:
            _ = try? await SkipRestIntent().perform()
        case .addWeight:
            _ = try? await AddWeightIntent().perform()
        case .subtractWeight:
            _ = try? await SubtractWeightIntent().perform()
        case .addAmount:
            _ = try? await AddRepIntent().perform()
        case .subtractAmount:
            _ = try? await SubtractRepIntent().perform()
        case .startHold:
            _ = try? await StartTimedSetIntent().perform()
        case .cancelHold:
            _ = try? await CancelTimedSetIntent().perform()
        case .stopHold:
            await stopHoldAndLog()
        case .finishHold:
            // The open workout log logs a hold itself at zero, which clears the
            // countdown. Only log here if the countdown is still showing,
            // so the set is never logged twice.
            if let end = liveActivity?.content.state.setTimerEnd, end <= Date().addingTimeInterval(1) {
                _ = try? await LogSetIntent().perform()
            }
        }
        // The workout log reacts to the intents a moment later; let it settle
        try? await Task.sleep(for: .milliseconds(250))
        lastSent = nil   // always answer a command, even if nothing changed
        pushCurrent()
    }
}

// MARK: - WCSessionDelegate

extension WatchBridge: WCSessionDelegate {

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor in
            self.lastSent = nil
            self.pushCurrent()
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        // Switched to another watch: reconnect to the new one
        WCSession.default.activate()
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.lastSent = nil
            self.pushCurrent()
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.isReachable else { return }
        Task { @MainActor in
            self.lastSent = nil
            self.pushCurrent()
        }
    }

    /// Commands queued while the phone wasn't reachable.
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let raw = userInfo[WatchMessage.commandKey] as? String,
              let command = WatchCommand(rawValue: raw) else { return }
        Task { @MainActor in
            await self.handle(command)
        }
    }
    
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let raw = message[WatchMessage.commandKey] as? String,
              let command = WatchCommand(rawValue: raw) else { return }
        Task { @MainActor in
            await self.handle(command)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        guard let raw = message[WatchMessage.commandKey] as? String,
              let command = WatchCommand(rawValue: raw) else {
            replyHandler([:])
            return
        }
        nonisolated(unsafe) let reply = replyHandler
        Task { @MainActor in
            await self.handle(command)
            reply(WatchMessage.payload(for: self.currentSnapshot()))
        }
    }
}
