// WidgetColors.swift
// WorkoutActivity (Widget Extension target ONLY)
//
// Color constants and shared bits for the home screen widget. The widget runs
// in a separate process and cannot access the main app's Color extensions or
// RecoveryState, so these mirror the app's values.

import SwiftUI

extension Color {
    static let widgetTeal = Color(red: 0.933, green: 0.918, blue: 0.890)   // #EEEAE3 limestone (legacy name)
    static let widgetCoral = Color(red: 0.824, green: 0.271, blue: 0.184)  // #D2452F hematite (legacy name)
    static let widgetAmber = Color(red: 0.878, green: 0.643, blue: 0.184)  // #E0A42F ochre
    static let widgetGreen = Color(red: 0.247, green: 0.769, blue: 0.541)  // #3FC48A malachite
    static let widgetBackground = Color(red: 0.047, green: 0.059, blue: 0.078) // #0C0F14 basalt
    static let widgetMuted = Color(red: 0.604, green: 0.588, blue: 0.561)  // #9A968F
    static let widgetHairline = Color.white.opacity(0.10)
}

/// Small uppercase tracked label.
struct WidgetLabel: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(1.2)
            .foregroundColor(.widgetMuted)
    }
}

/// Recovery state, the call for the day, and (optionally) the signals behind it.
struct WidgetRecoveryBlock: View {
    let entry: AtlasWidgetEntry
    var titleSize: CGFloat = 22
    var showsSignals: Bool = true

    private var recovery: WidgetRecovery { WidgetRecovery(raw: entry.recoveryState) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            WidgetRecoveryHeader(recovery: recovery, titleSize: titleSize)
            Text(entry.recoveryHint.isEmpty ? "Open STDY to update" : entry.recoveryHint)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white.opacity(0.85))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 11)
            if showsSignals && !entry.signals.isEmpty {
                Spacer(minLength: 4)
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(entry.signals, id: \.self) { signal in
                        Text(signal)
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundColor(.widgetMuted)
                            .lineLimit(1)
                    }
                }
                .padding(.leading, 11)
            }
        }
    }
}

/// Mirrors the app's RecoveryState (raw values must match).
struct WidgetRecovery {
    let raw: String

    var title: String {
        switch raw {
        case "ready": return "Ready to Crush"
        case "good": return "Good to Go"
        case "manage": return "Manage It"
        case "recover": return "Recover"
        default: return "No data"
        }
    }

    var color: Color {
        switch raw {
        case "ready": return .widgetGreen
        case "good": return .widgetTeal
        case "manage": return .widgetAmber
        case "recover": return .widgetCoral
        default: return .widgetMuted
        }
    }
}

/// "RECOVERY" label + state title with a solid color edge.
struct WidgetRecoveryHeader: View {
    let recovery: WidgetRecovery
    var titleSize: CGFloat = 22

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Rectangle()
                .fill(recovery.color)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 2) {
                Text("RECOVERY")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(1.2)
                    .foregroundColor(.widgetMuted)
                Text(recovery.title.uppercased())
                    .font(.system(size: titleSize, weight: .bold).width(.condensed))
                    .foregroundColor(recovery.color)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Today's training line.
struct WidgetTrainingLine: View {
    let entry: AtlasWidgetEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("TODAY")
                .font(.system(size: 10, weight: .semibold))
                .tracking(1.2)
                .foregroundColor(.widgetMuted)
            HStack(spacing: 4) {
                Text(entry.isRestDay ? "Rest Day" : entry.workoutName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(entry.workoutCompleted ? .widgetMuted : .white)
                    .lineLimit(1)
                if entry.workoutCompleted {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.widgetTeal)
                }
            }
            if !entry.isRestDay && !entry.workoutCompleted && entry.workoutType == "strength" && entry.workoutExerciseCount > 0 {
                Text("\(entry.workoutExerciseCount) exercises")
                    .font(.system(size: 11))
                    .foregroundColor(.widgetMuted)
            }
        }
    }
}
