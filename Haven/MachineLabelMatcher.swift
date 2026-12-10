import Foundation

// MARK: - Machine Label Matcher
// Turns the text read off a gym machine's name plate ("PRECOR / BICEPS CURL")
// into exercises from the library. Pure rules, no AI, no network:
//
// 1. Normalize each line: lowercase, drop brand names and model numbers,
//    fold plurals and synonyms ("Biceps" → "bicep", "Flyes" → "fly").
// 2. Score each line (and each pair of neighbouring lines) against every
//    exercise name and every alias in `aliases`, by shared words. Small
//    OCR slips ("CURI") still count as a word match.
// 3. Bigger text wins ties: the name plate is the largest text on a machine.
//
// Anything under `matchThreshold` is not offered as a match; the caller then
// offers to create a custom exercise named after the label.

/// One line of text found in the photo.
struct RecognizedTextLine {
    let text: String
    /// Recognizer confidence, 0...1.
    let confidence: Float
    /// Height of the line's box as a fraction of the image height.
    let height: Double
    /// Top edge of the line's box, 0 (bottom of image) ... 1 (top).
    let top: Double
}

struct MachineLabelMatch: Identifiable {
    let definition: ExerciseDefinition
    let score: Double
    /// The label text this match came from, as read.
    let matchedText: String
    var id: String { definition.id }
}

struct MachineLabelScanResult {
    /// Best first, at most `maxMatches`.
    let matches: [MachineLabelMatch]
    /// The label as a clean exercise name ("Biceps Curl"), for custom creation.
    let suggestedName: String?
    /// Closest exercise even when it is under the threshold: used to guess the
    /// muscle group and type when creating a custom exercise.
    let closest: ExerciseDefinition?
    /// True when the photo had no readable text at all.
    let foundNoText: Bool

    static let empty = MachineLabelScanResult(matches: [], suggestedName: nil, closest: nil, foundNoText: true)
}

enum MachineLabelMatcher {

    static let matchThreshold = 0.6
    static let maxMatches = 3

    // MARK: Public

    static func match(lines rawLines: [RecognizedTextLine], candidates: [ExerciseDefinition]) -> MachineLabelScanResult {
        let lines = rawLines
            .filter { $0.confidence >= 0.3 }
            .sorted { $0.top > $1.top }
            .map { NormalizedLine(raw: $0) }
            .filter { !$0.tokens.isEmpty && !$0.isWebOrLegal }

        guard !lines.isEmpty else { return .empty }

        let maxHeight = lines.map(\.height).max() ?? 1

        // Single lines plus neighbouring pairs ("SEATED" over "LEG CURL")
        var probes: [Probe] = lines.map { Probe(tokens: $0.tokens, text: $0.text, height: $0.height) }
        if lines.count > 1 {
            for i in 0..<(lines.count - 1) {
                let a = lines[i], b = lines[i + 1]
                guard a.tokens.count + b.tokens.count <= 6 else { continue }
                probes.append(Probe(tokens: a.tokens + b.tokens, text: a.text + " " + b.text, height: min(a.height, b.height)))
            }
        }

        let targets = buildTargets(candidates)
        // Words that are real exercise vocabulary only match exactly, so
        // "abduction" never passes for "adduction" or "hack" for "back".
        let vocabulary = Set(targets.flatMap(\.tokens))

        var best: [String: MachineLabelMatch] = [:]
        var closest: (definition: ExerciseDefinition, score: Double)?

        for probe in probes {
            let prominence = 0.85 + 0.15 * (probe.height / maxHeight)
            for target in targets {
                var score = similarity(label: probe.tokens, name: target.tokens, vocabulary: vocabulary)
                guard score > 0 else { continue }
                if target.definition.equipment == .machine { score += 0.05 }
                score *= prominence

                if closest == nil || score > closest!.score {
                    closest = (target.definition, score)
                }
                guard score >= matchThreshold else { continue }
                if let existing = best[target.definition.id], existing.score >= score { continue }
                best[target.definition.id] = MachineLabelMatch(definition: target.definition, score: score, matchedText: probe.text)
            }
        }

        let matches = best.values
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.definition.name < $1.definition.name }
            .prefix(maxMatches)

        let labelText = matches.first?.matchedText ?? titleLine(lines)?.text

        return MachineLabelScanResult(
            matches: Array(matches),
            suggestedName: labelText.map { displayName(from: $0) },
            closest: (closest?.score ?? 0) >= 0.3 ? closest?.definition : nil,
            foundNoText: false
        )
    }

    // MARK: Aliases
    // Common machine name plates → library exercise IDs. Written naturally;
    // they're normalized the same way as label text before matching.

    static let aliases: [(label: String, exerciseID: String)] = [
        // Chest
        ("Chest Press", "machine-chest-press"),
        ("Seated Chest Press", "machine-chest-press"),
        ("Vertical Chest Press", "machine-chest-press"),
        ("Incline Press", "machine-incline-press"),
        ("Incline Chest Press", "machine-incline-press"),
        ("Pec Fly", "pec-deck"),
        ("Pec Deck", "pec-deck"),
        ("Chest Fly", "pec-deck"),
        ("Butterfly", "pec-deck"),
        ("Fly", "pec-deck"),
        ("Cable Crossover", "cable-flyes"),
        ("Crossover", "cable-flyes"),
        // Back
        ("Rear Delt", "reverse-pec-deck"),
        ("Rear Deltoid", "reverse-pec-deck"),
        ("Reverse Fly", "reverse-pec-deck"),
        ("Rear Fly", "reverse-pec-deck"),
        ("Row", "machine-seated-row"),
        ("Seated Row", "machine-seated-row"),
        ("Low Row", "machine-seated-row"),
        ("Mid Row", "machine-seated-row"),
        ("Lat Pulldown", "lat-pulldown"),
        ("Pulldown", "lat-pulldown"),
        ("Lat Pull", "lat-pulldown"),
        ("Pullover", "machine-pullover"),
        ("Assisted Pull Up", "assisted-pull-up"),
        ("Assisted Chin Up", "assisted-pull-up"),
        ("Assisted Chin Dip", "assisted-pull-up"),
        ("Chin Assist", "assisted-pull-up"),
        ("Assisted Dip", "dip-machine"),
        // Legs
        ("Leg Press", "leg-press"),
        ("Hack Squat", "hack-squat"),
        ("Leg Extension", "leg-extension"),
        ("Knee Extension", "leg-extension"),
        ("Leg Curl", "leg-curl-seated"),
        ("Seated Leg Curl", "leg-curl-seated"),
        ("Hamstring Curl", "leg-curl-seated"),
        ("Lying Leg Curl", "leg-curl-lying"),
        ("Prone Leg Curl", "leg-curl-lying"),
        ("Abduction", "hip-abduction-machine"),
        ("Abductor", "hip-abduction-machine"),
        ("Hip Abduction", "hip-abduction-machine"),
        ("Outer Thigh", "hip-abduction-machine"),
        ("Adduction", "hip-adduction-machine"),
        ("Adductor", "hip-adduction-machine"),
        ("Hip Adduction", "hip-adduction-machine"),
        ("Inner Thigh", "hip-adduction-machine"),
        ("Glute", "glute-kickback-machine"),
        ("Glute Kickback", "glute-kickback-machine"),
        ("Rear Kick", "glute-kickback-machine"),
        ("Glute Ham", "glute-ham-raise"),
        ("Calf", "calf-raises-standing"),
        ("Calf Extension", "calf-raises-standing"),
        ("Standing Calf", "calf-raises-standing"),
        ("Seated Calf", "calf-raises-seated"),
        ("Back Extension", "back-extension"),
        ("Low Back", "back-extension"),
        ("Lower Back", "back-extension"),
        ("Hyperextension", "back-extension"),
        // Shoulders
        ("Shoulder Press", "machine-shoulder-press"),
        ("Overhead Press", "machine-shoulder-press"),
        ("Lateral Raise", "machine-lateral-raise"),
        ("Deltoid Raise", "machine-lateral-raise"),
        ("Lateral Deltoid", "machine-lateral-raise"),
        // Arms
        ("Biceps Curl", "machine-biceps-curl"),
        ("Bicep", "machine-biceps-curl"),
        ("Arm Curl", "machine-biceps-curl"),
        ("Preacher Curl", "machine-biceps-curl"),
        ("Triceps Extension", "machine-triceps-extension"),
        ("Tricep", "machine-triceps-extension"),
        ("Arm Extension", "machine-triceps-extension"),
        ("Pushdown", "tricep-pushdown"),
        // Core
        ("Abdominal", "machine-ab-crunch"),
        ("Ab Crunch", "machine-ab-crunch"),
        ("Abdominal Crunch", "machine-ab-crunch"),
        ("Rotary Torso", "rotary-torso"),
        ("Torso Rotation", "rotary-torso"),
    ]

    // MARK: Normalization

    /// Brand and series names printed on machines. Removed as phrases before
    /// splitting into words, so "Hammer Strength" goes but "Hammer Curl" stays.
    private static let brandPhrases: [String] = [
        "life fitness", "lifefitness", "hammer strength", "star trac", "startrac", "body solid",
        "true fitness", "prime fitness", "arsenal strength", "iso lateral", "plate loaded",
        "precor", "cybex", "technogym", "matrix", "nautilus", "hoist", "freemotion", "free motion",
        "keiser", "panatta", "gym80", "atlantis", "bodymaster", "icarian", "magnum", "nebula",
        "insignia", "signature", "discovery", "inspiration", "resolute", "vectra", "eleiko",
        "selection", "circuit", "experience", "prestige", "ultra", "aura", "pure strength",
    ]

    /// Words that carry no exercise meaning on a name plate.
    private static let noiseWords: Set<String> = [
        "the", "a", "an", "of", "and", "with", "for", "to", "on", "in",
        "series", "station", "unit", "selectorized", "strength", "fitness", "pro",
        "converging", "diverging", "independent", "dual", "multi", "adjustable",
        "machine", "plate", "loaded", "tm", "r", "inc", "ltd", "co",
    ]

    /// Words found in instructions and warning stickers, not in names.
    private static let instructionWords: Set<String> = [
        "warning", "caution", "adjust", "adjustment", "seat", "position", "start", "finish",
        "instruction", "exercise", "muscle", "primary", "secondary", "weight", "lb", "kg",
        "max", "maximum", "user", "capacity", "read", "before", "use", "patent", "pat",
        "made", "usa", "keep", "hand", "clear", "injury", "serious", "child",
    ]

    private static let synonyms: [String: String] = [
        "biceps": "bicep", "triceps": "tricep",
        "flye": "fly", "flyes": "fly", "flys": "fly", "flies": "fly",
        "pectoral": "pec", "pecs": "pec",
        "abdominal": "ab", "abdominals": "ab", "abs": "ab",
        "deltoid": "delt", "deltoids": "delt", "delts": "delt",
        "glutes": "glute", "gluteal": "glute", "gluteus": "glute",
        "hamstrings": "hamstring",
        "calves": "calf",
        "lats": "lat",
        "ext": "extension",
        "prone": "lying", "sitting": "seated",
        "abductor": "abduction", "abductors": "abduction",
        "adductor": "adduction", "adductors": "adduction",
        "rotation": "rotary", "rotational": "rotary",
    ]

    /// Two-word spellings joined into the one-word form library names use.
    private static let joins: [(String, String, String)] = [
        ("pull", "down", "pulldown"), ("push", "down", "pushdown"),
        ("pull", "up", "pullup"), ("chin", "up", "chinup"), ("push", "up", "pushup"),
        ("kick", "back", "kickback"), ("pull", "over", "pullover"),
        ("pull", "through", "pullthrough"), ("step", "up", "stepup"), ("sit", "up", "situp"),
    ]

    static func tokens(_ text: String) -> [String] {
        var s = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
        s = s.replacingOccurrences(of: "&", with: " and ")
        s = String(s.map { $0.isLetter || $0.isNumber ? $0 : " " })
        s = " " + s.split(separator: " ").joined(separator: " ") + " "
        for brand in brandPhrases {
            s = s.replacingOccurrences(of: " \(brand) ", with: " ")
        }

        var words: [String] = []
        for raw in s.split(separator: " ").map(String.init) {
            // Model numbers like "S100" or "C015"
            if raw.contains(where: \.isNumber) { continue }
            let word = stem(raw)
            guard word.count > 1, !noiseWords.contains(word) else { continue }
            words.append(word)
        }

        // Join split compounds: ["lat", "pull", "down"] → ["lat", "pulldown"]
        var joined: [String] = []
        var i = 0
        while i < words.count {
            if i + 1 < words.count, let j = joins.first(where: { $0.0 == words[i] && $0.1 == words[i + 1] }) {
                joined.append(j.2)
                i += 2
            } else {
                joined.append(words[i])
                i += 1
            }
        }
        return joined
    }

    private static func stem(_ word: String) -> String {
        if let mapped = synonyms[word] { return mapped }
        var w = word
        if w.count > 4, w.hasSuffix("sses") || w.hasSuffix("ches") || w.hasSuffix("shes") || w.hasSuffix("xes") {
            w.removeLast(2)
        } else if w.count > 3, w.hasSuffix("s"), !w.hasSuffix("ss"), !w.hasSuffix("us"), !w.hasSuffix("is") {
            w.removeLast()
        }
        return synonyms[w] ?? w
    }

    // MARK: Scoring

    /// Share of the name's words found on the label (coverage), blended with
    /// share of the label's words that belong to the name (precision).
    /// Label words outside `vocabulary` may match with a one-letter slip (OCR).
    static func similarity(label: [String], name: [String], vocabulary: Set<String> = []) -> Double {
        guard !label.isEmpty, !name.isEmpty else { return 0 }
        let nameSet = Array(Set(name))
        let labelSet = Array(Set(label))
        var used = Set<Int>()
        var matched = 0
        for n in nameSet {
            if let idx = labelSet.indices.first(where: { !used.contains($0) && wordsMatch(labelSet[$0], n, vocabulary: vocabulary) }) {
                used.insert(idx)
                matched += 1
            }
        }
        guard matched > 0 else { return 0 }
        let coverage = Double(matched) / Double(nameSet.count)
        let precision = Double(matched) / Double(labelSet.count)
        return 0.65 * coverage + 0.35 * precision
    }

    private static func wordsMatch(_ a: String, _ b: String, vocabulary: Set<String>) -> Bool {
        if a == b { return true }
        if vocabulary.contains(a) { return false }
        let shorter = min(a.count, b.count)
        guard shorter >= 4, abs(a.count - b.count) <= 2 else { return false }
        let allowed = shorter >= 8 ? 2 : 1
        return levenshtein(a, b, limit: allowed) <= allowed
    }

    private static func levenshtein(_ a: String, _ b: String, limit: Int) -> Int {
        let a = Array(a), b = Array(b)
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            var rowMin = cur[0]
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                rowMin = min(rowMin, cur[j])
            }
            if rowMin > limit { return limit + 1 }
            prev = cur
        }
        return prev[b.count]
    }

    // MARK: Helpers

    private struct NormalizedLine {
        let text: String
        let tokens: [String]
        let height: Double
        let isWebOrLegal: Bool
        let instructionWordCount: Int

        init(raw: RecognizedTextLine) {
            text = raw.text.trimmingCharacters(in: .whitespacesAndNewlines)
            tokens = MachineLabelMatcher.tokens(text)
            height = raw.height
            let lower = text.lowercased()
            isWebOrLegal = lower.contains("www") || lower.contains(".com") || lower.contains("©")
            instructionWordCount = tokens.filter { MachineLabelMatcher.instructionWords.contains($0) }.count
        }
    }

    private struct Probe {
        let tokens: [String]
        let text: String
        let height: Double
    }

    private struct Target {
        let definition: ExerciseDefinition
        let tokens: [String]
    }

    private static func buildTargets(_ candidates: [ExerciseDefinition]) -> [Target] {
        var targets = candidates.map { Target(definition: $0, tokens: tokens($0.name)) }
        let byID = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for alias in aliases {
            guard let def = byID[alias.exerciseID] else { continue }
            targets.append(Target(definition: def, tokens: tokens(alias.label)))
        }
        return targets.filter { !$0.tokens.isEmpty }
    }

    /// The line most likely to be the machine's name: big text, short, not an
    /// instruction sticker.
    private static func titleLine(_ lines: [NormalizedLine]) -> NormalizedLine? {
        lines
            .filter { $0.tokens.count <= 5 && $0.instructionWordCount == 0 && $0.tokens.contains { $0.count >= 3 } }
            .max { $0.height < $1.height }
    }

    /// "///PRECOR BICEPS CURL" → "Biceps Curl"
    static func displayName(from text: String) -> String {
        let cleaned = String(text.lowercased().map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : " " })
        var s = " " + cleaned.split(separator: " ").joined(separator: " ") + " "
        for brand in brandPhrases {
            s = s.replacingOccurrences(of: " \(brand) ", with: " ")
        }
        let words = s.split(separator: " ").map(String.init).filter { !$0.contains(where: \.isNumber) }
        return words.map { $0.capitalized }.joined(separator: " ")
    }
}
