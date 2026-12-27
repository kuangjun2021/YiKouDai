import Foundation
import AVFoundation
import NaturalLanguage
import MLKit
import WhisperKit

// MARK: - 离线错误与语言

enum OfflineError: LocalizedError {
    case noSpeech
    case notReady
    case missingModels(String)
    case ttsUnavailable

    var errorDescription: String? {
        switch self {
        case .noSpeech:
            return "没有听到可识别的声音"
        case .notReady:
            return "离线模型还没准备好"
        case .missingModels(let detail):
            return "离线翻译模型未准备好（首次请联网下载）：\(detail)"
        case .ttsUnavailable:
            return "离线朗读不可用"
        }
    }
}

enum OfflineLanguage {
    /// Whisper/ML Kit 的语种统一到 App 内部的 zh / en / ms
    static func normalize(_ raw: String, fallback: String = "en") -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.isEmpty { return fallback }
        if value.hasPrefix("zh") || value == "yue" || value == "cmn" || value == "chinese" { return "zh" }
        if value.hasPrefix("ms") || value == "id" || value == "zsm" || value == "malay" { return "ms" }
        if value.hasPrefix("en") || value == "english" { return "en" }
        return fallback
    }

    static func whisperCode(_ code: String) -> String? {
        switch code {
        case "zh": return "zh"
        case "en": return "en"
        case "ms": return "ms"
        default: return nil
        }
    }
}

// MARK: - 离线模型路径

enum OfflinePaths {
    static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("OfflineModels", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 我们手工导入的目录（模型文件和 tokenizer 都放这里）
    static var canonicalWhisperFolder: URL {
        root.appendingPathComponent("whisper-small", isDirectory: true)
    }

    /// WhisperKit 自动从 HuggingFace 下载后的缓存目录
    static var cachedWhisperFolder: URL {
        root.appendingPathComponent("models/argmaxinc/whisperkit-coreml/openai_whisper-small", isDirectory: true)
    }

    static var cachedTokenizerFolder: URL {
        root.appendingPathComponent("models/openai/whisper-small", isDirectory: true)
    }

    static func hasWhisperModelFiles(at folder: URL) -> Bool {
        let fm = FileManager.default
        for name in ["MelSpectrogram", "AudioEncoder", "TextDecoder"] {
            let mlmodelc = folder.appendingPathComponent(name + ".mlmodelc")
            let mlpackage = folder.appendingPathComponent(name + ".mlpackage")
            if !fm.fileExists(atPath: mlmodelc.path) && !fm.fileExists(atPath: mlpackage.path) {
                return false
            }
        }
        return true
    }

    static func hasTokenizer(at folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent("tokenizer.json").path)
    }

    static func localWhisperFolder() -> URL? {
        let candidates = [canonicalWhisperFolder, cachedWhisperFolder]
        for folder in candidates where hasWhisperModelFiles(at: folder) {
            if hasTokenizer(at: folder) || hasTokenizer(at: cachedTokenizerFolder) {
                return folder
            }
        }
        return nil
    }

    static var whisperModelPresent: Bool {
        localWhisperFolder() != nil
    }

    // MARK: - 本机中文 Sherpa-ONNX 模型（zh-14M int8，独立目录，不依赖 CallCaption）
    static var bundledSherpaZhFolder: URL {
        (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("sherpa-zh14m", isDirectory: true)
    }

    static var manualSherpaZhFolder: URL {
        root.appendingPathComponent("sherpa-zh14m", isDirectory: true)
    }

    static func hasSherpaZhFiles(at folder: URL) -> Bool {
        let fm = FileManager.default
        for name in ["encoder.int8.onnx", "decoder.onnx", "joiner.int8.onnx", "tokens.txt"] {
            if !fm.fileExists(atPath: folder.appendingPathComponent(name).path) {
                return false
            }
        }
        return true
    }

    static func sherpaZhFolder() -> URL? {
        for folder in [bundledSherpaZhFolder, manualSherpaZhFolder] where hasSherpaZhFiles(at: folder) {
            return folder
        }
        return nil
    }

    // MARK: - 本机马来/英语/中文/泰米尔/混说识别（Tiny Malaysian STT Transducer，约 50MB，独立目录）
    static var bundledTinyMsFolder: URL {
        (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("sherpa-tiny-ms", isDirectory: true)
    }

    static var manualTinyMsFolder: URL {
        root.appendingPathComponent("sherpa-tiny-ms", isDirectory: true)
    }

    static func hasTinyMsFiles(at folder: URL) -> Bool {
        let fm = FileManager.default
        for name in ["encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx", "tokens.txt"] {
            if !fm.fileExists(atPath: folder.appendingPathComponent(name).path) {
                return false
            }
        }
        return true
    }

    static func tinyMalaysianFolder() -> URL? {
        for folder in [bundledTinyMsFolder, manualTinyMsFolder] where hasTinyMsFiles(at: folder) {
            return folder
        }
        return nil
    }
}

// MARK: - 手动模式录音采样收集

final class OfflineAudioCollector {
    private let lock = NSLock()
    private var samples: [Float] = []
    private let maxSamples = 16000 * 30

    func reset() {
        lock.lock()
        samples.removeAll()
        lock.unlock()
    }

    func append(_ newSamples: [Float]) {
        guard !newSamples.isEmpty else { return }
        lock.lock()
        if samples.count < maxSamples {
            let room = maxSamples - samples.count
            if newSamples.count <= room {
                samples.append(contentsOf: newSamples)
            } else {
                samples.append(contentsOf: newSamples.prefix(room))
            }
        }
        lock.unlock()
    }

    func snapshot() -> [Float] {
        lock.lock()
        let copy = samples
        lock.unlock()
        return copy
    }
}

// MARK: - 自动模式本地 VAD 断句

/// 轻量的能量 VAD：持续攒 16k 采样，检测到说话并静音约 1 秒后交出一段音频。
final class OfflineVAD {
    private let sampleRate: Double = 16000
    private let frameSize = 320          // 20ms
    private let preRollLimit = 4800      // 0.3s 预卷，避免吃开头
    private let minSegment = 6400        // 0.4s
    private let maxSegment = 16000 * 25  // 单段最长 25 秒（Whisper 单窗 30 秒）

    /// 开口音量门槛：设置 → 识别微调 可改（默认 0.012，范围 0.003~0.100）
    private var startFloor: Float {
        Float(max(0.003, min(0.100, Settings.shared.model.offlineAutoStartFloor)))
    }

    /// 句尾静音判定时长：设置 → 识别微调 / 自动模式 按毫秒输入（默认 900 毫秒，范围 300~3000）
    private var endSilence: Int {
        let seconds = max(0.3, min(3.0, Settings.shared.model.offlineAutoEndSilence))
        return Int(seconds * sampleRate)
    }

    private var pending: [Float] = []
    private var preRoll: [Float] = []
    private var segment: [Float] = []
    private var inSpeech = false
    private var speechFrames = 0
    private var silenceSamples = 0
    private var noiseFloor: Float = 0.01

    func reset() {
        pending.removeAll()
        preRoll.removeAll()
        segment.removeAll()
        inSpeech = false
        speechFrames = 0
        silenceSamples = 0
    }

    /// 喂入任意长度的 16k 采样；攒够一句返回该句采样，否则返回 nil
    func append(_ samples: [Float]) -> [Float]? {
        guard !samples.isEmpty else { return nil }
        pending.append(contentsOf: samples)
        var emitted: [Float]?
        while pending.count >= frameSize {
            let frame = Array(pending.prefix(frameSize))
            pending.removeFirst(frameSize)
            var sum: Float = 0
            for value in frame { sum += value * value }
            let rms = (sum / Float(frameSize)).squareRoot()
            if !inSpeech {
                if rms < 0.15 {
                    noiseFloor = noiseFloor * 0.995 + rms * 0.005
                }
                let threshold = max(startFloor, noiseFloor * 3.0)
                if rms > threshold {
                    speechFrames += 1
                    if speechFrames >= 2 {
                        inSpeech = true
                        silenceSamples = 0
                        segment = preRoll
                        preRoll.removeAll()
                        segment.append(contentsOf: frame)
                    } else {
                        preRoll.append(contentsOf: frame)
                        trimPreRoll()
                    }
                } else {
                    speechFrames = 0
                    preRoll.append(contentsOf: frame)
                    trimPreRoll()
                }
            } else {
                segment.append(contentsOf: frame)
                let silenceThreshold = max(0.010, noiseFloor * 2.0)
                if rms < silenceThreshold {
                    silenceSamples += frameSize
                } else {
                    silenceSamples = 0
                }
                if segment.count >= maxSegment {
                    // 到上限是被迫截断，末尾很可能还在说话，不能当静音尾巴裁掉
                    if segment.count >= minSegment { emitted = segment }
                    resetSegment()
                    break
                }
                if silenceSamples >= endSilence {
                    if segment.count >= minSegment { emitted = trimTrailingSilence(segment) }
                    resetSegment()
                    break
                }
            }
        }
        return emitted
    }

    private func trimPreRoll() {
        if preRoll.count > preRollLimit {
            preRoll.removeFirst(preRoll.count - preRollLimit)
        }
    }

    private func trimTrailingSilence(_ input: [Float]) -> [Float] {
        // 不要把所有尾静音都裁掉：流式中文模型需要一点尾部静音把最后几个字冲出来。
        // 至少保留的尾静音可在 设置 → 识别微调 里调（默认 500 毫秒）。
        let keepFloor = Int(0.3 * sampleRate)
        let keepTailMs = max(0, min(1500, Settings.shared.model.offlineAutoKeepTailMs))
        let keepTail = Int(Double(keepTailMs) / 1000.0 * sampleRate)
        let maxTrim = max(0, endSilence - keepTail)
        let trim = min(maxTrim, max(0, input.count - keepFloor))
        if trim <= 0 { return input }
        return Array(input.prefix(input.count - trim))
    }

    private func resetSegment() {
        segment.removeAll()
        preRoll.removeAll()
        inSpeech = false
        speechFrames = 0
        silenceSamples = 0
    }
}

// MARK: - 离线语音识别（WhisperKit）

final class OfflineASR {
    static let shared = OfflineASR()

    private var pipe: WhisperKit?
    private var sherpaHandle: UnsafeMutableRawPointer?
    private var sherpaTinyHandle: UnsafeMutableRawPointer?
    private let sherpaQueue = DispatchQueue(label: "yikoudai.offline.sherpa", qos: .userInitiated)
    private var isLoading = false
    private var waiters: [(Error?) -> Void] = []
    private var jobs: [() -> Void] = []
    private var jobRunning = false

    private init() {}

    var isReady: Bool { pipe != nil }

    /// 离线开始监听前预热实际要用的模型：Tiny Malaysian + zh-14M（有内置模型时不再白加载 Whisper）
    func prewarm(completion: ((Error?) -> Void)? = nil) {
        let hasTiny = OfflinePaths.tinyMalaysianFolder() != nil
        let hasZh = OfflinePaths.sherpaZhFolder() != nil
        if !hasTiny && !hasZh {
            prepare(completion: completion)
            return
        }
        let started = Date()
        sherpaQueue.async { [weak self] in
            guard let self = self else { return }
            var ok = true
            if hasZh, self.loadSherpaZhLocked() == nil { ok = false }
            if hasTiny, self.loadTinyLocked() == nil { ok = false }
            let elapsed = Date().timeIntervalSince(started)
            DispatchQueue.main.async {
                Engine.shared.note(String(format: "离线识别模型预热完成（%.1f 秒）", elapsed))
                if ok {
                    completion?(nil)
                } else {
                    completion?(OfflineError.missingModels("离线识别模型预热失败"))
                }
            }
        }
    }

    /// 释放已加载的 Sherpa 识别模型内存（设置页按钮用）
    func releaseModels(completion: (() -> Void)? = nil) {
        sherpaQueue.async { [weak self] in
            guard let self = self else { return }
            if let handle = self.sherpaHandle {
                ykd_sherpa_destroy(handle)
                self.sherpaHandle = nil
            }
            if let handle = self.sherpaTinyHandle {
                ykd_sherpa_offline_destroy(handle)
                self.sherpaTinyHandle = nil
            }
            DispatchQueue.main.async {
                Engine.shared.note("已释放离线识别模型内存")
                completion?()
            }
        }
    }

    /// 必须在 sherpaQueue 上调用
    private func loadSherpaZhLocked() -> UnsafeMutableRawPointer? {
        if let existing = sherpaHandle { return existing }
        guard let folder = OfflinePaths.sherpaZhFolder() else { return nil }
        var errorBuf = [CChar](repeating: 0, count: 512)
        let created: UnsafeMutableRawPointer? = folder.path.withCString { dir in
            errorBuf.withUnsafeMutableBufferPointer { buf in
                ykd_sherpa_create(dir, buf.baseAddress!, Int32(buf.count))
            }
        }
        guard let handle = created else {
            let msg = String(decoding: errorBuf.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            DispatchQueue.main.async {
                Engine.shared.note("离线识别：Sherpa 中文模型加载失败：\(msg)")
            }
            return nil
        }
        sherpaHandle = handle
        DispatchQueue.main.async { Engine.shared.note("离线识别：Sherpa 中文模型已加载（zh-14M）") }
        return handle
    }

    /// 必须在 sherpaQueue 上调用
    private func loadTinyLocked() -> UnsafeMutableRawPointer? {
        if let existing = sherpaTinyHandle { return existing }
        guard let folder = OfflinePaths.tinyMalaysianFolder() else { return nil }
        var errorBuf = [CChar](repeating: 0, count: 512)
        let created: UnsafeMutableRawPointer? = folder.path.withCString { dir in
            errorBuf.withUnsafeMutableBufferPointer { buf in
                ykd_sherpa_offline_create(dir, buf.baseAddress!, Int32(buf.count))
            }
        }
        guard let handle = created else {
            let msg = String(decoding: errorBuf.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            DispatchQueue.main.async {
                Engine.shared.note("离线识别：Tiny Malaysian 模型加载失败：\(msg)")
            }
            return nil
        }
        sherpaTinyHandle = handle
        DispatchQueue.main.async { Engine.shared.note("离线识别：Tiny Malaysian 模型已加载") }
        return handle
    }

    /// 过滤 Tiny Malaysian 在静音/提示音上输出的音效标注（如 [MUSIC PLAYING]、[BEEP]、[发出哔声]）
    private static func stripSoundTags(_ text: String) -> String {
        var out = text
        for pattern in ["\\[[^\\]]*\\]", "【[^】]*】"] {
            out = out.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        out = out.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 准备 Whisper 模型：优先用 Application Support/OfflineModels/whisper-small（手工放进去的），
    /// 没有就按 WhisperKit 默认方式从 HuggingFace 下载一次（需要联网）。
    func prepare(completion: ((Error?) -> Void)? = nil) {
        DispatchQueue.main.async {
            if self.pipe != nil {
                completion?(nil)
                return
            }
            if let completion = completion { self.waiters.append(completion) }
            if self.isLoading { return }
            self.isLoading = true
            let root = OfflinePaths.root
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let localFolder = OfflinePaths.localWhisperFolder()
            Task {
                do {
                    let config: WhisperKitConfig
                    if let folder = localFolder {
                        config = WhisperKitConfig(modelFolder: folder.path,
                                                  tokenizerFolder: root,
                                                  verbose: false,
                                                  prewarm: false,
                                                  load: true,
                                                  download: false)
                    } else {
                        config = WhisperKitConfig(model: "openai_whisper-small",
                                                  downloadBase: root,
                                                  verbose: false,
                                                  prewarm: false,
                                                  load: true,
                                                  download: true)
                    }
                    let created = try await WhisperKit(config)
                    DispatchQueue.main.async { self.finishLoad(.success(created)) }
                } catch {
                    DispatchQueue.main.async { self.finishLoad(.failure(error)) }
                }
            }
        }
    }

    private func finishLoad(_ result: Result<WhisperKit, Error>) {
        isLoading = false
        switch result {
        case .success(let created):
            pipe = created
        case .failure:
            pipe = nil
        }
        let callbacks = waiters
        waiters.removeAll()
        for callback in callbacks {
            switch result {
            case .success:
                callback(nil)
            case .failure(let error):
                callback(error)
            }
        }
    }

    func transcribe(samples: [Float], language: String? = nil, prompt: String? = nil,
                    completion: @escaping (Result<(text: String, language: String), Error>) -> Void) {
        let audio = samples
        let promptText = prompt
        DispatchQueue.main.async {
            guard audio.count >= 1600 else {
                completion(.failure(OfflineError.noSpeech))
                return
            }
            self.jobs.append { [weak self] in
                guard let self = self else { return }
                self.recognize(samples: audio, language: language, prompt: promptText) { result in
                    DispatchQueue.main.async {
                        completion(result)
                        self.finishJob()
                    }
                }
            }
            self.runNextJob()
        }
    }

    /// 离线识别调度：
    /// - 手动“我说”中文：Sherpa zh-14M；
    /// - “对方说”：Tiny Malaysian STT（马来/英语/中文/泰米尔/混说），按识别文字判断语种；中文再用 zh-14M 精修；
    /// - Tiny 模型缺失/失败时回退 Whisper。
    private func recognize(samples: [Float], language: String?, prompt: String?,
                           completion: @escaping (Result<(text: String, language: String), Error>) -> Void) {
        if language == "zh", OfflinePaths.sherpaZhFolder() != nil {
            sherpaTranscribe(samples: samples) { [weak self] result in
                switch result {
                case .success(let text) where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
                    DispatchQueue.main.async {
                        completion(.success((text: text, language: "zh")))
                    }
                default:
                    self?.whisperTranscribe(samples: samples, language: language, prompt: prompt, completion: completion)
                }
            }
            return
        }
        if language == nil, OfflinePaths.tinyMalaysianFolder() != nil {
            tinyTranscribe(samples: samples) { [weak self] result in
                switch result {
                case .success(let rawText):
                    let text = Self.stripSoundTags(rawText)
                    guard !text.isEmpty else {
                        // 只有 [MUSIC PLAYING] / [BEEP] / [发出哔声] 这类音效标注，按没听清处理
                        DispatchQueue.main.async {
                            completion(.success((text: "", language: "en")))
                        }
                        return
                    }
                    let detected = Self.detectLanguage(text)
                    if detected == "zh", OfflinePaths.sherpaZhFolder() != nil {
                        self?.sherpaTranscribe(samples: samples) { zhResult in
                            DispatchQueue.main.async {
                                if case .success(let zhText) = zhResult {
                                    let trimmed = zhText.trimmingCharacters(in: .whitespacesAndNewlines)
                                    if !trimmed.isEmpty {
                                        completion(.success((text: trimmed, language: "zh")))
                                        return
                                    }
                                }
                                completion(.success((text: text, language: "zh")))
                            }
                        }
                    } else {
                        DispatchQueue.main.async {
                            completion(.success((text: text, language: detected)))
                        }
                    }
                default:
                    self?.whisperTranscribe(samples: samples, language: language, prompt: prompt, completion: completion)
                }
            }
            return
        }
        whisperTranscribe(samples: samples, language: language, prompt: prompt, completion: completion)
    }

    /// 根据识别文字判断语种（Tiny Malaysian 模型本身不返回语种）；映射到 App 内部的 zh / en / ms。
    private static func detectLanguage(_ text: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        if let raw = recognizer.dominantLanguage?.rawValue {
            if raw.hasPrefix("zh") { return "zh" }
            if raw == "ms" || raw == "id" { return "ms" }
            if raw == "en" { return "en" }
        }
        if text.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }) {
            return "zh"
        }
        return "en"
    }

    private func whisperTranscribe(samples: [Float], language: String?, prompt: String?,
                                   completion: @escaping (Result<(text: String, language: String), Error>) -> Void) {
        prepare { [weak self] error in
            guard let self = self else { return }
            if let error = error {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            guard let pipe = self.pipe else {
                DispatchQueue.main.async { completion(.failure(OfflineError.notReady)) }
                return
            }
            let audio = samples
            let promptText = prompt
            let hint = language.flatMap { OfflineLanguage.whisperCode($0) }
            Task {
                do {
                    var options = DecodingOptions()
                    options.task = .transcribe
                    options.language = hint
                    options.usePrefillPrompt = true
                    options.detectLanguage = (hint == nil)
                    options.withoutTimestamps = true
                    options.skipSpecialTokens = true
                    options.noSpeechThreshold = 0.6
                    options.logProbThreshold = -1.0
                    if let promptText = promptText, !promptText.isEmpty,
                       let tokenizer = pipe.tokenizer {
                        let ids = tokenizer.encode(text: promptText)
                        if !ids.isEmpty { options.promptTokens = ids }
                    }
                    let results = try await pipe.transcribe(audioArray: audio, decodeOptions: options)
                    let text = results.map { $0.text }.joined(separator: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let lang = results.compactMap { $0.language.isEmpty ? nil : $0.language }.first
                        ?? (hint ?? "")
                    let normalized = OfflineLanguage.normalize(lang, fallback: hint ?? "")
                    if normalized == "zh", OfflinePaths.sherpaZhFolder() != nil, !text.isEmpty {
                        self.sherpaTranscribe(samples: audio) { sherpaResult in
                            DispatchQueue.main.async {
                                if case .success(let sherpaText) = sherpaResult {
                                    let trimmed = sherpaText.trimmingCharacters(in: .whitespacesAndNewlines)
                                    if !trimmed.isEmpty {
                                        completion(.success((text: trimmed, language: "zh")))
                                        return
                                    }
                                }
                                completion(.success((text: text, language: lang)))
                            }
                        }
                    } else {
                        DispatchQueue.main.async {
                            completion(.success((text: text, language: lang)))
                        }
                    }
                } catch {
                    DispatchQueue.main.async { completion(.failure(error)) }
                }
            }
        }
    }

    private func sherpaTranscribe(samples: [Float], completion: @escaping (Result<String, Error>) -> Void) {
        let audio = samples
        sherpaQueue.async { [weak self] in
            guard let self = self else { return }
            let handle: UnsafeMutableRawPointer
            if let existing = self.sherpaHandle {
                handle = existing
            } else {
                guard let folder = OfflinePaths.sherpaZhFolder() else {
                    DispatchQueue.main.async {
                        completion(.failure(OfflineError.missingModels("未找到 Sherpa 中文识别模型")))
                    }
                    return
                }
                var errorBuf = [CChar](repeating: 0, count: 512)
                let created: UnsafeMutableRawPointer? = folder.path.withCString { dir in
                    errorBuf.withUnsafeMutableBufferPointer { buf in
                        ykd_sherpa_create(dir, buf.baseAddress!, Int32(buf.count))
                    }
                }
                guard let newHandle = created else {
                    let msg = String(decoding: errorBuf.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    DispatchQueue.main.async {
                        completion(.failure(OfflineError.missingModels(msg.isEmpty ? "Sherpa 中文识别模型加载失败" : msg)))
                    }
                    return
                }
                self.sherpaHandle = newHandle
                handle = newHandle
            }
            let capacity = 4096
            var outText = [CChar](repeating: 0, count: capacity)
            var errorBuf = [CChar](repeating: 0, count: 1024)
            let count: Int32 = audio.withUnsafeBufferPointer { input in
                outText.withUnsafeMutableBufferPointer { out in
                    errorBuf.withUnsafeMutableBufferPointer { err in
                        ykd_sherpa_transcribe(handle,
                                              input.baseAddress!,
                                              Int32(input.count),
                                              out.baseAddress!,
                                              Int32(out.count),
                                              err.baseAddress!,
                                              Int32(err.count))
                    }
                }
            }
            if count <= 0 {
                let msg = String(decoding: errorBuf.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                DispatchQueue.main.async {
                    completion(.failure(OfflineError.missingModels(msg.isEmpty ? "Sherpa 中文识别失败" : msg)))
                }
                return
            }
            let text = String(decoding: outText.prefix(Int(count)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            DispatchQueue.main.async { completion(.success(text)) }
        }
    }

    private func tinyTranscribe(samples: [Float], completion: @escaping (Result<String, Error>) -> Void) {
        let audio = samples
        sherpaQueue.async { [weak self] in
            guard let self = self else { return }
            let handle: UnsafeMutableRawPointer
            if let existing = self.sherpaTinyHandle {
                handle = existing
            } else {
                guard let folder = OfflinePaths.tinyMalaysianFolder() else {
                    DispatchQueue.main.async {
                        completion(.failure(OfflineError.missingModels("未找到 Tiny Malaysian 识别模型")))
                    }
                    return
                }
                var errorBuf = [CChar](repeating: 0, count: 512)
                let created: UnsafeMutableRawPointer? = folder.path.withCString { dir in
                    errorBuf.withUnsafeMutableBufferPointer { buf in
                        ykd_sherpa_offline_create(dir, buf.baseAddress!, Int32(buf.count))
                    }
                }
                guard let newHandle = created else {
                    let msg = String(decoding: errorBuf.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    DispatchQueue.main.async {
                        completion(.failure(OfflineError.missingModels(msg.isEmpty ? "Tiny Malaysian 模型加载失败" : msg)))
                    }
                    return
                }
                self.sherpaTinyHandle = newHandle
                handle = newHandle
            }
            let capacity = 4096
            var outText = [CChar](repeating: 0, count: capacity)
            var errorBuf = [CChar](repeating: 0, count: 1024)
            let count: Int32 = audio.withUnsafeBufferPointer { input in
                outText.withUnsafeMutableBufferPointer { out in
                    errorBuf.withUnsafeMutableBufferPointer { err in
                        ykd_sherpa_offline_transcribe(handle,
                                                      input.baseAddress!,
                                                      Int32(input.count),
                                                      out.baseAddress!,
                                                      Int32(out.count),
                                                      err.baseAddress!,
                                                      Int32(err.count))
                    }
                }
            }
            if count <= 0 {
                let msg = String(decoding: errorBuf.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                DispatchQueue.main.async {
                    completion(.failure(OfflineError.missingModels(msg.isEmpty ? "Tiny Malaysian 识别失败" : msg)))
                }
                return
            }
            let text = String(decoding: outText.prefix(Int(count)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            DispatchQueue.main.async { completion(.success(text)) }
        }
    }

    private func runNextJob() {
        guard !jobRunning, !jobs.isEmpty else { return }
        jobRunning = true
        let job = jobs.removeFirst()
        job()
    }

    private func finishJob() {
        jobRunning = false
        runNextJob()
    }
}

// MARK: - 离线翻译（ML Kit Translate）

final class OfflineTranslator {
    static let shared = OfflineTranslator()

    private var translators: [String: Translator] = [:]

    private init() {}

    static func mlLanguage(_ code: String) -> TranslateLanguage? {
        switch code {
        case "zh": return .chinese
        case "en": return .english
        case "ms": return .malay
        default: return nil
        }
    }

    private func translator(from source: TranslateLanguage, to target: TranslateLanguage) -> Translator {
        let key = source.rawValue + ">" + target.rawValue
        if let existing = translators[key] { return existing }
        let options = TranslatorOptions(sourceLanguage: source, targetLanguage: target)
        let created = Translator.translator(options: options)
        translators[key] = created
        return created
    }

    /// 翻译一段文字到多个目标语言。source 不在 zh/en/ms 时按 zh 处理。
    func translate(text: String, source: String, targets: [String],
                   completion: @escaping (Result<[String: String], Error>) -> Void) {
        DispatchQueue.main.async {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                completion(.success([:]))
                return
            }
            let sourceCode = OfflineLanguage.normalize(source, fallback: "zh")
            guard let sourceLang = Self.mlLanguage(sourceCode) else {
                completion(.failure(OfflineError.missingModels("不支持的语言：\(source)")))
                return
            }
            var results: [String: String] = [:]
            var firstError: String?
            var jobs: [(String, Translator)] = []
            for rawTarget in targets {
                let targetCode = OfflineLanguage.normalize(rawTarget, fallback: rawTarget)
                if targetCode == sourceCode {
                    results[rawTarget] = trimmed
                    continue
                }
                guard let targetLang = Self.mlLanguage(targetCode) else {
                    results[rawTarget] = trimmed
                    continue
                }
                jobs.append((rawTarget, self.translator(from: sourceLang, to: targetLang)))
            }
            guard !jobs.isEmpty else {
                completion(.success(results))
                return
            }
            self.translateNext(jobs: jobs, index: 0, trimmed: trimmed,
                               results: results, firstError: firstError, completion: completion)
        }
    }

    private func translateNext(jobs: [(String, Translator)], index: Int, trimmed: String,
                               results: [String: String], firstError: String?,
                               completion: @escaping (Result<[String: String], Error>) -> Void) {
        if index >= jobs.count {
            // 有目标成功就先返回成功的译文，不能因为另一个目标缺模型/失败把整轮都作废
            if let firstError = firstError, results.isEmpty {
                completion(.failure(OfflineError.missingModels(firstError)))
            } else {
                completion(.success(results))
            }
            return
        }
        let (rawTarget, tr) = jobs[index]
        tr.downloadModelIfNeeded { [weak self] error in
            DispatchQueue.main.async {
                if let error = error {
                    let nextError = firstError ?? error.localizedDescription
                    self?.translateNext(jobs: jobs, index: index + 1, trimmed: trimmed,
                                        results: results, firstError: nextError, completion: completion)
                    return
                }
                tr.translate(trimmed) { translated, error in
                    DispatchQueue.main.async {
                        var updated = results
                        var nextError = firstError
                        if let error = error {
                            if nextError == nil { nextError = error.localizedDescription }
                        } else if let translated = translated {
                            updated[rawTarget] = translated
                        }
                        self?.translateNext(jobs: jobs, index: index + 1, trimmed: trimmed,
                                            results: updated, firstError: nextError, completion: completion)
                    }
                }
            }
        }
    }

    /// 逐对确保模型下载好（中文/英文/马来语）；首次需要联网
    func prepare(completion: @escaping (Error?) -> Void) {
        DispatchQueue.main.async {
            let pairs: [(String, String)] = [("zh", "en"), ("zh", "ms"), ("en", "zh"), ("ms", "zh"),
                                             ("en", "ms"), ("ms", "en")]
            self.prepareNext(pairs: pairs, index: 0, firstError: nil, completion: completion)
        }
    }

    private func prepareNext(pairs: [(String, String)], index: Int, firstError: Error?,
                             completion: @escaping (Error?) -> Void) {
        if let firstError = firstError {
            completion(firstError)
            return
        }
        if index >= pairs.count {
            completion(nil)
            return
        }
        let pair = pairs[index]
        guard let source = Self.mlLanguage(pair.0), let target = Self.mlLanguage(pair.1) else {
            self.prepareNext(pairs: pairs, index: index + 1, firstError: nil, completion: completion)
            return
        }
        let tr = self.translator(from: source, to: target)
        tr.downloadModelIfNeeded { [weak self] error in
            DispatchQueue.main.async {
                self?.prepareNext(pairs: pairs, index: index + 1, firstError: error, completion: completion)
            }
        }
    }

    /// 中文/马来语模型是否已下载；英语是 ML Kit 内置模型，不需要下载
    func downloadedStatus() -> [String: Bool] {
        let manager = ModelManager.modelManager()
        let zh = manager.isModelDownloaded(TranslateRemoteModel.translateRemoteModel(language: .chinese))
        let ms = manager.isModelDownloaded(TranslateRemoteModel.translateRemoteModel(language: .malay))
        return ["zh": zh, "en": true, "ms": ms]
    }
}

// MARK: - 离线朗读系统音色目录

enum OfflineVoiceCatalog {
    static func voices(for lang: String) -> [AVSpeechSynthesisVoice] {
        let prefix: String
        switch lang {
        case "zh": prefix = "zh"
        case "ms": prefix = "ms"
        default: prefix = "en"
        }
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.lowercased().hasPrefix(prefix) }
            .sorted { a, b in
                if a.quality.rawValue != b.quality.rawValue {
                    return a.quality.rawValue > b.quality.rawValue
                }
                return a.name < b.name
            }
    }

    static func label(_ voice: AVSpeechSynthesisVoice) -> String {
        let quality: String
        switch voice.quality {
        case .premium: quality = "优质"
        case .enhanced: quality = "增强"
        default: quality = "标准"
        }
        return "\(voice.name)（\(quality)，\(voice.language)）"
    }

    static func selectedIdentifier(for lang: String) -> String {
        let model = Settings.shared.model
        switch lang {
        case "zh": return model.offlineVoiceZh
        case "ms": return model.offlineVoiceMs
        default: return model.offlineVoiceEn
        }
    }

    static func setSelectedIdentifier(_ identifier: String, for lang: String) {
        var model = Settings.shared.model
        switch lang {
        case "zh": model.offlineVoiceZh = identifier
        case "ms": model.offlineVoiceMs = identifier
        default: model.offlineVoiceEn = identifier
        }
        Settings.shared.model = model
        Settings.shared.save()
    }

    static func languageCode(for lang: String) -> String {
        switch lang {
        case "zh": return "zh-CN"
        case "ms": return "ms-MY"
        default: return "en-US"
        }
    }

    /// 返回选中的系统语音；选过但系统里已不存在时标记 missingSelected，方便日志提示
    static func selectedVoice(for lang: String) -> (voice: AVSpeechSynthesisVoice?, missingSelected: Bool) {
        let code = languageCode(for: lang)
        let identifier = selectedIdentifier(for: lang)
        if !identifier.isEmpty, let voice = AVSpeechSynthesisVoice(identifier: identifier) {
            return (voice, false)
        }
        let missing = !identifier.isEmpty
        // 没指定时：同语种装了增强/优质音色就优先用它（例如下载增强版 Amira 后系统默认也变好听）；否则用系统默认音色
        if let best = voices(for: lang).first(where: { $0.language == code && $0.quality != .default }) {
            return (best, missing)
        }
        if let voice = AVSpeechSynthesisVoice(language: code) {
            return (voice, missing)
        }
        return (voices(for: lang).first, missing)
    }
}

// MARK: - 离线朗读（系统 AVSpeechSynthesizer）

final class OfflineTTS: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = OfflineTTS()

    private let synthesizer = AVSpeechSynthesizer()
    private var finishHandler: (() -> Void)?
    private var currentUtterance: AVSpeechUtterance?
    private var timeoutWork: DispatchWorkItem?
    private var loggedMissingVoices: Set<String> = []

    private override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(text: String, lang: String, rate: Int, onFinish: @escaping () -> Void) {
        DispatchQueue.main.async {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                onFinish()
                return
            }
            self.timeoutWork?.cancel()
            self.timeoutWork = nil
            // 先把上一条停掉并清空回调；旧 utterance 的 didCancel 会因为不是 current 而被忽略
            if self.synthesizer.isSpeaking || self.synthesizer.isPaused {
                self.currentUtterance = nil
                self.finishHandler = nil
                self.synthesizer.stopSpeaking(at: .immediate)
            }
            let utterance = AVSpeechUtterance(string: trimmed)
            let languageCode = Self.voiceLanguage(for: lang)
            let selection = OfflineVoiceCatalog.selectedVoice(for: lang)
            if let voice = selection.voice {
                utterance.voice = voice
                if selection.missingSelected {
                    let key = "selected-\(languageCode)"
                    if !self.loggedMissingVoices.contains(key) {
                        self.loggedMissingVoices.insert(key)
                        Engine.shared.note("离线朗读：之前选的 \(languageCode) 音色不存在，改用 \(voice.name)")
                    }
                }
            } else {
                utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
                if !self.loggedMissingVoices.contains(languageCode) {
                    self.loggedMissingVoices.insert(languageCode)
                    Engine.shared.note("离线朗读：系统没有 \(languageCode) 语音，暂用 en-US")
                }
            }
            let ratePercent = max(50, min(150, rate))
            let scaled = AVSpeechUtteranceDefaultSpeechRate * Float(ratePercent) / 100.0
            utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate,
                                 max(AVSpeechUtteranceMinimumSpeechRate, scaled))
            utterance.volume = 1.0
            self.currentUtterance = utterance
            self.finishHandler = onFinish
            self.synthesizer.speak(utterance)
            // 兜底：万一系统合成器没有回调，也别让状态卡在“朗读中”
            let work = DispatchWorkItem { [weak self] in
                guard let self = self, self.currentUtterance === utterance else { return }
                self.currentUtterance = nil
                let handler = self.finishHandler
                self.finishHandler = nil
                self.synthesizer.stopSpeaking(at: .immediate)
                DispatchQueue.main.async { handler?() }
            }
            self.timeoutWork = work
            // 慢语速要说更久，超时也按语速放宽，避免长句被提前掐断
            let rateFactor = Double(ratePercent) / 100.0
            let limit = max(3.0, Double(trimmed.count) * 0.3 / rateFactor + 2.0)
            DispatchQueue.main.asyncAfter(deadline: .now() + limit, execute: work)
        }
    }

    /// 取消当前朗读，不触发回调
    func cancel() {
        DispatchQueue.main.async {
            self.timeoutWork?.cancel()
            self.timeoutWork = nil
            self.currentUtterance = nil
            self.finishHandler = nil
            if self.synthesizer.isSpeaking || self.synthesizer.isPaused {
                self.synthesizer.stopSpeaking(at: .immediate)
            }
        }
    }

    private func finish(_ utterance: AVSpeechUtterance) {
        DispatchQueue.main.async {
            guard utterance === self.currentUtterance else { return }
            self.timeoutWork?.cancel()
            self.timeoutWork = nil
            self.currentUtterance = nil
            let handler = self.finishHandler
            self.finishHandler = nil
            handler?()
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                           didFinish utterance: AVSpeechUtterance) {
        finish(utterance)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                           didCancel utterance: AVSpeechUtterance) {
        finish(utterance)
    }

    private static func voiceLanguage(for lang: String) -> String {
        switch lang {
        case "zh": return "zh-CN"
        case "ms": return "ms-MY"
        default: return "en-US"
        }
    }
}

// MARK: - 离线模型管理（设置页用）

enum OfflineModelManager {
    static func statusText() -> (whisper: String, translate: String) {
        let whisper: String
        if OfflineASR.shared.isReady {
            whisper = "已加载就绪"
        } else if OfflinePaths.whisperModelPresent {
            whisper = "已安装（使用时加载）"
        } else {
            whisper = "未下载（首次使用会联网下载约 490MB）"
        }
        let downloaded = OfflineTranslator.shared.downloadedStatus()
        let zh = downloaded["zh"] == true ? "✓" : "—"
        let ms = downloaded["ms"] == true ? "✓" : "—"
        let translate = "中文 \(zh)　马来语 \(ms)　英语 内置"
        return (whisper, translate)
    }

    /// 依次准备翻译模型和 Whisper 模型；需要联网
    static func prepareAll(progress: @escaping (String) -> Void,
                           completion: @escaping (Error?) -> Void) {
        progress("正在准备离线翻译模型…")
        OfflineTranslator.shared.prepare { translateError in
            DispatchQueue.main.async {
                if let translateError = translateError {
                    completion(translateError)
                    return
                }
                progress("翻译模型就绪，正在准备 Whisper 识别模型（约 490MB，首次较慢）…")
                OfflineASR.shared.prepare { asrError in
                    DispatchQueue.main.async {
                        completion(asrError)
                    }
                }
            }
        }
    }
}
