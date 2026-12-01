// WorkoutLiveActivityManager.swift
// atlas (main app target ONLY)
//
// Controls the Live Activity lifecycle from WorkoutLogView.
// BUG-015 FIX: Ends ALL active workout activities (not just the tracked reference),
// preventing orphaned Live Activities on force-quit, crash, or missed end calls.
//
// Lock screen fix: starting a workout used to end every activity in a Task that
// ran AFTER the new one was requested, so the new Live Activity was killed the
// moment it appeared. Starting now ends only the activities that existed before.

import ActivityKit
import Foundation

@MainActor
final class WorkoutLiveActivityManager {
    
    static let shared = WorkoutLiveActivityManager()
    
    private var currentActivity: Activity<WorkoutActivityAttributes>?
    
    private init() {}
    
    /// The activity to update: the one we started, or one the system still shows
    /// from before the app was relaunched (draft restore, lock screen intent launch).
    private var liveActivity: Activity<WorkoutActivityAttributes>? {
        if let activity = currentActivity, Self.isShowing(activity) {
            return activity
        }
        let adopted = Activity<WorkoutActivityAttributes>.activities.first { Self.isShowing($0) }
        currentActivity = adopted
        return adopted
    }
    
    /// Active, or past its stale date but still on the lock screen (still updatable).
    private static func isShowing(_ activity: Activity<WorkoutActivityAttributes>) -> Bool {
        switch activity.activityState {
        case .active, .stale: return true
        default: return false
        }
    }
    
    // MARK: - Start
    
    func startActivity(
        workoutName: String,
        exerciseName: String,
        totalSets: Int,
        totalExercises: Int,
        nextWeight: Double?,
        nextReps: Int,
        isBodyweight: Bool,
        amountSuffix: String? = nil
    ) {
        let now = Date()
        let initialState = WorkoutActivityAttributes.ContentState(
            exerciseName: exerciseName,
            currentSet: 1,
            totalSets: totalSets,
            nextWeight: nextWeight,
            nextReps: nextReps,
            isBodyweight: isBodyweight,
            restTimerEnd: nil,
            isResting: false,
            workoutName: workoutName,
            totalExercises: totalExercises,
            completedExercises: 0,
            workoutStartTime: now,
            amountSuffix: amountSuffix
        )
        request(state: initialState, workoutStartTime: now, staleDate: nil)
        WatchBridge.shared.push(initialState)
    }
    
    /// Ends whatever was showing before, then requests a fresh activity.
    private func request(
        state: WorkoutActivityAttributes.ContentState,
        workoutStartTime: Date,
        staleDate: Date?
    ) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            print("⚠️ Live Activities not enabled")
            return
        }
        
        // Snapshot the old activities BEFORE requesting, so the new one is never in the kill list
        let previous = Activity<WorkoutActivityAttributes>.activities
        currentActivity = nil
        end(previous)
        
        let attributes = WorkoutActivityAttributes(workoutStartTime: workoutStartTime)
        let content = ActivityContent(state: state, staleDate: staleDate)
        
        do {
            currentActivity = try Activity.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
            print("✅ Live Activity started")
        } catch {
            print("❌ Failed to start Live Activity: \(error)")
        }
    }
    
    /// Updates the running activity, or starts one if none is showing
    /// (for example after the app was relaunched and the draft restored).
    private func apply(_ state: WorkoutActivityAttributes.ContentState, staleDate: Date?) {
        // The watch shows whatever the lock screen shows
        WatchBridge.shared.push(state)
        let content = ActivityContent(state: state, staleDate: staleDate)
        guard let activity = liveActivity else {
            request(state: state, workoutStartTime: state.workoutStartTime ?? Date(), staleDate: staleDate)
            return
        }
        Task {
            await activity.update(content)
        }
    }
    
    // MARK: - Update (set completed)
    
    func updateSetCompleted(
        exerciseName: String,
        currentSet: Int,
        totalSets: Int,
        nextWeight: Double?,
        nextReps: Int,
        isBodyweight: Bool,
        amountSuffix: String? = nil,
        restEndDate: Date?,
        workoutName: String,
        totalExercises: Int,
        completedExercises: Int,
        workoutStartTime: Date?
    ) {
        let updatedState = WorkoutActivityAttributes.ContentState(
            exerciseName: exerciseName,
            currentSet: min(currentSet, totalSets),
            totalSets: totalSets,
            nextWeight: nextWeight,
            nextReps: nextReps,
            isBodyweight: isBodyweight,
            restTimerEnd: restEndDate,
            isResting: restEndDate != nil,
            workoutName: workoutName,
            totalExercises: totalExercises,
            completedExercises: completedExercises,
            workoutStartTime: workoutStartTime,
            amountSuffix: amountSuffix
        )
        
        // Stale at the end of rest, so the lock screen redraws from the
        // countdown back to the Log button without the app having to run.
        apply(updatedState, staleDate: restEndDate)
        print("✅ Live Activity updated: \(exerciseName) set \(currentSet)")
    }
    
    // MARK: - Update (rest dismissed)
    
    func updateRestDismissed(
        exerciseName: String,
        nextSet: Int,
        totalSets: Int,
        nextWeight: Double?,
        nextReps: Int,
        isBodyweight: Bool,
        amountSuffix: String? = nil,
        workoutName: String,
        totalExercises: Int,
        completedExercises: Int,
        workoutStartTime: Date?
    ) {
        let updatedState = WorkoutActivityAttributes.ContentState(
            exerciseName: exerciseName,
            currentSet: min(nextSet, totalSets),
            totalSets: totalSets,
            nextWeight: nextWeight,
            nextReps: nextReps,
            isBodyweight: isBodyweight,
            restTimerEnd: nil,
            isResting: false,
            workoutName: workoutName,
            totalExercises: totalExercises,
            completedExercises: completedExercises,
            workoutStartTime: workoutStartTime,
            amountSuffix: amountSuffix
        )
        
        apply(updatedState, staleDate: nil)
        print("✅ Live Activity: rest cleared")
    }
    
    /// Rest was extended in the app (+30s): move the lock screen countdown too.
    func updateRestEnd(_ end: Date) {
        guard let activity = liveActivity else { return }
        var state = activity.content.state
        state.restTimerEnd = end
        state.isResting = true
        apply(state, staleDate: end)
    }
    
    // MARK: - Timed set countdown (planks, holds)
    
    /// Shows the hold countdown on the lock screen. The state passed in is the
    /// set about to be held; the countdown runs from holdStart to holdEnd.
    func startSetCountdown(
        exerciseName: String,
        currentSet: Int,
        totalSets: Int,
        nextWeight: Double?,
        targetSeconds: Int,
        isBodyweight: Bool,
        workoutName: String,
        totalExercises: Int,
        completedExercises: Int,
        workoutStartTime: Date?,
        holdStart: Date,
        holdEnd: Date
    ) {
        var state = WorkoutActivityAttributes.ContentState(
            exerciseName: exerciseName,
            currentSet: min(currentSet, totalSets),
            totalSets: totalSets,
            nextWeight: nextWeight,
            nextReps: targetSeconds,
            isBodyweight: isBodyweight,
            restTimerEnd: nil,
            isResting: false,
            workoutName: workoutName,
            totalExercises: totalExercises,
            completedExercises: completedExercises,
            workoutStartTime: workoutStartTime,
            amountSuffix: "s"
        )
        state.setTimerStart = holdStart
        state.setTimerEnd = holdEnd
        apply(state, staleDate: holdEnd)
    }
    
    /// Clears the hold countdown (cancelled before it finished).
    func clearSetCountdown() {
        guard let activity = liveActivity else { return }
        var state = activity.content.state
        guard state.setTimerEnd != nil else { return }
        state.setTimerStart = nil
        state.setTimerEnd = nil
        apply(state, staleDate: nil)
    }
    
    // MARK: - End (Single tracked activity)
    
    /// Ends the currently tracked activity AND iterates over all active workout activities
    /// to catch any orphans from crashes, force-quits, or missed end calls.
    func endActivity() {
        endAllActivities()
        WatchBridge.shared.push(nil)
    }
    
    // MARK: - End ALL Activities (BUG-015 Fix)
    
    /// Iterates over ALL active workout Live Activities and ends them immediately.
    /// This catches orphaned activities that lost their reference (crash, force-quit, etc).
    /// Calling this on an already-ended activity is safe — it no-ops.
    private func endAllActivities() {
        var all = Activity<WorkoutActivityAttributes>.activities
        if let tracked = currentActivity, !all.contains(where: { $0.id == tracked.id }) {
            all.append(tracked)
        }
        currentActivity = nil
        end(all)
    }
    
    /// Ends exactly the activities passed in. The list is captured by the caller
    /// so a Live Activity requested right after this call is never swept up.
    private func end(_ activities: [Activity<WorkoutActivityAttributes>]) {
        guard !activities.isEmpty else { return }
        Task {
            for activity in activities {
                let finalState = activity.content.state
                let content = ActivityContent(state: finalState, staleDate: Date())
                await activity.end(content, dismissalPolicy: .immediate)
            }
            print("✅ Live Activity ended (\(activities.count) cleared)")
        }
    }
    
    // MARK: - Stale Activity Cleanup (call on app launch / foreground)
    
    /// Kills any Live Activities that have been running for more than 4 hours.
    /// Call this from scenePhase == .active or .task on the root view.
    /// Catches edge cases: app crash during workout, force-quit, or iOS killing the app.
    func cleanupStaleActivities() {
        Task {
            let staleThreshold: TimeInterval = 4 * 60 * 60  // 4 hours
            var cleanedCount = 0
            
            for activity in Activity<WorkoutActivityAttributes>.activities {
                let startTime = activity.attributes.workoutStartTime
                if Date().timeIntervalSince(startTime) > staleThreshold {
                    let finalState = activity.content.state
                    let content = ActivityContent(state: finalState, staleDate: Date())
                    await activity.end(content, dismissalPolicy: .immediate)
                    cleanedCount += 1
                    print("🧹 Killed stale Live Activity running since \(startTime.formatted(date: .abbreviated, time: .shortened))")
                }
            }
            
            if cleanedCount > 0 {
                print("🧹 Cleaned up \(cleanedCount) stale Live Activity(ies)")
            }
        }
    }
    
    // MARK: - Check
    
    var isActive: Bool {
        // Check both our tracked reference AND the system's active activities
        if currentActivity != nil { return true }
        return !Activity<WorkoutActivityAttributes>.activities.isEmpty
    }
}
