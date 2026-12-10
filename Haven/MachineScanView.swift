import SwiftUI
import SwiftData
import PhotosUI
import UIKit
import Vision

// MARK: - Machine Label Reader
// Reads text off a photo with Apple's on-device Vision text recognizer.
// Runs offline; the photo is never saved or sent anywhere.

enum MachineLabelReader {

    static func readLines(from image: UIImage) async -> [RecognizedTextLine] {
        await Task.detached(priority: .userInitiated) {
            recognize(image)
        }.value
    }

    private static func recognize(_ image: UIImage) -> [RecognizedTextLine] {
        guard let cgImage = image.cgImage else { return [] }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.customWords = [
            "Pulldown", "Pushdown", "Pullover", "Biceps", "Triceps", "Pec", "Delt",
            "Abduction", "Adduction", "Abductor", "Adductor", "Kickback", "Torso",
        ]

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: cgOrientation(image.imageOrientation), options: [:])
        do {
            try handler.perform([request])
        } catch {
            print("❌ Machine label read failed: \(error)")
            return []
        }

        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return RecognizedTextLine(
                text: candidate.string,
                confidence: candidate.confidence,
                height: Double(observation.boundingBox.height),
                top: Double(observation.boundingBox.maxY)
            )
        }
    }

    private static func cgOrientation(_ orientation: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch orientation {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }
}

// MARK: - Machine Scan View
// Opened from the workout log's Scan button. Opens the camera straight away;
// after a photo it shows the library matches for the machine's name plate,
// or offers a custom exercise named after the label.

struct MachineScanView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    let existingExerciseNames: Set<String>
    let onSelect: (ExerciseDefinition) -> Void

    private enum Phase {
        case waiting
        case reading
        case done(MachineLabelScanResult)
    }

    @State private var phase: Phase = .waiting
    @State private var photo: UIImage?
    @State private var showCamera = false
    @State private var pickerItem: PhotosPickerItem?
    @State private var showCreateCustom = false
    @State private var didAutoOpenCamera = false

    private var cameraAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.atlasBackground.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        photoPreview
                        content
                        captureButtons
                    }
                    .padding(20)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("SCAN MACHINE")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.atlasTextMuted)
                        .tracking(1.5)
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { dismiss() }
                        .foregroundColor(.atlasTextMuted)
                }
            }
            .fullScreenCover(isPresented: $showCamera) {
                CameraView(image: $photo)
                    .ignoresSafeArea()
            }
            .sheet(isPresented: $showCreateCustom) {
                CreateCustomExerciseView(
                    onCreated: { definition in
                        onSelect(definition)
                        dismiss()
                    },
                    prefillName: suggestedName ?? "",
                    prefillMuscleGroup: closestGuess?.muscleGroup,
                    prefillEquipment: .machine,
                    prefillCategory: closestGuess?.category
                )
            }
            .onChange(of: photo) { _, newPhoto in
                guard let newPhoto else { return }
                read(newPhoto)
            }
            .onChange(of: pickerItem) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        photo = image
                    }
                    pickerItem = nil
                }
            }
            .task {
                // Straight to the camera: one tap from the log to the shutter
                guard !didAutoOpenCamera, cameraAvailable else { return }
                didAutoOpenCamera = true
                try? await Task.sleep(nanoseconds: 350_000_000)
                showCamera = true
            }
        }
    }

    // MARK: Sections

    @ViewBuilder
    private var photoPreview: some View {
        if let photo {
            Image(uiImage: photo)
                .resizable()
                .scaledToFill()
                .frame(maxWidth: .infinity)
                .frame(height: 160)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.steadyHairline, lineWidth: 1)
                )
        }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .waiting:
            VStack(alignment: .leading, spacing: 8) {
                Text("Photograph the name plate")
                    .font(SteadyType.title)
                    .foregroundColor(.atlasText)
                Text("Fill the frame with the machine's name, square-on and out of the glare. The label is read on your phone and the photo isn't kept.")
                    .font(SteadyType.body)
                    .foregroundColor(.atlasTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .reading:
            HStack(spacing: 10) {
                ProgressView().tint(.atlasTextMuted)
                Text("Reading label…")
                    .font(SteadyType.body)
                    .foregroundColor(.atlasTextMuted)
            }
            .padding(.vertical, 8)

        case .done(let result):
            resultSection(result)
        }
    }

    @ViewBuilder
    private func resultSection(_ result: MachineLabelScanResult) -> some View {
        if result.foundNoText {
            VStack(alignment: .leading, spacing: 8) {
                Text("No label found")
                    .font(SteadyType.title)
                    .foregroundColor(.atlasText)
                Text("Get closer to the machine's name and keep the phone square to it. Glare and steep angles make the text unreadable.")
                    .font(SteadyType.body)
                    .foregroundColor(.atlasTextMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            VStack(alignment: .leading, spacing: 14) {
                if let label = suggestedName {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Label").steadyLabel()
                        Text(label)
                            .font(SteadyType.title)
                            .foregroundColor(.atlasText)
                    }
                }

                if result.matches.isEmpty {
                    Text("Not in the library yet.")
                        .font(SteadyType.body)
                        .foregroundColor(.atlasTextMuted)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(result.matches.count == 1 ? "Match" : "Matches").steadySectionHeader()
                        VStack(spacing: 0) {
                            ForEach(Array(result.matches.enumerated()), id: \.element.id) { index, match in
                                if index > 0 {
                                    Rectangle().fill(Color.steadyHairline).frame(height: 1)
                                }
                                matchRow(match, isBest: index == 0)
                            }
                        }
                        .steadyPanel(padding: 0)
                    }
                }

                if let name = suggestedName, !name.isEmpty {
                    Button {
                        showCreateCustom = true
                    } label: {
                        Label(result.matches.isEmpty ? "Create “\(name)”" : "None of these? Create “\(name)”", systemImage: "plus")
                    }
                    .buttonStyle(SteadySecondaryButtonStyle())
                }
            }
        }
    }

    private func matchRow(_ match: MachineLabelMatch, isBest: Bool) -> some View {
        let definition = match.definition
        let isAdded = existingExerciseNames.contains(definition.name)
        return Button {
            guard !isAdded else { return }
            onSelect(definition)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(definition.name)
                        .font(isBest ? SteadyType.bodyEmphasis : SteadyType.body)
                        .foregroundColor(isAdded ? .atlasTextMuted.opacity(0.5) : .atlasText)
                    Text("\(definition.muscleGroup.rawValue) · \(definition.equipment.rawValue)")
                        .font(SteadyType.caption)
                        .foregroundColor(.atlasTextMuted)
                }
                Spacer()
                if isAdded {
                    Text("Added")
                        .font(SteadyType.caption)
                        .foregroundColor(.atlasTextMuted.opacity(0.6))
                } else {
                    Text("Add")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(isBest ? .atlasBackground : .atlasText)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(isBest ? Color.atlasPrimary : Color.steadyRaised)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isAdded)
    }

    private var captureButtons: some View {
        HStack(spacing: 10) {
            if cameraAvailable {
                Button {
                    showCamera = true
                } label: {
                    Label(photo == nil ? "Take photo" : "Retake", systemImage: "camera")
                }
                .buttonStyle(SteadySecondaryButtonStyle())
            }
            PhotosPicker(selection: $pickerItem, matching: .images) {
                Label("Photos", systemImage: "photo.on.rectangle")
            }
            .buttonStyle(SteadySecondaryButtonStyle())
        }
        .disabled(isReading)
    }

    // MARK: Logic

    private var isReading: Bool {
        if case .reading = phase { return true }
        return false
    }

    private var scanResult: MachineLabelScanResult? {
        if case .done(let result) = phase { return result }
        return nil
    }

    private var suggestedName: String? { scanResult?.suggestedName }

    private var closestGuess: ExerciseDefinition? {
        scanResult?.matches.first?.definition ?? scanResult?.closest
    }

    private func read(_ image: UIImage) {
        phase = .reading
        let candidates = ExerciseLibrary.allIncludingCustom(modelContext: modelContext)
        Task {
            let lines = await MachineLabelReader.readLines(from: image)
            let result = MachineLabelMatcher.match(lines: lines, candidates: candidates)
            phase = .done(result)
        }
    }
}
