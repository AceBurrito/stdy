import SwiftUI
import SwiftData
import Combine
import UniformTypeIdentifiers
import ActivityKit
import AudioToolbox

struct WorkoutLogView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.unitFormatter) private var unitFormatter
    @Query private var profiles: [UserProfile]
    @Query(sort: \WorkoutSession.date, order: .reverse) private var previousSessions: [WorkoutSession]
    
    // Optional planned day (pre-fills exercises when launched from Today's training card)
    var plannedDay: PlannedWorkoutDay? = nil
    var onComplete: (() -> Void)? = nil
    
    // Draft restoration (set by parent when resuming)
    var restoredDraft: WorkoutDraft? = nil
    
    // Workout state
    @State private var workoutName: String = "Workout"
    @State private var exercises: [LoggingExercise] = []
    @State private var globalNotes: String = ""
    @State private var showingExercisePicker = false
    @State private var showingMachineScan = false
    @State private var showPRCelebration = false
    @State private var detectedPRs: [(exercise: String, prs: [PersonalRecord])] = []
    @State private var isSaving = false
    
    // ── BUG-005 Fix: Prevent double-save ──
    @State private var hasCompleted = false
    
    // Rest timer state
    @State private var activeRestTimer: RestTimer? = nil
    
    // Timed-set countdown (planks, holds, carries)
    @State private var activeSetTimer: SetTimer? = nil
    @State private var workoutStartTime: Date? = nil
    
    // Coaching message state
    @State private var activeCoachingMessage: CoachingMessage? = nil
    
    // Drag and drop state
    @State private var draggingExercise: LoggingExercise? = nil
    
    // ── Fix 4: Dismiss protection ──
    @State private var showCancelConfirmation = false
    
    // ── Fix 5: Exercise swap/delete ──
    @State private var exerciseToSwap: LoggingExercise? = nil
    
    private var userProfile: UserProfile? { profiles.first }
    
    /// True when any sets have been logged — used for dismiss protection + draft saving
    private var hasLoggedData: Bool {
        exercises.contains { $0.sets.contains { $0.isCompleted } }
    }
    
    // MARK: - Computed Stats
    
    private var workoutStats: WorkoutStats {
        let totalSets = exercises.reduce(0) { $0 + $1.sets.count }
        let completedSets = exercises.reduce(0) { total, exercise in
            total + exercise.sets.filter { $0.isCompleted }.count
        }
        let elapsedMinutes: Int = {
            guard let startTime = workoutStartTime else { return 0 }
            return Int(Date().timeIntervalSince(startTime) / 60)
        }()
        let totalVolume: Double = exercises.reduce(0) { total, exercise in
            total + exercise.sets.filter { $0.isCompleted && $0.measurement == .reps }.reduce(0) { setTotal, set in
                setTotal + (set.actualWeight ?? 0) * Double(set.actualReps)
            }
        }
        return WorkoutStats(
            totalExercises: exercises.count,
            totalSets: totalSets,
            completedSets: completedSets,
            elapsedMinutes: elapsedMinutes,
            totalVolume: totalVolume
        )
    }
    
    private var workoutInProgress: Bool { workoutStats.completedSets > 0 }
    
    private var progressPercentage: Double {
        guard workoutStats.totalSets > 0 else { return 0 }
        return Double(workoutStats.completedSets) / Double(workoutStats.totalSets)
    }
    
    private var estimatedDuration: Int {
        (workoutStats.totalSets * 3) + (exercises.count * 2)
    }
    
    private var canSave: Bool {
        exercises.contains { $0.sets.contains { $0.isCompleted } }
    }
    
    private var availablePlanWorkouts: [PlannedWorkoutDay] {
        let descriptor = FetchDescriptor<TrainingProgram>(
            predicate: #Predicate { $0.isActive == true }
        )
        guard let program = (try? modelContext.fetch(descriptor))?.first else { return [] }
        return program.workoutDays
            .filter { $0.dayType == "strength" }
            .sorted { $0.dayOfWeek < $1.dayOfWeek }
    }
    
    // MARK: - Body
    
    var body: some View {
        NavigationView {
            ZStack {
                Color.atlasBackground.ignoresSafeArea()
                
                ScrollView {
                    VStack(spacing: 20) {
                        headerSection
                        
                        if !exercises.isEmpty {
                            workoutSummaryCard
                        }
                        
                        if exercises.isEmpty {
                            loadFromPlanSection
                            
                            Rectangle()
                                .fill(Color.steadyHairline)
                                .frame(height: 1)
                            
                            addExerciseButton
                        } else {
                            exerciseListSection
                            addExerciseSection
                            globalNotesSection
                            completeButton
                        }
                        
                        Spacer().frame(height: 40)
                    }
                    .padding(16)
                }
                .onTapGesture { hideKeyboard() }
                
                // Coaching message (floating)
                if let message = activeCoachingMessage {
                    VStack {
                        CoachingMessageCard(message: message) {
                            withAnimation(.spring()) { activeCoachingMessage = nil }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 120)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        Spacer()
                    }
                }
                
                // Timed set countdown (floating at bottom, replaces rest timer while running)
                if let setTimer = activeSetTimer {
                    VStack {
                        Spacer()
                        SetTimerCard(
                            timer: setTimer,
                            onStop: { if !setTimer.stopEarly() { cancelSetTimer() } },
                            onCancel: { cancelSetTimer() }
                        )
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                } else if let timer = activeRestTimer {
                    // Rest Timer Overlay (floating at bottom)
                    VStack {
                        Spacer()
                        RestTimerCard(
                            timer: timer,
                            onDismiss: { dismissRestTimer() },
                            onAddTime: {
                                guard let timer = activeRestTimer else { return }
                                timer.addTime(30)
                                WorkoutLiveActivityManager.shared.updateRestEnd(
                                    Date().addingTimeInterval(TimeInterval(timer.remainingSeconds))
                                )
                            }
                        )
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }
            .navigationTitle("Log Workout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") {
                        if hasLoggedData {
                            showCancelConfirmation = true
                        } else {
                            WorkoutDraftManager.clearDraft()
                            SharedWorkoutStore.clear()
                            WorkoutLiveActivityManager.shared.endActivity()
                            // FEAT-002: Discard Apple Watch session
                            WorkoutSessionManager.shared.discardWorkoutSession()
                            dismiss()
                        }
                    }
                    .foregroundColor(.atlasTextMuted)
                }
                if !exercises.isEmpty {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("Clear") {
                            withAnimation {
                                exercises = []
                                workoutName = "Workout"
                                globalNotes = ""
                                workoutStartTime = nil
                                activeRestTimer = nil
                                cancelSetTimer()
                                activeCoachingMessage = nil
                                WorkoutDraftManager.clearDraft()
                                SharedWorkoutStore.clear()
                                WorkoutLiveActivityManager.shared.endActivity()
                                // FEAT-002: Discard Apple Watch session on clear
                                WorkoutSessionManager.shared.discardWorkoutSession()
                            }
                        }
                        .foregroundColor(.atlasTextMuted)
                    }
                }
            }
            .onAppear {
                if let draft = restoredDraft {
                    restoreFromDraft(draft)
                } else {
                    loadFromPlanIfNeeded()
                }
                // FEAT-002: Start Apple Watch workout session
                Task { await WorkoutSessionManager.shared.startWorkoutSession() }
            }
            // Keep the lock screen and watch working on this screen's sets, so
            // reorders, deletes, swaps and unchecked sets reach them too
            .onChange(of: sharedStateSignature) { _, _ in
                mirrorSharedState()
            }
            .onChange(of: scenePhase) { _, newPhase in
                if (newPhase == .background || newPhase == .inactive) && hasLoggedData {
                    saveDraft()
                }
                if newPhase == .active {
                    syncFromSharedState()
                }
            }
            // Lock screen buttons run in this process, so react right away
            .onReceive(NotificationCenter.default.publisher(for: .lockScreenStartTimedSet)) { _ in
                startTimedSetFromLockScreen()
            }
            .onReceive(NotificationCenter.default.publisher(for: .lockScreenStopTimedSet)) { _ in
                // Logged or cancelled on the lock screen; the Live Activity is already updated
                activeSetTimer?.cancel()
                activeSetTimer = nil
                syncFromSharedState()
            }
            .onReceive(NotificationCenter.default.publisher(for: .lockScreenSkippedRest)) { _ in
                activeRestTimer = nil
            }
            .sheet(isPresented: $showingExercisePicker) {
                ExercisePickerView(
                    existingExerciseNames: Set(exercises.map { $0.name }),
                    onSelect: { definition in addExercise(definition) }
                )
            }
            .sheet(isPresented: $showingMachineScan) {
                MachineScanView(
                    existingExerciseNames: Set(exercises.map { $0.name }),
                    onSelect: { definition in addExercise(definition) }
                )
            }
            .sheet(isPresented: $showPRCelebration, onDismiss: {
                // BUG-005: Dismiss entire workout log flow when PR sheet closes,
                // not just the sheet — prevents landing back on active Complete button
                onComplete?()
                dismiss()
            }) {
                PRCelebrationView(prs: detectedPRs) {
                    onComplete?()
                    dismiss()
                }
            }
            // ── Fix 5: Swap exercise sheet (item-based to avoid blank sheet) ──
            .sheet(item: $exerciseToSwap) { exercise in
                ExerciseSwapSheet(
                    exerciseName: exercise.name,
                    onSelect: { alternative in
                        swapExercise(exercise, with: alternative)
                    }
                )
            }
            .alert("End Workout?", isPresented: $showCancelConfirmation) {
                Button("Discard", role: .destructive) {
                    WorkoutDraftManager.clearDraft()
                    SharedWorkoutStore.clear()
                    WorkoutLiveActivityManager.shared.endActivity()
                    // FEAT-002: Discard Apple Watch session on cancel
                    WorkoutSessionManager.shared.discardWorkoutSession()
                    dismiss()
                }
                Button("Keep Logging", role: .cancel) { }
            } message: {
                Text("You have unsaved workout data. Are you sure you want to discard it?")
            }
        }
        .interactiveDismissDisabled(hasLoggedData)
    }
    
    // MARK: - Draft Persistence
    
    private func saveDraft() {
        WorkoutDraftManager.saveDraft(
            workoutName: workoutName,
            exercises: exercises,
            globalNotes: globalNotes,
            workoutStartTime: workoutStartTime
        )
    }
    
    private func dismissRestTimer() {
        guard let timer = activeRestTimer else { return }
        
        let completedExerciseCount = exercises.filter { ex in
            ex.sets.allSatisfy { $0.isCompleted } && !ex.sets.isEmpty
        }.count
        
        let currentExercise = exercises.first(where: { $0.name == timer.exerciseName })
        let nextSetIndex = currentExercise?.sets.firstIndex(where: { !$0.isCompleted })
        let nextSet = nextSetIndex != nil ? currentExercise?.sets[nextSetIndex!] : nil
        let lastCompleted = currentExercise?.sets.last(where: { $0.isCompleted })
        
        WorkoutLiveActivityManager.shared.updateRestDismissed(
            exerciseName: timer.exerciseName,
            nextSet: (nextSetIndex ?? (currentExercise?.sets.count ?? 1)) + 1,
            totalSets: currentExercise?.sets.count ?? 0,
            nextWeight: nextSet?.actualWeight ?? lastCompleted?.actualWeight,
            nextReps: nextSet?.actualReps ?? lastCompleted?.actualReps ?? 0,
            isBodyweight: currentExercise?.isBodyweight ?? false,
            amountSuffix: currentExercise.flatMap { amountSuffix(for: $0.measurement) },
            workoutName: workoutName,
            totalExercises: exercises.count,
            completedExercises: completedExerciseCount,
            workoutStartTime: workoutStartTime
        )
        
        activeRestTimer = nil
    }
    
    private func restoreFromDraft(_ draft: WorkoutDraft) {
        workoutName = draft.workoutName
        exercises = WorkoutDraftManager.restoreExercises(from: draft)
        globalNotes = draft.globalNotes
        workoutStartTime = draft.workoutStartTime
        WorkoutDraftManager.clearDraft()
        SharedWorkoutStore.clear()
        print("✅ Workout restored from draft")
    }
    
    /// Changes whenever an exercise or set that the lock screen shows changes.
    private var sharedStateSignature: String {
        exercises.map { ex in
            ex.name + ":" + ex.sets.map { set in
                "\(set.isCompleted ? 1 : 0)/\(set.actualWeight ?? -1)/\(set.actualReps)"
            }.joined(separator: ",")
        }.joined(separator: ";")
    }
    
    /// Rewrites the shared copy from this screen once the workout is live.
    private func mirrorSharedState() {
        guard workoutStartTime != nil else { return }
        let current = SharedWorkoutStore.load()?.currentExercise?.name
            .flatMap { name in exercises.contains { $0.name == name } ? name : nil }
        let name = current
            ?? exercises.first { ex in ex.sets.contains { !$0.isCompleted } }?.name
            ?? exercises.last?.name
        guard let name else { return }
        saveSharedState(currentExerciseName: name)
    }
    
    private func syncFromSharedState() {
        guard let shared = SharedWorkoutStore.load() else { return }
        
        // Only this workout's lock screen / watch state. A copy left over from an
        // earlier workout would mark sets done with that workout's weights.
        guard let viewStart = workoutStartTime,
              let sharedStart = shared.workoutStartTime,
              abs(viewStart.timeIntervalSince(sharedStart)) < 1 else { return }
        
        // Sync sets logged from the lock screen or watch. Match exercises by
        // name, not position: after a reorder, delete or swap, positions no
        // longer line up and sets would land on the wrong exercise.
        for sharedEx in shared.exercises {
            guard let exIdx = exercises.firstIndex(where: { $0.name == sharedEx.name }) else { continue }
            for (setIdx, sharedSet) in sharedEx.sets.enumerated() {
                guard setIdx < exercises[exIdx].sets.count else { continue }
                if sharedSet.isCompleted && !exercises[exIdx].sets[setIdx].isCompleted {
                    exercises[exIdx].sets[setIdx].isCompleted = true
                    exercises[exIdx].sets[setIdx].actualWeight = sharedSet.weight
                    exercises[exIdx].sets[setIdx].actualReps = sharedSet.reps
                }
            }
        }
        
        // If rest was skipped from lock screen, clear in-app timer
        if activeRestTimer != nil {
            for activity in Activity<WorkoutActivityAttributes>.activities {
                if !activity.content.state.isResting {
                    activeRestTimer = nil
                    break
                }
            }
        }
    }
    
    // MARK: - Header
    
    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(Date().formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                .steadyLabel()
            
            TextField("Workout name", text: $workoutName)
                .font(SteadyType.display(30))
                .foregroundColor(.atlasText)
                .textFieldStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    
    // MARK: - Workout Summary (sets, time, volume)
    
    private var workoutSummaryCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 0) {
                summaryStat("Sets", value: "\(workoutStats.completedSets)", unit: "/ \(workoutStats.totalSets)")
                summaryDivider
                summaryStat("Time", value: "\(workoutStats.elapsedMinutes)", unit: "min")
                summaryDivider
                summaryStat(
                    "Volume",
                    value: workoutStats.totalVolume > 0 ? unitFormatter.displayVolume(workoutStats.totalVolume) : "—",
                    unit: nil
                )
            }
            
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.steadyRaised)
                    Rectangle()
                        .fill(Color.atlasPrimary)
                        .frame(width: geo.size.width * progressPercentage)
                        .animation(.easeInOut, value: progressPercentage)
                }
            }
            .frame(height: 3)
            .clipShape(RoundedRectangle(cornerRadius: 1.5))
        }
        .steadyPanel(padding: 14)
    }
    
    private func summaryStat(_ label: String, value: String, unit: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).steadyLabel()
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(SteadyType.metric(22))
                    .foregroundColor(.atlasText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if let unit = unit {
                    Text(unit)
                        .font(SteadyType.caption)
                        .foregroundColor(.atlasTextMuted)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    
    private var summaryDivider: some View {
        Rectangle()
            .fill(Color.steadyHairline)
            .frame(width: 1, height: 36)
            .padding(.horizontal, 12)
    }
    
    // MARK: - Load from Plan
    
    private var loadFromPlanSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Start from your plan").steadySectionHeader()
            
            if availablePlanWorkouts.isEmpty {
                Text("No training plan yet. Set one up in Training Schedule, or add exercises below.")
                    .font(SteadyType.body)
                    .foregroundColor(.atlasTextMuted)
                    .steadyPanel()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(availablePlanWorkouts.enumerated()), id: \.element.id) { index, workout in
                        if index > 0 { Rectangle().fill(Color.steadyHairline).frame(height: 1) }
                        Button(action: { loadWorkoutFromPlan(workout) }) {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(workout.dayName)
                                        .font(SteadyType.bodyEmphasis)
                                        .foregroundColor(.atlasText)
                                    Text("\(workout.exercises.count) exercises · \(dayName(for: workout.dayOfWeek))")
                                        .font(SteadyType.caption)
                                        .foregroundColor(.atlasTextMuted)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.steadyTextFaint)
                            }
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .steadyPanel(padding: 14)
            }
        }
    }
    
    // MARK: - Add Exercise Button (empty state)
    
    private var addExerciseButton: some View {
        addExerciseRow
    }
    
    /// Add from the library, or scan a machine's name plate to find it.
    private var addExerciseRow: some View {
        HStack(spacing: 10) {
            Button(action: { showingExercisePicker = true }) {
                Label("Add exercise", systemImage: "plus")
            }
            .buttonStyle(SteadySecondaryButtonStyle())
            
            Button(action: { showingMachineScan = true }) {
                Label("Scan", systemImage: "camera.viewfinder")
            }
            .buttonStyle(SteadySecondaryButtonStyle())
            .frame(width: 112)
            .accessibilityLabel("Scan machine label")
        }
    }
    
    // MARK: - Exercise List with Drag-to-Reorder
    
    private var exerciseListSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Exercises").steadySectionHeader()
                Spacer()
                Text("Hold to reorder")
                    .font(SteadyType.caption)
                    .foregroundColor(.steadyTextFaint)
            }
            
            VStack(spacing: 12) {
                ForEach(exercises) { exercise in
                    ExerciseLoggingCard(
                        exercise: binding(for: exercise),
                        modelContext: modelContext,
                        onSetCompleted: { exerciseName, setNumber in
                            handleSetCompleted(exerciseName: exerciseName, setNumber: setNumber)
                        },
                        onStartTimer: { setIndex in
                            startSetTimer(exerciseID: exercise.id, setIndex: setIndex)
                        },
                        onSwap: {
                            exerciseToSwap = exercise
                        },
                        onDelete: {
                            deleteExercise(exercise)
                        }
                    )
                    .opacity(draggingExercise?.id == exercise.id ? 0.5 : 1.0)
                    .onDrag {
                        self.draggingExercise = exercise
                        return NSItemProvider(object: exercise.id.uuidString as NSString)
                    }
                    .onDrop(of: [.text], delegate: ExerciseDropDelegate(
                        exercise: exercise,
                        exercises: $exercises,
                        draggingExercise: $draggingExercise
                    ))
                }
            }
        }
    }
    
    private func binding(for exercise: LoggingExercise) -> Binding<LoggingExercise> {
        guard let index = exercises.firstIndex(where: { $0.id == exercise.id }) else {
            fatalError("Exercise not found")
        }
        return $exercises[index]
    }
    
    // MARK: - Add Exercise Section (when exercises exist)
    
    private var addExerciseSection: some View {
        addExerciseRow
    }
    
    // MARK: - Global Notes
    
    private var globalNotesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Notes").steadySectionHeader()
            
            TextEditor(text: $globalNotes)
                .frame(minHeight: 100)
                .padding(12)
                .scrollContentBackground(.hidden)
                .background(Color.atlasCardDark)
                .foregroundColor(.atlasText)
                .font(SteadyType.body)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.steadyHairline, lineWidth: 1)
                )
                .overlay(
                    Group {
                        if globalNotes.isEmpty {
                            Text("How it felt, what to change next time")
                                .font(SteadyType.body)
                                .foregroundColor(.steadyTextFaint)
                                .padding(12)
                                .padding(.leading, 5)
                                .padding(.top, 8)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .allowsHitTesting(false)
                        }
                    }
                )
        }
    }
    
    // MARK: - Complete Button
    
    private var completeButton: some View {
        let enabled = canSave && !hasCompleted
        return Button(action: saveWorkout) {
            HStack(spacing: 8) {
                if isSaving {
                    ProgressView().tint(.atlasBackground)
                } else {
                    Text("Complete workout")
                }
            }
            .font(SteadyType.bodyEmphasis)
            .foregroundColor(enabled ? .atlasBackground : .steadyTextFaint)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(enabled ? Color.atlasPrimary : Color.steadyRaised)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!canSave || isSaving || hasCompleted)
    }
    
    // MARK: - Handle Set Completion
    
    private func handleSetCompleted(exerciseName: String, setNumber: Int) {
        // Start workout timer on first set
        if workoutStartTime == nil {
            workoutStartTime = Date()
            
            let startExercise = exercises.first(where: { $0.name == exerciseName })
            let firstSet = startExercise?.sets.first
            WorkoutLiveActivityManager.shared.startActivity(
                workoutName: workoutName,
                exerciseName: exerciseName,
                totalSets: startExercise?.sets.count ?? 0,
                totalExercises: exercises.count,
                nextWeight: firstSet?.actualWeight,
                nextReps: firstSet?.actualReps ?? 0,
                isBodyweight: startExercise?.isBodyweight ?? false,
                amountSuffix: startExercise.flatMap { amountSuffix(for: $0.measurement) }
            )
        }
        
        guard let exerciseIndex = exercises.firstIndex(where: { $0.name == exerciseName }) else { return }
        let exercise = exercises[exerciseIndex]
        
        let completedSets = exercise.sets.filter { $0.isCompleted }.count
        let isLastSet = completedSets == exercise.sets.count
        
        // Generate coaching message
        if let message = generateCoachingMessage(
            exerciseName: exerciseName,
            setNumber: setNumber,
            isLastSet: isLastSet,
            exercise: exercise
        ) {
            activeCoachingMessage = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                withAnimation(.spring()) { activeCoachingMessage = message }
                DispatchQueue.main.asyncAfter(deadline: .now() + message.duration) {
                    withAnimation(.spring()) {
                        if activeCoachingMessage?.id == message.id {
                            activeCoachingMessage = nil
                        }
                    }
                }
            }
        }
        
        // Rest timer duration
        let definition = ExerciseLibrary.find(name: exerciseName)
        let restTime = definition?.suggestedRestTime ?? 90
        
        // Check if entire workout is done (no more incomplete sets anywhere)
        let isLastSetOfWorkout = isLastSet && !exercises.contains(where: { ex in
            ex.name != exerciseName && ex.sets.contains(where: { !$0.isCompleted })
        })
        
        // Calculate ONE shared end time for both timers
        let restEndDate = (isLastSet || isLastSetOfWorkout) ? nil : Date().addingTimeInterval(TimeInterval(restTime))
        
        // Start rest timer (not on last set of exercise, not on last set of workout)
        if !isLastSet && !isLastSetOfWorkout {
            withAnimation(.spring()) {
                activeRestTimer = RestTimer(
                    duration: restTime,
                    exerciseName: exerciseName,
                    setNumber: setNumber
                )
            }
        }
        
        // Haptic
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        
        // Update Live Activity
        let completedExerciseCount = exercises.filter { ex in
            ex.sets.allSatisfy { $0.isCompleted } && !ex.sets.isEmpty
        }.count
        
        let nextSetIndex = exercise.sets.firstIndex(where: { !$0.isCompleted })
        let nextSet = nextSetIndex != nil ? exercise.sets[nextSetIndex!] : nil
        let displaySet = nextSet ?? exercise.sets[setNumber]
        
        WorkoutLiveActivityManager.shared.updateSetCompleted(
            exerciseName: exerciseName,
            currentSet: (nextSetIndex ?? exercise.sets.count) + 1,
            totalSets: exercise.sets.count,
            nextWeight: displaySet.actualWeight,
            nextReps: displaySet.actualReps,
            isBodyweight: exercise.isBodyweight,
            amountSuffix: amountSuffix(for: exercise.measurement),
            restEndDate: restEndDate,
            workoutName: workoutName,
            totalExercises: exercises.count,
            completedExercises: completedExerciseCount,
            workoutStartTime: workoutStartTime
        )
        
        // Auto-save draft after each set completion
        saveDraft()
        
        // Save shared state for lock screen buttons
        saveSharedState(currentExerciseName: exerciseName)
    }
    
    /// Writes the workout to the App Group so the lock screen buttons
    /// (Log, +/−, Start) act on the same sets as this screen.
    private func saveSharedState(currentExerciseName: String) {
        let exerciseIdx = exercises.firstIndex(where: { $0.name == currentExerciseName }) ?? 0
        let sharedState = SharedWorkoutState(
            workoutName: workoutName,
            exercises: exercises.map { ex in
                SharedWorkoutState.SharedExercise(
                    name: ex.name,
                    exerciseId: ex.exerciseId,
                    sets: ex.sets.map { set in
                        SharedWorkoutState.SharedSet(
                            weight: set.actualWeight,
                            reps: set.actualReps,
                            isCompleted: set.isCompleted,
                            isBodyweight: set.isBodyweight
                        )
                    },
                    isBodyweight: ex.isBodyweight,
                    isTimed: ex.isTimed,
                    weightIncrement: ex.weightIncrement,
                    amountSuffix: amountSuffix(for: ex.measurement)
                )
            },
            currentExerciseIndex: exerciseIdx,
            workoutStartTime: workoutStartTime
        )
        SharedWorkoutStore.save(sharedState)
    }
    
    private func generateCoachingMessage(
        exerciseName: String,
        setNumber: Int,
        isLastSet: Bool,
        exercise: LoggingExercise
    ) -> CoachingMessage? {
        
        if isLastSet {
            return CoachingMessage(
                type: .success,
                title: "\(exerciseName) done",
                message: "All sets complete.",
                icon: "checkmark.circle.fill",
                duration: 3.0
            )
        }
        
        let definition = ExerciseLibrary.find(name: exerciseName)
        if setNumber == 2, let def = definition, def.isCompound, let cue = def.formCues.randomElement() {
            return CoachingMessage(
                type: .info,
                title: "Form check",
                message: cue,
                icon: "eye.fill",
                duration: 4.0
            )
        }
        
        return nil
    }
    
    // MARK: - Add Exercise from Library
    
    private func addExercise(_ definition: ExerciseDefinition) {
        exercises.append(buildLoggingExercise(
            name: definition.name,
            definition: definition,
            setCount: definition.defaultSets,
            plannedAmount: definition.defaultReps
        ))
    }
    
    /// One exercise ready to log: history, last performance, progression hint,
    /// and sets pre-filled from the last session. The measurement follows what
    /// was logged last time (so a carry switched to distance stays on distance),
    /// else the library default.
    private func buildLoggingExercise(
        name: String,
        definition: ExerciseDefinition?,
        setCount: Int,
        plannedAmount: Int,
        fallbackBodyweight: Bool = false
    ) -> LoggingExercise {
        let lastWorkout = WorkoutHistoryService.getLastWorkout(for: name, modelContext: modelContext)
        let lastPerformance = lastWorkout.map { WorkoutHistoryService.formatLastPerformance($0, unitFormatter: unitFormatter) } ?? ""
        let lastWeight = lastWorkout?.sets.sorted { $0.setNumber < $1.setNumber }.first?.weight
        let defaultMeasurement = definition?.measurement ?? .reps
        let measurement = lastWorkout?.loggedMeasurement ?? defaultMeasurement
        let isBodyweight = definition?.isBodyweight ?? fallbackBodyweight
        
        // Timed and distance work starts from last session's amount (hold longer,
        // carry further). Rep work keeps the planned reps, as before.
        var amount = measurement == defaultMeasurement ? plannedAmount : LoggingExercise.defaultAmount(for: measurement)
        if measurement != .reps,
           let first = lastWorkout?.sets.sorted(by: { $0.setNumber < $1.setNumber }).first,
           first.measurement == measurement {
            amount = first.amount(unitFormatter: unitFormatter)
        }
        
        var progressionSuggestion: String? = nil
        if let lastWorkout {
            let history = WorkoutHistoryService.getExerciseHistory(for: name, modelContext: modelContext, limit: 5)
            progressionSuggestion = WorkoutHistoryService.suggestProgression(
                for: lastWorkout,
                history: history,
                unitFormatter: unitFormatter
            ).recommendation
        }
        
        let sets = (0..<max(setCount, 1)).map { _ in
            LoggingSet(
                plannedWeight: lastWeight,
                plannedReps: amount,
                actualWeight: lastWeight,
                actualReps: amount,
                isBodyweight: isBodyweight,
                measurement: measurement
            )
        }
        
        return LoggingExercise(
            name: name,
            exerciseId: definition?.id,
            sets: sets,
            lastPerformance: lastPerformance,
            hasHistory: lastWorkout != nil,
            progressionSuggestion: progressionSuggestion,
            weightIncrement: definition?.weightIncrement ?? 5.0,
            isBodyweight: isBodyweight,
            measurement: measurement
        )
    }
    
    // MARK: - Swap Exercise (Fix 5)
    
    private func swapExercise(_ exercise: LoggingExercise, with alternative: ExerciseAlternatives.Alternative) {
        guard let index = exercises.firstIndex(where: { $0.id == exercise.id }) else { return }
        
        // Preserve set count from current exercise; completed sets stay as logged
        let setCount = exercises[index].sets.count
        let completedSets = exercises[index].sets.filter { $0.isCompleted }
        
        var swapped = buildLoggingExercise(
            name: alternative.name,
            definition: alternative.definition,
            setCount: setCount,
            plannedAmount: alternative.defaultReps
        )
        swapped.progressionSuggestion = nil
        for (i, done) in completedSets.enumerated() where i < swapped.sets.count {
            swapped.sets[i] = done
        }
        exercises[index] = swapped
        
        exerciseToSwap = nil
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }
    
    // MARK: - Delete Exercise (Fix 5)
    
    private func deleteExercise(_ exercise: LoggingExercise) {
        withAnimation(.easeInOut(duration: 0.25)) {
            exercises.removeAll { $0.id == exercise.id }
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
    
    // MARK: - Load from Plan
    
    private func loadFromPlanIfNeeded() {
        guard let plannedDay, plannedDay.dayType == "strength" else { return }
        loadWorkoutFromPlan(plannedDay)
    }
    
    private func loadWorkoutFromPlan(_ workout: PlannedWorkoutDay) {
        workoutName = workout.dayName
        
        exercises = workout.exercises
            .sorted { $0.orderIndex < $1.orderIndex }
            .map { planned -> LoggingExercise in
                buildLoggingExercise(
                    name: planned.name,
                    definition: ExerciseLibrary.findIncludingCustom(name: planned.name, modelContext: modelContext),
                    setCount: planned.targetSets,
                    plannedAmount: planned.targetRepsForLogging,
                    fallbackBodyweight: planned.isBodyweight
                )
            }
    }
    
    // MARK: - Save Workout
    
    private func saveWorkout() {
        // BUG-005: Guard against double-save — only execute once
        guard !hasCompleted else { return }
        hasCompleted = true
        isSaving = true
        Task { await performSave() }
    }
    
    private func performSave() async {
        let session = WorkoutSession(date: Date(), workoutName: workoutName)
        session.userProfile = userProfile
        session.notes = globalNotes.isEmpty ? nil : globalNotes
        
        var allPRs: [(exercise: String, prs: [PersonalRecord])] = []
        
        for (index, loggingExercise) in exercises.enumerated() {
            let completedSets = loggingExercise.sets.filter { $0.isCompleted }
            guard !completedSets.isEmpty else { continue }
            
            let exercise = Exercise(name: loggingExercise.name, orderIndex: index)
            exercise.workoutSession = session
            
            for (setIndex, loggingSet) in completedSets.enumerated() {
                let weight = loggingSet.isBodyweight ? nil : loggingSet.actualWeight
                let set: WorkoutSet
                switch loggingSet.measurement {
                case .reps:
                    set = WorkoutSet(
                        setNumber: setIndex + 1,
                        weight: weight,
                        reps: loggingSet.actualReps,
                        isBodyweight: loggingSet.isBodyweight
                    )
                case .time, .distance:
                    // Amount is seconds, or yards/meters in the display unit
                    set = WorkoutSet(
                        setNumber: setIndex + 1,
                        weight: weight,
                        isBodyweight: loggingSet.isBodyweight,
                        measurement: loggingSet.measurement,
                        amount: loggingSet.actualReps,
                        distanceMeters: unitFormatter.metersFromShortDistance(loggingSet.actualReps)
                    )
                }
                set.rpe = loggingSet.rpe
                set.exercise = exercise
                exercise.sets.append(set)
            }
            
            modelContext.insert(exercise)
            session.exercises.append(exercise)
        }
        
        session.totalVolume = session.exercises.reduce(0) { total, exercise in
            total + exercise.sets.reduce(0) { $0 + (($1.weight ?? 0) * Double($1.reps)) }
        }
        session.totalSets = session.exercises.reduce(0) { $0 + $1.sets.count }
        session.exerciseCount = session.exercises.count
        if let start = workoutStartTime {
            session.durationMinutes = Int(Date().timeIntervalSince(start) / 60)
        }
        
        modelContext.insert(session)
        
        for exercise in session.exercises {
            let prs = WorkoutHistoryService.detectPRs(for: exercise, modelContext: modelContext)
            if !prs.isEmpty {
                allPRs.append((exercise: exercise.name, prs: prs))
            }
        }
        
        // Mark the planned day done. Today's training card also treats any
        // strength session logged today as completion, so ad-hoc workouts count.
        if let plannedDay {
            plannedDay.isPrimaryCompleted = true
            plannedDay.isPrimaryCompletedDate = Date()
        }
        
        do {
            try modelContext.save()
            
            WorkoutDraftManager.clearDraft()
            SharedWorkoutStore.clear()
            WorkoutLiveActivityManager.shared.endActivity()
            
            // FEAT-002: End Apple Watch workout session and save to HealthKit
            await WorkoutSessionManager.shared.endWorkoutSession()
            
            await MainActor.run {
                isSaving = false
                if !allPRs.isEmpty {
                    detectedPRs = allPRs
                    showPRCelebration = true
                    // PRCelebrationView dismissal will call onComplete + dismiss
                } else {
                    onComplete?()
                    dismiss()
                }
            }
        } catch {
            print("❌ Failed to save workout: \(error)")
            await MainActor.run {
                isSaving = false
                // Reset hasCompleted so user can retry on error
                hasCompleted = false
            }
        }
    }
    
    // MARK: - Timed Sets
    
    private func startSetTimer(exerciseID: UUID, setIndex: Int) {
        guard let exIndex = exercises.firstIndex(where: { $0.id == exerciseID }),
              setIndex < exercises[exIndex].sets.count else { return }
        let exercise = exercises[exIndex]
        let target = max(exercise.sets[setIndex].actualReps, 1)
        
        hideKeyboard()
        activeSetTimer?.cancel()
        activeRestTimer = nil
        
        // A plank can be the first thing logged: start the workout clock and Live Activity here
        if workoutStartTime == nil {
            workoutStartTime = Date()
            WorkoutLiveActivityManager.shared.startActivity(
                workoutName: workoutName,
                exerciseName: exercise.name,
                totalSets: exercise.sets.count,
                totalExercises: exercises.count,
                nextWeight: exercise.sets[setIndex].actualWeight,
                nextReps: target,
                isBodyweight: exercise.isBodyweight,
                amountSuffix: amountSuffix(for: exercise.measurement)
            )
        }
        
        let timer = SetTimer(
            exerciseID: exerciseID,
            exerciseName: exercise.name,
            setIndex: setIndex,
            targetSeconds: target
        )
        timer.onFinish = { seconds in
            completeTimedSet(exerciseID: exerciseID, setIndex: setIndex, seconds: seconds)
        }
        withAnimation(.spring()) { activeSetTimer = timer }
        
        // Show the countdown on the lock screen too
        let completedExerciseCount = exercises.filter { ex in
            ex.sets.allSatisfy { $0.isCompleted } && !ex.sets.isEmpty
        }.count
        WorkoutLiveActivityManager.shared.startSetCountdown(
            exerciseName: exercise.name,
            currentSet: setIndex + 1,
            totalSets: exercise.sets.count,
            nextWeight: exercise.sets[setIndex].actualWeight,
            targetSeconds: target,
            isBodyweight: exercise.isBodyweight,
            workoutName: workoutName,
            totalExercises: exercises.count,
            completedExercises: completedExerciseCount,
            workoutStartTime: workoutStartTime,
            holdStart: timer.holdStart,
            holdEnd: timer.holdEnd
        )
        saveSharedState(currentExerciseName: exercise.name)
    }
    
    /// Start tapped on the lock screen: run the same countdown for the set the
    /// lock screen is showing, so it logs itself at zero.
    private func startTimedSetFromLockScreen() {
        syncFromSharedState()   // pick up sets already logged on the lock screen
        guard activeSetTimer == nil,
              let shared = SharedWorkoutStore.load(),
              let sharedExercise = shared.currentExercise,
              let exIndex = exercises.firstIndex(where: { $0.name == sharedExercise.name }),
              exercises[exIndex].measurement == .time,
              let setIndex = exercises[exIndex].sets.firstIndex(where: { !$0.isCompleted }) else { return }
        startSetTimer(exerciseID: exercises[exIndex].id, setIndex: setIndex)
    }
    
    /// Logs a timed set with the seconds actually held, then runs the normal
    /// set-completed flow (rest timer, Live Activity, draft).
    private func completeTimedSet(exerciseID: UUID, setIndex: Int, seconds: Int) {
        withAnimation(.spring()) { activeSetTimer = nil }
        guard let exIndex = exercises.firstIndex(where: { $0.id == exerciseID }),
              setIndex < exercises[exIndex].sets.count,
              !exercises[exIndex].sets[setIndex].isCompleted else { return }
        exercises[exIndex].sets[setIndex].actualReps = seconds
        exercises[exIndex].sets[setIndex].isCompleted = true
        handleSetCompleted(exerciseName: exercises[exIndex].name, setNumber: setIndex)
    }
    
    private func cancelSetTimer() {
        activeSetTimer?.cancel()
        withAnimation(.spring()) { activeSetTimer = nil }
        WorkoutLiveActivityManager.shared.clearSetCountdown()
    }
    
    /// Unit shown after the amount on the lock screen. nil for reps.
    private func amountSuffix(for measurement: MeasurementType) -> String? {
        switch measurement {
        case .reps: return nil
        case .time: return "s"
        case .distance: return " \(unitFormatter.shortDistanceUnit)"
        }
    }
    
    // MARK: - Helpers
    
    private func dayName(for dayOfWeek: Int) -> String {
        let days = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        guard dayOfWeek >= 0 && dayOfWeek < days.count else { return "" }
        return days[dayOfWeek]
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
// MARK: - Logging Data Models
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

struct LoggingExercise: Identifiable {
    let id = UUID()
    var name: String
    var exerciseId: String?
    var sets: [LoggingSet]
    var lastPerformance: String
    var hasHistory: Bool = true
    var progressionSuggestion: String?
    var weightIncrement: Double = 5.0
    var isBodyweight: Bool = false
    /// Reps, time, or distance. Sets carry their own copy; they match unless
    /// the measurement was switched mid-exercise (only allowed before any set is logged).
    var measurement: MeasurementType = .reps
    
    var isTimed: Bool { measurement == .time }
    
    /// Weight × reps for completed rep sets. Timed and distance sets add no tonnage.
    var completedVolume: Double {
        sets.filter { $0.isCompleted && $0.measurement == .reps }.reduce(0) { $0 + ($1.actualWeight ?? 0) * Double($1.actualReps) }
    }
    
    /// Starting amount when switching an exercise to a measurement.
    static func defaultAmount(for measurement: MeasurementType) -> Int {
        switch measurement {
        case .reps: return 10
        case .time: return 30
        case .distance: return 20
        }
    }
    
    var hasCompletedSets: Bool {
        sets.contains { $0.isCompleted }
    }
}

struct LoggingSet: Identifiable {
    let id = UUID()
    var plannedWeight: Double?
    /// The amount: reps, seconds (timed), or yards/meters in the display unit (distance).
    var plannedReps: Int
    var actualWeight: Double?
    var actualReps: Int
    var isBodyweight: Bool
    var measurement: MeasurementType = .reps
    var isCompleted: Bool = false
    var rpe: Int? = nil
    
    var isTimed: Bool { measurement == .time }
}

struct WorkoutStats {
    let totalExercises: Int
    let totalSets: Int
    let completedSets: Int
    let elapsedMinutes: Int
    let totalVolume: Double
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
// MARK: - Exercise Logging Card (with Swap + Delete)
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

struct ExerciseLoggingCard: View {
    @Binding var exercise: LoggingExercise
    let modelContext: ModelContext
    let onSetCompleted: (String, Int) -> Void
    /// Start the countdown for a timed set (set index).
    var onStartTimer: ((Int) -> Void)? = nil
    var onSwap: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil
    @Environment(\.unitFormatter) private var unitFormatter
    
    @State private var showDeleteConfirm = false
    
    private var hasAlternatives: Bool {
        ExerciseAlternatives.hasAlternatives(for: exercise.name)
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Exercise header with swap/delete actions
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.steadyTextFaint)
                
                Text(exercise.name)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.atlasText)
                    .lineLimit(2)
                
                Spacer(minLength: 8)
                
                if exercise.hasCompletedSets && exercise.completedVolume > 0 {
                    Text(unitFormatter.displayVolume(exercise.completedVolume))
                        .font(SteadyType.metric(12, weight: .medium))
                        .foregroundColor(.atlasTextMuted)
                }
                
                measurementMenu
                
                if hasAlternatives {
                    iconButton("arrow.triangle.2.circlepath") { onSwap?() }
                }
                iconButton("xmark") { showDeleteConfirm = true }
            }
            
            if !exercise.lastPerformance.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("Last").steadyLabel(.steadyTextFaint)
                        Text(exercise.lastPerformance)
                            .font(SteadyType.metric(13, weight: .regular))
                            .foregroundColor(.atlasTextMuted)
                    }
                    if let suggestion = exercise.progressionSuggestion {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("Next").steadyLabel(.steadyTextFaint)
                            Text(suggestion)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(.atlasPrimary)
                        }
                    }
                }
            }
            
            if !exercise.hasHistory {
                Text(firstTimeHint)
                    .font(SteadyType.caption)
                    .foregroundColor(.atlasTextMuted)
            }
            
            VStack(spacing: 4) {
                ForEach($exercise.sets.indices, id: \.self) { index in
                    SetLoggingRow(
                        set: $exercise.sets[index],
                        setNumber: index,
                        weightIncrement: exercise.weightIncrement,
                        isBodyweight: exercise.isBodyweight,
                        measurement: exercise.sets[index].measurement,
                        onCompleted: {
                            onSetCompleted(exercise.name, index)
                        },
                        onStartTimer: {
                            onStartTimer?(index)
                        }
                    )
                    .onChange(of: exercise.sets[index].actualWeight) { oldValue, newValue in
                        propagateWeight(from: index, oldValue: oldValue, newValue: newValue)
                    }
                    .onChange(of: exercise.sets[index].actualReps) { oldValue, newValue in
                        propagateReps(from: index, oldValue: oldValue, newValue: newValue)
                    }
                }
            }
            
            HStack {
                Button(action: addSet) {
                    Label("Add set", systemImage: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.atlasPrimary)
                }
                .buttonStyle(.plain)
                
                Spacer()
                
                if showFillRemaining {
                    Button(action: fillRemainingSets) {
                        Text("Fill remaining")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.atlasText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.steadyRaised)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 2)
        }
        .padding(14)
        .background(Color.atlasCardDark)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(exercise.hasCompletedSets ? Color.atlasPrimary.opacity(0.35) : Color.steadyHairline, lineWidth: 1)
        )
        .alert("Remove Exercise?", isPresented: $showDeleteConfirm) {
            Button("Remove", role: .destructive) { onDelete?() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(exercise.hasCompletedSets
                 ? "You have logged sets for \(exercise.name). Removing it will discard that data."
                 : "Remove \(exercise.name) from this workout?")
        }
    }
    
    private var firstTimeHint: String {
        switch exercise.measurement {
        case .reps: return "First time logging this. Start light and find your working weight."
        case .time: return "First time logging this. Hold with clean form and stop when it breaks down."
        case .distance: return "First time logging this. Pick a load you can move the whole way without stopping."
        }
    }
    
    private func iconButton(_ systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.atlasTextMuted)
                .frame(width: 30, height: 30)
                .background(Color.steadyRaised)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }
    
    private var showFillRemaining: Bool {
        let hasCompleted = exercise.sets.contains { $0.isCompleted }
        let hasUncompleted = exercise.sets.contains { !$0.isCompleted }
        return hasCompleted && hasUncompleted
    }
    
    // MARK: - Auto-fill Down Logic
    
    /// When weight changes on set N, propagate to subsequent sets that are uncompleted and still at default (0 or nil)
    private func propagateWeight(from index: Int, oldValue: Double?, newValue: Double?) {
        guard let newWeight = newValue else { return }
        for i in (index + 1)..<exercise.sets.count {
            guard !exercise.sets[i].isCompleted else { continue }
            // Only fill if the set is still at default (0 or nil = never manually edited)
            let currentWeight = exercise.sets[i].actualWeight ?? 0
            if currentWeight == 0 || currentWeight == (oldValue ?? 0) {
                exercise.sets[i].actualWeight = newWeight
            }
        }
    }
    
    /// When reps change on set N, propagate to subsequent sets that are uncompleted and still at their planned default
    private func propagateReps(from index: Int, oldValue: Int, newValue: Int) {
        for i in (index + 1)..<exercise.sets.count {
            guard !exercise.sets[i].isCompleted else { continue }
            // Only fill if the set still has the old value (i.e., hasn't been manually edited to something different)
            if exercise.sets[i].actualReps == oldValue {
                exercise.sets[i].actualReps = newValue
            }
        }
    }
    
    private func fillRemainingSets() {
        guard let sourceSet = exercise.sets.first(where: { $0.isCompleted }) else { return }
        
        for index in exercise.sets.indices {
            if !exercise.sets[index].isCompleted {
                exercise.sets[index].actualWeight = sourceSet.actualWeight
                exercise.sets[index].actualReps = sourceSet.actualReps
                exercise.sets[index].isCompleted = true
            }
        }
        
        if let lastIndex = exercise.sets.indices.last {
            onSetCompleted(exercise.name, lastIndex)
        }
        
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
    
    private func addSet() {
        let lastSet = exercise.sets.last
        exercise.sets.append(LoggingSet(
            plannedWeight: lastSet?.plannedWeight,
            plannedReps: lastSet?.plannedReps ?? LoggingExercise.defaultAmount(for: exercise.measurement),
            actualWeight: lastSet?.actualWeight,
            actualReps: lastSet?.actualReps ?? LoggingExercise.defaultAmount(for: exercise.measurement),
            isBodyweight: exercise.isBodyweight,
            measurement: exercise.measurement
        ))
    }
    
    // MARK: - Measurement (Reps / Time / Distance)
    
    /// Switch what this exercise tracks. Locked once a set is logged so one
    /// session never mixes measurements.
    private var measurementMenu: some View {
        Menu {
            Section("Track by") {
                ForEach(MeasurementType.allCases) { type in
                    Button {
                        switchMeasurement(to: type)
                    } label: {
                        if type == exercise.measurement {
                            Label(type.title, systemImage: "checkmark")
                        } else {
                            Text(type.title)
                        }
                    }
                }
            }
        } label: {
            Image(systemName: exercise.measurement.icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(exercise.hasCompletedSets ? .steadyTextFaint : .atlasTextMuted)
                .frame(width: 30, height: 30)
                .background(Color.steadyRaised)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .disabled(exercise.hasCompletedSets)
    }
    
    private func switchMeasurement(to type: MeasurementType) {
        guard type != exercise.measurement, !exercise.hasCompletedSets else { return }
        let definition = ExerciseLibrary.findIncludingCustom(name: exercise.name, modelContext: modelContext)
        let amount = definition?.measurement == type
            ? (definition?.defaultReps ?? LoggingExercise.defaultAmount(for: type))
            : LoggingExercise.defaultAmount(for: type)
        exercise.measurement = type
        for i in exercise.sets.indices {
            exercise.sets[i].measurement = type
            exercise.sets[i].plannedReps = amount
            exercise.sets[i].actualReps = amount
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
// MARK: - Exercise Swap Sheet
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

struct ExerciseSwapSheet: View {
    @Environment(\.dismiss) private var dismiss
    
    let exerciseName: String
    let onSelect: (ExerciseAlternatives.Alternative) -> Void
    
    private var alternatives: [ExerciseAlternatives.Alternative] {
        ExerciseAlternatives.alternatives(for: exerciseName)
    }
    
    var body: some View {
        NavigationView {
            ZStack {
                Color.atlasBackground.ignoresSafeArea()
                
                VStack(spacing: 0) {
                    // Current exercise header
                    VStack(spacing: 8) {
                        Text("Swap exercise")
                            .steadyLabel()
                        
                        Text(exerciseName)
                            .font(SteadyType.title)
                            .foregroundColor(.atlasText)
                        
                        if let def = ExerciseLibrary.find(name: exerciseName) {
                            Text("\(def.muscleGroup.rawValue) · \(def.category.rawValue)")
                                .font(SteadyType.caption)
                                .foregroundColor(.atlasTextMuted)
                        }
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 16)
                    
                    Rectangle().fill(Color.steadyHairline).frame(height: 1)
                    
                    if alternatives.isEmpty {
                        Spacer()
                        VStack(spacing: 12) {
                            Image(systemName: "questionmark.circle")
                                .font(.system(size: 36))
                                .foregroundColor(.atlasTextMuted)
                            Text("No alternatives found")
                                .font(.system(size: 16))
                                .foregroundColor(.atlasTextMuted)
                            Text("Pick a replacement from the full exercise list instead.")
                                .font(.system(size: 14))
                                .foregroundColor(.atlasTextMuted.opacity(0.7))
                        }
                        Spacer()
                    } else {
                        ScrollView {
                            VStack(spacing: 8) {
                                ForEach(alternatives) { alt in
                                    Button(action: {
                                        onSelect(alt)
                                        dismiss()
                                    }) {
                                        HStack(spacing: 12) {
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(alt.name)
                                                    .font(.system(size: 16, weight: .medium))
                                                    .foregroundColor(.atlasText)
                                                
                                                Text(alt.reason)
                                                    .font(.system(size: 13))
                                                    .foregroundColor(.atlasTextMuted)
                                                
                                                Text(alt.equipment)
                                                    .font(.system(size: 12, weight: .medium))
                                                    .foregroundColor(.steadyTextFaint)
                                            }
                                            
                                            Spacer()
                                            
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundColor(.steadyTextFaint)
                                        }
                                        .steadyPanel(padding: 14)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(PlainButtonStyle())
                                }
                            }
                            .padding(16)
                        }
                    }
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Cancel") { dismiss() }
                        .foregroundColor(.atlasTextMuted)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
// MARK: - Set Logging Row
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

struct SetLoggingRow: View {
    @Environment(\.unitFormatter) private var unitFormatter
    @Binding var set: LoggingSet
    let setNumber: Int
    let weightIncrement: Double   // always in lbs (from ExerciseDefinition)
    let isBodyweight: Bool
    let measurement: MeasurementType
    let onCompleted: () -> Void
    /// Timed sets only: start the countdown.
    var onStartTimer: (() -> Void)? = nil
    
    @State private var showRPESelector = false
    
    private var isTimed: Bool { measurement == .time }
    
    /// Weighted timed sets (carries) drop the amount steppers to fit the start button.
    private var showAmountSteppers: Bool { !(isTimed && !isBodyweight) }
    
    private var amountUnitLabel: String? {
        switch measurement {
        case .reps: return nil
        case .time: return "s"
        case .distance: return unitFormatter.shortDistanceUnit
        }
    }
    
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("\(setNumber + 1)")
                    .font(SteadyType.metric(14))
                    .foregroundColor(set.isCompleted ? .atlasText : .steadyTextFaint)
                    .frame(width: 20)
                
                if !set.isCompleted {
                    editableSetRow
                } else {
                    completedSetRow
                }
                
                Spacer()
                
                if isTimed && !set.isCompleted {
                    Button(action: { onStartTimer?() }) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.atlasPrimary)
                            .frame(width: 30, height: 30)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(Color.atlasPrimary.opacity(0.7), lineWidth: 1.5)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Start \(set.actualReps) second timer")
                }
                
                Button(action: toggleCompletion) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(set.isCompleted ? Color.atlasPrimary : Color.clear)
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(set.isCompleted ? Color.atlasPrimary : Color.atlasTextMuted.opacity(0.5), lineWidth: 1.5)
                        if set.isCompleted {
                            Image(systemName: "checkmark")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.atlasBackground)
                        }
                    }
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(set.isCompleted ? Color.steadyRaised : Color.clear)
            )
            
            if set.isCompleted && !showRPESelector && set.rpe == nil {
                Button(action: { withAnimation(.easeInOut(duration: 0.2)) { showRPESelector = true } }) {
                    Text("+ RPE")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.steadyTextFaint)
                        .padding(.top, 3)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 8)
            }
            
            if showRPESelector {
                rpeSelector
                    .transition(.opacity)
            }
            
            if set.isCompleted, let rpe = set.rpe, !showRPESelector {
                HStack {
                    Spacer()
                    Button(action: { withAnimation { showRPESelector = true } }) {
                        Text("RPE \(rpe)")
                            .font(SteadyType.metric(11))
                            .foregroundColor(.atlasTextMuted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.steadyRaised)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 8)
                }
                .padding(.top, 3)
            }
        }
    }
    
    // BUG-B: binding that converts lbs↔display unit for the weight TextField
    private var displayWeightBinding: Binding<Double?> {
        Binding(
            get: {
                guard let lbs = set.actualWeight else { return nil }
                return unitFormatter.fromLbs(lbs)
            },
            set: { newDisplayValue in
                guard let val = newDisplayValue else { return }
                set.actualWeight = unitFormatter.toLbs(val)
            }
        )
    }

    private var editableSetRow: some View {
        HStack(spacing: 6) {
            if !isBodyweight {
                stepperButton(label: "-\(unitFormatter.incrementLabel(weightIncrement))", action: {
                    let lbsIncrement = unitFormatter.weightIncrementInLbs
                    set.actualWeight = max(0, (set.actualWeight ?? 0) - lbsIncrement)
                })
                
                // BUG-B: show weight in display unit (kg or lbs), store as lbs
                TextField("0", value: displayWeightBinding, format: .number)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.center)
                    .frame(width: 50)
                    .padding(.vertical, 8)
                    .background(Color.steadyRaised)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.steadyHairline, lineWidth: 1))
                    .foregroundColor(.atlasText)
                    .font(SteadyType.metric(15, weight: .medium))
                
                stepperButton(label: "+\(unitFormatter.incrementLabel(weightIncrement))", action: {
                    let lbsIncrement = unitFormatter.weightIncrementInLbs
                    set.actualWeight = (set.actualWeight ?? 0) + lbsIncrement
                })
            } else if measurement == .reps {
                Text("BW")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.atlasTextMuted)
                    .frame(width: 30)
            }
            
            if !isBodyweight || measurement == .reps {
                Text("×")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.steadyTextFaint)
            }
            
            let step = measurement.amountStep
            
            if showAmountSteppers {
                stepperButton(label: "−\(step)", action: {
                    set.actualReps = max(0, set.actualReps - step)
                })
            }
            
            TextField("0", value: $set.actualReps, format: .number)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.center)
                .frame(width: measurement == .reps ? 36 : 44)
                .padding(.vertical, 8)
                .background(Color.steadyRaised)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.steadyHairline, lineWidth: 1))
                .foregroundColor(.atlasText)
                .font(SteadyType.metric(15, weight: .medium))
            
            if let unit = amountUnitLabel {
                Text(unit)
                    .font(SteadyType.caption)
                    .foregroundColor(.atlasTextMuted)
            }
            
            if showAmountSteppers {
                stepperButton(label: "+\(step)", action: {
                    set.actualReps += step
                })
            }
        }
    }
    
    /// Logged weight in the display unit (stored as lbs), without a trailing ".0".
    private var completedWeightText: String {
        let value = unitFormatter.fromLbs(set.actualWeight ?? 0)
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded() ? "\(Int(rounded))" : String(format: "%.1f", rounded)
    }
    
    private var completedSetRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if !isBodyweight {
                Text(completedWeightText)
                    .font(SteadyType.metric(16))
                    .foregroundColor(.atlasText)
                Text(unitFormatter.weightUnit)
                    .font(SteadyType.caption)
                    .foregroundColor(.atlasTextMuted)
            } else if measurement == .reps {
                Text("BW")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.atlasTextMuted)
            }
            
            if !isBodyweight || measurement == .reps {
                Text("×")
                    .font(.system(size: 14))
                    .foregroundColor(.steadyTextFaint)
            }
            
            switch measurement {
            case .reps:
                Text("\(set.actualReps)")
                    .font(SteadyType.metric(16))
                    .foregroundColor(.atlasText)
                Text("reps")
                    .font(SteadyType.caption)
                    .foregroundColor(.atlasTextMuted)
            case .time:
                Text(SetFormat.duration(set.actualReps))
                    .font(SteadyType.metric(16))
                    .foregroundColor(.atlasText)
            case .distance:
                Text("\(set.actualReps)")
                    .font(SteadyType.metric(16))
                    .foregroundColor(.atlasText)
                Text(unitFormatter.shortDistanceUnit)
                    .font(SteadyType.caption)
                    .foregroundColor(.atlasTextMuted)
            }
        }
    }
    
    private var rpeSelector: some View {
        HStack(spacing: 6) {
            ForEach([6, 7, 8, 9, 10], id: \.self) { rpe in
                Button(action: {
                    set.rpe = rpe
                    withAnimation(.easeInOut(duration: 0.2)) { showRPESelector = false }
                }) {
                    VStack(spacing: 2) {
                        Text("\(rpe)")
                            .font(SteadyType.metric(14))
                        Text(rpeLabel(rpe))
                            .font(.system(size: 9, weight: .medium))
                    }
                    .foregroundColor(set.rpe == rpe ? .atlasBackground : .atlasText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(set.rpe == rpe ? Color.atlasPrimary : Color.steadyRaised)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }
    
    private func toggleCompletion() {
        if !set.isCompleted {
            set.isCompleted = true
            onCompleted()
        } else {
            set.isCompleted = false
            set.rpe = nil
            showRPESelector = false
        }
    }
    
    private func stepperButton(label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(SteadyType.metric(12))
                .foregroundColor(.atlasText)
                .frame(width: 32, height: 32)
                .background(Color.steadyRaised.opacity(0.6))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.steadyHairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
    
    private func rpeLabel(_ rpe: Int) -> String {
        switch rpe {
        case 6: return "Easy"
        case 7: return "Mod"
        case 8: return "Hard"
        case 9: return "V.Hard"
        case 10: return "Max"
        default: return ""
        }
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
// MARK: - Exercise Picker (Library-based)
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

struct ExercisePickerView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    
    let existingExerciseNames: Set<String>
    let onSelect: (ExerciseDefinition) -> Void
    
    @State private var searchText = ""
    @State private var selectedGroup: MuscleGroup? = nil
    @State private var showCreateCustom = false
    
    private var filteredExercises: [ExerciseDefinition] {
        var results: [ExerciseDefinition]
        if !searchText.isEmpty {
            results = ExerciseLibrary.searchIncludingCustom(searchText, modelContext: modelContext)
        } else if let group = selectedGroup {
            let all = ExerciseLibrary.allIncludingCustom(modelContext: modelContext)
            results = all.filter { $0.muscleGroup == group }
        } else {
            results = ExerciseLibrary.allIncludingCustom(modelContext: modelContext)
        }
        return results
    }
    
    var body: some View {
        NavigationView {
            ZStack {
                Color.atlasBackground.ignoresSafeArea()
                
                VStack(spacing: 0) {
                    HStack {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.atlasTextMuted)
                        TextField("Search exercises", text: $searchText)
                            .foregroundColor(.atlasText)
                            .onChange(of: searchText) { _, _ in
                                if !searchText.isEmpty { selectedGroup = nil }
                            }
                        if !searchText.isEmpty {
                            Button(action: { searchText = "" }) {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.atlasTextMuted)
                            }
                        }
                    }
                    .padding(12)
                    .background(Color.steadyRaised)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.steadyHairline, lineWidth: 1))
                    .padding(.horizontal)
                    .padding(.top)
                    
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            groupTab(label: "All", icon: "list.bullet", isSelected: selectedGroup == nil) {
                                selectedGroup = nil
                                searchText = ""
                            }
                            ForEach(MuscleGroup.allCases.sorted { $0.sortOrder < $1.sortOrder }) { group in
                                groupTab(
                                    label: group.shortName,
                                    icon: group.icon,
                                    isSelected: selectedGroup == group
                                ) {
                                    selectedGroup = group
                                    searchText = ""
                                }
                            }
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 10)
                    }
                    
                    List {
                        // Create Custom Exercise button — always visible at top
                        Section {
                            Button {
                                showCreateCustom = true
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "plus")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundColor(.atlasPrimary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Create Custom Exercise")
                                            .font(SteadyType.bodyEmphasis)
                                            .foregroundColor(.atlasText)
                                        Text("Add an exercise not in the library")
                                            .font(.system(size: 12))
                                            .foregroundColor(.atlasTextMuted)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(.atlasTextMuted.opacity(0.5))
                                }
                            }
                            .listRowBackground(Color.atlasCardDark)
                            .listRowSeparatorTint(Color.steadyHairline)
                        }
                        
                        ForEach(filteredExercises) { exercise in
                            let isAlreadyAdded = existingExerciseNames.contains(exercise.name)
                            let isCustom = ExerciseLibrary.isCustomExercise(id: exercise.id)
                            
                            Button(action: {
                                guard !isAlreadyAdded else { return }
                                onSelect(exercise)
                                dismiss()
                            }) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(exercise.name)
                                                .font(.system(size: 15, weight: .medium))
                                                .foregroundColor(isAlreadyAdded ? .atlasTextMuted.opacity(0.4) : .atlasText)
                                            
                                            if isCustom {
                                                Text("Custom")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundColor(.atlasAmber)
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 1)
                                                    .background(Color.atlasAmber.opacity(0.15))
                                                    .cornerRadius(4)
                                            }
                                        }
                                        HStack(spacing: 8) {
                                            Text(exercise.equipment.rawValue)
                                                .font(.system(size: 12))
                                            Text("•")
                                                .font(.system(size: 10))
                                            Text(exercise.category.rawValue)
                                                .font(.system(size: 12))
                                            if exercise.isUnilateral {
                                                Text("•")
                                                    .font(.system(size: 10))
                                                Text("Unilateral")
                                                    .font(.system(size: 12))
                                            }
                                            if exercise.measurement != .reps {
                                                Text("•")
                                                    .font(.system(size: 10))
                                                Text(exercise.measurement == .time ? "Timed" : "Distance")
                                                    .font(.system(size: 12))
                                            }
                                        }
                                        .foregroundColor(isAlreadyAdded ? .atlasTextMuted.opacity(0.3) : .atlasTextMuted)
                                    }
                                    Spacer()
                                    if isAlreadyAdded {
                                        Text("Added")
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundColor(.atlasTextMuted.opacity(0.4))
                                    }
                                }
                            }
                            .disabled(isAlreadyAdded)
                            .listRowBackground(Color.atlasBackground)
                            .listRowSeparatorTint(Color.steadyHairline)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .navigationTitle("Add Exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { dismiss() }
                        .foregroundColor(.atlasTextMuted)
                }
            }
            .sheet(isPresented: $showCreateCustom) {
                CreateCustomExerciseView(
                    onCreated: { definition in
                        onSelect(definition)
                        dismiss()
                    },
                    prefillName: searchText
                )
            }
        }
    }
    
    /// Flat filter chip, matching the Lifts list. `icon` is kept for callers but no longer drawn.
    private func groupTab(label: String, icon: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(isSelected ? .atlasText : .atlasTextMuted)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(isSelected ? Color.steadyRaised : Color.atlasCardDark)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(isSelected ? Color.atlasPrimary.opacity(0.6) : Color.steadyHairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
// MARK: - Drag and Drop Delegate
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

struct ExerciseDropDelegate: DropDelegate {
    let exercise: LoggingExercise
    @Binding var exercises: [LoggingExercise]
    @Binding var draggingExercise: LoggingExercise?
    
    func performDrop(info: DropInfo) -> Bool {
        draggingExercise = nil
        return true
    }
    
    func dropEntered(info: DropInfo) {
        guard let dragging = draggingExercise,
              dragging.id != exercise.id,
              let from = exercises.firstIndex(where: { $0.id == dragging.id }),
              let to = exercises.firstIndex(where: { $0.id == exercise.id }) else { return }
        
        withAnimation(.spring()) {
            exercises.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
// MARK: - Coaching Message
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

struct CoachingMessage: Identifiable {
    let id = UUID()
    let type: MessageType
    let title: String
    let message: String
    let icon: String
    let duration: Double
    
    enum MessageType {
        case success, warning, info
        var color: Color {
            switch self {
            case .success: return .atlasPrimary
            case .warning: return .atlasAmber
            case .info: return .atlasAccent
            }
        }
    }
}

struct CoachingMessageCard: View {
    let message: CoachingMessage
    let onDismiss: () -> Void
    
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Rectangle()
                .fill(message.type.color)
                .frame(width: 3)
            
            VStack(alignment: .leading, spacing: 3) {
                Text(message.title)
                    .font(SteadyType.bodyEmphasis)
                    .foregroundColor(.atlasText)
                Text(message.message)
                    .font(SteadyType.caption)
                    .foregroundColor(.atlasTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            
            Spacer(minLength: 8)
            
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.atlasTextMuted)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
        .background(Color.steadyRaised)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.steadyHairline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
// MARK: - Rest Timer
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

class RestTimer: ObservableObject {
    @Published var remainingSeconds: Int
    @Published var isRunning: Bool = true
    let duration: Int
    let exerciseName: String
    let setNumber: Int
    
    private var timer: Timer?
    private var backgroundDate: Date?
    private let backgroundManager = BackgroundTimerManager.shared
    
    init(duration: Int, exerciseName: String, setNumber: Int) {
        self.duration = duration
        self.remainingSeconds = duration
        self.exerciseName = exerciseName
        self.setNumber = setNumber
        
        backgroundManager.enableBackgroundTimer()
        backgroundManager.preventScreenSleep()
        backgroundManager.beginBackgroundTask()
        
        requestNotificationPermissionIfNeeded()
        setupLifecycleObservers()
        startTimer()
    }
    
    private func requestNotificationPermissionIfNeeded() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            if settings.authorizationStatus == .notDetermined {
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
            }
        }
    }
    
    private func setupLifecycleObservers() {
        NotificationCenter.default.addObserver(self, selector: #selector(appDidEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appWillEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
    }
    
    @objc private func appDidEnterBackground() {
        backgroundDate = Date()
        timer?.invalidate()
        timer = nil
    }
    
    @objc private func appWillEnterForeground() {
        if let bgDate = backgroundDate {
            let elapsed = Int(Date().timeIntervalSince(bgDate))
            remainingSeconds = max(0, remainingSeconds - elapsed)
            if remainingSeconds == 0 {
                complete()
                return
            }
        }
        backgroundDate = nil
        startTimer()
    }
    
    func startTimer() {
        isRunning = true
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if self.remainingSeconds > 0 {
                self.remainingSeconds -= 1
            } else {
                self.complete()
            }
        }
        RunLoop.current.add(timer!, forMode: .common)
    }
    
    func pause() {
        isRunning = false
        timer?.invalidate()
        timer = nil
        backgroundManager.allowScreenSleep()
    }
    
    func resume() {
        backgroundManager.preventScreenSleep()
        startTimer()
    }
    
    func addTime(_ seconds: Int) {
        remainingSeconds += seconds
        if !isRunning {
            backgroundManager.preventScreenSleep()
            startTimer()
        }
    }
    
    private func complete() {
        timer?.invalidate()
        timer = nil
        isRunning = false
        SetTimer.timeUpAlert()
        
        if UIApplication.shared.applicationState != .active {
            sendCompletionNotification()
        }
    }
    
    private func sendCompletionNotification() {
        let content = UNMutableNotificationContent()
        content.title = "Rest Complete"
        content.body = "Ready for \(exerciseName) — Set \(setNumber + 1)"
        content.sound = .default
        
        let request = UNNotificationRequest(
            identifier: "rest-timer-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }
    
    deinit {
        timer?.invalidate()
        backgroundManager.disableBackgroundTimer()
        backgroundManager.allowScreenSleep()
        backgroundManager.endBackgroundTask()
        NotificationCenter.default.removeObserver(self)
    }
}

// MARK: - Rest Timer Card

struct RestTimerCard: View {
    @ObservedObject var timer: RestTimer
    let onDismiss: () -> Void
    let onAddTime: () -> Void
    
    private var progress: Double {
        guard timer.duration > 0 else { return 0 }
        return 1.0 - (Double(timer.remainingSeconds) / Double(timer.duration))
    }
    
    private var isComplete: Bool { timer.remainingSeconds == 0 }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(isComplete ? "Rest done" : "Rest")
                    .steadyLabel(isComplete ? .atlasPrimary : .atlasTextMuted)
                Spacer()
                Button(action: onDismiss) {
                    Text(isComplete ? "Dismiss" : "Skip")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.atlasTextMuted)
                }
                .buttonStyle(.plain)
            }
            
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(timeString(timer.remainingSeconds))
                        .font(SteadyType.metric(40))
                        .foregroundColor(isComplete ? .atlasPrimary : .atlasText)
                    Text("Next: \(timer.exerciseName), set \(timer.setNumber + 1)")
                        .font(SteadyType.caption)
                        .foregroundColor(.atlasTextMuted)
                        .lineLimit(1)
                }
                
                Spacer()
                
                if !isComplete {
                    Button(action: { timer.isRunning ? timer.pause() : timer.resume() }) {
                        Image(systemName: timer.isRunning ? "pause.fill" : "play.fill")
                            .font(.system(size: 15))
                            .foregroundColor(.atlasText)
                            .frame(width: 44, height: 40)
                            .background(Color.atlasCardDark)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.steadyHairline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    
                    Button(action: onAddTime) {
                        Text("+30s")
                            .font(SteadyType.metric(13))
                            .foregroundColor(.atlasText)
                            .frame(width: 52, height: 40)
                            .background(Color.atlasCardDark)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.steadyHairline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.atlasCardDark)
                    Rectangle()
                        .fill(Color.atlasPrimary)
                        .frame(width: geo.size.width * progress)
                        .animation(.linear(duration: 1), value: progress)
                }
            }
            .frame(height: 3)
            .clipShape(RoundedRectangle(cornerRadius: 1.5))
        }
        .padding(14)
        .background(Color.steadyRaised)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isComplete ? Color.atlasPrimary.opacity(0.6) : Color.steadyHairline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
    }
    
    private func timeString(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
// MARK: - Set Timer (timed sets)
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
//
// Tap play on a timed set: 3 seconds to get into position, then a countdown
// from the set's target. At zero the set logs itself with the target time, so
// nothing needs touching mid-plank. Stop early logs the seconds actually held.
// Date-based, so backgrounding the app doesn't lose time; a local notification
// fires at zero if the app isn't in front.

final class SetTimer: ObservableObject {
    enum Phase { case getReady, holding, done }
    
    static let leadInSeconds = 3
    
    let exerciseID: UUID
    let exerciseName: String
    let setIndex: Int
    let targetSeconds: Int
    let holdStart: Date
    let holdEnd: Date
    
    /// Called once with the seconds held.
    var onFinish: ((Int) -> Void)?
    
    @Published private(set) var now = Date()
    
    private var ticker: Timer?
    private var isFinished = false
    private var lastCueSecond: Int?
    private let backgroundManager = BackgroundTimerManager.shared
    
    init(exerciseID: UUID, exerciseName: String, setIndex: Int, targetSeconds: Int) {
        self.exerciseID = exerciseID
        self.exerciseName = exerciseName
        self.setIndex = setIndex
        self.targetSeconds = targetSeconds
        let start = Date().addingTimeInterval(TimeInterval(Self.leadInSeconds))
        self.holdStart = start
        self.holdEnd = start.addingTimeInterval(TimeInterval(targetSeconds))
        
        backgroundManager.preventScreenSleep()
        scheduleNotification()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }
    
    var phase: Phase {
        if isFinished || now >= holdEnd { return .done }
        return now < holdStart ? .getReady : .holding
    }
    
    /// 3, 2, 1 before the hold starts.
    var leadInRemaining: Int { max(Int(ceil(holdStart.timeIntervalSince(now))), 0) }
    
    /// Seconds left in the hold, counting down.
    var remaining: Int { max(Int(ceil(holdEnd.timeIntervalSince(now))), 0) }
    
    /// Whole seconds held so far.
    var elapsed: Int { max(Int(now.timeIntervalSince(holdStart)), 0) }
    
    var progress: Double {
        guard phase != .getReady, targetSeconds > 0 else { return 0 }
        return min(now.timeIntervalSince(holdStart) / Double(targetSeconds), 1)
    }
    
    private func tick() {
        now = Date()
        guard !isFinished else { return }
        
        if now >= holdEnd {
            finish(seconds: targetSeconds)
            return
        }
        
        // Haptic cues: each lead-in second, the start of the hold, and the last 3 seconds
        var cue: Int? = nil
        if phase == .getReady {
            cue = 100 + leadInRemaining
        } else if remaining <= 3 || elapsed == 0 {
            cue = remaining
        }
        if let cue, cue != lastCueSecond {
            lastCueSecond = cue
            let style: UIImpactFeedbackGenerator.FeedbackStyle = (phase == .holding && elapsed == 0) ? .heavy : .light
            UIImpactFeedbackGenerator(style: style).impactOccurred()
        }
    }
    
    /// Stop now and log what was held. Returns false (and cancels) when
    /// stopped during the lead-in, since nothing was held yet.
    @discardableResult
    func stopEarly() -> Bool {
        guard !isFinished else { return false }
        now = Date()
        if phase == .getReady || elapsed < 1 {
            cancel()
            onFinish = nil
            return false
        }
        finish(seconds: min(elapsed, targetSeconds))
        return true
    }
    
    func cancel() {
        guard !isFinished else { return }
        isFinished = true
        teardown()
    }
    
    private func finish(seconds: Int) {
        isFinished = true
        teardown()
        Self.timeUpAlert()
        let handler = onFinish
        onFinish = nil
        handler?(seconds)
    }
    
    private func teardown() {
        ticker?.invalidate()
        ticker = nil
        backgroundManager.allowScreenSleep()
        TimedSetAlert.cancel()
    }
    
    /// Time's up (hold or rest): four long vibrations with heavy taps between,
    /// plus a chime. Strong enough to feel through a pocket mid-carry, and it
    /// vibrates even with the ringer on silent.
    static func timeUpAlert() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        AudioServicesPlaySystemSound(1007)
        for delay in [0.0, 0.6, 1.2, 1.8] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred(intensity: 1.0)
            }
        }
    }
    
    private func scheduleNotification() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            if settings.authorizationStatus == .notDetermined {
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
            }
        }
        // Fires with sound and vibration if the phone is locked or the app is
        // suspended when the hold ends; the in-app alert covers the rest.
        TimedSetAlert.schedule(exerciseName: exerciseName, setNumber: setIndex + 1, seconds: targetSeconds, at: holdEnd)
    }
    
    deinit {
        ticker?.invalidate()
    }
}

// MARK: - Set Timer Card

struct SetTimerCard: View {
    @ObservedObject var timer: SetTimer
    let onStop: () -> Void
    let onCancel: () -> Void
    
    private var bigText: String {
        switch timer.phase {
        case .getReady: return "\(max(timer.leadInRemaining, 1))"
        case .holding, .done: return String(format: "%d:%02d", timer.remaining / 60, timer.remaining % 60)
        }
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(timer.phase == .getReady ? "Get set" : "Hold")
                    .steadyLabel(timer.phase == .getReady ? .atlasTextMuted : .atlasPrimary)
                Spacer()
                Button(action: onCancel) {
                    Text("Cancel")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.atlasTextMuted)
                }
                .buttonStyle(.plain)
            }
            
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(bigText)
                        .font(SteadyType.metric(40))
                        .foregroundColor(timer.phase == .getReady ? .atlasTextMuted : .atlasText)
                        .contentTransition(.numericText())
                    Text("\(timer.exerciseName), set \(timer.setIndex + 1) · target \(SetFormat.duration(timer.targetSeconds))")
                        .font(SteadyType.caption)
                        .foregroundColor(.atlasTextMuted)
                        .lineLimit(1)
                }
                
                Spacer()
                
                Button(action: onStop) {
                    Text(timer.phase == .getReady ? "Stop" : "Stop · \(SetFormat.duration(timer.elapsed))")
                        .font(SteadyType.metric(13))
                        .foregroundColor(.atlasText)
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .background(Color.atlasCardDark)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.steadyHairline, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.atlasCardDark)
                    Rectangle()
                        .fill(Color.atlasPrimary)
                        .frame(width: geo.size.width * timer.progress)
                        .animation(.linear(duration: 0.2), value: timer.progress)
                }
            }
            .frame(height: 3)
            .clipShape(RoundedRectangle(cornerRadius: 1.5))
        }
        .padding(14)
        .background(Color.steadyRaised)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.atlasPrimary.opacity(timer.phase == .holding ? 0.6 : 0.25), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
    }
}

// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
// MARK: - Keyboard Dismissal
// ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

extension View {
    func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

#Preview {
    WorkoutLogView()
}