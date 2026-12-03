// WorkoutSessionController.swift
// Strata Watch Watch App
//
// FEAT-002: the Apple Health workout on the watch. Running an HKWorkoutSession
// keeps the app on screen with the wrist down and the timers running, and it
// records heart rate and calories. When the workout is finished on the iPhone
// it's saved to Apple Health as Strength Training; when it's discarded there,
// it's thrown away here too.

import Combine
import Foundation
import HealthKit

@MainActor
final class WorkoutSessionController: NSObject, ObservableObject {

    static let shared = WorkoutSessionController()

    @Published private(set) var isRunning = false
    @Published private(set) var heartRate: Int?

    private let healthStore = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var isStarting = false
    /// Don't restart from a late "workout running" message right after ending.
    private var lastEnded: Date?

    private override init() { super.init() }

    // MARK: - Start

    /// The iPhone launched the watch app for a workout.
    func start(with configuration: HKWorkoutConfiguration) {
        Task { await begin(configuration) }
    }

    /// The watch app was opened during a workout without the phone launching it.
    func startIfNeeded() {
        guard !isRunning, !isStarting else { return }
        if let lastEnded, Date().timeIntervalSince(lastEnded) < 60 { return }
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .traditionalStrengthTraining
        configuration.locationType = .indoor
        Task { await begin(configuration) }
    }

    private func begin(_ configuration: HKWorkoutConfiguration) async {
        guard HKHealthStore.isHealthDataAvailable(), session == nil, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }

        await requestAuthorization()

        do {
            let session = try HKWorkoutSession(healthStore: healthStore, configuration: configuration)
            let builder = session.associatedWorkoutBuilder()
            builder.dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: configuration)
            session.delegate = self
            builder.delegate = self
            self.session = session
            self.builder = builder

            let start = Date()
            session.startActivity(with: start)
            try await builder.beginCollection(at: start)
            isRunning = true
        } catch {
            print("⚠️ Couldn't start the workout session: \(error.localizedDescription)")
            reset()
        }
    }

    private func requestAuthorization() async {
        var read: Set<HKObjectType> = [HKObjectType.workoutType()]
        if let heartRate = HKQuantityType.quantityType(forIdentifier: .heartRate) { read.insert(heartRate) }
        if let energy = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned) { read.insert(energy) }
        var share: Set<HKSampleType> = [HKObjectType.workoutType()]
        if let energy = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned) { share.insert(energy) }
        try? await healthStore.requestAuthorization(toShare: share, read: read)
    }

    // MARK: - End

    /// Save to Apple Health.
    func end() {
        guard let session, let builder else { return }
        lastEnded = Date()
        session.end()
        Task {
            do {
                try await builder.endCollection(at: Date())
                _ = try await builder.finishWorkout()
            } catch {
                print("⚠️ Couldn't save the workout: \(error.localizedDescription)")
            }
            reset()
        }
    }

    /// Throw it away.
    func discard() {
        guard let session, let builder else { return }
        lastEnded = Date()
        session.end()
        builder.discardWorkout()
        reset()
    }

    private func reset() {
        session = nil
        builder = nil
        isRunning = false
        heartRate = nil
    }

    fileprivate func updateHeartRate(_ bpm: Double?) {
        heartRate = bpm.map { Int($0.rounded()) }
    }
}

// MARK: - Delegates

extension WorkoutSessionController: HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState, from fromState: HKWorkoutSessionState, date: Date) {}

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        print("⚠️ Workout session failed: \(error.localizedDescription)")
    }

    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        guard let heartRateType = HKQuantityType.quantityType(forIdentifier: .heartRate),
              collectedTypes.contains(heartRateType) else { return }
        let bpm = workoutBuilder.statistics(for: heartRateType)?
            .mostRecentQuantity()?
            .doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
        Task { @MainActor in
            WorkoutSessionController.shared.updateHeartRate(bpm)
        }
    }
}
