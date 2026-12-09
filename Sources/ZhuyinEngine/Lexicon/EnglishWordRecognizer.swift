import Foundation

/// Recognizes English words, acronyms, and brand terms from raw keyboard sequences during mixed Chinese-English typing.
public final class EnglishWordRecognizer: @unchecked Sendable {
    public static let shared = EnglishWordRecognizer()

    /// Curated canonical casing map for common acronyms, brands, and tech terms (keyed by lowercase).
    public static let canonicalCaseMap: [String: [String]] = [
        "ai": ["AI", "ai", "Ai"],
        "api": ["API", "api", "Api"],
        "app": ["App", "app", "APP"],
        "ios": ["iOS", "ios", "IOS"],
        "macos": ["macOS", "MacOS", "macos"],
        "ipados": ["iPadOS", "ipados"],
        "iphone": ["iPhone", "iphone", "IPHONE"],
        "ipad": ["iPad", "ipad", "IPAD"],
        "mac": ["Mac", "mac", "MAC"],
        "macbook": ["MacBook", "macbook", "Macbook"],
        "imac": ["iMac", "imac"],
        "airpods": ["AirPods", "airpods"],
        "airdrop": ["AirDrop", "airdrop"],
        "icloud": ["iCloud", "icloud"],
        "xcode": ["Xcode", "xcode", "XCode"],
        "swift": ["Swift", "swift", "SWIFT"],
        "github": ["GitHub", "github", "Github"],
        "gitlab": ["GitLab", "gitlab"],
        "google": ["Google", "google", "GOOGLE"],
        "youtube": ["YouTube", "youtube", "Youtube"],
        "gmail": ["Gmail", "gmail"],
        "android": ["Android", "android"],
        "windows": ["Windows", "windows"],
        "linux": ["Linux", "linux"],
        "docker": ["Docker", "docker"],
        "python": ["Python", "python"],
        "javascript": ["JavaScript", "javascript", "Javascript"],
        "typescript": ["TypeScript", "typescript", "Typescript"],
        "react": ["React", "react"],
        "claude": ["Claude", "claude"],
        "gemini": ["Gemini", "gemini"],
        "chatgpt": ["ChatGPT", "chatgpt", "Chatgpt"],
        "openai": ["OpenAI", "openai"],
        "gpt": ["GPT", "gpt"],
        "llm": ["LLM", "llm"],
        "sdk": ["SDK", "sdk"],
        "ide": ["IDE", "ide"],
        "cli": ["CLI", "cli"],
        "gui": ["GUI", "gui"],
        "cpu": ["CPU", "cpu"],
        "gpu": ["GPU", "gpu"],
        "ram": ["RAM", "ram"],
        "ssd": ["SSD", "ssd"],
        "usb": ["USB", "usb"],
        "pdf": ["PDF", "pdf"],
        "url": ["URL", "url"],
        "uri": ["URI", "uri"],
        "sql": ["SQL", "sql"],
        "css": ["CSS", "css"],
        "html": ["HTML", "html"],
        "http": ["HTTP", "http"],
        "https": ["HTTPS", "https"],
        "json": ["JSON", "json"],
        "xml": ["XML", "xml"],
        "yaml": ["YAML", "yaml"],
        "jwt": ["JWT", "jwt"],
        "ssh": ["SSH", "ssh"],
        "ssl": ["SSL", "ssl"],
        "tls": ["TLS", "tls"],
        "dns": ["DNS", "dns"],
        "vpn": ["VPN", "vpn"],
        "wifi": ["Wi-Fi", "WiFi", "wifi"],
        "ui": ["UI", "ui"],
        "ux": ["UX", "ux"],
        "pr": ["PR", "pr"],
        "qa": ["QA", "qa"],
        "ok": ["OK", "ok", "Ok"],
        "id": ["ID", "id", "Id"],
        "os": ["OS", "os"],
        "pc": ["PC", "pc"],
        "tv": ["TV", "tv"],
        "vr": ["VR", "vr"],
        "ar": ["AR", "ar"],
        "ip": ["IP", "ip"],
        "line": ["LINE", "Line", "line"]
    ]

    /// Short (2–3 letter) English words that are valid when no exact Chinese match exists or when slot overwrites occur.
    public static let curatedShortWords: Set<String> = [
        // 2-letter words
        "is", "in", "on", "it", "to", "hi", "no", "do", "go", "up", "so", "ai", "ok",
        "be", "we", "me", "my", "by", "or", "as", "at", "an", "if", "of", "us", "am",
        "he", "id", "ui", "ux", "pr", "qa", "os", "pc", "tv", "vr", "ar", "ip",
        // 3-letter words
        "the", "and", "for", "are", "but", "not", "you", "all", "any", "can", "had",
        "her", "was", "one", "our", "out", "day", "get", "has", "him", "his", "how",
        "man", "new", "now", "old", "see", "two", "way", "who", "boy", "did", "its",
        "let", "put", "say", "she", "too", "use", "dad", "mom", "car", "bus", "dog",
        "cat", "sun", "sky", "sea", "tea", "cup", "box", "bag", "pen", "key", "bed",
        "red", "bad", "big", "low", "hot", "dry", "wet", "fun", "sad", "mad", "job",
        "pay", "buy", "try", "run", "eat", "fly", "win", "end", "top", "row", "col",
        "tab", "nav", "bar", "btn", "tag", "div", "sub", "app", "web", "api", "mac",
        "ios", "pro", "air", "max", "pad", "pod", "git", "bug", "fix", "dev", "env",
        "url", "uri", "sql", "css", "xml", "yml", "pdf", "usb", "lan", "wan", "vpn",
        "dns", "ssh", "ssl", "tls", "jwt", "sdk", "cli", "gui", "ide", "cpu", "gpu",
        "ram", "rom", "ssd", "hdd", "led", "lcd", "fps", "dpi", "rgb", "hex", "zip",
        "tar", "log", "msg", "err", "opt", "arg", "var", "int", "str", "obj", "nil",
        "map", "set", "arr", "idx", "len", "min", "sum", "avg", "cnt", "num", "txt",
        "doc", "csv", "png", "jpg", "gif", "svg", "mp3", "mp4", "wav", "mov", "exe",
        "dmg", "pkg", "ipa", "apk", "iso", "img", "bin", "lib", "src", "dst", "tmp",
        "usr", "etc", "cfg", "ini", "bot", "llm", "gpt", "rag", "mcp", "ime",
        "www", "com", "org", "net", "edu", "gov", "tw"
    ]

    /// Common 4+ letter English words always available even without system dictionary.
    public static let curatedLongWords: Set<String> = [
        "apple", "macbook", "iphone", "ipad", "macos", "watch", "airpods", "airdrop",
        "icloud", "safari", "xcode", "swift", "google", "android", "chrome", "youtube",
        "gmail", "microsoft", "windows", "office", "word", "excel", "powerpoint", "outlook",
        "teams", "github", "gitlab", "docker", "linux", "ubuntu", "python", "javascript",
        "typescript", "react", "angular", "node", "java", "kotlin", "rust", "golang",
        "claude", "gemini", "chatgpt", "openai", "anthropic", "cursor", "vscode", "slack",
        "notion", "figma", "canva", "discord", "telegram", "whatsapp", "line", "facebook",
        "instagram", "twitter", "threads", "netflix", "spotify", "amazon", "shopify",
        "paypal", "stripe", "code", "test", "build", "debug", "release", "deploy",
        "server", "client", "cloud", "model", "token", "prompt", "agent", "skill",
        "plugin", "system", "config", "update", "delete", "create", "insert", "remove",
        "select", "search", "filter", "sort", "group", "order", "limit", "offset",
        "index", "table", "query", "email", "mail", "message", "phone", "file", "folder",
        "path", "link", "page", "site", "home", "user", "admin", "login", "logout",
        "password", "account", "profile", "setting", "option", "menu", "window", "view",
        "button", "input", "label", "image", "video", "audio", "text", "font", "color",
        "style", "theme", "layout", "width", "height", "size", "frame", "point", "rect",
        "list", "item", "cell", "column", "header", "footer", "title", "name", "type",
        "value", "data", "info", "status", "state", "error", "result", "event", "action",
        "handle", "check", "valid", "open", "close", "start", "stop", "pause", "resume",
        "reset", "clear", "save", "load", "export", "import", "copy", "paste", "undo",
        "redo", "print", "share", "send", "receive", "upload", "download", "sync",
        "backup", "restore", "install", "uninstall", "hello", "world", "thank", "thanks",
        "please", "sorry", "welcome", "good", "great", "best", "nice", "cool", "awesome",
        "happy", "easy", "hard", "fast", "slow", "high", "long", "short", "full", "empty",
        "true", "false", "null", "void", "main", "init", "self", "super", "class",
        "struct", "enum", "protocol", "extension", "func", "return", "break", "continue",
        "switch", "case", "default", "while", "repeat", "guard", "defer", "throw",
        "throws", "catch", "async", "await", "actor", "public", "private", "internal",
        "static", "final", "override", "lazy", "weak", "book", "time", "year", "work",
        "life", "hand", "part", "child", "place", "week", "case", "company", "number",
        "problem", "fact", "water", "room", "mother", "area", "money", "story", "month",
        "right", "study", "book", "word", "business", "issue", "side", "kind", "head",
        "house", "service", "friend", "father", "power", "hour", "game", "member",
        "law", "city", "community", "team", "minute", "idea", "body", "information",
        "back", "parent", "face", "others", "level", "office", "door", "health", "person",
        "art", "war", "history", "party", "change", "morning", "reason", "research",
        "girl", "guy", "moment", "air", "teacher", "force", "education"
    ]

    private let lock = NSLock()
    private var systemDictionaryWords: Set<String>? = nil

    private init() {}

    private func ensureSystemDictionaryLoaded() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        if let existing = systemDictionaryWords {
            return existing
        }
        var words = Self.curatedLongWords
        let dictPath = "/usr/share/dict/words"
        if let content = try? String(contentsOfFile: dictPath, encoding: .utf8) {
            for line in content.split(whereSeparator: \.isNewline) {
                if line.count >= 4 {
                    words.insert(line.lowercased())
                }
            }
        }
        systemDictionaryWords = words
        return words
    }

    /// Returns true if `word` consists strictly of ASCII letters (`a`–`z`, `A`–`Z`).
    public func isAllASCIILetters(_ word: String) -> Bool {
        guard !word.isEmpty else { return false }
        for scalar in word.unicodeScalars {
            let v = scalar.value
            let isUpper = (v >= 65 && v <= 90)
            let isLower = (v >= 97 && v <= 122)
            if !isUpper && !isLower {
                return false
            }
        }
        return true
    }

    /// Returns true if `word` contains at least one uppercase ASCII letter (`A`–`Z`).
    public func containsUppercaseLetter(_ word: String) -> Bool {
        for scalar in word.unicodeScalars {
            if scalar.value >= 65 && scalar.value <= 90 {
                return true
            }
        }
        return false
    }

    /// Checks whether the lowercase string is a recognized English word.
    public func isRecognizedEnglishWord(_ rawKeys: String) -> Bool {
        guard isAllASCIILetters(rawKeys) else { return false }
        let lower = rawKeys.lowercased()
        if lower.count <= 3 {
            return Self.curatedShortWords.contains(lower) || Self.canonicalCaseMap[lower] != nil
        }
        if Self.curatedLongWords.contains(lower) || Self.canonicalCaseMap[lower] != nil {
            return true
        }
        return ensureSystemDictionaryLoaded().contains(lower)
    }

    /// Determines whether a syllable in mixed mode should automatically decode as an English word.
    /// - Parameters:
    ///   - syllable: The completed syllable carrying `rawKeys` and `overwriteCount`.
    ///   - hasExactChineseMatch: Whether the syllable has exact Chinese matches in the `Trie`.
    ///   - precededByEnglish: Whether the immediately preceding token in the sentence was recognized as an English word.
    /// - Returns: The preferred English string if it should auto-decode as English, or `nil` if it should remain Chinese.
    public func shouldAutoCommitAsEnglish(
        syllable: Syllable,
        hasExactChineseMatch: Bool,
        precededByEnglish: Bool = false
    ) -> String? {
        let rawKeys = syllable.rawKeys
        guard !rawKeys.isEmpty, isAllASCIILetters(rawKeys) else { return nil }

        // 1. Explicit uppercase letter (e.g. "Apple", "iPhone", "API", "Mac", "A"):
        // Zhuyin never uses Shift+Letter, so uppercase letters unambiguously signal English.
        if containsUppercaseLetter(rawKeys) {
            return rawKeys
        }

        // 2. If completed with explicit tone key 2/3/4/neutral (6, 3, 4, 7), user intended Zhuyin.
        guard syllable.tone == .first else { return nil }

        let lower = rawKeys.lowercased()

        // 3. Slot overwrite / out-of-order collision occurred (e.g. "apple", "code", "line", "mac", "app", "test")
        if syllable.overwriteCount >= 1 {
            if lower.count >= 4 && isRecognizedEnglishWord(lower) {
                return preferredDefaultForm(for: lower, original: rawKeys)
            }
            // 3b. Long ASCII sequences (5+ letters) with slot overwrites are almost
            // certainly English words, not a single Zhuyin syllable: a clean Zhuyin
            // syllable uses at most 3 letter keys (initial + medial + rhyme), so
            // 5+ letters means at least 2 overwrites. Brand names and technical
            // terms (e.g. "cloudflare", "cloudclare") are not in the dictionary,
            // so without this rule they would decode into Chinese. Return the raw
            // keys as English. Short sequences stay conservative so that typos
            // like "fru" (for 手機) still decode as Chinese.
            if lower.count >= 5 {
                return rawKeys
            }
            if lower.count == 3 && Self.curatedShortWords.contains(lower) {
                if syllable.overwriteCount >= 2 || !hasExactChineseMatch || Self.canonicalCaseMap[lower] != nil || precededByEnglish {
                    return preferredDefaultForm(for: lower, original: rawKeys)
                }
            }
            if lower.count == 2 && Self.curatedShortWords.contains(lower) {
                return preferredDefaultForm(for: lower, original: rawKeys)
            }
            return nil
        }

        // 4. Zero slot overwrite (1–3 letters following Initial->Medial->Rhyme order):
        // 4a. If preceded by an English word, allow common short English words (e.g. "a", "I", "to", "go", "up", "so")
        if precededByEnglish {
            if lower == "a" { return "a" }
            if lower == "i" { return "I" }
            if Self.curatedShortWords.contains(lower) {
                return preferredDefaultForm(for: lower, original: rawKeys)
            }
        }

        // 4b. When standalone/not preceded by English, only auto-commit 0-overwrite short words when the synthesized
        // Zhuyin syllable has NO valid 1st-tone Chinese character in the lexicon (e.g. "to" -> ㄔㄟ, "hi" -> ㄘㄛ, "no" -> ㄙㄟ, "do" -> ㄎㄟ).
        if !hasExactChineseMatch && lower.count >= 2 && Self.curatedShortWords.contains(lower) {
            return preferredDefaultForm(for: lower, original: rawKeys)
        }

        return nil
    }

    /// Generates English candidate variations (case variants and canonical forms) for the Down-Arrow Candidate Window.
    public func englishCandidates(for rawKeys: String) -> [String] {
        guard !rawKeys.isEmpty, isAllASCIILetters(rawKeys) else { return [] }
        let lower = rawKeys.lowercased()
        let hasUpper = containsUppercaseLetter(rawKeys)

        // Always offer the raw keys as an English candidate, even for words
        // not in the dictionary (e.g. brand names like "cloudflare"). This
        // makes the English text reachable from the Down-Arrow candidate
        // window instead of forcing the user to switch input methods.
        // Recognized words additionally get their canonical case variants.

        var results = [String]()
        func appendUnique(_ str: String) {
            if !str.isEmpty && !results.contains(str) {
                results.append(str)
            }
        }

        if hasUpper {
            appendUnique(rawKeys)
        }

        if let canonicalList = Self.canonicalCaseMap[lower] {
            for item in canonicalList {
                appendUnique(item)
            }
        }

        appendUnique(lower)
        let capitalized = lower.prefix(1).uppercased() + lower.dropFirst()
        appendUnique(capitalized)
        if lower.count >= 2 {
            appendUnique(lower.uppercased())
        }

        return results
    }

    private func preferredDefaultForm(for lower: String, original: String) -> String {
        if containsUppercaseLetter(original) {
            return original
        }
        if let canonical = Self.canonicalCaseMap[lower]?.first,
           lower == "ios" || lower == "macos" || lower == "iphone" || lower == "ipad" || lower == "macbook" || lower == "chatgpt" || lower == "github" || lower == "youtube" {
            return canonical
        }
        return original
    }
}

