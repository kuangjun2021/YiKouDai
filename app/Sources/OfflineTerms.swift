import Foundation

/// 离线模式使用的本机术语缓存：
/// - 识别纠错：Whisper 出字后按 terms 的 wrong → right 替换
/// - 识别热词：塞给 Whisper 的 prompt
/// - 翻译术语：送到翻译模型前用占位符保护，翻完替换成固定译文
/// - 简体转换：Whisper 有时输出繁体，统一转成简体再翻译
final class OfflineTerms {
    static let shared = OfflineTerms()

    static var cacheFileURL: URL {
        OfflinePaths.root.appendingPathComponent("terms-cache.json")
    }

    private let lock = NSLock()
    private var loadedOnce = false
    private var lastModification: Date?
    private var terms: [(wrong: String, right: String)] = []
    private var context: [(source: String, target: String, lang: String)] = []
    private var hotwords: [String] = []

    private init() {
        reloadIfNeeded()
    }

    /// 后端术语接口拿到数据后由 TermsStore 调这里落盘，离线时读同一份
    func writeCache(_ obj: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted]) {
            try? data.write(to: Self.cacheFileURL, options: [.atomic])
        }
        apply(obj)
    }

    func cachedKnowledge() -> [String: Any]? {
        guard let data = try? Data(contentsOf: Self.cacheFileURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj
    }

    func reloadIfNeeded() {
        let url = Self.cacheFileURL
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let mod = attrs?[.modificationDate] as? Date
        lock.lock()
        let need = !loadedOnce || mod != lastModification
        lock.unlock()
        guard need else { return }
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            lock.lock()
            terms = []
            context = []
            hotwords = []
            lastModification = mod
            loadedOnce = true
            lock.unlock()
            return
        }
        apply(obj, modification: mod)
    }

    private static func itemEnabled(_ item: [String: Any]) -> Bool {
        if let b = item["enabled"] as? Bool { return b }
        if let n = item["enabled"] as? NSNumber { return n.boolValue }
        return true
    }

    private func apply(_ obj: [String: Any], modification: Date? = nil) {
        let parsedTerms: [(String, String)] = (obj["terms"] as? [[String: Any]] ?? []).compactMap { item in
            guard Self.itemEnabled(item) else { return nil }
            let wrong = (item["wrong"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let right = (item["right"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !wrong.isEmpty, !right.isEmpty else { return nil }
            return (wrong, right)
        }
        let parsedContext: [(String, String, String)] = (obj["context"] as? [[String: Any]] ?? []).compactMap { item in
            guard Self.itemEnabled(item) else { return nil }
            let source = (item["source"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let target = (item["target"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let lang = (item["targetLang"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !source.isEmpty, !target.isEmpty else { return nil }
            return (source, target, lang)
        }
        let effective = obj["hotwordsEffective"] as? [String] ?? []
        let raw = effective.isEmpty ? (obj["hotwords"] as? [String] ?? []) : effective
        let parsedHotwords = raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }

        lock.lock()
        terms = parsedTerms
        context = parsedContext
        hotwords = parsedHotwords
        lastModification = modification
        loadedOnce = true
        lock.unlock()
    }

    func summary() -> (terms: Int, context: Int, hotwords: Int, synced: Bool) {
        reloadIfNeeded()
        lock.lock()
        defer { lock.unlock() }
        return (terms.count, context.count, hotwords.count, lastModification != nil)
    }

    /// 识别结果后处理：先统一简体，再套用 wrong → right 纠错
    func applyRecognition(_ text: String, language: String) -> String {
        reloadIfNeeded()
        let simplified = Self.toSimplified(text, language: language)
        lock.lock()
        let list = terms
        lock.unlock()
        guard !list.isEmpty else { return simplified }
        var out = simplified
        for item in list.sorted(by: { $0.wrong.count > $1.wrong.count }) {
            out = out.replacingOccurrences(of: item.wrong, with: item.right, options: [.caseInsensitive])
        }
        return out
    }

    func whisperPrompt(languageHint: String?) -> String? {
        reloadIfNeeded()
        lock.lock()
        let words = Array(hotwords.prefix(48))
        lock.unlock()
        let hot = words.joined(separator: "、")
        if languageHint == "zh" {
            let defaults = ["本地离线", "离线翻译", "翻译系统"]
            var all: [String] = []
            for word in defaults + words where !word.isEmpty && !all.contains(word) {
                all.append(word)
            }
            let joined = all.joined(separator: "、")
            return "以下是普通话简体中文的车间翻译对话，请使用简体中文输出。热词：" + joined
        }
        if languageHint == nil, !hot.isEmpty {
            return "术语热词：" + hot
        }
        return nil
    }

    /// 翻译前把命中的固定术语换成占位符，翻译后再还原，避免模型把专有词翻乱
    func maskTerms(text: String, target: String) -> (masked: String, replacements: [String: String]) {
        reloadIfNeeded()
        lock.lock()
        let entries = context
        lock.unlock()
        let original = text as NSString
        guard original.length > 0 else { return (text, [:]) }
        let matched = entries
            .filter { $0.lang.isEmpty || $0.lang == target }
            .sorted { $0.source.count > $1.source.count }
        var occupied = [Bool](repeating: false, count: original.length)
        var hits: [(range: NSRange, target: String)] = []
        for item in matched {
            if hits.count >= 16 { break }
            let needle = item.source
            guard !needle.isEmpty else { continue }
            var search = 0
            while search < original.length {
                let range = original.range(of: needle, options: [.caseInsensitive],
                                           range: NSRange(location: search, length: original.length - search))
                guard range.location != NSNotFound, range.length > 0 else { break }
                let end = range.location + range.length
                var free = true
                for i in range.location..<end where occupied[i] {
                    free = false
                    break
                }
                if free {
                    for i in range.location..<end { occupied[i] = true }
                    hits.append((range, item.target))
                    if hits.count >= 16 { break }
                }
                search = end
            }
        }
        guard !hits.isEmpty else { return (text, [:]) }
        let sorted = hits.sorted { $0.range.location < $1.range.location }
        var replacements: [String: String] = [:]
        var output = ""
        var cursor = 0
        for (index, hit) in sorted.enumerated() {
            let start = hit.range.location
            let length = hit.range.length
            if start > cursor {
                output += original.substring(with: NSRange(location: cursor, length: start - cursor))
            }
            let placeholder = "ZXQ\(index)QZ"
            replacements[placeholder] = hit.target
            output += placeholder
            cursor = start + length
        }
        if cursor < original.length {
            output += original.substring(from: cursor)
        }
        return (output, replacements)
    }

    func restoreTerms(_ text: String, replacements: [String: String]) -> String {
        guard !replacements.isEmpty else { return text }
        var out = text
        for (placeholder, target) in replacements.sorted(by: { $0.key.count > $1.key.count }) {
            out = out.replacingOccurrences(of: placeholder, with: target, options: [.caseInsensitive])
        }
        return out
    }

    static func toSimplified(_ text: String, language: String) -> String {
        guard language == "zh" else { return text }
        if let converted = text.applyingTransform(StringTransform(rawValue: "Traditional-Simplified"), reverse: false),
           !converted.isEmpty {
            return converted
        }
        return text
    }
}
