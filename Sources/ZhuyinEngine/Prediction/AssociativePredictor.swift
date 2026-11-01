import Foundation

/// Fast in-memory predictive phrase engine providing Chinese associative phrase continuations (聯想詞).
/// Features multi-tiered contextual predictions: User Lexicon / Ingested Articles -> Multi-Word Long Context
/// -> Word-Level Collocations -> Base Lexicon Compound Continuations -> Single-Character Defense.
public final class AssociativePredictor: Sendable {
    public struct ContinuationEntry: Sendable, Equatable {
        public let text: String
        public let cost: Double

        public init(text: String, cost: Double) {
            self.text = text
            self.cost = cost
        }
    }

    /// Pre-indexed continuations keyed by prefix string.
    private let index: [String: [ContinuationEntry]]

    /// Checks if a string consists exclusively of Hanzi (CJK Unified Ideographs).
    public static func isChineseWord(_ word: String) -> Bool {
        guard !word.isEmpty else { return false }
        return word.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x4E00 && v <= 0x9FFF) || (v >= 0x3400 && v <= 0x4DBF) || (v >= 0x20000 && v <= 0x2A6DF)
        }
    }

    /// Builds the continuation index from the given `Lexicon`.
    public init(lexicon: Lexicon) {
        var rawMap = [String: [ContinuationEntry]]()
        rawMap.reserveCapacity(25000)

        for entry in lexicon.entries {
            let w = entry.word
            let count = w.count
            guard count >= 2, Self.isChineseWord(w) else { continue }

            // Extract prefix -> suffix continuations (prefix length from 1 to count - 1)
            for l in 1..<count {
                let p = String(w.prefix(l))
                let s = String(w.dropFirst(l))
                if Self.isChineseWord(s) {
                    rawMap[p, default: []].append(ContinuationEntry(text: s, cost: entry.unigramCost))
                }
            }
        }

        // Deduplicate and pre-sort by frequency (lowest cost first), keeping top 15 candidates per prefix
        var sortedMap = [String: [ContinuationEntry]]()
        sortedMap.reserveCapacity(rawMap.count)

        for (prefix, list) in rawMap {
            let sorted = list.sorted(by: { $0.cost < $1.cost })
            var seen = Set<String>()
            var unique = [ContinuationEntry]()
            for item in sorted {
                if !seen.contains(item.text) {
                    seen.insert(item.text)
                    unique.append(item)
                    if unique.count >= 15 { break }
                }
            }
            sortedMap[prefix] = unique
        }

        self.index = sortedMap
    }

    /// Predicts associative phrases following `context`.
    /// - Parameters:
    ///   - context: The preceding Chinese text context (can be 1 to 8+ characters, e.g. "中華視窗" or "今天天氣").
    ///   - userLexicon: Optional user lexicon to prioritize learned bigram/trigram continuations.
    ///   - maxCount: Maximum candidates to return (default: 9).
    /// - Returns: An ordered array of unique associative phrase candidates.
    public func predict(after context: String, userLexicon: UserLexicon? = nil, maxCount: Int = 9) -> [String] {
        guard !context.isEmpty, Self.isChineseWord(context) else { return [] }

        var results: [String] = []
        var seen = Set<String>()

        func appendCandidate(_ text: String) {
            guard !text.isEmpty, !seen.contains(text), Self.isChineseWord(text) else { return }
            seen.insert(text)
            results.append(text)
        }

        // Helper: Query user lexicon bigram / trigram counts
        func queryUserLexicon(keyPrefix: String) {
            guard let uLex = userLexicon else { return }
            let prefixKey = "\(keyPrefix)|"
            let userBigrams = uLex.data.bigramCounts
                .filter { $0.key.hasPrefix(prefixKey) }
                .sorted(by: { $0.value > $1.value })

            for (pairKey, _) in userBigrams {
                let nextWord = String(pairKey.dropFirst(prefixKey.count))
                appendCandidate(nextWord)
                if results.count >= maxCount { return }
            }
        }

        // MARK: - Tier 0: Personal Dynamic Learning (UserLexicon Bigrams & Trigrams)
        // 0a. Full context key (e.g. "今天天氣|" or "中華視窗|")
        queryUserLexicon(keyPrefix: context)
        if results.count >= maxCount { return results }

        // 0b. Suffix word keys if context has 2+ characters (e.g. "視窗|" or "天氣|")
        if context.count >= 3 {
            let sub3 = String(context.suffix(3))
            queryUserLexicon(keyPrefix: sub3)
            if results.count >= maxCount { return results }
        }
        if context.count >= 2 {
            let sub2 = String(context.suffix(2))
            queryUserLexicon(keyPrefix: sub2)
            if results.count >= maxCount { return results }
        }

        // MARK: - Tier 1: Multi-Word Long Context (CollocationTable)
        // Checks full context or trailing 4-char / 3-char context
        if let list = CollocationTable.multiWordContexts[context] {
            for item in list {
                appendCandidate(item)
                if results.count >= maxCount { return results }
            }
        }

        if context.count > 4 {
            let last4 = String(context.suffix(4))
            if let list = CollocationTable.multiWordContexts[last4] {
                for item in list {
                    appendCandidate(item)
                    if results.count >= maxCount { return results }
                }
            }
        }

        if context.count > 3 {
            let last3 = String(context.suffix(3))
            if let list = CollocationTable.multiWordContexts[last3] {
                for item in list {
                    appendCandidate(item)
                    if results.count >= maxCount { return results }
                }
            }
        }

        // MARK: - Tier 2: Word-Level Collocations (CollocationTable)
        // Resolves the last complete word (2~3 characters)
        if context.count >= 3 {
            let sub3 = String(context.suffix(3))
            if let list = CollocationTable.wordCollocations[sub3] {
                for item in list {
                    appendCandidate(item)
                    if results.count >= maxCount { return results }
                }
            }
        }

        if context.count >= 2 {
            let sub2 = String(context.suffix(2))
            if let list = CollocationTable.wordCollocations[sub2] {
                for item in list {
                    appendCandidate(item)
                    if results.count >= maxCount { return results }
                }
            }
        }

        // MARK: - Tier 3: Direct Prefix Continuations from Base Lexicon
        // 3a. Full context
        if let continuations = index[context] {
            for item in continuations {
                appendCandidate(item.text)
                if results.count >= maxCount { return results }
            }
        }

        // 3b. Suffix word continuations (length >= 2 only)
        if context.count >= 3 {
            let sub3 = String(context.suffix(3))
            if let continuations = index[sub3] {
                for item in continuations {
                    appendCandidate(item.text)
                    if results.count >= maxCount { return results }
                }
            }
        }

        if context.count >= 2 {
            let sub2 = String(context.suffix(2))
            if let continuations = index[sub2] {
                for item in continuations {
                    appendCandidate(item.text)
                    if results.count >= maxCount { return results }
                }
            }
        }

        // MARK: - Tier 4: Single Character Continuation (STRICT DEFENSE)
        // ONLY allow single character completion if the user truly entered only 1 character!
        // When context.count >= 2, NEVER fall back to a single character!
        // This strictly prevents "視窗" from degrading to "窗" -> "口/戶/外/簾".
        if context.count == 1 {
            if let continuations = index[context] {
                for item in continuations {
                    appendCandidate(item.text)
                    if results.count >= maxCount { return results }
                }
            }
        }

        return Array(results.prefix(maxCount))
    }
}
