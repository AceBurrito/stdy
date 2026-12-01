// WorkoutSessionManager.swift
// Haven (main app target ONLY)
//
// FEAT-002: the Apple Watch side of a workout. HKWorkoutSession only exists on
// watchOS, so the phone doesn't run one. It asks the watch app to:
// - start: launches the watch app straight into the workout (heart rate,
//   calories, and the app stays on screen with the wrist down)
// - end: save the workout to Apple Health as Strength Training
// - discard: throw it away
// All three do nothing if there's no watch or the watch app isn't installed.

import Foundation
import Combine
import HealthKit
import WatchConnectivity

class WorkoutSessionManager: ObservableObject {
    static let shared = WorkoutSessionManager()

    @Published var isSessionActive = false

    private let healthStore = HKHealthStore()

    func startWorkoutSession() async {
        guard HKHealthStore.isHealthDataAvailable(),
              WCSession.isSupported(),
              WCSession.default.isPaired,
              WCSession.default.isWatchAppInstalled else { return }

        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .traditionalStrengthTraining
        configuration.locationType = .indoor

        let started: Bool = await withCheckedContinuation { continuation in
            healthStore.startWatchApp(with: configuration) { @Sendable success, error in
                if let error {
                    print("⚠️ Couldn't start the watch workout: \(error.localizedDescription)")
                }
                continuation.resume(returning: success)
            }
        }
        await MainActor.run { isSessionActive = started }
    }

    func endWorkoutSession() async {
        await MainActor.run {
            WatchBridge.shared.sendSessionAction(.end)
            isSessionActive = false
        }
    }

    func discardWorkoutSession() {
        Task { @MainActor in
            WatchBridge.shared.sendSessionAction(.discard)
            isSessionActive = false
        }
    }
}
