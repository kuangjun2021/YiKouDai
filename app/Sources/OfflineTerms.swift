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
        let cachedTerms = terms.count
        let cachedContext = context.count
        let cachedHotwords = hotwords.count
        let synced = lastModification != nil
        lock.unlock()
        let local = LocalTermsStore.shared.summary()
        return (cachedTerms + local.terms, cachedContext + local.context, cachedHotwords + local.hotwords, synced)
    }

    /// 识别结果后处理：先统一简体，再套用 wrong → right 纠错（本机术语 + 云端缓存）
    func applyRecognition(_ text: String, language: String) -> String {
        reloadIfNeeded()
        let simplified = Self.toSimplified(text, language: language)
        lock.lock()
        let list = terms
        lock.unlock()
        let all = list + LocalTermsStore.shared.corrections()
        guard !all.isEmpty else { return simplified }
        var out = simplified
        for item in all.sorted(by: { $0.wrong.count > $1.wrong.count }) {
            out = out.replacingOccurrences(of: item.wrong, with: item.right, options: [.caseInsensitive])
        }
        return out
    }

    func whisperPrompt(languageHint: String?) -> String? {
        reloadIfNeeded()
        lock.lock()
        let cachedWords = hotwords
        lock.unlock()
        let words = Array((LocalTermsStore.shared.hotwordList() + cachedWords).prefix(48))
        if languageHint == "zh" {
            let defaults = ["本地离线", "离线翻译", "翻译系统"]
            var all: [String] = []
            for word in defaults + words where !word.isEmpty && !all.contains(word) {
                all.append(word)
            }
            let joined = all.joined(separator: "、")
            return "以下是普通话简体中文的车间翻译对话，请使用简体中文输出。热词：" + joined
        }
        // 自动语种（对方说）不能塞中文热词，否则会把 Whisper 的语种检测带偏成中文/泰文
        return nil
    }

    /// 翻译前把命中的固定术语换成占位符，翻译后再还原，避免模型把专有词翻乱
    func maskTerms(text: String, target: String) -> (masked: String, replacements: [String: String]) {
        reloadIfNeeded()
        lock.lock()
        let cached = context
        lock.unlock()
        // 本机术语放在前面；同长度时优先本机固定译法
        let entries = LocalTermsStore.shared.contextEntries() + cached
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

// MARK: - 本机离线术语库（不联网也能增删改，手动/自动离线共用）

enum LocalTermsError: LocalizedError {
    case invalidJSON

    var errorDescription: String? {
        switch self {
        case .invalidJSON: return "术语 JSON 格式不对"
        }
    }
}

struct LocalTermsData: Codable {
    struct Correction: Codable {
        var wrong: String
        var right: String
    }

    struct Translation: Codable {
        var source: String
        var targets: [String: String]
    }

    var terms: [Correction] = []
    var context: [Translation] = []
    var hotwords: [String] = []
    var seedVersion: Int? = nil
}

final class LocalTermsStore {
    static let shared = LocalTermsStore()
    static let currentSeedVersion = 1

    static var fileURL: URL {
        OfflinePaths.root.appendingPathComponent("local-terms.json")
    }

    private let lock = NSLock()
    private var data = LocalTermsData()

    private init() {
        loadFromDisk()
    }

    private func loadFromDisk() {
        if let raw = try? Data(contentsOf: Self.fileURL),
           let decoded = try? JSONDecoder().decode(LocalTermsData.self, from: raw) {
            data = decoded
        } else {
            data = LocalTermsData()
        }
        if (data.seedVersion ?? 0) < Self.currentSeedVersion {
            Self.merge(defaults: Self.defaultSeed(), into: &data)
            data.seedVersion = Self.currentSeedVersion
            saveLocked()
        }
    }

    /// 内置常用车间术语（均取自已验证的后端术语表/实测记录；用户可在本机术语页改删）
    private static func defaultSeed() -> LocalTermsData {
        var d = LocalTermsData()
        let ctx: [(String, String, String)] = [
            ("压铸机", "die casting machine", "mesin die casting"),
            ("模具", "mold", "acuan"),
            ("模具师傅", "", "juruteknik acuan"),
            ("模具钢", "mold steel", "keluli acuan"),
            ("调机", "adjust machine", "laraskan mesin"),
            ("拉伤", "scuff mark", "calar"),
            ("顶针", "ejector pin", "pin pendorong"),
            ("顶针痕", "ejector pin mark", "kesan pin pendorong"),
            ("开模", "open mold", "buka acuan"),
            ("报废率", "scrap rate", "kadar reject"),
            ("报废", "scrap", "buang"),
            ("飞边", "flash", "flash"),
            ("披锋", "flash", "flash"),
            ("毛刺", "burr", "buri"),
            ("去毛刺", "deburring", "nyahbur"),
            ("毛边", "ragged edge", "tepi bergerigi"),
            ("首件", "first article", "first article"),
            ("缩水", "shrinkage", "penyusutan"),
            ("打磨", "grinding", "menggilap"),
            ("返工", "rework", "kerja semula"),
            ("公差", "tolerance", "toleransi"),
            ("位置度", "position", "kedudukan"),
            ("冷却水路", "cooling channel", "saluran penyejukan"),
            ("锁模力", "clamping force", "daya pengapit"),
            ("注塑机", "injection molding machine", "mesin acuan suntikan"),
            ("注塑", "injection molding", "acuan suntikan"),
            ("冲压", "stamping", "pengecapan"),
            ("电镀", "plating", "penyaduran"),
            ("不良率", "defect rate", "kadar kecacatan"),
            ("交期", "delivery date", "tarikh penghantaran"),
            ("加班", "overtime", "kerja lebih masa"),
            ("库存", "inventory", "inventori"),
            ("来料检验", "incoming inspection", "pemeriksaan bahan masuk"),
            ("出货检验", "outgoing inspection", "pemeriksaan sebelum penghantaran"),
            ("出货", "shipment", "penghantaran"),
            ("巡检", "patrol inspection", "pemeriksaan rondaan"),
            ("全检", "100% inspection", "pemeriksaan 100%"),
            ("抽检", "sampling inspection", "pemeriksaan sampel"),
            ("硬度", "hardness", "kekerasan"),
            ("裂纹", "crack", "retak"),
            ("气孔", "porosity", "porositi"),
            ("变形", "deformation", "ubah bentuk"),
            ("碰伤", "dent", "kemek"),
            ("油污", "oil stain", "kesan minyak"),
            ("生锈", "rust", "karat"),
            ("试模", "trial run", "ujian acuan"),
            ("保养", "maintenance", "penyelenggaraan"),
            ("8D报告", "8D report", "laporan 8D"),
            ("隔离", "isolate", "asingkan"),
            ("标识", "label", "label"),
            // 压铸汤勺/舀勺用被覆剂（老爹指定加入；可在本机术语页按厂内叫法改）
            ("被覆剂", "coating agent", "agen salutan"),
        ]
        for (source, en, ms) in ctx {
            var targets: [String: String] = [:]
            if !en.isEmpty { targets["en"] = en }
            if !ms.isEmpty { targets["ms"] = ms }
            if !targets.isEmpty {
                d.context.append(LocalTermsData.Translation(source: source, targets: targets))
            }
        }
        let reverse: [(String, String)] = [
            ("first article", "首件"),
            ("parting line flash", "分型线披锋"),
            ("parting line", "分型线"),
            ("flash", "披锋"),
            ("burr", "毛刺"),
            ("burrs", "毛刺"),
            ("buri", "毛刺"),
            ("scuff mark", "拉伤"),
            ("calar", "拉伤"),
            ("shrinkage", "缩水"),
            ("penyusutan", "缩水"),
            ("die casting machine", "压铸机"),
            ("mesin die casting", "压铸机"),
            ("mold", "模具"),
            ("acuan", "模具"),
            ("rework", "返工"),
            ("kerja semula", "返工"),
            ("tolerance", "公差"),
            ("toleransi", "公差"),
            ("position", "位置度"),
            ("kedudukan", "位置度"),
            ("cooling channel", "冷却水路"),
            ("saluran penyejukan", "冷却水路"),
            ("clamping force", "锁模力"),
            ("daya pengapit", "锁模力"),
        ]
        for (source, zh) in reverse {
            d.context.append(LocalTermsData.Translation(source: source, targets: ["zh": zh]))
        }
        let corrections: [(String, String)] = [
            ("披峰", "披锋"), ("批锋", "披锋"), ("批封", "披锋"), ("批风", "披锋"),
            ("披风", "披锋"), ("批峰", "披锋"),
            ("压住", "压铸"), ("押注", "压铸"), ("押注机", "压铸机"),
            ("未知度", "位置度"), ("样满", "样板"), ("马老玉", "马来语"), ("好来用", "好难用"),
        ]
        d.terms = corrections.map { LocalTermsData.Correction(wrong: $0.0, right: $0.1) }
        d.hotwords = ["披锋", "压铸机", "模具师傅", "首件", "缩水", "拉伤", "顶针", "开模", "报废率", "8D报告", "被覆剂"]
        return d
    }

    private static func merge(defaults seed: LocalTermsData, into data: inout LocalTermsData) {
        for item in seed.terms {
            if !data.terms.contains(where: { $0.wrong.caseInsensitiveCompare(item.wrong) == .orderedSame }) {
                data.terms.append(item)
            }
        }
        for item in seed.context {
            if let idx = data.context.firstIndex(where: { $0.source.caseInsensitiveCompare(item.source) == .orderedSame }) {
                for (lang, target) in item.targets where data.context[idx].targets[lang] == nil {
                    data.context[idx].targets[lang] = target
                }
            } else {
                data.context.append(item)
            }
        }
        for word in seed.hotwords {
            if !data.hotwords.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) {
                data.hotwords.append(word)
            }
        }
    }

    private func saveLocked() {
        guard let raw = try? JSONEncoder().encode(data) else { return }
        try? raw.write(to: Self.fileURL, options: [.atomic])
    }

    func snapshot() -> LocalTermsData {
        lock.lock()
        defer { lock.unlock() }
        return data
    }

    func corrections() -> [(wrong: String, right: String)] {
        snapshot().terms.compactMap { item in
            let wrong = item.wrong.trimmingCharacters(in: .whitespacesAndNewlines)
            let right = item.right.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !wrong.isEmpty, !right.isEmpty else { return nil }
            return (wrong, right)
        }
    }

    func contextEntries() -> [(source: String, target: String, lang: String)] {
        var out: [(String, String, String)] = []
        for item in snapshot().context {
            let source = item.source.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !source.isEmpty else { continue }
            for (lang, target) in item.targets {
                let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
                guard ["zh", "en", "ms"].contains(lang), !trimmed.isEmpty else { continue }
                out.append((source, trimmed, lang))
            }
        }
        return out
    }

    func hotwordList() -> [String] {
        snapshot().hotwords.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    func summary() -> (terms: Int, context: Int, hotwords: Int) {
        let s = snapshot()
        let ctx = s.context.reduce(0) { partial, item in
            partial + item.targets.values.filter {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }.count
        }
        return (s.terms.count, ctx, s.hotwords.count)
    }

    @discardableResult
    func addCorrection(wrong: String, right: String) -> Bool {
        let w = wrong.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = right.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty, !r.isEmpty else { return false }
        lock.lock()
        if let idx = data.terms.firstIndex(where: { $0.wrong.caseInsensitiveCompare(w) == .orderedSame }) {
            data.terms[idx].right = r
        } else {
            data.terms.append(LocalTermsData.Correction(wrong: w, right: r))
        }
        saveLocked()
        lock.unlock()
        return true
    }

    @discardableResult
    func addTranslation(source: String, en: String = "", ms: String = "", zh: String = "") -> Bool {
        let src = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !src.isEmpty else { return false }
        let candidates: [(String, String)] = [
            ("zh", zh.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("en", en.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("ms", ms.trimmingCharacters(in: .whitespacesAndNewlines)),
        ]
        let fresh = candidates.filter { !$0.1.isEmpty }
        guard !fresh.isEmpty else { return false }
        lock.lock()
        if let idx = data.context.firstIndex(where: { $0.source.caseInsensitiveCompare(src) == .orderedSame }) {
            for (lang, target) in fresh { data.context[idx].targets[lang] = target }
        } else {
            var targets: [String: String] = [:]
            for (lang, target) in fresh { targets[lang] = target }
            data.context.append(LocalTermsData.Translation(source: src, targets: targets))
        }
        saveLocked()
        lock.unlock()
        return true
    }

    @discardableResult
    func addHotwords(_ words: [String]) -> Int {
        let cleaned = words.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.count <= 60 }
        guard !cleaned.isEmpty else { return 0 }
        lock.lock()
        var added = 0
        for word in cleaned {
            if !data.hotwords.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) {
                data.hotwords.append(word)
                added += 1
            }
        }
        if added > 0 { saveLocked() }
        lock.unlock()
        return added
    }

    func removeCorrection(_ index: Int) {
        lock.lock()
        if data.terms.indices.contains(index) { data.terms.remove(at: index); saveLocked() }
        lock.unlock()
    }

    func removeTranslation(_ index: Int) {
        lock.lock()
        if data.context.indices.contains(index) { data.context.remove(at: index); saveLocked() }
        lock.unlock()
    }

    func removeHotword(_ index: Int) {
        lock.lock()
        if data.hotwords.indices.contains(index) { data.hotwords.remove(at: index); saveLocked() }
        lock.unlock()
    }

    func exportJSON() -> String {
        let s = snapshot()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let raw = try? encoder.encode(s) else { return "{}" }
        return String(data: raw, encoding: .utf8) ?? "{}"
    }

    @discardableResult
    func importJSON(_ text: String) -> Result<LocalTermsData, Error> {
        guard let raw = text.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(LocalTermsData.self, from: raw) else {
            return .failure(LocalTermsError.invalidJSON)
        }
        lock.lock()
        data = decoded
        saveLocked()
        lock.unlock()
        return .success(decoded)
    }
}
