// ContentView.swift
// Strata Watch Watch App
//
// One screen that follows the workout on the iPhone:
// - Ready: exercise, set, weight and reps with − / +, and Log Set
//   (Start for timed sets like planks)
// - Resting: the rest countdown and Skip
// - Holding: get-ready lead-in, then the countdown, and Stop

import SwiftUI

struct ContentView: View {

    @ObservedObject private var connector = WatchConnector.shared
    @ObservedObject private var workout = WorkoutSessionController.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            screen(at: context.date)
        }
        .overlay(alignment: .top) {
            if let problem = connector.problem {
                Text(problem)
                    .font(.system(size: 12, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
                    .background(WatchTheme.coral, in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(.black)
            }
        }
        .onAppear { connector.refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { connector.refresh() }
        }
    }

    @ViewBuilder
    private func screen(at now: Date) -> some View {
        if let snapshot = connector.snapshot {
            if snapshot.isComplete {
                CompleteView()
            } else if let holdStart = snapshot.holdStart, let holdEnd = snapshot.holdEnd, holdEnd > now {
                HoldView(snapshot: snapshot, holdStart: holdStart, holdEnd: holdEnd, now: now, send: connector.send)
            } else if let restEnd = snapshot.restEnd, restEnd > now {
                RestView(snapshot: snapshot, restEnd: restEnd, now: now, heartRate: workout.heartRate, send: connector.send)
            } else {
                SetView(snapshot: snapshot, heartRate: workout.heartRate, send: connector.send)
            }
        } else {
            IdleView(sessionRunning: workout.isRunning, onEnd: workout.end)
        }
    }
}

// MARK: - Palette (matches the iPhone app)

enum WatchTheme {
    static let teal = Color(red: 0xEE / 255, green: 0xEA / 255, blue: 0xE3 / 255)   // limestone (legacy name)
    static let coral = Color(red: 0xD2 / 255, green: 0x45 / 255, blue: 0x2F / 255)  // hematite (legacy name)
    static let amber = Color(red: 0xE0 / 255, green: 0xA4 / 255, blue: 0x2F / 255)  // ochre
    static let raised = Color(red: 0x22 / 255, green: 0x28 / 255, blue: 0x33 / 255)
    static let muted = Color.white.opacity(0.55)
}

private extension Text {
    /// Small uppercase tracked label.
    func watchLabel() -> some View {
        self.font(.system(size: 11, weight: .semibold))
            .tracking(0.8)
            .textCase(.uppercase)
            .foregroundStyle(WatchTheme.muted)
    }
}

// MARK: - Formatting

enum WatchFormat {
    /// "135 lb" or "61 kg". Weights arrive in lbs.
    static func weight(_ lbs: Double?, metric: Bool) -> String {
        guard let lbs else { return "—" }
        if metric {
            let kg = (lbs * 0.453592 * 2).rounded() / 2
            return kg == kg.rounded() ? "\(Int(kg)) kg" : String(format: "%.1f kg", kg)
        }
        return lbs == lbs.rounded() ? "\(Int(lbs)) lb" : String(format: "%.1f lb", lbs)
    }

    /// "8 reps", "45s", "40 yd"
    static func amount(_ snapshot: WatchWorkoutSnapshot) -> String {
        if let suffix = snapshot.amountSuffix {
            return "\(snapshot.amount)\(suffix)"
        }
        return snapshot.amount == 1 ? "1 rep" : "\(snapshot.amount) reps"
    }

    /// "0:45", "1:30"
    static func clock(_ seconds: Int) -> String {
        let s = max(seconds, 0)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    static func secondsLeft(until date: Date, from now: Date) -> Int {
        Int(ceil(date.timeIntervalSince(now)))
    }

    /// "Bench Press · 135 lb × 8"
    static func nextUp(_ snapshot: WatchWorkoutSnapshot) -> String {
        var parts = "Set \(snapshot.currentSet) of \(snapshot.totalSets)"
        if !snapshot.isBodyweight, snapshot.weight != nil {
            parts += " · \(weight(snapshot.weight, metric: snapshot.usesMetric)) × \(snapshot.amount)\(snapshot.amountSuffix ?? "")"
        } else {
            parts += " · \(amount(snapshot))"
        }
        return parts
    }
}

// MARK: - Ready to lift

private struct SetView: View {
    let snapshot: WatchWorkoutSnapshot
    let heartRate: Int?
    let send: (WatchCommand) -> Void
    
    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                VStack(spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Set \(snapshot.currentSet) of \(snapshot.totalSets)").watchLabel()
                        HeartRateLabel(bpm: heartRate)
                    }
                    Text(snapshot.exerciseName)
                        .font(.system(size: 17, weight: .bold))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity)
                
                if !snapshot.isBodyweight {
                    StepperRow(
                        value: WatchFormat.weight(snapshot.weight, metric: snapshot.usesMetric),
                        onMinus: { send(.subtractWeight) },
                        onPlus: { send(.addWeight) }
                    )
                }
                
                StepperRow(
                    value: WatchFormat.amount(snapshot),
                    onMinus: { send(.subtractAmount) },
                    onPlus: { send(.addAmount) }
                )
                
                Spacer(minLength: 6)
                
                if snapshot.isTimedSet {
                    Button {
                        send(.startHold)
                    } label: {
                        Label("Start \(snapshot.amount)s", systemImage: "play.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(WatchTheme.teal)
                    .foregroundStyle(.black)
                } else {
                    Button {
                        send(.logSet)
                    } label: {
                        Label("Log Set", systemImage: "checkmark")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(WatchTheme.teal)
                    .foregroundStyle(.black)
                }
            }
            .padding(.horizontal, 2)
        }
    }
}

private struct StepperRow: View {
    let value: String
    let onMinus: () -> Void
    let onPlus: () -> Void
    
    var body: some View {
        HStack(spacing: 6) {
            Button(action: onMinus) {
                Image(systemName: "minus")
            }
            .buttonStyle(StepButtonStyle())
            
            Text(value)
                .font(.system(size: 20, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity)
            
            Button(action: onPlus) {
                Image(systemName: "plus")
            }
            .buttonStyle(StepButtonStyle())
        }
    }
}

/// − / + button. The whole square is the tap target. With a plain style only the
/// glyph was tappable, and watchOS sent taps on the rest of the square to the
/// nearest big button, which was Log Set.
private struct StepButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 38)
            .background(
                WatchTheme.raised.opacity(configuration.isPressed ? 1 : 0.8),
                in: RoundedRectangle(cornerRadius: 9)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9))
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
    }
}

// MARK: - Resting

private struct RestView: View {
    let snapshot: WatchWorkoutSnapshot
    let restEnd: Date
    let now: Date
    let heartRate: Int?
    let send: (WatchCommand) -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Text("Rest").watchLabel()
                HeartRateLabel(bpm: heartRate)
            }

            Text(WatchFormat.clock(WatchFormat.secondsLeft(until: restEnd, from: now)))
                .font(.system(size: 48, weight: .semibold).monospacedDigit())
                .frame(maxWidth: .infinity)

            VStack(spacing: 2) {
                Text(snapshot.exerciseName)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(WatchFormat.nextUp(snapshot))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(WatchTheme.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }

            Spacer(minLength: 0)

            Button {
                send(.skipRest)
            } label: {
                Label("Skip", systemImage: "forward.end.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
    }
}

// MARK: - Timed set (plank, hold)

private struct HoldView: View {
    let snapshot: WatchWorkoutSnapshot
    let holdStart: Date
    let holdEnd: Date
    let now: Date
    let send: (WatchCommand) -> Void

    private var gettingReady: Bool { now < holdStart }

    var body: some View {
        VStack(spacing: 6) {
            Text(gettingReady ? "Get ready" : "Hold").watchLabel()

            if gettingReady {
                Text("\(WatchFormat.secondsLeft(until: holdStart, from: now))")
                    .font(.system(size: 56, weight: .semibold).monospacedDigit())
                    .foregroundStyle(WatchTheme.amber)
                    .frame(maxWidth: .infinity)
            } else {
                Text(WatchFormat.clock(WatchFormat.secondsLeft(until: holdEnd, from: now)))
                    .font(.system(size: 48, weight: .semibold).monospacedDigit())
                    .foregroundStyle(WatchTheme.teal)
                    .frame(maxWidth: .infinity)
                ProgressView(value: progress)
                    .tint(WatchTheme.teal)
            }

            Text("\(snapshot.exerciseName) · set \(snapshot.currentSet) of \(snapshot.totalSets)")
                .font(.system(size: 12))
                .foregroundStyle(WatchTheme.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            Spacer(minLength: 0)

            Button {
                // Like Stop in the app: log the seconds held. Nothing held yet: just cancel.
                send(gettingReady ? .cancelHold : .stopHold)
            } label: {
                Label(gettingReady ? "Cancel" : "Stop & Log", systemImage: "stop.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
    }

    private var progress: Double {
        let total = holdEnd.timeIntervalSince(holdStart)
        guard total > 0 else { return 1 }
        return min(max(now.timeIntervalSince(holdStart) / total, 0), 1)
    }
}

// MARK: - Other states

private struct HeartRateLabel: View {
    let bpm: Int?

    var body: some View {
        if let bpm {
            HStack(spacing: 2) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(WatchTheme.coral)
                Text("\(bpm)")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
            }
        }
    }
}

private struct CompleteView: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 32))
                .foregroundStyle(WatchTheme.teal)
            Text("All sets logged")
                .font(.system(size: 16, weight: .bold))
            Text("Finish the workout on your iPhone to save it.")
                .font(.system(size: 13))
                .foregroundStyle(WatchTheme.muted)
                .multilineTextAlignment(.center)
        }
    }
}

private struct IdleView: View {
    let sessionRunning: Bool
    let onEnd: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Text("Strata")
                    .font(.system(size: 18, weight: .bold))
                Text("Start a workout on your iPhone and log your first set. It'll show up here.")
                    .font(.system(size: 13))
                    .foregroundStyle(WatchTheme.muted)
                    .multilineTextAlignment(.center)

                if sessionRunning {
                    Button("End Workout", action: onEnd)
                        .buttonStyle(.bordered)
                        .padding(.top, 4)
                }
            }
        }
    }
}

#Preview {
    ContentView()
}
