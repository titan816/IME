import XCTest
@testable import ZhuyinEngine

final class MixedTypingTests: XCTestCase {
    func testMixedModeDisabledPreservesPureZhuyinBehavior() {
        let composer = BopomofoComposer()
        composer.isMixedModeEnabled = false
        let engine = ZhuyinEngine.production()
        engine.isMixedModeEnabled = false

        // Typing "Apple " when mixed mode is disabled should behave as standard lowercase Zhuyin (ㄍㄠ)
        composer.handleKeys("Apple ")
        XCTAssertEqual(composer.completedSyllables.count, 1)
        XCTAssertEqual(composer.completedSyllables.first?.rawKeys, "")
        let decoded = engine.decode(syllables: composer.completedSyllables, topK: 1)
        XCTAssertNotEqual(decoded.bestText, "Apple")
    }

    func testUppercaseEnglishMixedWithChinese() {
        let composer = BopomofoComposer()
        composer.isMixedModeEnabled = true
        let engine = ZhuyinEngine.production()
        engine.isMixedModeEnabled = true

        // 我 (ji3) + 用 (m/4) + Mac + Space + 打 (283) + 字 (y4)
        composer.handleKeys("ji3m/4Mac 283y4")
        let decoded = engine.decode(syllables: composer.completedSyllables, topK: 1)
        XCTAssertEqual(decoded.bestText, "我用Mac打字")
        XCTAssertEqual(decoded.candidates.first?.slotTexts, ["我", "用", "Mac", "打", "字"])
    }

    func testLowercaseEnglishWordsAutoRecognizedInSentence() {
        let composer = BopomofoComposer()
        composer.isMixedModeEnabled = true
        let engine = ZhuyinEngine.production()
        engine.isMixedModeEnabled = true

        // 我 (ji3) + 想 (vu;3) + 買 (a93) + apple (apple ) + 手 (g.3) + 機 (ru )
        composer.handleKeys("ji3vu;3a93apple g.3ru ")
        let decoded = engine.decode(syllables: composer.completedSyllables, topK: 1)
        XCTAssertEqual(decoded.bestText, "我想買apple手機")
        XCTAssertEqual(decoded.candidates.first?.slotTexts, ["我", "想", "買", "apple", "手", "機"])
    }

    func testShortInvalidZhuyinSyllableRecognizedAsEnglish() {
        let composer = BopomofoComposer()
        composer.isMixedModeEnabled = true
        let engine = ZhuyinEngine.production()
        engine.isMixedModeEnabled = true

        // "is " -> ㄋㄛ (no valid 1st-tone Mandarin word), should auto-commit as "is"
        composer.handleKeys("is ")
        let decoded = engine.decode(syllables: composer.completedSyllables, topK: 1)
        XCTAssertEqual(decoded.bestText, "is")
    }

    func testZhuyinSlotOverwriteTypoNotMisclassifiedAsEnglish() {
        let composer = BopomofoComposer()
        composer.isMixedModeEnabled = true
        let engine = ZhuyinEngine.production()
        engine.isMixedModeEnabled = true

        // User wants to type 手機 (g.3 + ru ), but accidentally hits 'f' (ㄑ) before 'r' (ㄐ) -> "fru "
        // Since "fru" is NOT an English word, it must decode as Chinese "手機"!
        composer.handleKeys("g.3fru ")
        let decoded = engine.decode(syllables: composer.completedSyllables, topK: 1)
        XCTAssertEqual(decoded.bestText, "手機")
    }

    func testBidirectionalDownArrowCandidates() {
        let composer = BopomofoComposer()
        composer.isMixedModeEnabled = true
        let engine = ZhuyinEngine.production()
        engine.isMixedModeEnabled = true

        // 1. Ambiguous short word "ai " -> defaults to Chinese (ㄇㄛ = 摸), but Down-Arrow candidates include "AI", "ai"
        composer.handleKeys("ai ")
        let aiSyllables = composer.completedSyllables
        let aiDecoded = engine.decode(syllables: aiSyllables, topK: 1)
        XCTAssertEqual(aiDecoded.bestText, "摸")

        let aiCandidates = engine.candidatesWithSpan(for: aiSyllables, startIndex: 0).map(\.text)
        XCTAssertTrue(aiCandidates.contains("摸"), "Down-arrow menu for 'ai ' must include Chinese character 摸")
        XCTAssertTrue(aiCandidates.contains("AI"), "Down-arrow menu for 'ai ' must include English acronym AI")
        XCTAssertTrue(aiCandidates.contains("ai"), "Down-arrow menu for 'ai ' must include lowercase ai")

        // 2. Auto-recognized English word "apple " -> defaults to "apple", and Down-Arrow candidates include case variants + Chinese fallback
        composer.clear()
        composer.handleKeys("apple ")
        let appleSyllables = composer.completedSyllables
        let appleDecoded = engine.decode(syllables: appleSyllables, topK: 1)
        XCTAssertEqual(appleDecoded.bestText, "apple")

        let appleCandidates = engine.candidatesWithSpan(for: appleSyllables, startIndex: 0).map(\.text)
        XCTAssertEqual(appleCandidates.first, "apple")
        XCTAssertTrue(appleCandidates.contains("Apple"))
        XCTAssertTrue(appleCandidates.contains("APPLE"))
        XCTAssertTrue(appleCandidates.contains("高"), "Down-arrow menu for 'apple ' must still include underlying Zhuyin (ㄍㄠ) Chinese candidates")
    }

    func testConsecutiveEnglishWordsSeparatedBySpace() {
        let composer = BopomofoComposer()
        composer.isMixedModeEnabled = true
        let engine = ZhuyinEngine.production()
        engine.isMixedModeEnabled = true

        // 1. Two English words in a row: "apple watch " -> "apple watch"
        composer.handleKeys("apple watch ")
        let decoded1 = engine.decode(syllables: composer.completedSyllables, topK: 1)
        XCTAssertEqual(decoded1.bestText, "apple watch")
        XCTAssertEqual(decoded1.candidates.first?.slotTexts, ["apple ", "watch"])

        // 2. Mixed sentence with multiple consecutive English words: "我想買 apple watch 手機"
        composer.clear()
        composer.handleKeys("ji3vu;3a93apple watch g.3ru ")
        let decoded2 = engine.decode(syllables: composer.completedSyllables, topK: 1)
        XCTAssertEqual(decoded2.bestText, "我想買apple watch手機")
        XCTAssertEqual(decoded2.candidates.first?.slotTexts, ["我", "想", "買", "apple ", "watch", "手", "機"])

        // 3. Multi-word English phrase with short words: "it is a cat " -> "it is a cat"
        composer.clear()
        composer.handleKeys("it is a cat ")
        let decoded3 = engine.decode(syllables: composer.completedSyllables, topK: 1)
        XCTAssertEqual(decoded3.bestText, "it is a cat")
    }

    func testEnglishPunctuationPeriodCommaAndQuoteInMixedMode() {
        let composer = BopomofoComposer()
        composer.isMixedModeEnabled = true
        let engine = ZhuyinEngine.production()
        engine.isMixedModeEnabled = true

        // Helper to decode mixed items (syllables + punctuation) just like ZhuyinInputController
        func decodeItems(_ items: [CompositionItem]) -> String {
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

        // 1. Domain with periods: "www.apple.com " -> "www.apple.com"
        composer.handleKeys("www.apple.com ")
        XCTAssertEqual(decodeItems(composer.items), "www.apple.com")

        // 2. Quoted English phrase with comma and period: "\"Hello, world.\""
        composer.clear()
        composer.handleKeys("\"Hello, world.\"")
        // Note: space after `,` in composer.handleKeys is ignored as tone unless handled as space,
        // while `Hello,` and `world.` are separated by `,`
        XCTAssertEqual(decodeItems(composer.items), "\"Hello,world.\"")

        // 3. Verify Chinese syllables using `,` (ㄝ) and `.` (ㄡ) still work normally!
        // 手機 (g.3 + ru ) and 學校 (vm,6 + vul4)
        composer.clear()
        composer.handleKeys("vm,6vul4g.3ru ")
        XCTAssertEqual(decodeItems(composer.items), "學校手機")

        // 4. Verify "我是一位學生" (ji3 + g4 + u1 + jo4 + vm,6 + g/1)
        composer.clear()
        composer.handleKeys("ji3g4u jo4vm,6g/ ")
        XCTAssertEqual(decodeItems(composer.items), "我是一位學生")
    }

    func testLongUnrecognizedEnglishWordAutoCommitsAsEnglish() {
        let composer = BopomofoComposer()
        composer.isMixedModeEnabled = true
        let engine = ZhuyinEngine.production()
        engine.isMixedModeEnabled = true

        // "cloudclare" is not in the dictionary, but a 10-letter ASCII sequence
        // with slot overwrites is almost certainly an English word (a clean
        // Zhuyin syllable uses at most 3 letter keys), not a single syllable.
        // It must decode as English, not Chinese (previously became ㄍㄧㄠ).
        composer.handleKeys("cloudclare ")
        let decoded1 = engine.decode(syllables: composer.completedSyllables, topK: 1)
        XCTAssertEqual(decoded1.bestText, "cloudclare")

        // Same for the correctly-spelled brand name "cloudflare".
        composer.clear()
        composer.handleKeys("cloudflare ")
        let decoded2 = engine.decode(syllables: composer.completedSyllables, topK: 1)
        XCTAssertEqual(decoded2.bestText, "cloudflare")

        // And the English text must be reachable from the Down-Arrow candidate window.
        let candidates = EnglishWordRecognizer.shared.englishCandidates(for: "cloudflare")
        XCTAssertTrue(candidates.contains("cloudflare"))
    }

    func testSingleLetterArticleAAndStudentTypingFeel() {
        let composer = BopomofoComposer()
        composer.isMixedModeEnabled = true
        let engine = ZhuyinEngine.production()
        engine.isMixedModeEnabled = true

        // 1. Verify "I " followed by "am " makes isLastCompletedItemEnglish true
        composer.handleKeys("I ")
        XCTAssertTrue(composer.isLastCompletedItemEnglish)
        composer.handleKeys("am ")
        XCTAssertTrue(composer.isLastCompletedItemEnglish)

        // 2. When preceded by English ("am"), typing "a" must immediately recognize as in-flight English
        composer.handleKey(character: "a")
        XCTAssertTrue(composer.isCurrentInFlightEnglish, "Single letter article 'a' preceded by English must be recognized as in-flight English")

        // 3. Completing "a " with Space must keep isLastCompletedItemEnglish true
        composer.handleKey(character: " ")
        XCTAssertTrue(composer.isLastCompletedItemEnglish, "Completed 'a' must be recognized as last completed English item")

        // 4. Typing "student " decodes smoothly with correct spacing between "a" and "student"
        composer.handleKeys("student ")
        let decoded = engine.decode(syllables: composer.completedSyllables, topK: 1)
        XCTAssertEqual(decoded.bestText, "I am a student")
        XCTAssertEqual(decoded.candidates.first?.slotTexts, ["I ", "am ", "a ", "student"])
    }
}

