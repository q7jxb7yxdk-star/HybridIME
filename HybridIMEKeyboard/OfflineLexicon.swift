import Foundation
import SQLite3

@MainActor
final class OfflineLexicon {
    struct WeightedCandidate {
        let text: String
        let weight: Int
    }

    enum AssociationLanguage: Int {
        case chinese = 0
        case english = 1
    }

    private struct CacheKey: Hashable {
        let table: String
        let kind: Int
        let key: String
    }

    private var database: OpaquePointer?
    private var cache: [CacheKey: [String]] = [:]
    private var cacheOrder: [CacheKey] = []
    private let cacheLimit = 128
    private var cangjiePrefixCache: [String: [(code: String, text: String)]] = [:]
    private var cangjiePrefixCacheOrder: [String] = []
    private let cangjiePrefixCacheLimit = 16

    init(bundle: Bundle = .main) {
        guard let url = Self.resourceURL(in: bundle) else {
            NSLog("HybridIMEKeyboard could not find hybridime-lexicon.sqlite3")
            return
        }

        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(url.path, &database, flags, nil) == SQLITE_OK else {
            NSLog("HybridIMEKeyboard could not open the offline lexicon")
            if database != nil {
                sqlite3_close(database)
                database = nil
            }
            return
        }
    }

    deinit {
        if let database {
            sqlite3_close(database)
        }
    }

    /// Drop only reconstructible data; the bundled database and learned data
    /// are unchanged. Subsequent lookups refill these caches on demand.
    func releaseCaches() {
        cache.removeAll(keepingCapacity: false)
        cacheOrder.removeAll(keepingCapacity: false)
        cangjiePrefixCache.removeAll(keepingCapacity: false)
        cangjiePrefixCacheOrder.removeAll(keepingCapacity: false)
        if let database {
            sqlite3_db_release_memory(database)
        }
    }

    func chineseCandidates(for english: String, limit: Int = 10) -> [String] {
        candidates(
            table: "bilingual",
            kindColumn: "direction",
            kind: 0,
            key: english.lowercased(),
            limit: limit
        )
    }

    func cangjieCandidates(for code: String, limit: Int = 10) -> [String] {
        guard limit > 0 else { return [] }
        let normalizedCode = code.lowercased()
        guard !normalizedCode.isEmpty, database != nil else { return [] }
        let cacheKey = CacheKey(table: "cangjie", kind: -1, key: normalizedCode)
        if let cached = cache[cacheKey] {
            return Array(cached.prefix(limit))
        }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            database,
            "SELECT candidates FROM cangjie WHERE code = ?",
            -1,
            &statement,
            nil
        ) == SQLITE_OK else {
            return []
        }
        defer { sqlite3_finalize(statement) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, normalizedCode, -1, transient)
        let candidates: [String]
        if sqlite3_step(statement) == SQLITE_ROW,
           let bytes = sqlite3_column_text(statement, 0)
        {
            candidates = String(cString: bytes).components(separatedBy: "\t")
        } else {
            candidates = []
        }
        store(candidates, for: cacheKey)
        return Array(candidates.prefix(limit))
    }

    func cangjieCandidates(codePrefix: String) -> [(code: String, text: String)] {
        let normalizedPrefix = codePrefix.lowercased()
        guard !normalizedPrefix.isEmpty, database != nil else { return [] }
        if let cached = cangjiePrefixCache[normalizedPrefix] {
            return cached
        }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            database,
            """
            SELECT code, candidates FROM cangjie
            WHERE code >= ? AND code < ? ORDER BY code ASC
            """,
            -1,
            &statement,
            nil
        ) == SQLITE_OK else {
            return []
        }
        defer { sqlite3_finalize(statement) }

        let lowerBound = normalizedPrefix
        let upperBound = normalizedPrefix + "{"
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let lowerBoundResult = lowerBound.withCString {
            sqlite3_bind_text(statement, 1, $0, -1, transient)
        }
        let upperBoundResult = upperBound.withCString {
            sqlite3_bind_text(statement, 2, $0, -1, transient)
        }
        guard lowerBoundResult == SQLITE_OK, upperBoundResult == SQLITE_OK else {
            return []
        }
        var result: [(code: String, text: String)] = []
        while sqlite3_step(statement) == SQLITE_ROW,
              let codeBytes = sqlite3_column_text(statement, 0),
              let candidateBytes = sqlite3_column_text(statement, 1)
        {
            let code = String(cString: codeBytes)
            result.append(contentsOf: String(cString: candidateBytes)
                .components(separatedBy: "\t")
                .map { (code: code, text: $0) })
        }
        if cangjiePrefixCache[normalizedPrefix] == nil {
            cangjiePrefixCacheOrder.append(normalizedPrefix)
        }
        cangjiePrefixCache[normalizedPrefix] = result
        while cangjiePrefixCacheOrder.count > cangjiePrefixCacheLimit {
            let removed = cangjiePrefixCacheOrder.removeFirst()
            cangjiePrefixCache.removeValue(forKey: removed)
        }
        return result
    }

    func englishCandidates(for chinese: String, limit: Int = 10) -> [String] {
        candidates(
            table: "bilingual",
            kindColumn: "direction",
            kind: 1,
            key: chinese,
            limit: limit
        )
    }

    func associationCandidates(
        language: AssociationLanguage,
        key: String
    ) -> [WeightedCandidate] {
        let fields = candidates(
            table: "association",
            kindColumn: "language",
            kind: language.rawValue,
            key: key,
            limit: .max
        )
        guard fields.count >= 2 else { return [] }

        return stride(from: 0, to: fields.count - 1, by: 2).compactMap { index in
            guard let weight = Int(fields[index + 1]) else { return nil }
            return WeightedCandidate(text: fields[index], weight: weight)
        }
    }

    private func candidates(
        table: String,
        kindColumn: String,
        kind: Int,
        key: String,
        limit: Int
    ) -> [String] {
        guard limit > 0, !key.isEmpty, database != nil else { return [] }
        let cacheKey = CacheKey(table: table, kind: kind, key: key)
        if let cached = cache[cacheKey] {
            return Array(cached.prefix(limit))
        }

        let sql = "SELECT candidates FROM \(table) WHERE \(kindColumn) = ? AND key = ?"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            return []
        }
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_int(statement, 1, Int32(kind))
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 2, key, -1, transient)

        guard sqlite3_step(statement) == SQLITE_ROW,
              let bytes = sqlite3_column_text(statement, 0)
        else {
            store([], for: cacheKey)
            return []
        }

        let result = String(cString: bytes).components(separatedBy: "\t")
        store(result, for: cacheKey)
        return Array(result.prefix(limit))
    }

    private func store(_ value: [String], for key: CacheKey) {
        if cache[key] == nil {
            cacheOrder.append(key)
        }
        cache[key] = value
        while cacheOrder.count > cacheLimit {
            let removed = cacheOrder.removeFirst()
            cache.removeValue(forKey: removed)
        }
    }

    nonisolated static func resourceURL(in bundle: Bundle) -> URL? {
        bundle.url(
            forResource: "hybridime-lexicon",
            withExtension: "sqlite3",
            subdirectory: "LexiconData"
        ) ?? bundle.url(
            forResource: "hybridime-lexicon",
            withExtension: "sqlite3"
        )
    }
}

/// Serializes full-vocabulary work without sharing OfflineLexicon's main-actor handle.
actor SwipeDecodingWorker {
    static let shared = SwipeDecodingWorker()

    struct Result: Sendable {
        let english: [SwipeWord]
        let chinese: [SwipeCodeMatch]
    }

    private enum LoadError: Error { case unavailable, queryFailed }
    private var cachedSwipeWords: [SwipeWord]?
    private var cachedSwipeCodes: [String]?

    func releaseCaches() {
        cachedSwipeWords = nil
        cachedSwipeCodes = nil
    }

    func decode(path: [SwipePoint], keys: [SwipeKey]) throws -> Result {
        try Task.checkCancellation()
        let codes = try swipeCangjieCodes()
        let chinese = SwipePathDecoder.rankCodes(path: path, keys: keys, codes: codes, limit: 64)
        try Task.checkCancellation()
        let words = try swipeEnglishWords()
        let english = SwipePathDecoder.rank(path: path, keys: keys, words: words, limit: 24)
        try Task.checkCancellation()
        return Result(english: english, chinese: chinese)
    }

    func canonicalMatches(for code: String, keys: [SwipeKey]) throws -> [SwipeCodeMatch] {
        try Task.checkCancellation()
        guard (2...5).contains(code.count) else { return [] }
        let centers = Dictionary(uniqueKeysWithValues: keys.map {
            ($0.letter, SwipePoint(x: $0.x, y: $0.y))
        })
        let path = code.lowercased().compactMap { centers[String($0)] }
        guard path.count == code.count else { return [] }
        let codes = try swipeCangjieCodes()
        let matches = SwipePathDecoder.rankCodes(path: path, keys: keys, codes: codes, limit: 64)
        try Task.checkCancellation()
        return matches
    }

    private func openDatabase() throws -> OpaquePointer {
        try Task.checkCancellation()
        guard let url = OfflineLexicon.resourceURL(in: .main) else { throw LoadError.unavailable }
        var database: OpaquePointer?
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let opened = database else {
            if let database { sqlite3_close(database) }
            throw LoadError.unavailable
        }
        return opened
    }

    /// Reuses the bundled CC0 English associations; counts are approximate word priors.
    private func swipeEnglishWords() throws -> [SwipeWord] {
        if let cachedSwipeWords { return cachedSwipeWords }
        let database = try openDatabase()
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database,
            "SELECT key, candidates FROM association WHERE language = 1",
            -1, &statement, nil) == SQLITE_OK else { throw LoadError.queryFailed }
        defer { sqlite3_finalize(statement) }
        var weights: [String: Int] = [:]
        func isWord(_ word: String) -> Bool {
            (2...24).contains(word.count)
                && word.utf8.allSatisfy { (97...122).contains($0) }
        }
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            try Task.checkCancellation()
            defer { status = sqlite3_step(statement) }
            guard let keyBytes = sqlite3_column_text(statement, 0),
                  let valueBytes = sqlite3_column_text(statement, 1) else { continue }
            let key = String(cString: keyBytes)
            if isWord(key) { weights[key, default: 1] += 1 }
            let fields = String(cString: valueBytes).split(separator: "\t")
            for index in stride(from: 0, to: max(0, fields.count - 1), by: 2) {
                try Task.checkCancellation()
                let word = String(fields[index])
                if isWord(word), let count = Int(fields[index + 1]) {
                    weights[word, default: 1] += min(max(count, 0), 1_000_000)
                }
            }
        }
        guard status == SQLITE_DONE else { throw LoadError.queryFailed }
        try Task.checkCancellation()
        let words = weights.map { SwipeWord(text: $0.key, weight: $0.value) }
            .sorted { $0.text < $1.text }
        try Task.checkCancellation()
        cachedSwipeWords = words
        return words
    }

    private func swipeCangjieCodes() throws -> [String] {
        if let cachedSwipeCodes { return cachedSwipeCodes }
        let database = try openDatabase()
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database,
            "SELECT code FROM cangjie WHERE length(code) BETWEEN 1 AND 5 ORDER BY code",
            -1, &statement, nil) == SQLITE_OK else { throw LoadError.queryFailed }
        defer { sqlite3_finalize(statement) }
        var codes: [String] = []
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            try Task.checkCancellation()
            defer { status = sqlite3_step(statement) }
            guard let bytes = sqlite3_column_text(statement, 0) else { continue }
            let code = String(cString: bytes)
            if code.utf8.allSatisfy({ (97...122).contains($0) }) { codes.append(code) }
        }
        guard status == SQLITE_DONE else { throw LoadError.queryFailed }
        try Task.checkCancellation()
        cachedSwipeCodes = codes
        return codes
    }

}
