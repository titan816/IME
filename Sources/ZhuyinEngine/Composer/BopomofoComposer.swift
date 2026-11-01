import Foundation

/// Represents the classification of a Zhuyin phonetic symbol.
public enum BopomofoComponentType: Sendable, Equatable {
    case initial
    case medial
    case rhyme
    case tone
}

/// The result returned after processing a keyboard event in `BopomofoComposer`.
public enum KeyHandlingResult: Sendable, Equatable {
    /// A symbol was appended or replaced in the current in-flight syllable buffer.
    case composing(currentSyllable: String, displayText: String)
    /// A tone key completed an entire syllable.
    case syllableCompleted(Syllable, displayText: String)
    /// A backspace operation deleted a component or a completed item.
    case backspaced(displayText: String)
    /// The key has no mapping or was ignored.
    case ignored
    /// The buffer was already empty when backspace or an invalid action occurred.
    case empty
}

/// A state machine that converts raw keyboard input (standard Dachen layout) into Zhuyin syllables and composition items.
public final class BopomofoComposer: @unchecked Sendable {
    // MARK: - Dachen Keyboard Layout Mappings

    public static let initialMap: [Character: Character] = [
        "1": "ㄅ", "q": "ㄆ", "a": "ㄇ", "z": "ㄈ",
        "2": "ㄉ", "w": "ㄊ", "s": "ㄋ", "x": "ㄌ",
        "e": "ㄍ", "d": "ㄎ", "c": "ㄏ",
        "r": "ㄐ", "f": "ㄑ", "v": "ㄒ",
        "5": "ㄓ", "t": "ㄔ", "g": "ㄕ", "b": "ㄖ",
        "y": "ㄗ", "h": "ㄘ", "n": "ㄙ"
    ]

    public static let medialMap: [Character: Character] = [
        "u": "ㄧ", "j": "ㄨ", "m": "ㄩ"
    ]

    public static let rhymeMap: [Character: Character] = [
        "8": "ㄚ", "i": "ㄛ", "k": "ㄜ", ",": "ㄝ",
        "9": "ㄞ", "o": "ㄟ", "l": "ㄠ", ".": "ㄡ",
        "0": "ㄢ", "p": "ㄣ", ";": "ㄤ", "/": "ㄥ",
        "-": "ㄦ"
    ]

    public static let toneMap: [Character: Tone] = [
        " ": .first,
        "6": .second,
        "3": .third,
        "4": .fourth,
        "7": .neutral
    ]

    // MARK: - Spatial Error Tolerance Model

    public static let spatialModel = KeyboardSpatialModel.shared

    /// Whether adjacent keyboard spatial model error tolerance is active. Defaults to false.
    public var isSpatialModelEnabled: Bool = false

    /// Whether mixed Chinese-English typing (中英混打) is active. Defaults to false.
    public var isMixedModeEnabled: Bool = false

    /// Whether mixed Chinese-English-Numeric typing (中英數混打) is active. Defaults to false.
    public var isNumericModeEnabled: Bool = false

    /// Closure to validate if a synthesized Syllable exists in the lexicon (injected from Controller/Engine).
    public var syllableValidator: ((Syllable) -> Bool)?

    /// Returns spatial candidate syllables for a given syllable with distance penalty costs.
    public func spatialCandidates(for syllable: Syllable) -> [SpatialSyllableCandidate] {
        guard isSpatialModelEnabled else {
            return [SpatialSyllableCandidate(syllable: syllable, penalty: 0.0)]
        }
        return Self.spatialModel.generateCandidates(for: syllable)
    }

    /// Returns spatial candidate slots for a sequence of syllables.
    public func candidateSlots(for syllables: [Syllable]) -> [[SpatialSyllableCandidate]] {
        guard isSpatialModelEnabled else {
            return syllables.map { [SpatialSyllableCandidate(syllable: $0, penalty: 0.0)] }
        }
        return Self.spatialModel.generateCandidateSlots(for: syllables)
    }

    /// Returns candidate slots for all completed syllables currently in `items`.
    public func allCandidateSlots() -> [[SpatialSyllableCandidate]] {
        return candidateSlots(for: completedSyllables)
    }

    // MARK: - Internal State

    /// All fully finalized composition items (syllables and punctuation marks) in the composing buffer.
    public private(set) var items: [CompositionItem] = []

    /// Backwards compatibility accessor returning only the Syllables from `items`.
    public var completedSyllables: [Syllable] {
        return items.compactMap(\.syllable)
    }

    /// Current uncompleted syllable slots.
    public private(set) var currentInitial: Character?
    public private(set) var currentMedial: Character?
    public private(set) var currentRhyme: Character?

    /// Raw ASCII keys accumulated for the current in-flight token in mixed mode.
    public private(set) var currentRawKeys: String = ""

    /// Count of slot overwrites or reverse-order collisions in the current in-flight token.
    public private(set) var currentOverwriteCount: Int = 0

    /// True if the current in-flight composition represents a numeric token in numeric mixed mode.
    public private(set) var isInFlightNumeric: Bool = false

    /// History stack of slot changes in the current syllable for precise step-by-step backspace.
    private var componentHistory: [BopomofoComponentType] = []

    private struct InFlightSnapshot {
        let initial: Character?
        let medial: Character?
        let rhyme: Character?
        let componentHistory: [BopomofoComponentType]
        let rawKeys: String
        let overwriteCount: Int
        let isInFlightNumeric: Bool
    }

    private var inFlightSnapshots: [InFlightSnapshot] = []

    public init() {}

    /// True if there are currently no completed items and no in-flight symbols.
    public var isEmpty: Bool {
        return items.isEmpty && !hasComposingComponents
    }

    /// True if there are any symbols currently in the in-flight syllable buffer.
    public var hasComposingComponents: Bool {
        return currentInitial != nil || currentMedial != nil || currentRhyme != nil || !currentRawKeys.isEmpty || isInFlightNumeric
    }

    /// True if the last completed item in `items` looks like a recognized English token (or English punctuation) in mixed mode.
    public var isLastCompletedItemEnglish: Bool {
        guard isMixedModeEnabled, !items.isEmpty else {
            return false
        }
        // Walk backward past spaces and English punctuation marks (",", ".", "\"")
        for idx in stride(from: items.count - 1, through: 0, by: -1) {
            switch items[idx] {
            case .punctuation(let p):
                if p == "\"" {
                    return true
                }
                if p == " " || p == "," || p == "." {
                    continue
                }
                return false
            case .syllable(let syl):
                guard !syl.rawKeys.isEmpty, EnglishWordRecognizer.shared.isAllASCIILetters(syl.rawKeys) else {
                    return false
                }
                if EnglishWordRecognizer.shared.containsUppercaseLetter(syl.rawKeys) {
                    return true
                }
                guard syl.tone == .first else { return false }
                let lower = syl.rawKeys.lowercased()
                if syl.overwriteCount >= 1 && EnglishWordRecognizer.shared.isRecognizedEnglishWord(lower) {
                    return true
                }
                if lower.count >= 2 && EnglishWordRecognizer.curatedShortWords.contains(lower) {
                    return true
                }
                if (lower == "a" || lower == "i") && idx > 0 {
                    return true
                }
                return false
            }
        }
        return false
    }

    /// True if the currently in-flight buffer represents an English word or token in mixed mode.
    public var isCurrentInFlightEnglish: Bool {
        guard isMixedModeEnabled, !currentRawKeys.isEmpty, EnglishWordRecognizer.shared.isAllASCIILetters(currentRawKeys) else {
            return false
        }
        if EnglishWordRecognizer.shared.containsUppercaseLetter(currentRawKeys) {
            return true
        }
        let lower = currentRawKeys.lowercased()
        if currentOverwriteCount >= 1 && EnglishWordRecognizer.shared.isRecognizedEnglishWord(lower) {
            return true
        }
        if isLastCompletedItemEnglish {
            if lower == "a" || lower == "i" {
                return true
            }
            if lower.count >= 2 && EnglishWordRecognizer.shared.isRecognizedEnglishWord(lower) {
                return true
            }
        }
        return false
    }

    /// The Zhuyin (or mixed-mode English/Numeric) string representation of the currently in-flight syllable.
    public var currentComposingZhuyin: String {
        if isInFlightNumeric {
            return currentRawKeys
        }
        if isMixedModeEnabled && !currentRawKeys.isEmpty {
            if EnglishWordRecognizer.shared.containsUppercaseLetter(currentRawKeys) {
                return currentRawKeys
            }
            if currentOverwriteCount >= 1 && EnglishWordRecognizer.shared.isAllASCIILetters(currentRawKeys) && currentRawKeys.count >= 2 {
                return currentRawKeys
            }
            if isLastCompletedItemEnglish && EnglishWordRecognizer.shared.isAllASCIILetters(currentRawKeys) {
                return currentRawKeys
            }
        }
        var str = ""
        if let initial = currentInitial { str.append(initial) }
        if let medial = currentMedial { str.append(medial) }
        if let rhyme = currentRhyme { str.append(rhyme) }
        return str.isEmpty ? currentRawKeys : str
    }

    /// The complete display string showing completed items separated by space,
    /// followed by any in-flight composing Zhuyin symbols.
    public var displayText: String {
        var parts: [String] = []
        for item in items {
            parts.append(item.rawText)
        }
        let current = currentComposingZhuyin
        if !current.isEmpty {
            parts.append(current)
        }
        return parts.joined(separator: " ")
    }

    /// All syllables, including completed ones. If an in-flight syllable exists without tone,
    /// it is tentatively finalized with first tone.
    public var allSyllables: [Syllable] {
        var list = completedSyllables
        if hasComposingComponents && !isInFlightNumeric {
            list.append(Syllable(
                initial: currentInitial,
                medial: currentMedial,
                rhyme: currentRhyme,
                tone: .first,
                rawKeys: (isMixedModeEnabled || isNumericModeEnabled) ? currentRawKeys : "",
                overwriteCount: (isMixedModeEnabled || isNumericModeEnabled) ? currentOverwriteCount : 0
            ))
        }
        return list
    }

    // MARK: - Key Handling

    private func pushInFlightSnapshot() {
        guard isMixedModeEnabled || isNumericModeEnabled else { return }
        inFlightSnapshots.append(InFlightSnapshot(
            initial: currentInitial,
            medial: currentMedial,
            rhyme: currentRhyme,
            componentHistory: componentHistory,
            rawKeys: currentRawKeys,
            overwriteCount: currentOverwriteCount,
            isInFlightNumeric: isInFlightNumeric
        ))
    }

    private func finalizeCurrentInFlightAsFirstTone() {
        guard hasComposingComponents else { return }
        if isInFlightNumeric {
            finalizeCurrentInFlightAsNumeric()
            return
        }
        let syllable = Syllable(
            initial: currentInitial,
            medial: currentMedial,
            rhyme: currentRhyme,
            tone: .first,
            rawKeys: (isMixedModeEnabled || isNumericModeEnabled) ? currentRawKeys : "",
            overwriteCount: (isMixedModeEnabled || isNumericModeEnabled) ? currentOverwriteCount : 0
        )
        items.append(.syllable(syllable))
        clearInFlight()
    }

    /// Finalizes the current in-flight numeric token as a literal punctuation item.
    public func finalizeCurrentInFlightAsNumeric() {
        guard !currentRawKeys.isEmpty else { return }
        items.append(.punctuation(currentRawKeys))
        clearInFlight()
    }

    /// Finalizes in-flight buffer for commit (Enter / return / caret move).
    /// Pure numeric tokens are finalized as literal numbers; syllables are finalized as first-tone.
    public func finalizeInFlightForCommit() {
        guard hasComposingComponents else { return }
        if isInFlightNumeric {
            finalizeCurrentInFlightAsNumeric()
            return
        }
        if isNumericModeEnabled && !currentRawKeys.isEmpty && currentRawKeys.allSatisfy({ $0.isNumber }) {
            finalizeCurrentInFlightAsNumeric()
            return
        }
        finalizeCurrentInFlightAsFirstTone()
    }

    /// Appends a digit or decimal point directly from the numeric keypad.
    public func appendKeypadCharacter(_ char: Character) {
        pushInFlightSnapshot()
        if !isInFlightNumeric {
            if hasComposingComponents {
                finalizeCurrentInFlightAsFirstTone()
            }
            isInFlightNumeric = true
            currentRawKeys = String(char)
        } else {
            currentRawKeys.append(char)
        }
    }

    /// Validates whether a synthesized syllable exists in the Mandarin lexicon.
    private func isPhoneticallyValidSyllable(_ syl: Syllable) -> Bool {
        if let validator = syllableValidator {
            return validator(syl)
        }
        // Fallback: ㄅ(1) and ㄉ(2) initials cannot take a tone without a rhyme or medial
        if (syl.initial == "ㄅ" || syl.initial == "ㄉ") && syl.medial == nil && syl.rhyme == nil {
            return false
        }
        return true
    }

    /// Checks whether an initial and a medial can be combined in standard Mandarin phonotactics.
    public static func canCombineInitialAndMedial(initial: Character?, medial: Character) -> Bool {
        guard let initial = initial else { return true }
        switch medial {
        case "ㄩ": // ü (撮口呼)
            // In Mandarin, only [ㄐ, ㄑ, ㄒ, ㄋ, ㄌ] can combine with ㄩ.
            // Specifically, digit initials ㄅ(1), ㄉ(2), ㄓ(5) can NEVER combine with ㄩ.
            return initial == "ㄐ" || initial == "ㄑ" || initial == "ㄒ" || initial == "ㄋ" || initial == "ㄌ"
        case "ㄧ": // i (齊齒呼)
            // In Mandarin, retroflexes [ㄓ, ㄔ, ㄕ, ㄖ], velars [ㄍ, ㄎ, ㄏ], and dental sibilants [ㄗ, ㄘ, ㄙ] can NEVER combine with ㄧ.
            // Specifically, digit initial ㄓ(5) can NEVER combine with ㄧ.
            return initial != "ㄓ" && initial != "ㄔ" && initial != "ㄕ" && initial != "ㄖ" &&
                   initial != "ㄍ" && initial != "ㄎ" && initial != "ㄏ" &&
                   initial != "ㄗ" && initial != "ㄘ" && initial != "ㄙ"
        case "ㄨ": // u (合口呼)
            return true
        default:
            return true
        }
    }

    /// Checks whether an initial (without medial) and a rhyme can be combined in standard Mandarin phonotactics.
    public static func canCombineInitialAndRhyme(initial: Character?, rhyme: Character) -> Bool {
        guard let initial = initial else { return true }
        switch rhyme {
        case "ㄛ": // o
            // Digit initials ㄓ(5) and ㄉ(2) cannot combine with ㄛ (no ㄓㄛ, ㄉㄛ).
            return initial != "ㄓ" && initial != "ㄉ" && initial != "ㄔ" && initial != "ㄕ" && initial != "ㄖ"
        case "ㄟ": // ei
            // Digit initial ㄓ(5) cannot combine with ㄟ (no ㄓㄟ).
            return initial != "ㄓ" && initial != "ㄔ" && initial != "ㄕ" && initial != "ㄖ"
        case "ㄜ": // e
            // Digit initial ㄅ(1) cannot combine with ㄜ (no ㄅㄜ).
            return initial != "ㄅ" && initial != "ㄆ" && initial != "ㄇ" && initial != "ㄈ"
        default:
            return true
        }
    }

    /// Processes a single input character according to the standard Dachen keyboard layout.
    @discardableResult
    public func handleKey(character: Character) -> KeyHandlingResult {
        // Ignore control characters (except Space), escape characters, and Unicode Private Use area function keys
        if let ascii = character.asciiValue, ascii < 0x20 && ascii != 0x20 {
            return .ignored
        }
        if character == "\u{1B}" {
            return .ignored
        }
        if character >= "\u{F700}" && character <= "\u{F8FF}" {
            return .ignored
        }

        let isUppercaseASCII = character.asciiValue.map { $0 >= 65 && $0 <= 90 } ?? false
        let isLowercaseASCII = character.asciiValue.map { $0 >= 97 && $0 <= 122 } ?? false
        let isASCIILetter = isUppercaseASCII || isLowercaseASCII
        let key = character.isLetter ? Character(character.lowercased()) : character

        if isNumericModeEnabled {
            if isInFlightNumeric {
                if character.isNumber {
                    pushInFlightSnapshot()
                    currentRawKeys.append(character)
                    return .composing(currentSyllable: currentRawKeys, displayText: displayText)
                }
                if character == "." || character == "," || character == "-" || character == "/" || character == ":" {
                    pushInFlightSnapshot()
                    currentRawKeys.append(character)
                    return .composing(currentSyllable: currentRawKeys, displayText: displayText)
                }
                if character == " " {
                    let token = currentRawKeys
                    finalizeCurrentInFlightAsNumeric()
                    return .syllableCompleted(Syllable(rawKeys: token), displayText: displayText)
                }
                // Letter or non-number key: finalize numeric token and let new key process
                finalizeCurrentInFlightAsNumeric()
            } else {
                // Pattern A: Tone key pressed when nothing is composing
                if !hasComposingComponents && (character == "3" || character == "4" || character == "6" || character == "7") {
                    pushInFlightSnapshot()
                    isInFlightNumeric = true
                    currentRawKeys = String(character)
                    return .composing(currentSyllable: currentRawKeys, displayText: displayText)
                }

                let isAllDigitsSoFar = !currentRawKeys.isEmpty && currentRawKeys.allSatisfy({ $0.isNumber })
                if hasComposingComponents && isAllDigitsSoFar {
                    if character.isNumber {
                        // Pattern B1: Initial digit collision (1, 2, 5)
                        if (character == "1" || character == "2" || character == "5") && (currentInitial != nil || currentMedial != nil || currentRhyme != nil) {
                            pushInFlightSnapshot()
                            isInFlightNumeric = true
                            currentInitial = nil
                            currentMedial = nil
                            currentRhyme = nil
                            componentHistory.removeAll()
                            currentRawKeys.append(character)
                            return .composing(currentSyllable: currentRawKeys, displayText: displayText)
                        }
                        // Pattern B2: Rhyme digit collision (8, 9, 0)
                        if (character == "8" || character == "9" || character == "0") && currentRhyme != nil {
                            pushInFlightSnapshot()
                            isInFlightNumeric = true
                            currentInitial = nil
                            currentMedial = nil
                            currentRhyme = nil
                            componentHistory.removeAll()
                            currentRawKeys.append(character)
                            return .composing(currentSyllable: currentRawKeys, displayText: displayText)
                        }
                        // Pattern E: Tone digit key (3, 4, 6, 7) yielding invalid syllable
                        if let tone = Self.toneMap[character] {
                            let candidateSyl = Syllable(initial: currentInitial, medial: currentMedial, rhyme: currentRhyme, tone: tone)
                            if !isPhoneticallyValidSyllable(candidateSyl) {
                                pushInFlightSnapshot()
                                isInFlightNumeric = true
                                currentInitial = nil
                                currentMedial = nil
                                currentRhyme = nil
                                componentHistory.removeAll()
                                currentRawKeys.append(character)
                                return .composing(currentSyllable: currentRawKeys, displayText: displayText)
                            }
                        }
                    } else if character.isLetter {
                        // Pattern C / Scheme A: Incoming letter key colliding with current digit composition
                        // or phonotactically illegal combination (e.g. 5 + m(ㄩ) or 5 + u(ㄧ))
                        let wouldCollide: Bool
                        if Self.initialMap[key] != nil {
                            wouldCollide = (currentInitial != nil || currentMedial != nil || currentRhyme != nil)
                        } else if let medial = Self.medialMap[key] {
                            wouldCollide = (currentRhyme != nil || !Self.canCombineInitialAndMedial(initial: currentInitial, medial: medial))
                        } else if let rhyme = Self.rhymeMap[key] {
                            wouldCollide = (currentRhyme != nil || (currentMedial == nil && !Self.canCombineInitialAndRhyme(initial: currentInitial, rhyme: rhyme)))
                        } else {
                            wouldCollide = false
                        }

                        if wouldCollide {
                            finalizeCurrentInFlightAsNumeric()
                        }
                    }
                }
            }
        }

        if isMixedModeEnabled {
            // 0a. English double quote `"` in mixed mode: finalize any in-flight token and append `"` punctuation
            if character == "\"" {
                if hasComposingComponents {
                    finalizeCurrentInFlightAsFirstTone()
                }
                items.append(.punctuation("\""))
                return .composing(currentSyllable: currentComposingZhuyin, displayText: displayText)
            }

            // 0b. English period `.` and comma `,` when in an English token or immediately following an English token
            if character == "." || character == "," {
                if isCurrentInFlightEnglish {
                    finalizeCurrentInFlightAsFirstTone()
                    items.append(.punctuation(String(character)))
                    return .composing(currentSyllable: currentComposingZhuyin, displayText: displayText)
                } else if !hasComposingComponents && isLastCompletedItemEnglish {
                    items.append(.punctuation(String(character)))
                    return .composing(currentSyllable: currentComposingZhuyin, displayText: displayText)
                }
            }

            // 1. If user starts typing an uppercase letter while a pure lowercase/non-English Zhuyin syllable is in-flight,
            // auto-finalize the preceding Zhuyin syllable first so they don't merge,
            // EXCEPT for common camelCase single-letter prefixes like 'i' or 'e' (e.g. iPhone, iPad, iMac, iOS, eBay).
            if isUppercaseASCII && hasComposingComponents && !EnglishWordRecognizer.shared.containsUppercaseLetter(currentRawKeys) && currentOverwriteCount == 0 {
                if currentRawKeys != "i" && currentRawKeys != "e" {
                    finalizeCurrentInFlightAsFirstTone()
                }
            }

            // 2. If in-flight buffer is an explicit English token (contains uppercase, or is a recognized English word with overwrites)
            // and the user presses a non-letter Zhuyin key (e.g. digits 1, 2, 5, 8, 9, 0 or punctuation rhymes - ; / , .),
            // auto-finalize the English token first and let the new key start the next Zhuyin syllable!
            if !isASCIILetter && Self.toneMap[key] == nil && hasComposingComponents {
                let isCurrentEnglishToken = EnglishWordRecognizer.shared.containsUppercaseLetter(currentRawKeys) ||
                    (currentOverwriteCount >= 1 && EnglishWordRecognizer.shared.isRecognizedEnglishWord(currentRawKeys))
                if isCurrentEnglishToken {
                    finalizeCurrentInFlightAsFirstTone()
                }
            }
        }

        // 1. Check Initials
        if let initial = Self.initialMap[key] {
            pushInFlightSnapshot()
            if isMixedModeEnabled || isNumericModeEnabled {
                if currentInitial != nil || currentMedial != nil || currentRhyme != nil {
                    currentOverwriteCount += 1
                }
                currentRawKeys.append(character)
            }
            currentInitial = initial
            if !componentHistory.contains(.initial) {
                componentHistory.append(.initial)
            }
            return .composing(currentSyllable: currentComposingZhuyin, displayText: displayText)
        }

        // 2. Check Medials
        if let medial = Self.medialMap[key] {
            pushInFlightSnapshot()
            if isMixedModeEnabled || isNumericModeEnabled {
                if currentMedial != nil || currentRhyme != nil {
                    currentOverwriteCount += 1
                }
                currentRawKeys.append(character)
            }
            currentMedial = medial
            if !componentHistory.contains(.medial) {
                componentHistory.append(.medial)
            }
            return .composing(currentSyllable: currentComposingZhuyin, displayText: displayText)
        }

        // 3. Check Rhymes
        if let rhyme = Self.rhymeMap[key] {
            pushInFlightSnapshot()
            if isMixedModeEnabled || isNumericModeEnabled {
                if currentRhyme != nil {
                    currentOverwriteCount += 1
                }
                currentRawKeys.append(character)
            }
            currentRhyme = rhyme
            if !componentHistory.contains(.rhyme) {
                componentHistory.append(.rhyme)
            }
            return .composing(currentSyllable: currentComposingZhuyin, displayText: displayText)
        }

        // 4. Check Tone keys (Space, 6, 3, 4, 7)
        if let tone = Self.toneMap[key] {
            guard hasComposingComponents else {
                return .ignored
            }

            var recordedRawKeys = currentRawKeys
            if tone != .first && (isMixedModeEnabled || isNumericModeEnabled) {
                recordedRawKeys.append(character)
            }

            let candidateSyl = Syllable(
                initial: currentInitial,
                medial: currentMedial,
                rhyme: currentRhyme,
                tone: tone,
                rawKeys: (isMixedModeEnabled || isNumericModeEnabled) ? recordedRawKeys : "",
                overwriteCount: (isMixedModeEnabled || isNumericModeEnabled) ? currentOverwriteCount : 0
            )

            // Scheme B: Fallback splitting for invalid syllables starting with digit initials (1, 2, 5)
            if isNumericModeEnabled && !isPhoneticallyValidSyllable(candidateSyl) {
                if let firstKey = recordedRawKeys.first, firstKey.isNumber,
                   (currentInitial == "ㄅ" || currentInitial == "ㄉ" || currentInitial == "ㄓ") {
                    let remainderSyl = Syllable(
                        initial: nil,
                        medial: currentMedial,
                        rhyme: currentRhyme,
                        tone: tone,
                        rawKeys: String(recordedRawKeys.dropFirst()),
                        overwriteCount: 0
                    )
                    if isPhoneticallyValidSyllable(remainderSyl) {
                        items.append(.punctuation(String(firstKey)))
                        items.append(.syllable(remainderSyl))
                        clearInFlight()
                        return .syllableCompleted(remainderSyl, displayText: displayText)
                    }
                }
            }

            items.append(.syllable(candidateSyl))

            // Reset current syllable slots
            clearInFlight()

            return .syllableCompleted(candidateSyl, displayText: displayText)
        }

        return .ignored
    }

    /// Convenience method for string input sequences.
    @discardableResult
    public func handleKeys(_ keys: String) -> [KeyHandlingResult] {
        // Strip ANSI escape sequences like \u{1b}[D, \u{1b}[A, etc.
        let cleaned = keys.replacingOccurrences(of: #"\x1b\[[0-9;]*[a-zA-Z]"#, with: "", options: .regularExpression)
        return cleaned.map { handleKey(character: $0) }
    }

    /// Handles Backspace key editing:
    /// - Deletes the last entered component in the in-flight syllable.
    /// - If the in-flight syllable is empty, deletes the previous completed item.
    @discardableResult
    public func handleBackspace() -> KeyHandlingResult {
        if hasComposingComponents {
            if (isMixedModeEnabled || isNumericModeEnabled), let snapshot = inFlightSnapshots.popLast() {
                currentInitial = snapshot.initial
                currentMedial = snapshot.medial
                currentRhyme = snapshot.rhyme
                componentHistory = snapshot.componentHistory
                currentRawKeys = snapshot.rawKeys
                currentOverwriteCount = snapshot.overwriteCount
                isInFlightNumeric = snapshot.isInFlightNumeric
                return .backspaced(displayText: displayText)
            }
            // Delete the last component according to history or fallback hierarchy
            if let lastType = componentHistory.popLast() {
                switch lastType {
                case .rhyme:
                    currentRhyme = nil
                case .medial:
                    currentMedial = nil
                case .initial:
                    currentInitial = nil
                case .tone:
                    break
                }
            } else {
                // Fallback hierarchy: Rhyme -> Medial -> Initial
                if currentRhyme != nil {
                    currentRhyme = nil
                } else if currentMedial != nil {
                    currentMedial = nil
                } else if currentInitial != nil {
                    currentInitial = nil
                }
            }
            currentRawKeys = ""
            currentOverwriteCount = 0
            return .backspaced(displayText: displayText)
        }

        // If in-flight buffer is empty, pop the last completed item
        if !items.isEmpty {
            items.removeLast()
            return .backspaced(displayText: displayText)
        }

        return .empty
    }

    /// Clears all completed items and in-flight buffers.
    public func clear() {
        items.removeAll()
        clearInFlight()
    }

    /// Clears any currently uncompleted in-flight components without clearing completed items.
    public func clearInFlight() {
        currentInitial = nil
        currentMedial = nil
        currentRhyme = nil
        currentRawKeys = ""
        currentOverwriteCount = 0
        componentHistory.removeAll()
        inFlightSnapshots.removeAll()
        isInFlightNumeric = false
    }

    // MARK: - Item & Syllable Manipulation at Arbitrary Index

    /// Appends a punctuation mark to the end of the composition items.
    public func appendPunctuation(_ punctuation: String) {
        items.append(.punctuation(punctuation))
    }

    /// Inserts a punctuation mark at the specified index.
    public func insertPunctuation(_ punctuation: String, at index: Int) {
        let safeIndex = max(0, min(index, items.count))
        items.insert(.punctuation(punctuation), at: safeIndex)
    }

    /// Appends a composition item.
    public func appendItem(_ item: CompositionItem) {
        items.append(item)
    }

    /// Inserts a composition item at the specified index.
    public func insertItem(_ item: CompositionItem, at index: Int) {
        let safeIndex = max(0, min(index, items.count))
        items.insert(item, at: safeIndex)
    }

    /// Removes a composition item at the given index.
    @discardableResult
    public func removeItem(at index: Int) -> CompositionItem? {
        guard index >= 0 && index < items.count else { return nil }
        return items.remove(at: index)
    }

    /// Removes a completed syllable at the given index in `items`.
    @discardableResult
    public func removeCompletedSyllable(at index: Int) -> Syllable? {
        guard index >= 0 && index < items.count else { return nil }
        let removed = items.remove(at: index)
        return removed.syllable
    }

    /// Inserts a completed syllable at the given index in `items`.
    public func insertCompletedSyllable(_ syllable: Syllable, at index: Int) {
        let safeIndex = max(0, min(index, items.count))
        items.insert(.syllable(syllable), at: safeIndex)
    }
}
