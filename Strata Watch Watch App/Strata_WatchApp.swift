// Strata_WatchApp.swift
// Strata Watch Watch App
//
// A remote for the workout running on the iPhone: log the current set,
// adjust weight and reps, see and skip rest, and count down timed sets.

import HealthKit
import SwiftUI
import WatchKit

@main
struct Strata_Watch_Watch_AppApp: App {

    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

final class WatchAppDelegate: NSObject, WKApplicationDelegate {

    func applicationDidFinishLaunching() {
        WatchConnector.shared.activate()
    }

    /// The iPhone started a workout and launched this app for it.
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        WorkoutSessionController.shared.start(with: workoutConfiguration)
    }
}
