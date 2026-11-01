import XCTest
@testable import ZhuyinEngine

final class AssociativePredictionTests: XCTestCase {
    var engine: ZhuyinEngine!
    var tempLexiconURL: URL!

    override func setUp() {
        super.setUp()
        tempLexiconURL = FileManager.default.temporaryDirectory.appendingPathComponent("associative_test_\(UUID().uuidString).json")
        let userLex = UserLexicon(storageURL: tempLexiconURL)
        engine = ZhuyinEngine(lexicon: Lexicon(), userLexicon: userLex)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempLexiconURL)
        super.tearDown()
    }

    func testChineseWordFilter() {
        XCTAssertTrue(AssociativePredictor.isChineseWord("人工"))
        XCTAssertTrue(AssociativePredictor.isChineseWord("智慧"))
        XCTAssertTrue(AssociativePredictor.isChineseWord("台灣"))
        XCTAssertFalse(AssociativePredictor.isChineseWord("iPhone"))
        XCTAssertFalse(AssociativePredictor.isChineseWord("Mac"))
        XCTAssertFalse(AssociativePredictor.isChineseWord("2026"))
        XCTAssertFalse(AssociativePredictor.isChineseWord("，。"))
        XCTAssertFalse(AssociativePredictor.isChineseWord(""))
    }

    func testBaseLexiconContinuations() {
        let prodEngine = ZhuyinEngine.production()

        // 1. "人工" -> should predict "智慧", "呼吸", etc.
        let candidates1 = prodEngine.associativePhrases(after: "人工", maxCount: 9)
        XCTAssertFalse(candidates1.isEmpty, "Should find continuations for 人工")
        XCTAssertTrue(candidates1.contains("智慧"), "人工 continuations should include 智慧")

        // 2. "台灣" -> should predict continuations
        let candidates2 = prodEngine.associativePhrases(after: "台灣", maxCount: 9)
        XCTAssertFalse(candidates2.isEmpty, "Should find continuations for 台灣")

        // 3. "中華" -> should predict "民國", "電信", etc.
        let candidates3 = prodEngine.associativePhrases(after: "中華", maxCount: 9)
        XCTAssertFalse(candidates3.isEmpty, "Should find continuations for 中華")
        XCTAssertTrue(candidates3.contains("民國") || candidates3.contains("電信"), "中華 continuations should include 民國 or 電信")
    }

    func testChainedAssociativePredictions() {
        let prodEngine = ZhuyinEngine.production()

        // Chain round 1: "人工" -> "智慧"
        let round1 = prodEngine.associativePhrases(after: "人工", maxCount: 9)
        XCTAssertTrue(round1.contains("智慧"))

        // Chain round 2: "智慧" -> "財產權" or "型" or "化"
        let round2 = prodEngine.associativePhrases(after: "智慧", maxCount: 9)
        XCTAssertFalse(round2.isEmpty, "Chained prediction for 智慧 should produce next continuations")
        XCTAssertTrue(round2.contains("財產權") || round2.contains("科技") || round2.contains("型") || round2.contains("化"))
    }

    func testUserBigramPriorityBoost() {
        let prodEngine = ZhuyinEngine.production()

        // Learn custom bigram: "台灣" -> "科技"
        prodEngine.userLexicon.recordBigram(prev: "台灣", next: "科技")
        prodEngine.userLexicon.recordBigram(prev: "台灣", next: "科技")
        prodEngine.userLexicon.recordBigram(prev: "台灣", next: "科技")

        let results = prodEngine.associativePhrases(after: "台灣", maxCount: 9)
        XCTAssertEqual(results.first, "科技", "Learned high-frequency bigram must be promoted to 1st place in associative suggestions")
    }

    func testNonChineseInputsYieldNoAssociativePhrases() {
        let prodEngine = ZhuyinEngine.production()

        // Per user requirement "英數混打無須擴充聯想", non-Chinese words must produce empty results
        XCTAssertTrue(prodEngine.associativePhrases(after: "iPhone").isEmpty)
        XCTAssertTrue(prodEngine.associativePhrases(after: "Mac").isEmpty)
        XCTAssertTrue(prodEngine.associativePhrases(after: "2026").isEmpty)
        XCTAssertTrue(prodEngine.associativePhrases(after: "Apple").isEmpty)
        XCTAssertTrue(prodEngine.associativePhrases(after: "").isEmpty)
    }

    func testCandidateCountNeverExceedsMaxCount() {
        let prodEngine = ZhuyinEngine.production()
        let results = prodEngine.associativePhrases(after: "台灣", maxCount: 5)
        XCTAssertLessThanOrEqual(results.count, 5)

        let results9 = prodEngine.associativePhrases(after: "台灣", maxCount: 9)
        XCTAssertLessThanOrEqual(results9.count, 9)
    }

    func testIncrementalCharacterContinuations() {
        let prodEngine = ZhuyinEngine.production()

        // Per user request "無須按Enter，每多一個字即出現":
        // Single characters like "人" or "中" or "窗" should immediately yield associative candidates
        let candidatesRen = prodEngine.associativePhrases(after: "人", maxCount: 9)
        XCTAssertFalse(candidatesRen.isEmpty, "Single character '人' must yield associative continuations")

        let candidatesZhong = prodEngine.associativePhrases(after: "中", maxCount: 9)
        XCTAssertFalse(candidatesZhong.isEmpty, "Single character '中' must yield associative continuations")
        XCTAssertTrue(candidatesZhong.contains("心") || candidatesZhong.contains("國際"), "'中' should predict '心' or '國際'")

        let candidatesChuang = prodEngine.associativePhrases(after: "窗", maxCount: 9)
        XCTAssertFalse(candidatesChuang.isEmpty, "Single character '窗' must yield associative continuations")
        XCTAssertTrue(candidatesChuang.contains("口") || candidatesChuang.contains("戶"), "'窗' should predict '口' or '戶'")
    }

    func testMultiWordLongContextContinuations() {
        let prodEngine = ZhuyinEngine.production()

        // 1. "今天天氣" -> "很好", "不錯", "真好", etc.
        let candWeather = prodEngine.associativePhrases(after: "今天天氣", maxCount: 9)
        XCTAssertFalse(candWeather.isEmpty)
        XCTAssertTrue(candWeather.contains("很好") || candWeather.contains("不錯") || candWeather.contains("真好"))

        // 2. "人工智慧" -> "技術", "模型", "應用", etc.
        let candAI = prodEngine.associativePhrases(after: "人工智慧", maxCount: 9)
        XCTAssertFalse(candAI.isEmpty)
        XCTAssertTrue(candAI.contains("技術") || candAI.contains("模型") || candAI.contains("應用"))

        // 3. "中華民國" -> "憲法", "總統", etc.
        let candROC = prodEngine.associativePhrases(after: "中華民國", maxCount: 9)
        XCTAssertFalse(candROC.isEmpty)
        XCTAssertTrue(candROC.contains("憲法") || candROC.contains("總統"))
    }

    func testWordLevelCollocationAndSingleCharacterDefense() {
        let prodEngine = ZhuyinEngine.production()

        // 1. Typing "視窗":
        // MUST NOT degrade to "窗" suffixes ("口", "戶", "子", "外", "簾")!
        // MUST provide word-level collocations like "程式", "系統", "介面".
        let candWindow = prodEngine.associativePhrases(after: "視窗", maxCount: 9)
        XCTAssertFalse(candWindow.isEmpty)
        XCTAssertFalse(candWindow.contains("口"), "視窗 must NOT degrade to 窗口")
        XCTAssertFalse(candWindow.contains("戶"), "視窗 must NOT degrade to 窗戶")
        XCTAssertFalse(candWindow.contains("簾"), "視窗 must NOT degrade to 窗簾")
        XCTAssertTrue(candWindow.contains("程式") || candWindow.contains("系統") || candWindow.contains("介面"))

        // 2. Typing "中華視窗":
        // MUST NOT degrade to "窗" suffixes ("口", "戶", "簾")!
        let candChinaWindow = prodEngine.associativePhrases(after: "中華視窗", maxCount: 9)
        XCTAssertFalse(candChinaWindow.contains("口"))
        XCTAssertFalse(candChinaWindow.contains("戶"))
        XCTAssertFalse(candChinaWindow.contains("簾"))

        // 3. Typing "文章":
        let candArticle = prodEngine.associativePhrases(after: "文章", maxCount: 9)
        XCTAssertFalse(candArticle.isEmpty)
        XCTAssertTrue(candArticle.contains("內容") || candArticle.contains("結構") || candArticle.contains("撰寫"))
    }

    func testArticleIngestionTrigramLearning() {
        let prodEngine = ZhuyinEngine.production()
        let pipeline = ArticleIngestionPipeline(engine: prodEngine)

        // Ingest article text with recurring multi-word collocations
        let sampleArticle = """
        台灣積體電路製造股份有限公司是全球半導體產業的核心。
        今天天氣真好，我們一起努力完成專案報告。
        """

        let analysis = pipeline.analyze(text: sampleArticle, sourceName: "測試文章", mode: .autoImport)
        pipeline.commit(analysis: analysis)

        // Verify multi-word trigram learned from ingestion
        let candIngested = prodEngine.associativePhrases(after: "今天天氣", maxCount: 9)
        XCTAssertFalse(candIngested.isEmpty)
        XCTAssertTrue(candIngested.contains("真好") || candIngested.contains("很好"))
    }
}
