// WatchConnector.swift
// Strata Watch Watch App
//
// The watch side of WatchConnectivity. Holds the latest snapshot from the
// iPhone, sends button presses back as commands, and buzzes the wrist when a
// rest or a timed hold ends.

import Combine
import Foundation
import WatchConnectivity
import WatchKit

@MainActor
final class WatchConnector: NSObject, ObservableObject {

    static let shared = WatchConnector()

    /// nil = no workout running on the iPhone.
    @Published private(set) var snapshot: WatchWorkoutSnapshot?
    /// False until the first state arrives, so the screen can say "connecting".
    @Published private(set) var hasHeardFromPhone = false
    /// Set when a button press couldn't reach the iPhone.
    @Published var problem: String?

    private var session: WCSession? { WCSession.isSupported() ? WCSession.default : nil }
    private var alertTask: Task<Void, Never>?
    private var scheduledAlertKey: AlertKey?

    private override init() { super.init() }

    func activate() {
        guard let session else { return }
        session.delegate = self
        session.activate()
    }

    // MARK: - Commands

    func send(_ command: WatchCommand) {
        guard let session, session.activationState == .activated else {
            problem = "Not connected to iPhone"
            return
        }
        guard session.isReachable else {
            problem = "iPhone not reachable"
            return
        }
        problem = nil
        applyOptimistically(command)

        let message: [String: Any] = [WatchMessage.commandKey: command.rawValue]
        let onReply: @Sendable ([String: Any]) -> Void = { reply in
            guard let update = WatchMessage.snapshot(from: reply) else { return }
            Task { @MainActor in WatchConnector.shared.apply(update) }
        }
        let onError: @Sendable (Error) -> Void = { _ in
            Task { @MainActor in WatchConnector.shared.problem = "iPhone didn't answer" }
        }
        session.sendMessage(message, replyHandler: onReply, errorHandler: onError)
    }

    /// Ask for the current state (on launch and when coming back to the screen).
    func refresh() {
        guard let session, session.activationState == .activated else { return }
        if let context = WatchMessage.snapshot(from: session.receivedApplicationContext) {
            apply(context)
        }
        if session.isReachable {
            send(.sync)
        }
    }

    /// Instant feedback for presses whose result is obvious. The phone's reply
    /// replaces this a moment later.
    private func applyOptimistically(_ command: WatchCommand) {
        guard var current = snapshot else { return }
        switch command {
        case .skipRest:
            current.restEnd = nil
        case .cancelHold:
            current.holdStart = nil
            current.holdEnd = nil
        default:
            return
        }
        snapshot = current
        scheduleAlerts(for: current)
    }

    // MARK: - State from the iPhone

    fileprivate func apply(_ update: WatchWorkoutSnapshot?) {
        hasHeardFromPhone = true
        if update != nil { problem = nil }
        snapshot = update
        scheduleAlerts(for: update)

        // Opened the watch app mid-workout without the phone launching it:
        // start the Apple Health session here so the screen stays up
        if let update, !update.isComplete {
            WorkoutSessionController.shared.startIfNeeded()
        }
    }

    fileprivate func handleSessionAction(_ action: WatchSessionAction) {
        switch action {
        case .end: WorkoutSessionController.shared.end()
        case .discard: WorkoutSessionController.shared.discard()
        }
    }

    // MARK: - Haptics

    private struct AlertKey: Equatable {
        var restEnd: Date?
        var holdStart: Date?
        var holdEnd: Date?
    }

    /// One buzz when a hold starts, one when it ends, one when rest is over.
    /// Rescheduled only when those times change, not on every +/− press.
    private func scheduleAlerts(for snapshot: WatchWorkoutSnapshot?) {
        let key = AlertKey(restEnd: snapshot?.restEnd, holdStart: snapshot?.holdStart, holdEnd: snapshot?.holdEnd)
        guard key != scheduledAlertKey else { return }
        scheduledAlertKey = key
        alertTask?.cancel()
        alertTask = nil

        if let holdEnd = key.holdEnd, holdEnd > Date() {
            let holdStart = key.holdStart
            alertTask = Task {
                if let holdStart, holdStart > Date() {
                    guard await Self.sleep(until: holdStart) else { return }
                    WKInterfaceDevice.current().play(.start)
                }
                guard await Self.sleep(until: holdEnd) else { return }
                WKInterfaceDevice.current().play(.success)

                // The phone logs the hold at zero when its workout log is open.
                // If it hasn't a moment later, ask it to.
                guard await Self.sleep(until: Date().addingTimeInterval(1.5)) else { return }
                if self.snapshot?.holdEnd == holdEnd {
                    self.send(.finishHold)
                }
            }
        } else if let restEnd = key.restEnd, restEnd > Date() {
            alertTask = Task {
                guard await Self.sleep(until: restEnd) else { return }
                WKInterfaceDevice.current().play(.notification)
            }
        }
    }

    /// false if cancelled.
    private static func sleep(until date: Date) async -> Bool {
        let interval = date.timeIntervalSinceNow
        if interval > 0 {
            try? await Task.sleep(for: .seconds(interval))
        }
        return !Task.isCancelled
    }
}

// MARK: - WCSessionDelegate

extension WatchConnector: WCSessionDelegate {

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor in WatchConnector.shared.refresh() }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.isReachable else { return }
        Task { @MainActor in WatchConnector.shared.refresh() }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let update = WatchMessage.snapshot(from: applicationContext) else { return }
        Task { @MainActor in WatchConnector.shared.apply(update) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        Self.route(message)
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        Self.route(userInfo)
    }

    private nonisolated static func route(_ message: [String: Any]) {
        if let raw = message[WatchMessage.sessionKey] as? String,
           let action = WatchSessionAction(rawValue: raw) {
            Task { @MainActor in WatchConnector.shared.handleSessionAction(action) }
        } else if let update = WatchMessage.snapshot(from: message) {
            Task { @MainActor in WatchConnector.shared.apply(update) }
        }
    }
}
