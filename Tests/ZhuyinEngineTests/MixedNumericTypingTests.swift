import XCTest
@testable import ZhuyinEngine

final class MixedNumericTypingTests: XCTestCase {
    private func createSetup() -> (BopomofoComposer, ZhuyinEngine) {
        let composer = BopomofoComposer()
        let engine = ZhuyinEngine.production()
        composer.isMixedModeEnabled = true
        engine.isMixedModeEnabled = true
        composer.isNumericModeEnabled = true
        engine.isNumericModeEnabled = true
        composer.syllableValidator = { syl in
            return engine.trie.root.children[syl] != nil
        }
        return (composer, engine)
    }

    private func decodeItems(_ items: [CompositionItem], engine: ZhuyinEngine) -> String {
        var result = ""
        var i = 0
        var prevWasEnglish = false
        while i < items.count {
            switch items[i] {
            case .punctuation(let p):
                result += p
                if p == "\"" { prevWasEnglish = true }
                i += 1
            case .syllable:
                var run = [Syllable]()
                while i < items.count, case .syllable(let s) = items[i] {
                    run.append(s)
                    i += 1
                }
                let dec = engine.decode(syllables: run, topK: 1, precededByEnglish: prevWasEnglish)
                result += dec.bestText
                if let lastWord = dec.candidates.first?.words.last {
                    prevWasEnglish = EnglishWordRecognizer.shared.isAllASCIILetters(lastWord)
                }
            }
        }
        return result
    }

    /// Pattern A: Tone key without composition starts a number token ("我有3個")
    func testPatternAToneKeyWithoutCompositionProducesNumber() {
        let (composer, engine) = createSetup()

        // ji3 (我) + u.3 (有) + 3 (digit 3) + ek7 (個)
        composer.handleKeys("ji3u.3")
        XCTAssertFalse(composer.hasComposingComponents)

        // Type '3': buffer is empty -> Pattern A starts numeric token
        composer.handleKey(character: "3")
        XCTAssertTrue(composer.isInFlightNumeric)
        XCTAssertEqual(composer.currentRawKeys, "3")

        // Next character 'e' (ㄍ, letter) finalizes '3' as punctuation and starts '個'
        composer.handleKeys("ek7")
        XCTAssertEqual(decodeItems(composer.items, engine: engine), "我有3個")
    }

    /// Pattern B: Pure digit slot collisions convert to a number token ("2026年")
    func testPatternBPureDigitSlotCollisionProducesNumber() {
        let (composer, engine) = createSetup()

        // 2 (ㄉ) + 0 (ㄢ) -> 2 (initial collision!) -> converts to number 202 -> 6 (digit) -> 2026
        // su06 (ㄋㄧㄢˊ = 年)
        composer.handleKeys("2026su06")
        XCTAssertEqual(decodeItems(composer.items, engine: engine), "2026年")
    }

    /// Pattern C: Digit token followed by colliding letter key finalizes number ("我18歲")
    func testPatternCDigitFollowedByCollidingLetterProducesNumber() {
        let (composer, engine) = createSetup()

        // ji3 (我) + 18 (ㄅㄚ, all digits) + n (ㄙ, initial letter collision!) -> 18 finalized + njo4 (歲)
        composer.handleKeys("ji318njo4")
        XCTAssertEqual(decodeItems(composer.items, engine: engine), "我18歲")
    }

    /// Pattern D: Pure digits committed by Enter without tone key ("50")
    func testPatternDPureDigitsCommittedByEnter() {
        let (composer, engine) = createSetup()

        // 5 (ㄓ) + 0 (ㄢ) -> user presses Enter (calls finalizeInFlightForCommit)
        composer.handleKeys("50")
        XCTAssertTrue(composer.hasComposingComponents)
        XCTAssertFalse(composer.isInFlightNumeric)

        composer.finalizeInFlightForCommit()
        XCTAssertEqual(decodeItems(composer.items, engine: engine), "50")
    }

    /// Pattern E: Pure digit + tone key producing invalid Mandarin syllable converts to number ("13", "14")
    func testPatternEToneKeyWithInvalidSyllableProducesNumber() {
        let (composer, engine) = createSetup()

        // 1 (ㄅ) + 3 (ˇ): ㄅˇ does not exist in Mandarin -> converts to number 13
        composer.handleKeys("13")
        XCTAssertTrue(composer.isInFlightNumeric)
        XCTAssertEqual(composer.currentRawKeys, "13")

        composer.finalizeInFlightForCommit()
        XCTAssertEqual(decodeItems(composer.items, engine: engine), "13")

        // 1 (ㄅ) + 4 (ˋ): ㄅˋ does not exist in Mandarin -> converts to number 14
        composer.clear()
        composer.handleKeys("14")
        XCTAssertTrue(composer.isInFlightNumeric)
        XCTAssertEqual(composer.currentRawKeys, "14")

        composer.finalizeInFlightForCommit()
        XCTAssertEqual(decodeItems(composer.items, engine: engine), "14")
    }

    /// Q1 Choice: Ambiguous syllables default to Chinese with Down Arrow candidate containing halfwidth digits
    func testAmbiguousDigitSyllablesDefaultToChineseWithNumericCandidate() {
        let (composer, engine) = createSetup()

        // 18 + Space: ㄅㄚ (1st tone) -> Chinese default "八"
        composer.handleKeys("18 ")
        XCTAssertEqual(composer.completedSyllables.count, 1)
        let syl18 = composer.completedSyllables[0]
        let decoded18 = engine.decode(syllables: [syl18], topK: 1)
        XCTAssertEqual(decoded18.bestText, "八")

        // Candidate window for 18 includes halfwidth "18"
        let cands18 = engine.candidatesWithSpan(for: [syl18]).map { $0.text }
        XCTAssertTrue(cands18.contains("18"), "Candidates for '八' should include halfwidth '18'")

        // 183: ㄅㄚˇ (3rd tone) -> Chinese default "把"
        composer.clear()
        composer.handleKeys("183")
        XCTAssertEqual(composer.completedSyllables.count, 1)
        let syl183 = composer.completedSyllables[0]
        let decoded183 = engine.decode(syllables: [syl183], topK: 1)
        XCTAssertEqual(decoded183.bestText, "把")

        // Candidate window for 183 includes halfwidth "183"
        let cands183 = engine.candidatesWithSpan(for: [syl183]).map { $0.text }
        XCTAssertTrue(cands183.contains("183"), "Candidates for '把' should include halfwidth '183'")
    }

    /// Decimal number input with period ("3.14")
    func testDecimalNumberInput() {
        let (composer, engine) = createSetup()

        // 3 (Pattern A) + . + 1 + 4
        composer.handleKeys("3.14")
        XCTAssertTrue(composer.isInFlightNumeric)
        XCTAssertEqual(composer.currentRawKeys, "3.14")

        composer.finalizeInFlightForCommit()
        XCTAssertEqual(decodeItems(composer.items, engine: engine), "3.14")
    }

    /// Date format with slashes ("2026/11/01")
    func testDateInputWithSlashes() {
        let (composer, engine) = createSetup()

        composer.handleKeys("2026/11/01")
        XCTAssertTrue(composer.isInFlightNumeric)
        XCTAssertEqual(composer.currentRawKeys, "2026/11/01")

        composer.finalizeInFlightForCommit()
        XCTAssertEqual(decodeItems(composer.items, engine: engine), "2026/11/01")
    }

    /// Time format with colon ("12:30")
    func testTimeInputWithColon() {
        let (composer, engine) = createSetup()

        composer.handleKeys("12:30")
        XCTAssertTrue(composer.isInFlightNumeric)
        XCTAssertEqual(composer.currentRawKeys, "12:30")

        composer.finalizeInFlightForCommit()
        XCTAssertEqual(decodeItems(composer.items, engine: engine), "12:30")
    }

    /// Amount / counter pattern with colliding initial or medial ("50年", "50m06")
    func testAmountPatternWithCollidingMedial() {
        let (composer, engine) = createSetup()

        // 5 (ㄓ) + 0 (ㄢ) + s (ㄋ, initial colliding) + u (ㄧ) + 0 (ㄢ) + 6 (ˊ) -> 50 finalized + 年
        composer.handleKeys("50su06")
        XCTAssertEqual(composer.items.first, .punctuation("50"))
        XCTAssertEqual(decodeItems(composer.items, engine: engine), "50年")

        // Also test 50m06 directly: verifies 50 is auto-finalized as punctuation and m06 forms ㄩㄢˊ
        composer.clear()
        composer.handleKeys("50m06")
        XCTAssertEqual(composer.items.count, 2)
        XCTAssertEqual(composer.items[0], .punctuation("50"))
        XCTAssertEqual(composer.items[1].syllable?.raw, "ㄩㄢˊ")
    }

    /// Numeric Keypad input
    func testNumericKeypadInput() {
        let (composer, engine) = createSetup()

        composer.appendKeypadCharacter("2")
        composer.appendKeypadCharacter("0")
        composer.appendKeypadCharacter("2")
        composer.appendKeypadCharacter("6")
        XCTAssertTrue(composer.isInFlightNumeric)
        XCTAssertEqual(composer.currentRawKeys, "2026")

        composer.finalizeInFlightForCommit()
        XCTAssertEqual(decodeItems(composer.items, engine: engine), "2026")
    }

    /// Mixed Chinese + English + Numbers together ("我用iPhone15")
    func testMixedChineseEnglishNumericTogether() {
        let (composer, engine) = createSetup()

        // ji3 (我) + m/4 (用) + iPhone + 15 (1ㄅ + 5ㄓ initial collision -> 15)
        composer.handleKeys("ji3m/4iPhone15")
        composer.finalizeInFlightForCommit()
        XCTAssertEqual(decodeItems(composer.items, engine: engine), "我用iPhone15")
    }

    /// Ensure Chinese sentences remain completely intact ("我是一位學生")
    func testChineseSentencesUnaffected() {
        let (composer, engine) = createSetup()

        // 我 (ji3) + 是 (g4) + 一 (u ) + 位 (jo4) + 學 (vm,6) + 生 (g/ )
        composer.handleKeys("ji3g4u jo4vm,6g/ ")
        XCTAssertEqual(decodeItems(composer.items, engine: engine), "我是一位學生")
    }

    /// Step-by-step Backspace with numeric tokens
    func testStepByStepBackspaceWithNumericTokens() {
        let (composer, _) = createSetup()

        composer.handleKeys("2026")
        XCTAssertEqual(composer.currentComposingZhuyin, "2026")

        composer.handleBackspace()
        XCTAssertEqual(composer.currentComposingZhuyin, "202")

        composer.handleBackspace()
        XCTAssertEqual(composer.currentComposingZhuyin, "ㄉㄢ")

        composer.handleBackspace()
        XCTAssertEqual(composer.currentComposingZhuyin, "ㄉ")

        composer.handleBackspace()
        XCTAssertTrue(composer.isEmpty)
    }

    /// When numeric mode is disabled, pure Zhuyin behavior is preserved
    func testNumericModeDisabledPreservesPureZhuyinBehavior() {
        let composer = BopomofoComposer()
        let engine = ZhuyinEngine.production()
        composer.isMixedModeEnabled = false
        engine.isMixedModeEnabled = false
        composer.isNumericModeEnabled = false
        engine.isNumericModeEnabled = false

        // In pure Zhuyin, pressing '3' with empty buffer is ignored
        let res = composer.handleKey(character: "3")
        XCTAssertEqual(res, .ignored)
        XCTAssertTrue(composer.isEmpty)
    }

    /// Full date scenario: "2026年5月18日"
    func testFullDateScenario2026Year5Month18Day() {
        let (composer, engine) = createSetup()

        // 2026 + su06 (年) + 5 + m,4 (月) + 18 + b4 (日)
        composer.handleKeys("2026su065m,418b4")
        XCTAssertEqual(decodeItems(composer.items, engine: engine), "2026年5月18日")
    }

    /// Single digit month and counting unit combinations with phonotactic splitting (Scheme A + B)
    func testSingleDigitInitialPhonotacticCombinations() {
        let (composer, engine) = createSetup()

        // 1月 (1 + m,4): ㄅ + ㄩ cannot combine -> 1月
        composer.handleKeys("1m,4")
        XCTAssertEqual(decodeItems(composer.items, engine: engine), "1月")

        // 2月 (2 + m,4): ㄉ + ㄩ cannot combine -> 2月
        composer.clear()
        composer.handleKeys("2m,4")
        XCTAssertEqual(decodeItems(composer.items, engine: engine), "2月")

        // 5月 (5 + m,4): ㄓ + ㄩ cannot combine -> 5月
        composer.clear()
        composer.handleKeys("5m,4")
        XCTAssertEqual(decodeItems(composer.items, engine: engine), "5月")

        // 5 + u4 (ㄧˋ): ㄓ + ㄧ cannot combine -> 5 is split into punctuation, u4 forms ㄧˋ
        composer.clear()
        composer.handleKeys("5u4")
        XCTAssertEqual(composer.items.count, 2)
        XCTAssertEqual(composer.items[0], .punctuation("5"))
        XCTAssertEqual(composer.items[1].syllable?.raw, "ㄧˋ")
    }
}
