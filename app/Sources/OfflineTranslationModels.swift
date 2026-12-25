import Foundation
import Tokenizers
import llama

// MARK: - 离线翻译模型选择与路径

enum OfflineTranslationModel: String, CaseIterable {
    case mlkit = "mlkit"
    case nllb600 = "nllb600"
    case nllb1300 = "nllb1300"
    case qwen15 = "qwen15"
    case qwen3 = "qwen3"

    var title: String {
        switch self {
        case .mlkit: return "ML Kit"
        case .nllb600: return "NLLB 600M"
        case .nllb1300: return "NLLB 1.3B"
        case .qwen15: return "Qwen2.5 1.5B"
        case .qwen3: return "Qwen2.5 3B"
        }
    }

    var folderName: String {
        switch self {
        case .mlkit: return ""
        case .nllb600: return "nllb-600m-int8"
        case .nllb1300: return "nllb-1.3b-int8"
        case .qwen15: return "qwen2.5-1.5b-int4"
        case .qwen3: return "qwen2.5-3b-int4"
        }
    }

    var detail: String {
        switch self {
        case .mlkit:
            return "Google ML Kit 本机模型；速度快，中文/马来语模型首次需联网下载。"
        case .nllb600:
            return "NLLB-200 distilled 600M INT8（encoder/decoder/with_past 三个 onnx；6GB 机型内存不足会闪退）"
        case .nllb1300:
            return "NLLB-200 distilled 1.3B INT8（模型更大更慢，占内存更多；本机内存不足时不运行）"
        case .qwen15:
            return "Qwen2.5-1.5B-Instruct Q4_K_M（GGUF，CPU 运行，按术语提示翻译）"
        case .qwen3:
            return "Qwen2.5-3B-Instruct Q4_K_M（GGUF，CPU 运行，质量优先但更占内存）"
        }
    }

    /// NLLB ONNX 模型常驻内存很大（600M 实测峰值约 2.8GB，叠加 Whisper 后超过 6GB 机型上限），
    /// 6GB 机型上会在系统层被直接终止；统一要求 8GB 及以上内存，避免闪退。
    var isRunnableOnThisDevice: Bool {
        switch self {
        case .nllb600, .nllb1300:
            return ProcessInfo.processInfo.physicalMemory >= UInt64(7) * 1024 * 1024 * 1024
        default:
            return true
        }
    }

    var memoryWarning: String? {
        guard !isRunnableOnThisDevice else { return nil }
        return "本机内存不足（NLLB 需要 8GB 及以上内存，6GB 机型会闪退），请改用 Qwen2.5 1.5B/3B 或 ML Kit"
    }
}

extension OfflinePaths {
    static var translationRoot: URL {
        let dir = root.appendingPathComponent("translation", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func subfolders() -> [URL] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: translationRoot,
                                                      includingPropertiesForKeys: [.isDirectoryKey],
                                                      options: [.skipsHiddenFiles]) else { return [] }
        return items.filter { url in
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
        }
    }

    private static func nllbFiles(in folder: URL) -> (encoder: URL, decoder: URL, decoderPast: URL, tokenizerFolder: URL)? {
        let enc = folder.appendingPathComponent("encoder_model.onnx")
        let dec = folder.appendingPathComponent("decoder_model.onnx")
        let past = folder.appendingPathComponent("decoder_with_past_model.onnx")
        let tok = folder.appendingPathComponent("tokenizer.json")
        let fm = FileManager.default
        guard fm.fileExists(atPath: enc.path), fm.fileExists(atPath: dec.path),
              fm.fileExists(atPath: past.path), fm.fileExists(atPath: tok.path) else { return nil }
        return (enc, dec, past, folder)
    }

    static func nllbFiles(for model: OfflineTranslationModel) -> (encoder: URL, decoder: URL, decoderPast: URL, tokenizerFolder: URL)? {
        let exact = translationRoot.appendingPathComponent(model.folderName, isDirectory: true)
        if let files = nllbFiles(in: exact) { return files }
        let keys: [String]
        switch model {
        case .nllb600: keys = ["600m", "nllb-200-distilled-600m"]
        case .nllb1300: keys = ["1.3b", "1_3b", "1.3b-int8"]
        default: return nil
        }
        for folder in subfolders() {
            let name = folder.lastPathComponent.lowercased()
            if keys.contains(where: { name.contains($0) }), let files = nllbFiles(in: folder) {
                return files
            }
        }
        return nil
    }

    static func qwenFile(for model: OfflineTranslationModel) -> URL? {
        let fm = FileManager.default
        let expectedName: String
        switch model {
        case .qwen15: expectedName = "qwen2.5-1.5b-instruct-q4_k_m.gguf"
        case .qwen3: expectedName = "qwen2.5-3b-instruct-q4_k_m.gguf"
        default: return nil
        }
        let exact = translationRoot.appendingPathComponent(model.folderName, isDirectory: true)
            .appendingPathComponent(expectedName)
        if fm.fileExists(atPath: exact.path) { return exact }
        let key = model == .qwen15 ? "1.5b" : "3b"
        for folder in subfolders() {
            let name = folder.lastPathComponent.lowercased()
            guard name.contains(key) else { continue }
            if let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                if let gguf = files.first(where: { $0.pathExtension.lowercased() == "gguf" }) {
                    return gguf
                }
            }
        }
        // 兜底：整个 translation 目录里直接找匹配文件名
        if let files = try? fm.contentsOfDirectory(at: translationRoot, includingPropertiesForKeys: nil) {
            if let gguf = files.first(where: {
                $0.pathExtension.lowercased() == "gguf" && $0.lastPathComponent.lowercased().contains(key)
            }) {
                return gguf
            }
        }
        return nil
    }

    static func translationModelInstalled(_ model: OfflineTranslationModel) -> Bool {
        switch model {
        case .mlkit:
            let status = OfflineTranslator.shared.downloadedStatus()
            return status["zh"] == true && status["ms"] == true
        case .nllb600, .nllb1300:
            return nllbFiles(for: model) != nil
        case .qwen15, .qwen3:
            return qwenFile(for: model) != nil
        }
    }

    static func translationLocationDescription(_ model: OfflineTranslationModel) -> String {
        switch model {
        case .mlkit:
            return "ML Kit 模型由 App 自动管理（设置 → 离线模型 → 准备离线模型）"
        case .nllb600, .nllb1300:
            let folder = nllbFiles(for: model)?.tokenizerFolder
                ?? translationRoot.appendingPathComponent(model.folderName, isDirectory: true)
            return folder.path
        case .qwen15, .qwen3:
            let file = qwenFile(for: model)
                ?? translationRoot.appendingPathComponent(model.folderName, isDirectory: true)
                    .appendingPathComponent(model == .qwen15 ? "qwen2.5-1.5b-instruct-q4_k_m.gguf" : "qwen2.5-3b-instruct-q4_k_m.gguf")
            return file.path
        }
    }
}

// MARK: - 离线翻译调度（术语保护 + 选择模型）

final class OfflineTranslationService {
    static let shared = OfflineTranslationService()
    private init() {}

    var selectedModel: OfflineTranslationModel {
        OfflineTranslationModel(rawValue: Settings.shared.model.offlineTranslationModel) ?? .mlkit
    }

    func unloadAll() {
        NLLBTranslator.shared.unload()
        QwenTranslator.shared.unload()
    }

    /// 设置里改了离线翻译模型后调用：记录日志并释放旧模型内存
    func modelChanged() {
        Engine.shared.note("离线翻译模型：\(selectedModel.title)")
        unloadAll()
    }

    /// 离线开始监听前预热当前翻译模型（ML Kit 准备模型；Qwen 提前加载 GGUF），避免第一句冷启动等待
    func prewarm(completion: (() -> Void)? = nil) {
        let model = selectedModel
        switch model {
        case .mlkit:
            OfflineTranslator.shared.prepare { _ in
                DispatchQueue.main.async { completion?() }
            }
        case .qwen15, .qwen3:
            QwenTranslator.shared.prewarm(model: model) { _ in
                DispatchQueue.main.async { completion?() }
            }
        default:
            DispatchQueue.main.async { completion?() }
        }
    }

    func translate(text: String, source: String, targets: [String],
                   completion: @escaping (Result<[String: String], Error>) -> Void) {
        DispatchQueue.main.async {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                completion(.success([:]))
                return
            }
            let sourceCode = OfflineLanguage.normalize(source, fallback: "zh")
            let model = self.selectedModel
            self.translateNext(model: model, text: trimmed, source: sourceCode,
                               targets: targets, index: 0, results: [:],
                               firstError: nil, completion: completion)
        }
    }

    private func translateNext(model: OfflineTranslationModel, text: String, source: String,
                               targets: [String], index: Int, results: [String: String],
                               firstError: Error?,
                               completion: @escaping (Result<[String: String], Error>) -> Void) {
        if index >= targets.count {
            if results.isEmpty, let error = firstError {
                completion(.failure(error))
            } else {
                completion(.success(results))
            }
            return
        }
        let rawTarget = targets[index]
        let target = OfflineLanguage.normalize(rawTarget, fallback: rawTarget)
        if target == source || !["zh", "en", "ms"].contains(target) {
            var updated = results
            updated[rawTarget] = text
            translateNext(model: model, text: text, source: source, targets: targets,
                          index: index + 1, results: updated, firstError: firstError,
                          completion: completion)
            return
        }
        let masked = OfflineTerms.shared.maskTerms(text: text, target: target)
        translateOne(model: model, text: masked.masked, source: source, target: target) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                var updated = results
                var nextError = firstError
                switch result {
                case .success(let translated):
                    let restored = OfflineTerms.shared.restoreTerms(translated, replacements: masked.replacements)
                    if !restored.isEmpty {
                        updated[rawTarget] = restored
                    } else if nextError == nil {
                        nextError = OfflineError.missingModels("翻译结果为空")
                    }
                case .failure(let error):
                    if nextError == nil { nextError = error }
                }
                self.translateNext(model: model, text: text, source: source, targets: targets,
                                   index: index + 1, results: updated, firstError: nextError,
                                   completion: completion)
            }
        }
    }

    private func translateOne(model: OfflineTranslationModel, text: String, source: String,
                              target: String,
                              completion: @escaping (Result<String, Error>) -> Void) {
        switch model {
        case .mlkit:
            OfflineTranslator.shared.translate(text: text, source: source, targets: [target]) { result in
                switch result {
                case .success(let dict):
                    if let value = dict[target] ?? dict.values.first {
                        completion(.success(value))
                    } else {
                        completion(.failure(OfflineError.missingModels("ML Kit 没有返回译文")))
                    }
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        case .nllb600, .nllb1300:
            if let warning = model.memoryWarning {
                completion(.failure(NSError(domain: "yikoudai.offline", code: 1,
                                            userInfo: [NSLocalizedDescriptionKey: warning])))
                return
            }
            NLLBTranslator.shared.translate(text: text, source: source, target: target,
                                            model: model, completion: completion)
        case .qwen15, .qwen3:
            QwenTranslator.shared.translate(text: text, source: source, target: target,
                                            model: model, completion: completion)
        }
    }
}

// MARK: - NLLB ONNX 翻译

final class NLLBTranslator {
    static let shared = NLLBTranslator()

    private let queue = DispatchQueue(label: "yikoudai.offline.nllb")
    private var loadedModel: OfflineTranslationModel?
    private var tokenizer: Tokenizer?
    private var handle: UnsafeMutableRawPointer?

    private init() {}

    deinit {
        if let handle = handle {
            ykd_nllb_destroy(handle)
        }
    }

    func unload() {
        queue.sync {
            if let handle = handle {
                ykd_nllb_destroy(handle)
                self.handle = nil
            }
            tokenizer = nil
            loadedModel = nil
        }
    }

    private static func languageToken(_ code: String) -> Int64? {
        switch code {
        case "zh": return 256200 // zho_Hans
        case "en": return 256047 // eng_Latn
        case "ms": return 256125 // zsm_Latn
        default: return nil
        }
    }

    private func ensureLoaded(model: OfflineTranslationModel) throws {
        if loadedModel == model, handle != nil, tokenizer != nil { return }
        if let old = handle {
            ykd_nllb_destroy(old)
            handle = nil
        }
        tokenizer = nil
        loadedModel = nil
        guard let files = OfflinePaths.nllbFiles(for: model) else {
            throw OfflineError.missingModels("未找到 \(model.title) 模型，请放到 Application Support/OfflineModels/translation/\(model.folderName)")
        }

        // swift-transformers 的 Tokenizer 加载是 async，这里在串行队列里等待完成
        let semaphore = DispatchSemaphore(value: 0)
        var loadedTokenizer: Tokenizer?
        var loadError: Error?
        Task {
            do {
                loadedTokenizer = try await AutoTokenizer.from(modelFolder: files.tokenizerFolder, strict: false)
            } catch {
                loadError = error
            }
            semaphore.signal()
        }
        semaphore.wait()
        guard let tok = loadedTokenizer else {
            throw OfflineError.missingModels(loadError?.localizedDescription ?? "NLLB 分词器加载失败")
        }

        var errorBuf = [CChar](repeating: 0, count: 1024)
        let created: UnsafeMutableRawPointer? = files.encoder.path.withCString { enc in
            files.decoder.path.withCString { dec in
                files.decoderPast.path.withCString { past in
                    errorBuf.withUnsafeMutableBufferPointer { buf in
                        ykd_nllb_create(enc, dec, past, buf.baseAddress!, Int32(buf.count))
                    }
                }
            }
        }
        guard let engineHandle = created else {
            let msg = String(decoding: errorBuf.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            throw OfflineError.missingModels(msg.isEmpty ? "NLLB 模型加载失败" : msg)
        }
        handle = engineHandle
        tokenizer = tok
        loadedModel = model
    }

    private func run(text: String, source: String, target: String) throws -> String {
        guard let sourceToken = Self.languageToken(source),
              let targetToken = Self.languageToken(target) else {
            throw OfflineError.missingModels("NLLB 不支持的语言：\(source)->\(target)")
        }
        guard let tok = tokenizer, let engineHandle = handle else {
            throw OfflineError.notReady
        }
        let bodyIds = tok.encode(text: text, addSpecialTokens: false)
        guard !bodyIds.isEmpty else {
            throw OfflineError.missingModels("NLLB 输入为空")
        }
        var inputIds: [Int64] = [sourceToken]
        inputIds.append(contentsOf: bodyIds.map { Int64($0) })
        inputIds.append(2) // </s>
        let maxNew = max(32, min(256, text.count * 4 + 32))
        var outputIds = [Int64](repeating: 0, count: maxNew)
        var errorBuf = [CChar](repeating: 0, count: 1024)
        let generated: Int32 = inputIds.withUnsafeBufferPointer { inBuf in
            outputIds.withUnsafeMutableBufferPointer { outBuf in
                errorBuf.withUnsafeMutableBufferPointer { err in
                    ykd_nllb_generate(engineHandle,
                                      inBuf.baseAddress!,
                                      Int32(inputIds.count),
                                      targetToken,
                                      Int32(maxNew),
                                      outBuf.baseAddress!,
                                      Int32(maxNew),
                                      err.baseAddress!,
                                      Int32(err.count))
                }
            }
        }
        if generated < 0 {
            let msg = String(decoding: errorBuf.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            throw OfflineError.missingModels(msg.isEmpty ? "NLLB 推理失败" : msg)
        }
        let tokens = outputIds.prefix(Int(generated)).map { Int($0) }
        let decoded = tok.decode(tokens: tokens, skipSpecialTokens: true)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if decoded.isEmpty {
            throw OfflineError.missingModels("NLLB 没有返回译文")
        }
        return decoded
    }

    func translate(text: String, source: String, target: String,
                   model: OfflineTranslationModel,
                   completion: @escaping (Result<String, Error>) -> Void) {
        queue.async {
            do {
                try self.ensureLoaded(model: model)
                let result = try self.run(text: text, source: source, target: target)
                DispatchQueue.main.async { completion(.success(result)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }
}

// MARK: - Qwen2.5 GGUF 本地 LLM 翻译（llama.cpp）

final class QwenTranslator {
    static let shared = QwenTranslator()

    private let queue = DispatchQueue(label: "yikoudai.offline.qwen")
    private var loadedModel: OfflineTranslationModel?
    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private var vocab: OpaquePointer?
    private var batch: OpaquePointer?

    private static let backendReady: Void = {
        llama_backend_init()
    }()

    private init() {}

    deinit {
        if let batch = batch { llama_batch_ext_free(batch) }
        if let context = context { llama_free(context) }
        if let model = model { llama_model_free(model) }
    }

    func unload() {
        queue.sync {
            cleanupLocked()
        }
    }

    /// 预热：提前加载 GGUF/上下文，不生成译文；失败也没关系，真正翻译时还会再试
    func prewarm(model wanted: OfflineTranslationModel, completion: @escaping (Error?) -> Void) {
        queue.async {
            do {
                try self.ensureLoaded(model: wanted)
                DispatchQueue.main.async { completion(nil) }
            } catch {
                DispatchQueue.main.async { completion(error) }
            }
        }
    }

    private func cleanupLocked() {
        if let batch = batch { llama_batch_ext_free(batch) }
        batch = nil
        if let context = context { llama_free(context) }
        context = nil
        if let model = model { llama_model_free(model) }
        model = nil
        vocab = nil
        loadedModel = nil
    }

    private func ensureLoaded(model wanted: OfflineTranslationModel) throws {
        if loadedModel == wanted, model != nil, context != nil, vocab != nil, batch != nil { return }
        cleanupLocked()
        guard let file = OfflinePaths.qwenFile(for: wanted) else {
            throw OfflineError.missingModels("未找到 \(wanted.title) 模型，请放到 Application Support/OfflineModels/translation/\(wanted.folderName)")
        }
        _ = Self.backendReady
        var mparams = llama_model_default_params()
        // 这台 iPhone 的 Metal 路径在 llama.cpp b13710 下会直接 abort，统一用 CPU 跑（实测 1.5B/3B 均可稳定运行）。
        mparams.n_gpu_layers = 0
        guard let loadedModelPtr = llama_model_load_from_file(file.path, mparams) else {
            throw OfflineError.missingModels("\(wanted.title) 模型加载失败")
        }
        var cparams = llama_context_default_params()
        cparams.n_ctx = 2048
        cparams.n_batch = 512
        cparams.n_threads = 4
        cparams.n_threads_batch = 4
        guard let ctx = llama_init_from_model(loadedModelPtr, cparams) else {
            llama_model_free(loadedModelPtr)
            throw OfflineError.missingModels("\(wanted.title) 上下文创建失败")
        }
        guard let b = llama_batch_ext_init(ctx) else {
            llama_free(ctx)
            llama_model_free(loadedModelPtr)
            throw OfflineError.missingModels("\(wanted.title) batch 创建失败")
        }
        self.model = loadedModelPtr
        self.context = ctx
        self.vocab = llama_model_get_vocab(loadedModelPtr)
        self.batch = b
        self.loadedModel = wanted
    }

    private static func languageName(_ code: String) -> String {
        switch code {
        case "zh": return "Simplified Chinese"
        case "ms": return "Malay"
        default: return "English"
        }
    }

    private func buildPrompt(text: String, source: String, target: String) -> String {
        let src = Self.languageName(source)
        let tgt = Self.languageName(target)
        return "<|im_start|>system\nYou are a professional translator. Translate the user's text from \(src) to \(tgt). Output ONLY the translation, no explanation or quotes. If a placeholder like ZXQ0QZ appears, keep it unchanged.<|im_end|>\n<|im_start|>user\n\(text)<|im_end|>\n<|im_start|>assistant\n"
    }

    private func tokenize(_ text: String, vocab: OpaquePointer) -> [llama_token] {
        let utf8Count = text.utf8.count
        guard utf8Count > 0 else { return [] }
        var capacity = max(64, utf8Count * 2 + 32)
        while capacity <= 65536 {
            let buffer = UnsafeMutablePointer<llama_token>.allocate(capacity: capacity)
            defer { buffer.deallocate() }
            let count = text.withCString { cstr in
                llama_tokenize(vocab, cstr, Int32(utf8Count), buffer, Int32(capacity), false, true)
            }
            if count > 0 {
                return Array(UnsafeBufferPointer(start: buffer, count: Int(count)))
            }
            if count > Int32.min && count < 0 {
                capacity = Int(-count) + 8
                continue
            }
            return []
        }
        return []
    }

    private func tokenPiece(_ token: llama_token, vocab: OpaquePointer) -> [CChar] {
        let capacity = 64
        let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: capacity)
        buffer.initialize(repeating: 0, count: capacity)
        defer { buffer.deallocate() }
        let n = llama_token_to_piece(vocab, token, buffer, Int32(capacity), 0, false)
        if n < 0 {
            let need = Int(-n)
            let larger = UnsafeMutablePointer<CChar>.allocate(capacity: need)
            larger.initialize(repeating: 0, count: need)
            defer { larger.deallocate() }
            let n2 = llama_token_to_piece(vocab, token, larger, Int32(need), 0, false)
            if n2 > 0 {
                return Array(UnsafeBufferPointer(start: larger, count: Int(n2)))
            }
            return []
        }
        if n > 0 {
            return Array(UnsafeBufferPointer(start: buffer, count: Int(n)))
        }
        return []
    }

    private func generateLocked(text: String, source: String, target: String) throws -> String {
        guard let ctx = context, let vocab = vocab, let batch = batch else {
            throw OfflineError.notReady
        }
        let prompt = buildPrompt(text: text, source: source, target: target)
        let promptTokens = tokenize(prompt, vocab: vocab)
        guard !promptTokens.isEmpty else {
            throw OfflineError.missingModels("Qwen 提示 token 为空")
        }
        llama_memory_clear(llama_get_memory(ctx), true)
        llama_batch_ext_clear(batch)
        for (i, token) in promptTokens.enumerated() {
            let idx = llama_batch_ext_add_token(batch, 0, token)
            if idx < 0 { throw OfflineError.missingModels("Qwen prompt batch 失败") }
            var pos = Int32(i)
            llama_batch_ext_set_pos(batch, idx, &pos)
            llama_batch_ext_set_output_logits(batch, idx, i == promptTokens.count - 1)
        }
        if llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch) != 0 {
            throw OfflineError.missingModels("Qwen prompt 推理失败")
        }
        let nVocab = Int(llama_vocab_n_tokens(vocab))
        let maxNew = max(48, min(384, text.count * 4 + 48))
        var generated: [llama_token] = []
        var nextPos = Int32(promptTokens.count)
        for _ in 0..<maxNew {
            guard let logits = llama_get_logits_ith(ctx, -1) else { break }
            var bestId: llama_token = 0
            var bestValue = -Float.greatestFiniteMagnitude
            for i in 0..<nVocab {
                let value = logits[i]
                if value > bestValue {
                    bestValue = value
                    bestId = llama_token(i)
                }
            }
            if llama_vocab_is_eog(vocab, bestId) { break }
            generated.append(bestId)
            llama_batch_ext_clear(batch)
            let idx = llama_batch_ext_add_token(batch, 0, bestId)
            if idx < 0 { break }
            var pos = nextPos
            llama_batch_ext_set_pos(batch, idx, &pos)
            llama_batch_ext_set_output_logits(batch, idx, true)
            if llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch) != 0 { break }
            nextPos += 1
        }
        var bytes: [UInt8] = []
        for token in generated {
            for c in tokenPiece(token, vocab: vocab) {
                bytes.append(UInt8(bitPattern: c))
            }
        }
        var output = String(decoding: bytes, as: UTF8.self)
        if let range = output.range(of: "<|im_end|>") {
            output = String(output[..<range.lowerBound])
        }
        if let range = output.range(of: "<|endoftext|>") {
            output = String(output[..<range.lowerBound])
        }
        output = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if output.hasPrefix("\"") && output.hasSuffix("\"") && output.count >= 2 {
            output = String(output.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if output.isEmpty {
            throw OfflineError.missingModels("Qwen 没有返回译文")
        }
        return output
    }

    func translate(text: String, source: String, target: String,
                   model wanted: OfflineTranslationModel,
                   completion: @escaping (Result<String, Error>) -> Void) {
        queue.async {
            do {
                try self.ensureLoaded(model: wanted)
                let result = try self.generateLocked(text: text, source: source, target: target)
                DispatchQueue.main.async { completion(.success(result)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }
}
