import Cocoa
import InputMethodKit
import UniformTypeIdentifiers
import ZhuyinEngine

@objc(ZhuyinInputController)
public final class ZhuyinInputController: IMKInputController {
    private let composer = BopomofoComposer()
    private var engine: ZhuyinEngine {
        return HaoZhuyinAppDelegate.sharedEngine
    }

    private let candidateWindow = CandidateWindow()
    private let associativeBarWindow = AssociativeBarWindow()
    private var isNavigatingAssociativeWithShift: Bool = false
    private var lastCommittedWordForAssociation: String? = nil
    private var isSelectingCandidate = false
    private var currentCandidates: [String] = []
    private var deletableCandidateSet: Set<String> = []
    private struct CandidateSpanInfo {
        let spanLength: Int
        let startOffset: Int
    }
    private var candidateSpanMap: [String: CandidateSpanInfo] = [:]

    /// Current insertion caret position (measured in completed items index, 0 ... composer.items.count).
    private var cursorIndex: Int = 0

    /// User-overridden characters/words/punctuations at specific item indices (0-indexed).
    private var userOverrides: [Int: String] = [:]

    /// The target item index currently being modified by the candidate window.
    private var targetOverrideIndex: Int? = nil

    /// Cached composition items from the last display string decode, preventing redundant Viterbi decoding
    /// and guaranteeing character stability during pure cursor navigation.
    private var cachedDecodedItems: [CompositionItem] = []

    /// Cached user overrides from the last display string decode.
    private var cachedDecodedOverrides: [Int: String] = [:]

    /// Cached decoded characters (1-to-1 with `cachedDecodedItems`).
    private var cachedDecodedChars: [String] = []

    /// Indicates whether a visual trailing space is pending immediately after completing an English word with Space.
    private var hasPendingEnglishSpace: Bool = false

    /// Reference to the active text input client for mouse/async candidate selection.
    private var currentClient: Any? = nil

    /// Last known caret screen rectangle, tracked during marked text composition and right before text insertion.
    /// Essential for placing the associative floating bar directly at the caret in Electron/Chromium/VSCode apps.
    private var lastKnownCaretRect: NSRect = .zero

    public override init!(server: IMKServer!, delegate: Any!, client: Any!) {
        super.init(server: server, delegate: delegate, client: client)
        self.currentClient = client

        // Synchronize initial preferences
        let prefs = HaoZhuyinPreferences.shared
        candidateWindow.orientation = prefs.candidateOrientation
        associativeBarWindow.orientation = prefs.candidateOrientation
        composer.isSpatialModelEnabled = prefs.isSpatialToleranceEnabled
        engine.isSpatialToleranceEnabled = prefs.isSpatialToleranceEnabled
        let mixedOrNumeric = prefs.isMixedModeEnabled || prefs.isMixedNumericModeEnabled
        composer.isMixedModeEnabled = mixedOrNumeric
        engine.isMixedModeEnabled = mixedOrNumeric
        composer.isNumericModeEnabled = prefs.isMixedNumericModeEnabled
        engine.isNumericModeEnabled = prefs.isMixedNumericModeEnabled

        composer.syllableValidator = { [weak self] syl in
            guard let self = self else { return false }
            return self.engine.trie.root.children[syl] != nil
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handlePreferencesChanged(_:)),
            name: HaoZhuyinPreferences.didChangeNotification,
            object: nil
        )

        candidateWindow.onCandidateSelected = { [weak self] candidate in
            guard let self = self else { return }
            self.applyCandidateSelection(candidate, client: self.currentClient)
        }

        candidateWindow.onCandidateDeleted = { [weak self] candidate in
            guard let self = self else { return }
            self.deleteLearnedCandidate(candidate, client: self.currentClient)
        }

        associativeBarWindow.onCandidateSelected = { [weak self] candidate in
            guard let self = self, let client = self.currentClient else { return }
            self.commitAssociativeCandidate(candidate, client: client)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handlePreferencesChanged(_ notification: Notification) {
        let prefs = HaoZhuyinPreferences.shared
        candidateWindow.orientation = prefs.candidateOrientation
        associativeBarWindow.orientation = prefs.candidateOrientation
        composer.isSpatialModelEnabled = prefs.isSpatialToleranceEnabled
        engine.isSpatialToleranceEnabled = prefs.isSpatialToleranceEnabled
        let mixedOrNumeric = prefs.isMixedModeEnabled || prefs.isMixedNumericModeEnabled
        composer.isMixedModeEnabled = mixedOrNumeric
        engine.isMixedModeEnabled = mixedOrNumeric
        composer.isNumericModeEnabled = prefs.isMixedNumericModeEnabled
        engine.isNumericModeEnabled = prefs.isMixedNumericModeEnabled
        invalidateDecodedCache()
    }

    public override func recognizedEvents(_ sender: Any!) -> Int {
        return Int(NSEvent.EventTypeMask.keyDown.rawValue | NSEvent.EventTypeMask.flagsChanged.rawValue)
    }

    public override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        resetState()
    }

    public override func deactivateServer(_ sender: Any!) {
        if !composer.isEmpty {
            commitComposedText(client: sender)
        }
        resetState()
        super.deactivateServer(sender)
    }

    private func invalidateDecodedCache() {
        cachedDecodedItems.removeAll()
        cachedDecodedOverrides.removeAll()
        cachedDecodedChars.removeAll()
    }

    private func resetState() {
        candidateWindow.hide()
        associativeBarWindow.hide()
        isNavigatingAssociativeWithShift = false
        lastCommittedWordForAssociation = nil
        isSelectingCandidate = false
        currentCandidates.removeAll()
        deletableCandidateSet.removeAll()
        candidateSpanMap.removeAll()
        userOverrides.removeAll()
        targetOverrideIndex = nil
        hasPendingEnglishSpace = false
        invalidateDecodedCache()
        currentClient = nil
        cursorIndex = 0
        composer.clear()
        engine.resetStabilizedHistory()
    }

    // MARK: - Keyboard Event Handling

    @objc(handleEvent:client:)
    public override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event = event else { return false }
        if event.type == .flagsChanged {
            return handleFlagsChanged(event, client: sender)
        }
        if event.type == .keyUp {
            return handleKeyUp(event, client: sender)
        }
        guard event.type == .keyDown else {
            return false
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return processKeyEvent(
            keyCode: Int(event.keyCode),
            characters: event.characters,
            flags: flags,
            client: sender
        )
    }

    private func handleFlagsChanged(_ event: NSEvent, client sender: Any!) -> Bool {
        if associativeBarWindow.isVisible && isNavigatingAssociativeWithShift {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if !flags.contains(.shift) {
                // Shift key released after navigation! Commit currently selected associative candidate!
                isNavigatingAssociativeWithShift = false
                if let candidate = associativeBarWindow.currentCandidate() {
                    commitAssociativeCandidate(candidate, client: sender)
                    return true
                }
            }
        }
        return false
    }

    private func handleKeyUp(_ event: NSEvent, client sender: Any!) -> Bool {
        if associativeBarWindow.isVisible && isNavigatingAssociativeWithShift {
            let code = Int(event.keyCode)
            // 0x7B: Left, 0x7C: Right, 0x7D: Down, 0x7E: Up
            if code == 0x7B || code == 0x7C || code == 0x7D || code == 0x7E {
                isNavigatingAssociativeWithShift = false
                if let candidate = associativeBarWindow.currentCandidate() {
                    commitAssociativeCandidate(candidate, client: sender)
                    return true
                }
            }
        }
        return false
    }

    @objc(inputText:key:modifiers:client:)
    public override func inputText(_ string: String!, key keyCode: Int, modifiers flags: Int, client sender: Any!) -> Bool {
        let modifierFlags = NSEvent.ModifierFlags(rawValue: UInt(flags)).intersection(.deviceIndependentFlagsMask)
        return processKeyEvent(
            keyCode: keyCode,
            characters: string,
            flags: modifierFlags,
            client: sender
        )
    }

    @objc(inputText:client:)
    public override func inputText(_ string: String!, client sender: Any!) -> Bool {
        guard let string = string, !string.isEmpty else { return false }

        // Detect ANSI escape sequences and function keys
        if string == "\u{001B}[D" || string == "\u{F702}" {
            return processKeyEvent(keyCode: 0x7B, characters: nil, flags: [], client: sender)
        }
        if string == "\u{001B}[C" || string == "\u{F703}" {
            return processKeyEvent(keyCode: 0x7C, characters: nil, flags: [], client: sender)
        }
        if string == "\u{001B}[B" || string == "\u{F701}" {
            return processKeyEvent(keyCode: 0x7D, characters: nil, flags: [], client: sender)
        }
        if string == "\u{001B}[A" || string == "\u{F700}" {
            return processKeyEvent(keyCode: 0x7E, characters: nil, flags: [], client: sender)
        }
        if string == "\u{F72C}" || string == "\u{001B}[5~" {
            return processKeyEvent(keyCode: 0x74, characters: nil, flags: [], client: sender)
        }
        if string == "\u{F72D}" || string == "\u{001B}[6~" {
            return processKeyEvent(keyCode: 0x79, characters: nil, flags: [], client: sender)
        }
        if string == "\t" {
            return processKeyEvent(keyCode: 0x30, characters: nil, flags: [], client: sender)
        }
        if string == "\r" || string == "\n" {
            return processKeyEvent(keyCode: 0x24, characters: nil, flags: [], client: sender)
        }
        if string == "\u{7F}" || string == "\u{08}" {
            return processKeyEvent(keyCode: 0x33, characters: nil, flags: [], client: sender)
        }
        if string == "\u{1B}" {
            return processKeyEvent(keyCode: 0x35, characters: nil, flags: [], client: sender)
        }
        if string == " " {
            return processKeyEvent(keyCode: 0x31, characters: " ", flags: [], client: sender)
        }

        // Strip ANSI escape codes if present
        let cleaned = string.replacingOccurrences(of: #"\x1b\[[0-9;]*[a-zA-Z]"#, with: "", options: .regularExpression)
        guard !cleaned.isEmpty else { return true }

        var handled = false
        for char in cleaned {
            if processKeyEvent(keyCode: -1, characters: String(char), flags: [], client: sender) {
                handled = true
            }
        }
        return handled
    }

    // MARK: - Unified Key Event Processing

    private func processKeyEvent(
        keyCode: Int,
        characters: String?,
        flags: NSEvent.ModifierFlags,
        client sender: Any!
    ) -> Bool {
        self.currentClient = sender
        // Pass-through standard command / control keyboard shortcuts (Cmd+C, Cmd+V, Cmd+A, etc.)
        if flags.contains(.command) || flags.contains(.control) {
            if isSelectingCandidate {
                candidateWindow.hide()
                isSelectingCandidate = false
                targetOverrideIndex = nil
            }
            if associativeBarWindow.isVisible {
                associativeBarWindow.hide()
                isNavigatingAssociativeWithShift = false
            }
            return false
        }

        // Normalize virtual key code using character metadata if non-standard
        var effectiveKeyCode = keyCode
        if let chars = characters, chars.count == 1, let first = chars.first {
            switch first {
            case "\u{F702}": effectiveKeyCode = 0x7B // Left Arrow
            case "\u{F703}": effectiveKeyCode = 0x7C // Right Arrow
            case "\u{F701}": effectiveKeyCode = 0x7D // Down Arrow
            case "\u{F700}": effectiveKeyCode = 0x7E // Up Arrow
            case "\u{F728}": effectiveKeyCode = 0x75 // Forward Delete
            case "\u{F72C}": effectiveKeyCode = 0x74 // Page Up
            case "\u{F72D}": effectiveKeyCode = 0x79 // Page Down
            default: break
            }
        }

        let isShift = flags.contains(.shift)
        let isOption = flags.contains(.option)
        let char = characters?.first

        // MARK: Actions when Candidate Window is OPEN
        if isSelectingCandidate {
            // If punctuation key is pressed while candidate window is open:
            // Confirm currently highlighted candidate, close candidate window, then proceed to handle punctuation.
            if let punctDef = PunctuationTable.lookup(keyCode: effectiveKeyCode, character: char, isShift: isShift, isOption: isOption) {
                if let selected = candidateWindow.currentCandidate() {
                    applyCandidateSelection(selected, client: sender)
                } else {
                    candidateWindow.hide()
                    isSelectingCandidate = false
                    targetOverrideIndex = nil
                }
                insertPunctuationAtCursor(punctDef.primary)
                updateMarkedText(client: sender)
                return true
            }

            // 1. Page Down (0x79)
            if effectiveKeyCode == 0x79 {
                candidateWindow.pageNext()
                return true
            }

            // 2. Page Up (0x74)
            if effectiveKeyCode == 0x74 {
                candidateWindow.pagePrevious()
                return true
            }

            // 3. Tab (0x30)
            if effectiveKeyCode == 0x30 {
                if isShift {
                    candidateWindow.pagePrevious()
                } else {
                    candidateWindow.pageNext()
                }
                return true
            }

            // 4. Directional Navigation (Up, Down, Left, Right Arrow)
            if candidateWindow.orientation == .vertical {
                // Vertical Layout: Down/Up navigates candidates, Right/Left flips pages
                if effectiveKeyCode == 0x7D { // Down Arrow
                    candidateWindow.selectNext()
                    return true
                }
                if effectiveKeyCode == 0x7E { // Up Arrow
                    candidateWindow.selectPrevious()
                    return true
                }
                if effectiveKeyCode == 0x7C { // Right Arrow
                    candidateWindow.pageNext()
                    return true
                }
                if effectiveKeyCode == 0x7B { // Left Arrow
                    candidateWindow.pagePrevious()
                    return true
                }
            } else {
                // Horizontal Layout: Left/Right navigates candidates, Down/Up flips pages
                if effectiveKeyCode == 0x7D { // Down Arrow
                    if candidateWindow.totalPages > 1 {
                        candidateWindow.pageNext()
                    } else {
                        candidateWindow.selectNext()
                    }
                    return true
                }
                if effectiveKeyCode == 0x7E { // Up Arrow
                    if candidateWindow.totalPages > 1 {
                        candidateWindow.pagePrevious()
                    } else {
                        candidateWindow.selectPrevious()
                    }
                    return true
                }
                if effectiveKeyCode == 0x7C { // Right Arrow
                    candidateWindow.selectNext()
                    return true
                }
                if effectiveKeyCode == 0x7B { // Left Arrow
                    candidateWindow.selectPrevious()
                    return true
                }
            }

            // 8. Space Bar (0x31): Flip to next page if multi-page; confirm candidate if single-page
            if effectiveKeyCode == 0x31 {
                if candidateWindow.totalPages > 1 {
                    candidateWindow.pageNext()
                } else if let selected = candidateWindow.currentCandidate() {
                    applyCandidateSelection(selected, client: sender)
                }
                return true
            }

            // 9. Return / Enter (0x24): Confirm highlighted candidate, stay in composing state.
            // Do NOT commit here: the user often wants to pick another character next.
            // A second Enter (with the candidate window closed) commits the whole sentence.
            if effectiveKeyCode == 0x24 {
                if let selected = candidateWindow.currentCandidate() {
                    applyCandidateSelection(selected, client: sender)
                } else {
                    // No highlighted candidate (should not normally happen): fall back to commit.
                    commitComposedText(client: sender)
                }
                return true
            }

            // 10. Number Keys (1 ~ 9): Select corresponding candidate on current page
            if let chars = characters, let firstChar = chars.first,
               let digit = Int(String(firstChar)), digit >= 1 && digit <= 9 {
                if let candidate = candidateWindow.candidateForCurrentPage(digit: digit) {
                    applyCandidateSelection(candidate, client: sender)
                    return true
                }
            }

            // 11. Escape (0x35) / Backspace (0x33): Close candidate window
            if effectiveKeyCode == 0x35 || effectiveKeyCode == 0x33 {
                candidateWindow.hide()
                isSelectingCandidate = false
                targetOverrideIndex = nil
                updateMarkedText(client: sender)
                return true
            }

            // 12. Forward Delete (0x75, Fn+Delete): Delete highlighted user-learned candidate
            if effectiveKeyCode == 0x75 {
                if let selected = candidateWindow.currentCandidate(),
                   deletableCandidateSet.contains(selected) {
                    deleteLearnedCandidate(selected, client: sender)
                }
                return true
            }

            return true
        }

        // MARK: Actions when Candidate Window is NOT OPEN

        // MARK: Actions when Associative Bar Window is OPEN
        if associativeBarWindow.isVisible {
            // 1. Shift + Arrow Keys: Navigate candidates with Shift held (releasing Shift or Arrow commits)
            if isShift && (effectiveKeyCode == 0x7B || effectiveKeyCode == 0x7C || effectiveKeyCode == 0x7D || effectiveKeyCode == 0x7E) {
                isNavigatingAssociativeWithShift = true
                if effectiveKeyCode == 0x7C || effectiveKeyCode == 0x7D { // Right or Down
                    associativeBarWindow.selectNext()
                } else { // Left or Up
                    associativeBarWindow.selectPrevious()
                }
                return true
            }

            // 2. Space (0x31) or Tab (0x30) or Shift+Enter (0x24): Commit highlighted candidate (default 1st)
            let isShiftEnter = isShift && effectiveKeyCode == 0x24
            if effectiveKeyCode == 0x31 || effectiveKeyCode == 0x30 || isShiftEnter {
                if let candidate = associativeBarWindow.currentCandidate() {
                    commitAssociativeCandidate(candidate, client: sender)
                    return true
                }
            }

            // 3. Escape (0x35): Dismiss associative bar
            if effectiveKeyCode == 0x35 {
                associativeBarWindow.hide()
                isNavigatingAssociativeWithShift = false
                return true
            }

            // 4. Backspace (0x33): Dismiss associative bar and delete
            if effectiveKeyCode == 0x33 {
                associativeBarWindow.hide()
                isNavigatingAssociativeWithShift = false
                if !composer.isEmpty {
                    handleBackspace(client: sender)
                    return true
                }
                return false
            }

            // 5. Any other key (including Number keys 0~9, Zhuyin initials/tones, letters):
            // Dismiss associative bar immediately and fall through to let normal composition proceed!
            // Per user request, number keys must NOT intercept associative candidates.
            associativeBarWindow.hide()
            isNavigatingAssociativeWithShift = false
        }

        // In Mixed Chinese-English mode, support English punctuation `.`, `,`, and `"`
        if composer.isMixedModeEnabled && !isOption {
            // 1. Double quote `"` (Shift + ')
            if char == "\"" || (isShift && effectiveKeyCode == 0x27) {
                if composer.hasComposingComponents {
                    finalizeInFlightSyllableAtCursor()
                    hasPendingEnglishSpace = false
                } else if hasPendingEnglishSpace {
                    hasPendingEnglishSpace = false
                    if !isPrecedingItemAtCursorSpace() {
                        insertPunctuationAtCursor(" ")
                    }
                }
                insertPunctuationAtCursor("\"")
                updateMarkedText(client: sender)
                return true
            }

            // 2. Unshifted or shifted `.` and `,` when in an English context
            let isCommaKey = (!isShift && (char == "," || effectiveKeyCode == 0x2B)) || (isShift && (char == "<" || effectiveKeyCode == 0x2B))
            let isPeriodKey = (!isShift && (char == "." || effectiveKeyCode == 0x2F)) || (isShift && (char == ">" || effectiveKeyCode == 0x2F))
            if isCommaKey || isPeriodKey {
                let punctStr = isCommaKey ? "," : "."
                if composer.isCurrentInFlightEnglish {
                    finalizeInFlightSyllableAtCursor()
                    hasPendingEnglishSpace = false
                    insertPunctuationAtCursor(punctStr)
                    updateMarkedText(client: sender)
                    return true
                } else if !composer.hasComposingComponents && isPrecedingItemAtCursorEnglish() {
                    // Place `,` or `.` directly attached to the English word (moving any pending space after `,`)
                    let hadPendingSpace = hasPendingEnglishSpace
                    hasPendingEnglishSpace = false
                    insertPunctuationAtCursor(punctStr)
                    if hadPendingSpace && isCommaKey {
                        hasPendingEnglishSpace = true
                    }
                    updateMarkedText(client: sender)
                    return true
                }
            }
        }

        // In Mixed Chinese-English-Numeric mode, support numeric keypad and time colon
        if composer.isNumericModeEnabled {
            let keypadChar: Character?
            switch effectiveKeyCode {
            case 0x52: keypadChar = "0"
            case 0x53: keypadChar = "1"
            case 0x54: keypadChar = "2"
            case 0x55: keypadChar = "3"
            case 0x56: keypadChar = "4"
            case 0x57: keypadChar = "5"
            case 0x58: keypadChar = "6"
            case 0x59: keypadChar = "7"
            case 0x5B: keypadChar = "8"
            case 0x5C: keypadChar = "9"
            case 0x41: keypadChar = "."
            default: keypadChar = nil
            }
            if let kChar = keypadChar {
                composer.appendKeypadCharacter(kChar)
                hasPendingEnglishSpace = false
                updateMarkedText(client: sender)
                return true
            }

            if composer.isInFlightNumeric && (char == ":" || (isShift && effectiveKeyCode == 0x29)) {
                _ = composer.handleKey(character: ":")
                updateMarkedText(client: sender)
                return true
            }
        }

        // Check for macOS Punctuation Shortcuts
        if let punctDef = PunctuationTable.lookup(keyCode: effectiveKeyCode, character: char, isShift: isShift, isOption: isOption) {
            // If in-flight Zhuyin components exist, finalize them (first tone)
            hasPendingEnglishSpace = false
            finalizeInFlightSyllableAtCursor()

            let isSymbolPalette = (effectiveKeyCode == 0x0B || char == "B" || char == "b") && isShift && isOption
            insertPunctuationAtCursor(punctDef.primary)

            if isSymbolPalette {
                // Option + Shift + B: Open the full symbol palette immediately
                showCandidateWindowForCursor(client: sender, customCandidates: punctDef.candidates)
            } else {
                updateMarkedText(client: sender)
            }
            return true
        }

        // 1. Left Arrow (0x7B): Move caret / highlight left within composing text
        if effectiveKeyCode == 0x7B {
            if !composer.isEmpty {
                hasPendingEnglishSpace = false
                finalizeInFlightSyllableAtCursor()
                cursorIndex = max(0, cursorIndex - 1)
                updateMarkedText(client: sender)
                return true
            }
            return false
        }

        // 2. Right Arrow (0x7C): Move caret / highlight right within composing text
        if effectiveKeyCode == 0x7C {
            if !composer.isEmpty {
                hasPendingEnglishSpace = false
                finalizeInFlightSyllableAtCursor()
                cursorIndex = min(composer.items.count, cursorIndex + 1)
                updateMarkedText(client: sender)
                return true
            }
            return false
        }

        // 3. Down Arrow (0x7D): Open candidate window for the focused character or punctuation
        if effectiveKeyCode == 0x7D {
            if !composer.isEmpty {
                hasPendingEnglishSpace = false
                finalizeInFlightSyllableAtCursor()
                showCandidateWindowForCursor(client: sender)
                return true
            }
            return false
        }

        // 4. Up Arrow (0x7E)
        if effectiveKeyCode == 0x7E {
            if !composer.isEmpty {
                return true
            }
            return false
        }

        // 5. Return / Enter (0x24): Commit finalized text
        if effectiveKeyCode == 0x24 {
            if !composer.isEmpty {
                hasPendingEnglishSpace = false
                finalizeInFlightSyllableAtCursor()
                commitComposedText(client: sender)
                return true
            }
            return false
        }

        // 6. Escape (0x35): Cancel composition
        if effectiveKeyCode == 0x35 {
            if !composer.isEmpty {
                clearMarkedText(client: sender)
                resetState()
                return true
            }
            return false
        }

        // 7. Backspace (0x33)
        if effectiveKeyCode == 0x33 {
            if !composer.isEmpty {
                handleBackspace(client: sender)
                return true
            }
            return false
        }

        // 8. Forward Delete (0x75)
        if effectiveKeyCode == 0x75 {
            if !composer.isEmpty {
                handleForwardDelete(client: sender)
                return true
            }
            return false
        }

        // 9. Space Bar (0x31)
        if effectiveKeyCode == 0x31 {
            if composer.hasComposingComponents {
                let wasInFlightEnglish = composer.isMixedModeEnabled && composer.isCurrentInFlightEnglish
                // Space acts as 1st tone (陰平聲) or English word completion
                let prevCount = composer.items.count
                _ = composer.handleKey(character: " ")
                let addedCount = composer.items.count - prevCount
                if addedCount > 0 {
                    onSyllablesCompletedAtCursor(count: addedCount)
                }
                hasPendingEnglishSpace = wasInFlightEnglish
                updateMarkedText(client: sender)
                return true
            }
            if !composer.items.isEmpty {
                // In mixed mode, if cursor is right after a recognized English word, pressing Space inserts a space
                // instead of opening the candidate window (Down Arrow opens the candidate window).
                if composer.isMixedModeEnabled && isPrecedingItemAtCursorEnglish() {
                    hasPendingEnglishSpace = false
                    if !isPrecedingItemAtCursorSpace() {
                        insertPunctuationAtCursor(" ")
                    }
                    updateMarkedText(client: sender)
                    return true
                }
                // Otherwise, Space triggers candidate window for focused character or punctuation
                showCandidateWindowForCursor(client: sender)
                return true
            }
            return false
        }

        // 10. Printable Characters (Zhuyin composer keys)
        guard let characters = characters, !characters.isEmpty else {
            return false
        }

        let firstChar = characters.first!
        // Ignore control characters, escape, and Unicode private use characters
        if let ascii = firstChar.asciiValue, ascii < 0x20 {
            return false
        }
        if firstChar == "\u{1B}" || (firstChar >= "\u{F700}" && firstChar <= "\u{F8FF}") {
            return false
        }

        let prevCount = composer.items.count
        let result = composer.handleKey(character: firstChar)

        if result != .ignored {
            let addedCount = composer.items.count - prevCount
            if addedCount > 0 {
                // One or more items completed (e.g. auto-finalized English/Zhuyin token + new syllable)
                onSyllablesCompletedAtCursor(count: addedCount)
                hasPendingEnglishSpace = false
            } else if hasPendingEnglishSpace {
                // Clear pending visual space if user starts typing non-letter Zhuyin keys (e.g. 2, 5, 8, 9, 0, ., ;)
                if !EnglishWordRecognizer.shared.isAllASCIILetters(composer.currentRawKeys) {
                    hasPendingEnglishSpace = false
                }
            }
            updateMarkedText(client: sender)
            return true
        } else {
            if !composer.isEmpty {
                // Non-Zhuyin key entered during composition: commit current text first
                commitComposedText(client: sender)
                return false
            }
            return false
        }
    }

    // MARK: - Internal Item Insertion & Editing Operations

    /// Finalizes any in-flight Zhuyin components as a first-tone syllable at the current cursor position.
    private func finalizeInFlightSyllableAtCursor() {
        guard composer.hasComposingComponents else { return }
        if composer.isNumericModeEnabled && (composer.isInFlightNumeric || (!composer.currentRawKeys.isEmpty && composer.currentRawKeys.allSatisfy({ $0.isNumber }))) {
            let prevCount = composer.items.count
            composer.finalizeInFlightForCommit()
            let addedCount = composer.items.count - prevCount
            if addedCount > 0 {
                onSyllablesCompletedAtCursor(count: addedCount)
            }
            return
        }
        let prevCount = composer.items.count
        _ = composer.handleKey(character: " ")
        let addedCount = composer.items.count - prevCount
        if addedCount > 0 {
            onSyllablesCompletedAtCursor(count: addedCount)
        } else {
            composer.clearInFlight()
        }
    }

    private func isPrecedingItemAtCursorSpace() -> Bool {
        guard cursorIndex > 0, cursorIndex <= composer.items.count else { return false }
        if case .punctuation(let p) = composer.items[cursorIndex - 1], p == " " {
            return true
        }
        return false
    }

    private func isPrecedingItemAtCursorEnglish() -> Bool {
        guard cursorIndex > 0, cursorIndex <= composer.items.count else { return false }
        for idx in stride(from: cursorIndex - 1, through: 0, by: -1) {
            if let ov = userOverrides[idx] {
                let trimmed = ov.trimmingCharacters(in: .whitespaces)
                if trimmed == "\"" { return true }
                if trimmed == "," || trimmed == "." || trimmed.isEmpty { continue }
                return EnglishWordRecognizer.shared.isAllASCIILetters(trimmed)
            }
            switch composer.items[idx] {
            case .punctuation(let p):
                if p == "\"" { return true }
                if p == " " || p == "," || p == "." { continue }
                return false
            case .syllable(let syl):
                if idx < cachedDecodedChars.count {
                    let trimmed = cachedDecodedChars[idx].trimmingCharacters(in: .whitespaces)
                    if EnglishWordRecognizer.shared.isAllASCIILetters(trimmed) {
                        return true
                    }
                }
                guard !syl.rawKeys.isEmpty, EnglishWordRecognizer.shared.isAllASCIILetters(syl.rawKeys) else {
                    return false
                }
                if EnglishWordRecognizer.shared.containsUppercaseLetter(syl.rawKeys) {
                    return true
                }
                if syl.tone == .first && syl.overwriteCount >= 1 && EnglishWordRecognizer.shared.isRecognizedEnglishWord(syl.rawKeys) {
                    return true
                }
                let lowerRaw = syl.rawKeys.lowercased()
                if syl.tone == .first && ((lowerRaw.count >= 2 && EnglishWordRecognizer.curatedShortWords.contains(lowerRaw)) || lowerRaw == "a" || lowerRaw == "i") {
                    return true
                }
                return false
            }
        }
        return false
    }

    /// Called whenever one or more new syllables are completed (via tone key, space, or mixed-mode auto-split).
    private func onSyllableCompletedAtCursor() {
        onSyllablesCompletedAtCursor(count: 1)
    }

    private func onSyllablesCompletedAtCursor(count: Int) {
        guard count > 0 else { return }
        let total = composer.items.count
        guard total >= count else { return }

        var newlyAdded: [CompositionItem] = []
        newlyAdded.reserveCapacity(count)
        for _ in 0..<count {
            if let item = composer.removeItem(at: composer.items.count - 1) {
                newlyAdded.append(item)
            }
        }
        newlyAdded.reverse()

        for completedItem in newlyAdded {
            let insertPos = min(max(0, cursorIndex), composer.items.count)
            composer.insertItem(completedItem, at: insertPos)

            var shifted: [Int: String] = [:]
            for (key, val) in userOverrides {
                if key >= insertPos {
                    shifted[key + 1] = val
                } else {
                    shifted[key] = val
                }
            }
            userOverrides = shifted
            cursorIndex = insertPos + 1
        }
    }

    /// Inserts a punctuation mark at current cursor position.
    private func insertPunctuationAtCursor(_ punctuation: String) {
        let insertPos = min(max(0, cursorIndex), composer.items.count)
        composer.insertPunctuation(punctuation, at: insertPos)

        var shifted: [Int: String] = [:]
        for (key, val) in userOverrides {
            if key >= insertPos {
                shifted[key + 1] = val
            } else {
                shifted[key] = val
            }
        }
        userOverrides = shifted

        cursorIndex = insertPos + 1
    }

    /// Retrieves the text of the character immediately preceding the given item index using full-context Viterbi decoding.
    private func precedingCharacterText(before index: Int) -> String? {
        guard index > 0 && index <= composer.items.count else { return nil }
        let prevIdx = index - 1
        if let ov = userOverrides[prevIdx] {
            return ov
        }
        let items = composer.items
        if cachedDecodedItems == items && prevIdx < cachedDecodedChars.count {
            return cachedDecodedChars[prevIdx]
        }
        switch items[prevIdx] {
        case .punctuation(let p):
            return p
        case .syllable:
            var runStart = prevIdx
            while runStart > 0, case .syllable = items[runStart - 1], userOverrides[runStart - 1] == nil {
                runStart -= 1
            }
            var runSyls: [Syllable] = []
            for k in runStart...prevIdx {
                if case .syllable(let s) = items[k] {
                    runSyls.append(s)
                }
            }
            let decoded = engine.decode(syllables: runSyls, runId: runStart, topK: 1, updateHistory: false)
            let chars = decoded.candidates.first?.slotTexts ?? Array(decoded.bestText).map(String.init)
            let offset = prevIdx - runStart
            if offset < chars.count {
                return String(chars[offset])
            }
            if case .syllable(let syl) = items[prevIdx] {
                return syl.raw
            }
            return nil
        }
    }

    /// Opens the Candidate Window for the character or punctuation immediately preceding the caret.
    private func showCandidateWindowForCursor(client sender: Any!, customCandidates: [String]? = nil) {
        let items = composer.items
        guard !items.isEmpty else { return }

        associativeBarWindow.hide()
        isNavigatingAssociativeWithShift = false

        // When caret is behind an item (cursorIndex > 0), target that item (cursorIndex - 1).
        // When caret is at position 0, target the first item (index 0).
        let targetIdx: Int
        if cursorIndex > 0 {
            targetIdx = min(cursorIndex - 1, items.count - 1)
        } else {
            targetIdx = 0
        }

        deletableCandidateSet.removeAll()

        if let custom = customCandidates {
            currentCandidates = custom
            candidateSpanMap.removeAll()
            for cand in custom {
                candidateSpanMap[cand] = CandidateSpanInfo(spanLength: 1, startOffset: 0)
            }
        } else {
            let item = items[targetIdx]
            switch item {
            case .syllable:
                var subSyllables: [Syllable] = []
                var k = targetIdx
                while k < items.count, case .syllable(let s) = items[k] {
                    subSyllables.append(s)
                    k += 1
                }

                // Extract preceding contiguous syllables (up to 3) for backward phrase/idiom deduction
                var precedingSyllables: [Syllable] = []
                var p = targetIdx - 1
                while p >= 0, case .syllable(let s) = items[p] {
                    precedingSyllables.insert(s, at: 0)
                    if precedingSyllables.count >= 3 { break }
                    p -= 1
                }

                // Preceding context word
                let prevWord = precedingCharacterText(before: targetIdx)

                let entries = engine.candidatesWithSpan(
                    for: subSyllables,
                    startIndex: 0,
                    precedingSyllables: precedingSyllables,
                    prevWord: prevWord,
                    maxCount: 100
                )
                currentCandidates = entries.map { $0.text }
                candidateSpanMap.removeAll()
                for entry in entries {
                    candidateSpanMap[entry.text] = CandidateSpanInfo(spanLength: entry.spanLength, startOffset: entry.startOffset)
                    if entry.isUserLearned {
                        deletableCandidateSet.insert(entry.text)
                    }
                }

            case .punctuation(let punct):
                let activePunct = userOverrides[targetIdx] ?? punct
                currentCandidates = PunctuationTable.candidates(for: activePunct, maxCount: 100)
                candidateSpanMap.removeAll()
                for cand in currentCandidates {
                    candidateSpanMap[cand] = CandidateSpanInfo(spanLength: 1, startOffset: 0)
                }
            }
        }

        guard !currentCandidates.isEmpty else {
            candidateWindow.hide()
            isSelectingCandidate = false
            targetOverrideIndex = nil
            updateMarkedText(client: sender)
            return
        }

        self.currentClient = sender
        targetOverrideIndex = targetIdx
        isSelectingCandidate = true
        updateMarkedText(client: sender)

        // Obtain caret rectangle from client
        var caretRect = NSRect.zero
        if let client = sender as? IMKTextInput {
            let utf16Idx = (targetIdx <= cachedDecodedChars.count)
                ? cachedDecodedChars[0..<targetIdx].joined().utf16.count
                : targetIdx
            _ = client.attributes(forCharacterIndex: utf16Idx, lineHeightRectangle: &caretRect)
            if caretRect == .zero || caretRect.width == 0 {
                var actualRange = NSRange(location: NSNotFound, length: 0)
                caretRect = client.firstRect(forCharacterRange: NSRange(location: utf16Idx, length: 1), actualRange: &actualRange)
            }
            if caretRect == .zero || caretRect.width == 0 {
                if utf16Idx > 0 {
                    _ = client.attributes(forCharacterIndex: utf16Idx - 1, lineHeightRectangle: &caretRect)
                }
            }
        }
        if caretRect == .zero || caretRect.width == 0 {
            caretRect = NSRect(origin: NSEvent.mouseLocation, size: CGSize(width: 20, height: 20))
        }

        if caretRect != .zero && (caretRect.origin.x > 10 || caretRect.origin.y > 10) {
            self.lastKnownCaretRect = caretRect
        }

        var initialIndex = 0
        if let override = userOverrides[targetIdx], let idx = currentCandidates.firstIndex(of: override) {
            initialIndex = idx
        }

        candidateWindow.show(
            candidates: currentCandidates,
            deletableCandidates: deletableCandidateSet,
            selectedIndex: initialIndex,
            at: caretRect
        )
    }

    /// Deletes a user-learned word directly from the candidate menu, removes it from the learned database,
    /// immediately re-decodes the composing text to auto-correct, and refreshes the candidate menu.
    private func deleteLearnedCandidate(_ candidate: String, client sender: Any!) {
        guard !candidate.isEmpty else { return }

        if let targetIdx = targetOverrideIndex {
            if let spanInfo = candidateSpanMap[candidate], spanInfo.spanLength > 1 {
                let effectiveStartIdx = max(0, targetIdx + spanInfo.startOffset)
                let chars = Array(candidate).map(String.init)
                var allMatched = true
                for i in 0..<min(chars.count, spanInfo.spanLength) {
                    if userOverrides[effectiveStartIdx + i] != chars[i] {
                        allMatched = false
                        break
                    }
                }
                if allMatched {
                    for i in 0..<min(chars.count, spanInfo.spanLength) {
                        userOverrides.removeValue(forKey: effectiveStartIdx + i)
                    }
                }
            } else if userOverrides[targetIdx] == candidate {
                userOverrides.removeValue(forKey: targetIdx)
            }
        }

        _ = engine.removeLearnedWord(candidate)
        invalidateDecodedCache()

        if !composer.items.isEmpty {
            showCandidateWindowForCursor(client: sender)
        } else {
            candidateWindow.hide()
            isSelectingCandidate = false
            targetOverrideIndex = nil
            updateMarkedText(client: sender)
        }
    }

    /// Applies the selected candidate to the target character/punctuation index.
    /// Adaptive learning is deferred until `commitComposedText` so live lexicon costs are not mutated mid-composition.
    private func applyCandidateSelection(_ candidate: String, client sender: Any!) {
        guard let targetIdx = targetOverrideIndex else { return }
        let spanInfo = candidateSpanMap[candidate] ?? CandidateSpanInfo(spanLength: 1, startOffset: 0)
        let spanLength = spanInfo.spanLength
        let startOffset = spanInfo.startOffset
        let effectiveStartIdx = max(0, targetIdx + startOffset)
        let items = composer.items

        if spanLength > 1 {
            // Multi-syllable phrase candidate selected
            let chars = Array(candidate)
            for i in 0..<min(chars.count, spanLength) {
                userOverrides[effectiveStartIdx + i] = String(chars[i])
            }
            // Advance caret to the end of the selected phrase
            cursorIndex = min(items.count, effectiveStartIdx + spanLength)
        } else {
            // Single character or punctuation
            userOverrides[targetIdx] = candidate
            // Advance caret past the selected character
            cursorIndex = min(items.count, targetIdx + 1)
        }

        candidateWindow.hide()
        isSelectingCandidate = false
        targetOverrideIndex = nil
        updateMarkedText(client: sender)
    }

    /// Handles Backspace key editing.
    private func handleBackspace(client sender: Any!) {
        if composer.hasComposingComponents {
            _ = composer.handleBackspace()
        } else if hasPendingEnglishSpace {
            hasPendingEnglishSpace = false
        } else if !composer.items.isEmpty {
            if cursorIndex > 0 {
                // Delete the item immediately preceding the caret
                let deleteIdx = cursorIndex - 1
                composer.removeItem(at: deleteIdx)
                userOverrides.removeValue(forKey: deleteIdx)
                shiftOverridesLeft(from: deleteIdx)
                cursorIndex = max(0, cursorIndex - 1)
            }
        }

        if composer.isEmpty {
            clearMarkedText(client: sender)
            resetState()
        } else {
            updateMarkedText(client: sender)
        }
    }

    /// Handles Forward Delete (Fn+Backspace / Delete) key editing.
    private func handleForwardDelete(client sender: Any!) {
        if composer.hasComposingComponents {
            composer.clearInFlight()
        } else if !composer.items.isEmpty {
            if cursorIndex < composer.items.count {
                // Delete the item immediately following the caret
                let deleteIdx = cursorIndex
                composer.removeItem(at: deleteIdx)
                userOverrides.removeValue(forKey: deleteIdx)
                shiftOverridesLeft(from: deleteIdx)
            }
        }

        if composer.isEmpty {
            clearMarkedText(client: sender)
            resetState()
        } else {
            updateMarkedText(client: sender)
        }
    }

    private func shiftOverridesLeft(from deleteIdx: Int) {
        var shifted: [Int: String] = [:]
        for (key, val) in userOverrides {
            if key > deleteIdx {
                shifted[key - 1] = val
            } else if key < deleteIdx {
                shifted[key] = val
            }
        }
        userOverrides = shifted
    }

    // MARK: - Display String Construction

    /// Assembles the composed text and selection range based on cursor position, punctuated tokens, and in-flight Zhuyin symbols.
    private func buildDisplayString() -> (fullText: String, selectionRange: NSRange) {
        let items = composer.items
        let inFlight = composer.currentComposingZhuyin

        if items.isEmpty {
            invalidateDecodedCache()
            return (inFlight, NSRange(location: inFlight.utf16.count, length: 0))
        }

        var chars: [String]

        if cachedDecodedItems == items && cachedDecodedChars.count == items.count {
            // Fast & stable path: items have not changed (e.g. Left/Right arrow navigation or candidate selection).
            // Never re-run Viterbi over already-decoded items so other characters cannot flip.
            chars = cachedDecodedChars
            if cachedDecodedOverrides != userOverrides {
                for (overrideIdx, overrideText) in userOverrides {
                    if overrideIdx >= 0 && overrideIdx < chars.count {
                        chars[overrideIdx] = overrideText
                    }
                }
                cachedDecodedOverrides = userOverrides
                cachedDecodedChars = chars
            }
        } else {
            // Items changed (new syllable completed or item deleted):
            // Decode contiguous runs of non-overridden syllables while locking userOverrides as fixed boundaries.
            chars = [String]()
            chars.reserveCapacity(items.count)
            var idx = 0
            while idx < items.count {
                if let overrideText = userOverrides[idx] {
                    chars.append(overrideText)
                    idx += 1
                    continue
                }
                switch items[idx] {
                case .punctuation(let punct):
                    chars.append(punct)
                    idx += 1
                case .syllable:
                    let runStart = idx
                    var runSyllables = [Syllable]()
                    while idx < items.count, userOverrides[idx] == nil, case .syllable(let s) = items[idx] {
                        runSyllables.append(s)
                        idx += 1
                    }
                    let precededByEng: Bool = {
                        guard composer.isMixedModeEnabled, runStart > 0 else { return false }
                        for backIdx in stride(from: runStart - 1, through: 0, by: -1) {
                            let backStr = chars[backIdx].trimmingCharacters(in: .whitespaces)
                            if backStr == "\"" { return true }
                            if backStr == "," || backStr == "." || backStr.isEmpty { continue }
                            return EnglishWordRecognizer.shared.isAllASCIILetters(backStr)
                        }
                        return false
                    }()
                    let decoded = engine.decode(
                        syllables: runSyllables,
                        runId: runStart,
                        topK: 1,
                        precededByEnglish: precededByEng
                    )
                    var runChars = decoded.candidates.first?.slotTexts ?? Array(decoded.bestText).map(String.init)
                    if runChars.count != runSyllables.count {
                        runChars = runSyllables.map {
                            let text = engine.decode(syllables: [$0], topK: 1, updateHistory: false).bestText
                            return text.isEmpty ? $0.raw : text
                        }
                    }
                    chars.append(contentsOf: runChars)
                }
            }
            cachedDecodedItems = items
            cachedDecodedOverrides = userOverrides
            cachedDecodedChars = chars
        }

        // Safe insertion position
        let safeCursor = min(max(0, cursorIndex), chars.count)

        // 3. Assemble fullText (with smart space after English word when pending or typing next English word)
        var before = chars[0..<safeCursor].joined()
        let after = chars[safeCursor...].joined()
        if composer.isMixedModeEnabled && !before.hasSuffix(" ") {
            let precedingIsEnglish = isPrecedingItemAtCursorEnglish()
            if hasPendingEnglishSpace {
                if inFlight.isEmpty || EnglishWordRecognizer.shared.isAllASCIILetters(inFlight) {
                    before += " "
                }
            } else if precedingIsEnglish && !inFlight.isEmpty && EnglishWordRecognizer.shared.isAllASCIILetters(inFlight) {
                // Defensive safety net: if preceding item is an English word and user is typing next English word,
                // ensure a space visually separates them even if hasPendingEnglishSpace was somehow cleared
                before += " "
            }
        }
        let fullText = before + inFlight + after

        // 4. Determine selection range:
        // In macOS IMK / NSTextInputClient, a selectionRange with length > 0 causes the client
        // application's caret appearance to jump to the very end of the marked text.
        // Keeping length == 0 ensures the visual cursor remains stably at the user's current
        // caret position (cursorIndex) when modifying characters or browsing candidates.
        let caretLoc = before.utf16.count + inFlight.utf16.count
        return (fullText, NSRange(location: caretLoc, length: 0))
    }

    // MARK: - Client Text Operations

    private func updateMarkedText(client sender: Any!) {
        guard let client = sender as? IMKTextInput else { return }
        let displayInfo = buildDisplayString()
        guard !displayInfo.fullText.isEmpty else {
            clearMarkedText(client: sender)
            return
        }

        let attrString = NSAttributedString(
            string: displayInfo.fullText,
            attributes: [
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .markedClauseSegment: 0
            ]
        )

        client.setMarkedText(
            attrString,
            selectionRange: displayInfo.selectionRange,
            replacementRange: NSRange(location: NSNotFound, length: NSNotFound)
        )

        // Capture current caret position while marked text is active
        var rect = NSRect.zero
        let selLoc = displayInfo.selectionRange.location
        let queryIdx = max(0, selLoc > 0 ? selLoc - 1 : 0)
        _ = client.attributes(forCharacterIndex: queryIdx, lineHeightRectangle: &rect)
        if rect == .zero || rect.width == 0 {
            var actualRange = NSRange(location: NSNotFound, length: 0)
            rect = client.firstRect(forCharacterRange: NSRange(location: queryIdx, length: 1), actualRange: &actualRange)
        }
        if rect != .zero && (rect.origin.x > 10 || rect.origin.y > 10) {
            if selLoc > 0 {
                rect.origin.x += (rect.width > 0 ? rect.width : 16.0)
            }
            self.lastKnownCaretRect = rect
        }

        updateAssociativeBarIfNeeded(client: sender)
    }

    private func clearMarkedText(client sender: Any!) {
        guard let client = sender as? IMKTextInput else { return }
        client.setMarkedText(
            NSAttributedString(string: ""),
            selectionRange: NSRange(location: 0, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: NSNotFound)
        )
        if composer.isEmpty {
            associativeBarWindow.hide()
            isNavigatingAssociativeWithShift = false
        }
    }

    private func commitComposedText(client sender: Any!) {
        guard let client = sender as? IMKTextInput else { return }
        hasPendingEnglishSpace = false
        finalizeInFlightSyllableAtCursor()
        // Ensure internal cursor is positioned at the very end of the composed items
        cursorIndex = composer.items.count
        let displayInfo = buildDisplayString()
        var committedChineseWord: String? = nil
        if !displayInfo.fullText.isEmpty {
            let fullLen = displayInfo.fullText.utf16.count
            // 1. Explicitly move client selection to the end of the marked text before inserting
            client.setMarkedText(
                NSAttributedString(string: displayInfo.fullText),
                selectionRange: NSRange(location: fullLen, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: NSNotFound)
            )

            // Capture the caret position AT THE VERY END OF THE COMMITTED TEXT right before inserting
            if fullLen > 0 {
                var rect = NSRect.zero
                let queryIdx = fullLen - 1
                _ = client.attributes(forCharacterIndex: queryIdx, lineHeightRectangle: &rect)
                if rect == .zero || rect.width == 0 {
                    var actualRange = NSRange(location: NSNotFound, length: 0)
                    rect = client.firstRect(forCharacterRange: NSRange(location: queryIdx, length: 1), actualRange: &actualRange)
                }
                if rect != .zero && (rect.origin.x > 10 || rect.origin.y > 10) {
                    rect.origin.x += (rect.width > 0 ? rect.width : 16.0)
                    self.lastKnownCaretRect = rect
                }
            }

            // 2. Insert the committed text into the document
            client.insertText(displayInfo.fullText, replacementRange: NSRange(location: NSNotFound, length: NSNotFound))

            // Trigger adaptive learning on the committed sentence:
            engine.learnCommittedSentence(
                items: composer.items,
                committedText: displayInfo.fullText,
                userOverrides: userOverrides
            )

            if HaoZhuyinPreferences.shared.isAssociativePhraseEnabled {
                committedChineseWord = extractLastChineseWord(from: displayInfo.fullText)
            }
        }
        resetState()

        // 3. Show associative phrase bar if enabled and word found
        if let word = committedChineseWord {
            showAssociativeBar(after: word, client: client)
        }
    }

    // MARK: - Associative Phrase Prediction (聯想詞) Operations

    /// Checks and updates the associative prediction bar based on current composition or recently committed text.
    private func updateAssociativeBarIfNeeded(client sender: Any!) {
        guard HaoZhuyinPreferences.shared.isAssociativePhraseEnabled else {
            if associativeBarWindow.isVisible {
                associativeBarWindow.hide()
                isNavigatingAssociativeWithShift = false
            }
            return
        }

        // 1. If candidate window (選字窗) is open, associative bar must stay hidden
        if isSelectingCandidate {
            associativeBarWindow.hide()
            isNavigatingAssociativeWithShift = false
            return
        }

        // 2. If user is in the middle of typing Zhuyin components for a syllable (e.g. ㄍ, ㄍㄨ), hide
        if composer.hasComposingComponents {
            associativeBarWindow.hide()
            isNavigatingAssociativeWithShift = false
            return
        }

        // 3. If composer has items and cursorIndex > 0:
        if !composer.items.isEmpty && cursorIndex > 0 {
            let maxIdx = min(cursorIndex, cachedDecodedChars.count)
            let textBeforeCursor = cachedDecodedChars.prefix(maxIdx).joined()
            if let word = extractLastChineseWord(from: textBeforeCursor), let client = sender as? IMKTextInput {
                showAssociativeBar(after: word, client: client)
                return
            }
        }

        // Otherwise (composer empty or no Chinese word before cursor), hide
        associativeBarWindow.hide()
        isNavigatingAssociativeWithShift = false
    }

    private func extractLastChineseWord(from text: String) -> String? {
        guard !text.isEmpty else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let lastChar = trimmed.last, "。！？\n".contains(lastChar) {
            return nil
        }
        var hanChars: [Character] = []
        for ch in trimmed.reversed() {
            if let scalar = ch.unicodeScalars.first,
               (scalar.value >= 0x4E00 && scalar.value <= 0x9FFF) ||
               (scalar.value >= 0x3400 && scalar.value <= 0x4DBF) ||
               (scalar.value >= 0x20000 && scalar.value <= 0x2A6DF) {
                hanChars.append(ch)
                if hanChars.count >= 8 { break }
            } else {
                if !hanChars.isEmpty { break }
            }
        }
        guard !hanChars.isEmpty else { return nil }
        return String(hanChars.reversed())
    }

    private func showAssociativeBar(after word: String, client: IMKTextInput) {
        guard HaoZhuyinPreferences.shared.isAssociativePhraseEnabled else { return }
        self.currentClient = client
        lastCommittedWordForAssociation = word
        let candidates = engine.associativePhrases(after: word, maxCount: 9)
        guard !candidates.isEmpty else {
            associativeBarWindow.hide()
            return
        }

        var caretRect = NSRect.zero
        if self.lastKnownCaretRect != .zero && (self.lastKnownCaretRect.origin.x > 10 || self.lastKnownCaretRect.origin.y > 10) {
            caretRect = self.lastKnownCaretRect
        } else {
            let selRange = client.selectedRange()
            if selRange.location != NSNotFound {
                var actual = NSRange(location: NSNotFound, length: 0)
                let r = client.firstRect(forCharacterRange: NSRange(location: max(0, selRange.location - 1), length: 1), actualRange: &actual)
                if r != .zero && r.width > 0 && (r.origin.x > 10 || r.origin.y > 10) {
                    caretRect = r
                } else {
                    var attrRect = NSRect.zero
                    if client.attributes(forCharacterIndex: max(0, selRange.location - 1), lineHeightRectangle: &attrRect) != nil {
                        if attrRect != .zero && attrRect.width > 0 && (attrRect.origin.x > 10 || attrRect.origin.y > 10) {
                            caretRect = attrRect
                        }
                    }
                }
            }
            if caretRect == .zero || (caretRect.origin.x <= 10 && caretRect.origin.y <= 10) {
                caretRect = NSRect(origin: NSEvent.mouseLocation, size: CGSize(width: 20, height: 20))
            }
        }

        associativeBarWindow.show(candidates: candidates, at: caretRect)
    }

    private func commitAssociativeCandidate(_ candidate: String, client sender: Any!) {
        guard let client = sender as? IMKTextInput else { return }
        hasPendingEnglishSpace = false
        finalizeInFlightSyllableAtCursor()

        let precedingWord: String?
        if !composer.isEmpty {
            let displayInfo = buildDisplayString()
            let composedText = displayInfo.fullText
            let combinedText = composedText + candidate
            let fullLen = combinedText.utf16.count

            // Explicitly set marked text with the combined text and caret at the end
            client.setMarkedText(
                NSAttributedString(string: combinedText),
                selectionRange: NSRange(location: fullLen, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: NSNotFound)
            )

            // Capture the caret position AT THE VERY END OF THE COMBINED TEXT right before inserting
            var rect = NSRect.zero
            let queryIdx = max(0, fullLen - 1)
            _ = client.attributes(forCharacterIndex: queryIdx, lineHeightRectangle: &rect)
            if rect == .zero || rect.width == 0 {
                var actualRange = NSRange(location: NSNotFound, length: 0)
                rect = client.firstRect(forCharacterRange: NSRange(location: queryIdx, length: 1), actualRange: &actualRange)
            }
            if rect != .zero && (rect.origin.x > 10 || rect.origin.y > 10) {
                rect.origin.x += (rect.width > 0 ? rect.width : 16.0)
                self.lastKnownCaretRect = rect
            }

            // Insert combined text into document
            client.insertText(combinedText, replacementRange: NSRange(location: NSNotFound, length: NSNotFound))

            // Trigger adaptive learning on the composed portion
            engine.learnCommittedSentence(
                items: composer.items,
                committedText: composedText,
                userOverrides: userOverrides
            )

            precedingWord = extractLastChineseWord(from: composedText) ?? lastCommittedWordForAssociation
            resetState()
        } else {
            precedingWord = lastCommittedWordForAssociation
            client.insertText(candidate, replacementRange: NSRange(location: NSNotFound, length: NSNotFound))

            let charWidth = (self.lastKnownCaretRect.width > 0) ? self.lastKnownCaretRect.width : 16.0
            self.lastKnownCaretRect.origin.x += CGFloat(candidate.count) * charWidth
        }

        // Record bigram transition in user lexicon if previous word existed
        if let prevWord = precedingWord {
            engine.userLexicon.recordBigram(prev: prevWord, next: candidate)
        }
        lastCommittedWordForAssociation = candidate

        // Chain associative prediction (連鎖聯想)
        if HaoZhuyinPreferences.shared.isAssociativePhraseEnabled {
            showAssociativeBar(after: candidate, client: client)
        } else {
            associativeBarWindow.hide()
            isNavigatingAssociativeWithShift = false
        }
    }

    // MARK: - Menu Bar Menu (Input Method Menu)

    public override func menu() -> NSMenu! {
        let menu = NSMenu()

        // 1. Version title (simplified to "好注音 V1.0.2")
        let titleItem = NSMenuItem(title: "好注音 V1.0.2", action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)

        menu.addItem(NSMenuItem.separator())

        // 2. Candidate Window Orientation (Horizontal / Vertical)
        // NOTE: IMK input menus are rendered out-of-process by TextInputMenuAgent, which
        // does NOT dispatch actions for items nested inside submenus. These items must
        // therefore be top-level, otherwise selecting them silently does nothing.
        let isVertical = (HaoZhuyinPreferences.shared.candidateOrientation == .vertical)

        let horizontalItem = NSMenuItem(
            title: "橫式選字窗",
            action: #selector(setOrientationHorizontalAction(_:)),
            keyEquivalent: ""
        )
        horizontalItem.target = self
        horizontalItem.state = isVertical ? .off : .on
        menu.addItem(horizontalItem)

        let verticalItem = NSMenuItem(
            title: "直式選字窗",
            action: #selector(setOrientationVerticalAction(_:)),
            keyEquivalent: ""
        )
        verticalItem.target = self
        verticalItem.state = isVertical ? .on : .off
        menu.addItem(verticalItem)

        menu.addItem(NSMenuItem.separator())

        // 3. Keyboard Spatial Model (手滑相鄰按鍵容錯) Toggle
        let isSpatialEnabled = HaoZhuyinPreferences.shared.isSpatialToleranceEnabled
        let spatialItem = NSMenuItem(
            title: "按鍵相鄰容錯 (手滑自動修正)",
            action: #selector(toggleSpatialToleranceAction(_:)),
            keyEquivalent: ""
        )
        spatialItem.target = self
        spatialItem.state = isSpatialEnabled ? .on : .off
        menu.addItem(spatialItem)

        // 4. Mixed Chinese-English Typing (中英混打) Toggle
        let isMixedEnabled = HaoZhuyinPreferences.shared.isMixedModeEnabled
        let mixedItem = NSMenuItem(
            title: "中英混打",
            action: #selector(toggleMixedModeAction(_:)),
            keyEquivalent: ""
        )
        mixedItem.target = self
        mixedItem.state = isMixedEnabled ? .on : .off
        menu.addItem(mixedItem)

        // 5. Mixed Chinese-English-Numeric Typing (中英數混打) Toggle
        let isNumericEnabled = HaoZhuyinPreferences.shared.isMixedNumericModeEnabled
        let numericItem = NSMenuItem(
            title: "中英數混打",
            action: #selector(toggleMixedNumericModeAction(_:)),
            keyEquivalent: ""
        )
        numericItem.target = self
        numericItem.state = isNumericEnabled ? .on : .off
        menu.addItem(numericItem)

        // 6. Associative Phrase Prediction (聯想詞) Toggle
        let isAssociativeEnabled = HaoZhuyinPreferences.shared.isAssociativePhraseEnabled
        let associativeItem = NSMenuItem(
            title: "聯想詞",
            action: #selector(toggleAssociativePhraseAction(_:)),
            keyEquivalent: ""
        )
        associativeItem.target = self
        associativeItem.state = isAssociativeEnabled ? .on : .off
        menu.addItem(associativeItem)

        menu.addItem(NSMenuItem.separator())

        // 4. Pause Self-Learning Toggle
        let isPaused = engine.userLexicon.data.isLearningPaused
        let pauseItem = NSMenuItem(
            title: "暫停自我學習",
            action: #selector(togglePauseLearningAction(_:)),
            keyEquivalent: ""
        )
        pauseItem.target = self
        pauseItem.state = isPaused ? .on : .off
        menu.addItem(pauseItem)

        // 4. Clear Learned Data
        let clearItem = NSMenuItem(
            title: "清除學習紀錄...",
            action: #selector(clearLearningDataAction(_:)),
            keyEquivalent: ""
        )
        clearItem.target = self
        menu.addItem(clearItem)

        menu.addItem(NSMenuItem.separator())

        // 5. Article Ingestion Learning & Export/Import Learning Records
        let articleImportItem = NSMenuItem(
            title: "匯入文章學習...",
            action: #selector(importArticleLearningAction(_:)),
            keyEquivalent: ""
        )
        articleImportItem.target = self
        menu.addItem(articleImportItem)

        let exportItem = NSMenuItem(
            title: "匯出學習紀錄...",
            action: #selector(exportLearningDataAction(_:)),
            keyEquivalent: ""
        )
        exportItem.target = self
        menu.addItem(exportItem)

        let importItem = NSMenuItem(
            title: "匯入學習紀錄...",
            action: #selector(importLearningDataAction(_:)),
            keyEquivalent: ""
        )
        importItem.target = self
        menu.addItem(importItem)

        return menu
    }

    @objc private func importArticleLearningAction(_ sender: Any?) {
        NSLog("[HaoZhuyin] Menu: opening ArticleImportWindowController")
        ArticleImportWindowController.shared.presentWindow()
    }

    @objc private func setOrientationHorizontalAction(_ sender: Any?) {
        NSLog("[HaoZhuyin] Menu: candidate orientation -> horizontal")
        HaoZhuyinPreferences.shared.candidateOrientation = .horizontal
    }

    @objc private func setOrientationVerticalAction(_ sender: Any?) {
        NSLog("[HaoZhuyin] Menu: candidate orientation -> vertical")
        HaoZhuyinPreferences.shared.candidateOrientation = .vertical
    }

    @objc private func toggleSpatialToleranceAction(_ sender: Any?) {
        let current = HaoZhuyinPreferences.shared.isSpatialToleranceEnabled
        NSLog("[HaoZhuyin] Menu: spatial tolerance -> \(!current)")
        HaoZhuyinPreferences.shared.isSpatialToleranceEnabled = !current
    }

    @objc private func toggleMixedModeAction(_ sender: Any?) {
        let current = HaoZhuyinPreferences.shared.isMixedModeEnabled
        NSLog("[HaoZhuyin] Menu: mixed Chinese-English mode -> \(!current)")
        HaoZhuyinPreferences.shared.isMixedModeEnabled = !current
    }

    @objc private func toggleMixedNumericModeAction(_ sender: Any?) {
        let current = HaoZhuyinPreferences.shared.isMixedNumericModeEnabled
        NSLog("[HaoZhuyin] Menu: mixed Chinese-English-Numeric mode -> \(!current)")
        HaoZhuyinPreferences.shared.isMixedNumericModeEnabled = !current
    }

    @objc private func toggleAssociativePhraseAction(_ sender: Any?) {
        let current = HaoZhuyinPreferences.shared.isAssociativePhraseEnabled
        NSLog("[HaoZhuyin] Menu: associative phrase mode -> \(!current)")
        HaoZhuyinPreferences.shared.isAssociativePhraseEnabled = !current
        if current {
            associativeBarWindow.hide()
            isNavigatingAssociativeWithShift = false
        }
    }

    @objc private func togglePauseLearningAction(_ sender: Any?) {
        let current = engine.userLexicon.data.isLearningPaused
        engine.userLexicon.setLearningPaused(!current)
    }

    @objc private func clearLearningDataAction(_ sender: Any?) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "確定要清除學習紀錄嗎？"
        alert.informativeText = "此動作將會清除所有已自我學習的選字偏好、常用詞與詞庫統計，且無法復原。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "確定清除")
        alert.addButton(withTitle: "取消")

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            engine.userLexicon.clearAllLearnedData()
            engine.reloadUserLexicon()
            invalidateDecodedCache()
            NSLog("[HaoZhuyin] User confirmed and cleared all learned data.")
        } else {
            NSLog("[HaoZhuyin] User cancelled clearing learned data.")
        }
    }

    @objc private func exportLearningDataAction(_ sender: Any?) {
        NSApp.activate(ignoringOtherApps: true)
        let savePanel = NSSavePanel()
        savePanel.title = "匯出好注音學習紀錄"
        savePanel.prompt = "匯出"
        savePanel.nameFieldStringValue = "HaoZhuyin_LearningData.json"
        savePanel.canCreateDirectories = true
        savePanel.allowedContentTypes = [.json]

        if savePanel.runModal() == .OK, let targetURL = savePanel.url {
            do {
                try engine.userLexicon.export(to: targetURL)
                let alert = NSAlert()
                alert.messageText = "匯出成功"
                alert.informativeText = "學習紀錄已成功匯出至：\n\(targetURL.lastPathComponent)"
                alert.alertStyle = .informational
                alert.addButton(withTitle: "好")
                alert.runModal()
            } catch {
                let alert = NSAlert()
                alert.messageText = "匯出失敗"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .critical
                alert.addButton(withTitle: "好")
                alert.runModal()
            }
        }
    }

    @objc private func importLearningDataAction(_ sender: Any?) {
        NSApp.activate(ignoringOtherApps: true)
        let openPanel = NSOpenPanel()
        openPanel.title = "匯入好注音學習紀錄"
        openPanel.prompt = "選擇檔案"
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = false
        openPanel.allowsMultipleSelection = false
        openPanel.allowedContentTypes = [.json]

        if openPanel.runModal() == .OK, let sourceURL = openPanel.url {
            let choiceAlert = NSAlert()
            choiceAlert.messageText = "匯入學習紀錄"
            choiceAlert.informativeText = "請問要將檔案內容「合併」至現有學習紀錄，還是完全「覆蓋」目前紀錄？"
            choiceAlert.alertStyle = .informational
            choiceAlert.addButton(withTitle: "合併")
            choiceAlert.addButton(withTitle: "覆蓋")
            choiceAlert.addButton(withTitle: "取消")

            let choice = choiceAlert.runModal()
            if choice == .alertThirdButtonReturn {
                return
            }
            let shouldMerge = (choice == .alertFirstButtonReturn)

            do {
                try engine.userLexicon.importData(from: sourceURL, merge: shouldMerge)
                engine.reloadUserLexicon()
                invalidateDecodedCache()
                let modeString = shouldMerge ? "合併" : "覆蓋"
                let successAlert = NSAlert()
                successAlert.messageText = "匯入成功"
                successAlert.informativeText = "學習紀錄已成功\(modeString)載入。"
                successAlert.alertStyle = .informational
                successAlert.addButton(withTitle: "好")
                successAlert.runModal()
            } catch {
                let errorAlert = NSAlert()
                errorAlert.messageText = "匯入失敗"
                errorAlert.informativeText = "檔案格式不正確或已損毀：\n\(error.localizedDescription)"
                errorAlert.alertStyle = .critical
                errorAlert.addButton(withTitle: "好")
                errorAlert.runModal()
            }
        }
    }
}
