import Foundation

enum BackendError: LocalizedError {
    case notConfigured
    case badURL
    case http(Int, String)
    case timeout(String)
    case server(String)
    case empty
    case noSpeech

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "还没填 Key"
        case .badURL: return "后端地址写得不对"
        case .http(let code, let body):
            let detail = body.isEmpty ? "" : "：" + body.prefix(120).description
            return "服务器返回 \(code)\(detail)"
        case .timeout(let what): return "\(what)超时"
        case .server(let message): return "服务器说：\(message)"
        case .empty: return "服务器没返回内容"
        case .noSpeech: return "没听到声音，请重录"
        }
    }
}

struct Transcription {
    let text: String
    let language: String
    let probability: Double
}

/// 一次识别：连上 /v1/asr，发 auth，等 ready，发 start，发音频，发 stop，收 final
final class AsrSession {
    private var task: URLSessionWebSocketTask?
    private let queue = DispatchQueue(label: "yikoudai.asr")
    private var ready = false
    private var finished = false
    private var stopping = false
    private var outgoing: [Data] = []
    private var drainTimer: DispatchSourceTimer?
    private var guardTimer: DispatchSourceTimer?
    private var pingTimer: DispatchSourceTimer?
    private var onResult: ((Result<Transcription, Error>) -> Void)?
    // 后端 0.55 秒静音就切一段；这里把多段拼起来，等用户按键或我们自己的静音计时到点再交卷
    private var segments: [(text: String, language: String, probability: Double)] = []
    private var serverState = ""
    private var pendingFinish = false
    // 自动模式用：一条流连续收多段 final，不每句 stop/重连
    private var continuous = false
    // 本地 VAD 判到静音后，用同一条 WebSocket 走 stop→final→start
    private var flushing = false
    private var onReady: (() -> Void)?
    private var onSegment: ((Transcription) -> Void)?
    private var onFailure: ((Error) -> Void)?
    private var onWarning: ((String) -> Void)?
    /// 连接被关掉时的关闭码和原因（服务器主动关时能看到：1000 空闲、1011 心跳超时等）
    private(set) var lastCloseInfo = ""
    /// 一句一次会话的模式下，连接阶段已经连了几次（握手失败会自动再连）
    private var connectAttempts = 0
    /// 每开一条新连接加一：旧连接被取消后报的错不算数
    private var connectionGen = 0

    /// queue 上的操作都走这里，避免几条线程同时改状态
    private func onQueue(_ block: @escaping (AsrSession) -> Void) {
        queue.async { [weak self] in
            guard let self = self, !self.finished else { return }
            block(self)
        }
    }

    func start(done: @escaping (Result<Transcription, Error>) -> Void) {
        continuous = false
        onReady = nil
        onSegment = nil
        onFailure = nil
        onWarning = nil
        onResult = done
        connect()
    }

    /// 自动模式：连一次，之后每个 final 都通过 onSegment 交出来；
    /// 不自动 complete，也不每句 stop；只在停止/暂停时 cancel。
    func startContinuous(onReady: (() -> Void)? = nil,
                         onSegment: @escaping (Transcription) -> Void,
                         onFailure: @escaping (Error) -> Void,
                         onWarning: @escaping (String) -> Void) {
        continuous = true
        flushing = false
        onResult = nil
        self.onReady = onReady
        self.onSegment = onSegment
        self.onFailure = onFailure
        self.onWarning = onWarning
        connect()
    }

    private func connect() {
        queue.sync { self.connectLocked() }
    }

    private func connectLocked() {
        // 排队的重连可能在这句已经取消/交卷之后才轮到：那就别再开新连接
        guard !finished else { return }
        let settings = Settings.shared
        var base = settings.baseUrl
        if base.hasPrefix("https://") { base = "wss://" + String(base.dropFirst(8)) }
        else if base.hasPrefix("http://") { base = "ws://" + String(base.dropFirst(7)) }
        guard !settings.model.apiKey.isEmpty else {
            fail(BackendError.notConfigured)
            return
        }
        guard let url = URL(string: base + "/v1/asr") else {
            fail(BackendError.badURL)
            return
        }
        connectAttempts += 1
        connectionGen += 1
        do {
            let t = URLSession.shared.webSocketTask(with: url)
            task = t
            t.resume()
            sendRaw(.string(Self.json(["type": "auth", "key": settings.model.apiKey, "client": settings.model.clientName])))
            arm(10, "连接") { $0.fail(BackendError.timeout("连接")) }
            receiveLoop(gen: connectionGen)
        }
    }

    func sendAudio(_ packet: Data) {
        onQueue { s in
            // 正在切段（stop → final → start）时也照收：先攒着，等 start 发出去以后按顺序补发。
            // 以前是直接丢，后端出字慢的时候下一句的开头就被掐掉了
            s.outgoing.append(packet)
            // 最多攒 15 秒（100 毫秒一包，150 包），再多的丢掉最旧的，别让延迟越滚越大
            if s.outgoing.count > 150 { s.outgoing.removeFirst(s.outgoing.count - 150) }
        }
    }

    /// 说完了：把攒着的音频发完，再发 stop；已经切好段就直接交卷
    func finish() {
        onQueue { s in
            guard !s.stopping else { return }
            s.stopping = true
            s.drainTimer?.cancel()
            guard s.ready else {
                // 还在连接/等 ready：记下来，ready 以后补发
                s.pendingFinish = true
                return
            }
            s.flushAndStop()
        }
    }

    /// 本地 VAD 判到静音：把攒着的音频发完，发 stop；final 后同一条连接再 start
    func flushContinuous() {
        onQueue { s in
            guard s.continuous, s.ready, !s.finished, !s.stopping, !s.flushing else { return }
            s.flushing = true
            s.drainTimer?.cancel()
            while !s.outgoing.isEmpty { s.sendRaw(.data(s.outgoing.removeFirst())) }
            s.sendRaw(.string(#"{"type":"stop"}"#))
            // 后端没有录音时会回 turn_end；万一没等到，兜底自己恢复。
            // 0.9 秒：后端出字一般 0.5～1 秒，等太久会白白漏掉后面的半句话
            s.arm(0.9, "切段") { $0.finishFlush() }
        }
    }

    private func finishFlush() {
        guard flushing, !finished else { return }
        flushing = false
        guardTimer?.cancel()
        sendRaw(.string(#"{"type":"start"}"#))
        startDrain()
    }

    /// 这一段不要了（只是响了一声）：让后端把当前这段录音丢掉、不做识别，连接照常用
    func cancelContinuous() {
        onQueue { s in
            guard s.continuous, !s.finished else { return }
            s.sendRaw(.string(#"{"type":"cancel"}"#))
        }
    }

    /// 只有一个语气词（嗯/啊/哦…）的结果：多半是开头一声轻响被识别出来了，不当成内容
    static func isFillerOnly(_ text: String) -> Bool {
        let compact = text.replacingOccurrences(of: "[\\s\\p{P}\\p{S}]", with: "", options: .regularExpression)
        return compact.count == 1 && "嗯啊哦呃唉呀哈噢唔哎嘿".contains(compact)
    }

    private func flushAndStop() {
        drainTimer?.cancel()
        while !outgoing.isEmpty { sendRaw(.data(outgoing.removeFirst())) }
        sendRaw(.string(#"{"type":"stop"}"#))
        // 后端：还有录音就回 final，什么都没有就回 turn_end。等它回话为准，最多 6 秒
        // （一句都没收到过就等 20 秒）。不能看“服务器当前状态”提前交卷——那个状态比音频慢半拍，
        // 网络一抖就会把还在路上的半句话丢掉，只剩开头的一声“嗯。”
        let wait: Double = segments.isEmpty ? 20 : 6
        arm(wait, "识别") { $0.complete() }
    }

    /// 取消：不再回调结果，免得 Engine 把取消当成失败
    func cancel() {
        queue.sync {
            guard !finished else { return }
            finished = true
            flushing = false
            stopTimers()
            onResult = nil
            onReady = nil
            onSegment = nil
            onFailure = nil
            onWarning = nil
            sendRaw(.string(#"{"type":"cancel"}"#))
            close()
        }
    }

    // MARK: - 内部

    private func receiveLoop(gen: Int) {
        task?.receive { [weak self] result in
            guard let self = self else { return }
            self.queue.async {
                guard !self.finished, gen == self.connectionGen else { return }
                switch result {
                case .failure(let error):
                    self.fail(error)
                case .success(let message):
                    switch message {
                    case .string(let text):
                        self.handle(text)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) { self.handle(text) }
                    @unknown default:
                        break
                    }
                    if !self.finished, gen == self.connectionGen { self.receiveLoop(gen: gen) }
                }
            }
        }
    }

    private func handle(_ text: String) {
        guard let data = text.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = obj["type"] as? String else { return }
        switch type {
        case "ready":
            guard !ready, !finished else { return }
            ready = true
            guardTimer?.cancel()
            sendRaw(.string(#"{"type":"start"}"#))
            startDrain()
            if continuous {
                startPing()
                onReady?()
            }
            if pendingFinish { flushAndStop() }
        case "status":
            serverState = obj["state"] as? String ?? ""
        case "final":
            let display = obj["displayText"] as? String ?? ""
            let plain = obj["text"] as? String ?? ""
            let text = (display.isEmpty ? plain : display).trimmingCharacters(in: .whitespacesAndNewlines)
            let language = obj["language"] as? String ?? ""
            let probability = (obj["languageProbability"] as? NSNumber)?.doubleValue ?? 0
            if continuous {
                if !text.isEmpty {
                    onSegment?(Transcription(text: text, language: language, probability: probability))
                }
                if flushing { finishFlush() }
                return
            }
            // 还没按结束就先收到一个语气词（嗯/啊…）：多半是开头一声轻响，不算内容；
            // 按结束以后收到的一律算最后一段
            if !text.isEmpty, stopping || !Self.isFillerOnly(text) {
                segments.append((text: text, language: language, probability: probability))
            }
            // 用户已经按结束了：这就是最后一段，交卷
            if stopping { complete() }
        case "warning":
            if continuous {
                onWarning?(obj["message"] as? String ?? "识别服务警告")
            }
        case "turn_end":
            if continuous {
                // 后端没有录音可切时只回 turn_end，也要把同一条流重新 start
                if flushing { finishFlush() }
            } else if stopping {
                // 手动模式：后端明确说这轮没内容，别等 20 秒超时
                if segments.isEmpty {
                    fail(BackendError.noSpeech)
                } else {
                    complete()
                }
            }
        case "error":
            let message = obj["message"] as? String ?? "识别出错"
            fail(BackendError.server(message))
        default:
            break
        }
    }

    /// 每 20 毫秒发一次。攒得多就一次发 5 包追上去，平时一包一包地发
    private func startDrain() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.02, repeating: 0.02, leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in
            guard let self = self, self.ready, !self.finished, !self.stopping else { return }
            let burst = self.outgoing.count > 25 ? 5 : 1
            for _ in 0..<burst {
                guard !self.outgoing.isEmpty else { break }
                self.sendRaw(.data(self.outgoing.removeFirst()))
            }
        }
        timer.resume()
        drainTimer = timer
    }

    private func arm(_ seconds: Double, _ label: String, _ fire: @escaping (AsrSession) -> Void) {
        guardTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + seconds)
        timer.setEventHandler { [weak self] in
            guard let self = self, !self.finished else { return }
            fire(self)
        }
        timer.resume()
        guardTimer = timer
    }

    /// 自动模式每 25 秒发一次 WebSocket ping：保活反代/网关空闲超时，连接被掐也能第一时间发现重连
    private func startPing() {
        pingTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 25, repeating: 25, leeway: .seconds(1))
        timer.setEventHandler { [weak self] in
            guard let self = self, !self.finished else { return }
            let gen = self.connectionGen
            self.task?.sendPing { [weak self] error in
                guard let self = self, let error = error else { return }
                self.queue.async {
                    guard gen == self.connectionGen else { return }
                    self.fail(error)
                }
            }
        }
        timer.resume()
        pingTimer = timer
    }

    private func sendRaw(_ message: URLSessionWebSocketTask.Message) {
        let gen = connectionGen
        task?.send(message) { [weak self] error in
            guard let self = self, let error = error else { return }
            self.queue.async {
                // 旧连接被取消时报的错不算数
                guard gen == self.connectionGen else { return }
                self.fail(error)
            }
        }
    }

    /// 把攒下来的多段拼成一句交出去
    private func complete() {
        guard !finished else { return }
        guard !segments.isEmpty else {
            fail(BackendError.timeout("识别"))
            return
        }
        finished = true
        stopTimers()
        close()
        var text = ""
        var language = ""
        var probability: Double = 0
        for segment in segments {
            if !text.isEmpty {
                // 中文直接接上；英语、马来语之间补一个空格
                text += segment.language.lowercased() == "zh" ? "" : " "
            }
            text += segment.text
            if !segment.language.isEmpty { language = segment.language }
            probability = max(probability, segment.probability)
        }
        let result = Transcription(text: text, language: language, probability: probability)
        let callback = onResult
        onResult = nil
        callback?(.success(result))
    }

    /// 网络抖一下的错误：握手失败、连接被丢、连不上、超时、socket 被系统关掉。隔一下重试通常就好了
    static func isNetworkGlitch(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .secureConnectionFailed, .networkConnectionLost, .cannotConnectToHost, .timedOut,
                 .notConnectedToInternet, .dnsLookupFailed, .cannotFindHost:
                return true
            default:
                return false
            }
        }
        let ns = error as NSError
        // POSIX：57 socket 没连上、54 连接被重置、32 管道断、60/61 超时、64 主机不可达、65 没路由、101–104 网络断了/拒绝/复位
        if ns.domain == NSPOSIXErrorDomain {
            switch ns.code {
            case 32, 54, 57, 60, 61, 64, 65, 101, 102, 103, 104: return true
            default: return false
            }
        }
        return false
    }

    private func fail(_ error: Error) {
        guard !finished else { return }
        // 一句一次会话（手动模式）还没连上就断了（走代理时握手经常失败一下）：隔 0.3/0.6 秒再连，最多 3 次，不报失败
        if !continuous, !ready, connectAttempts < 3, Self.isNetworkGlitch(error) {
            stopTimers()
            close()
            let delay = Double(connectAttempts) * 0.3
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.connectLocked() }
            return
        }
        finished = true
        flushing = false
        stopTimers()
        // 关之前先把关闭码记下来：是服务器主动关（1000 空闲 / 1011 心跳超时…）还是网络直接断，日志里要看得出
        if let task = task {
            let reason = task.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            lastCloseInfo = "关闭码 \(task.closeCode.rawValue)" + (reason.isEmpty ? "" : "（\(reason)）")
        } else {
            lastCloseInfo = "连接直接断开（没有关闭帧）"
        }
        close()
        if continuous {
            continuous = false
            let callback = onFailure
            onFailure = nil
            onReady = nil
            onSegment = nil
            onWarning = nil
            onResult = nil
            callback?(error)
        } else {
            let callback = onResult
            onResult = nil
            callback?(.failure(error))
        }
    }

    private func stopTimers() {
        drainTimer?.cancel()
        guardTimer?.cancel()
        pingTimer?.cancel()
        drainTimer = nil
        guardTimer = nil
        pingTimer = nil
    }

    private func close() {
        // 关掉连接。之后接收那边会收到一个“已取消”的错，因为 finished 已经是 true，不会再往外报
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
    }

    private static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}

/// 翻译、朗读、健康检查这几个普通接口
final class Backend {
    static let shared = Backend()

    /// 一段合成好的声音，以及后端花了多少秒
    struct Speech {
        let data: Data
        let seconds: Double
    }

    private func authorizedRequest(_ path: String, method: String, body: [String: Any]?, timeout: TimeInterval) -> URLRequest? {
        let settings = Settings.shared
        guard !settings.model.apiKey.isEmpty, let url = URL(string: settings.baseUrl + path) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue(settings.model.apiKey, forHTTPHeaderField: "X-API-Key")
        request.setValue(settings.model.clientName, forHTTPHeaderField: "X-Client-Name")
        if let body = body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    private func send(_ request: URLRequest?, done: @escaping (Result<Data, Error>) -> Void) {
        guard let request = request else {
            done(.failure(BackendError.notConfigured))
            return
        }
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error { done(.failure(error)); return }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard let data = data else { done(.failure(BackendError.empty)); return }
            guard (200..<300).contains(code) else {
                done(.failure(BackendError.http(code, String(data: data, encoding: .utf8) ?? "")))
                return
            }
            done(.success(data))
        }.resume()
    }

    /// 返回各目标语言的译文，例如 ["en": "...", "ms": "..."]
    func translate(text: String, source: String, targets: [String], terms: Bool,
                   done: @escaping (Result<[String: String], Error>) -> Void) {
        let body: [String: Any] = [
            "text": text,
            "source": source,
            "segmentId": String(Int(Date().timeIntervalSince1970 * 1000)),
            "terms": terms,
            "targets": targets,
        ]
        send(authorizedRequest("/v1/translate", method: "POST", body: body, timeout: 20)) { result in
            switch result {
            case .failure(let error):
                done(.failure(error))
            case .success(let data):
                guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let translations = obj["translations"] as? [String: String] else {
                    done(.failure(BackendError.server("翻译返回的格式不对")))
                    return
                }
                done(.success(translations))
            }
        }
    }

    /// 向后端要一段声音。后端第一次合成某种语言可能要现场准备，所以默认等得久一点
    func tts(text: String, lang: String, voice: String, rate: Int, terms: Bool,
             timeout: TimeInterval = 90,
             done: @escaping (Result<Speech, Error>) -> Void) {
        let body: [String: Any] = [
            "lang": lang,
            "text": text,
            "voice": voice,
            "rate": rate,
            "segmentId": String(Int(Date().timeIntervalSince1970 * 1000)),
            "chunkIndex": 0,
            "chunkCount": 1,
            "terms": terms,
            // 向后台要 MP3：体积约为 WAV 的 1/7，公网下载快得多、不容易断。
            // 老后台不认识这个字段，会照旧回 WAV，AVAudioPlayer 两种都能播。
            "format": "mp3",
            // 外放增强交给后台做：MP3 没法在手机里按采样点放大（Loudness 只认 PCM WAV）。
            // 后台如果回了 WAV，手机这边的 Loudness 仍会按原规则放大，不会两边重复生效。
            "normalize": Settings.shared.model.loudBoost,
        ]
        let started = Date()
        guard let baseRequest = authorizedRequest("/v1/tts", method: "POST", body: body, timeout: timeout) else {
            done(.failure(BackendError.notConfigured))
            return
        }
        // 第一回走复用连接：省掉每次新建加密连接的 0.1–0.8 秒，也少一次握手失败的机会。
        // 老问题是“走代理时复用连接偶尔卡住不动”，所以派一个看门狗：10 秒还没回来，就改用一条全新的连接再要一次
        ttsAttempt(baseRequest, timeout: timeout, fresh: false) { [weak self] outcome in
            guard let self = self else { return }
            switch outcome {
            case .ok(let data):
                done(.success(Speech(data: data, seconds: Date().timeIntervalSince(started))))
            case .failed(let error):
                done(.failure(error))
            case .stalled:
                var freshRequest = baseRequest
                freshRequest.setValue("close", forHTTPHeaderField: "Connection")
                self.ttsAttempt(freshRequest, timeout: timeout, fresh: true) { outcome2 in
                    switch outcome2 {
                    case .ok(let data):
                        done(.success(Speech(data: data, seconds: Date().timeIntervalSince(started))))
                    case .failed(let error):
                        done(.failure(error))
                    case .stalled:
                        done(.failure(BackendError.timeout("合成")))
                    }
                }
            }
        }
    }

    /// 一次合成请求的结果：成功、失败，或者“复用的那条连接 10 秒都不动”
    private enum TtsOutcome {
        case ok(Data)
        case stalled
        case failed(Error)
    }

    private func ttsAttempt(_ request: URLRequest, timeout: TimeInterval, fresh: Bool,
                            completion: @escaping (TtsOutcome) -> Void) {
        // 看门狗和请求本身都会回报，只认第一个
        let lock = NSLock()
        var reported = false
        func report(_ outcome: TtsOutcome) {
            lock.lock()
            let first = !reported
            reported = true
            lock.unlock()
            if first { completion(outcome) }
        }
        let task: URLSessionDataTask
        if fresh {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = timeout
            config.timeoutIntervalForResource = timeout + 5
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            let session = URLSession(configuration: config)
            task = session.dataTask(with: request) { data, response, error in
                session.finishTasksAndInvalidate()
                report(Self.decodeTTS(data: data, response: response, error: error))
            }
        } else {
            task = URLSession.shared.dataTask(with: request) { data, response, error in
                report(Self.decodeTTS(data: data, response: response, error: error))
            }
        }
        task.resume()
        if !fresh {
            DispatchQueue.global().asyncAfter(deadline: .now() + 10.0) {
                task.cancel()
                report(.stalled)
            }
        }
    }

    private static func decodeTTS(data: Data?, response: URLResponse?, error: Error?) -> TtsOutcome {
        if let error = error { return .failed(error) }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard let data = data else { return .failed(BackendError.empty) }
        guard (200..<300).contains(code) else {
            return .failed(BackendError.http(code, String(data: data, encoding: .utf8) ?? ""))
        }
        return .ok(data)
    }

    /// 预热：翻译模型和合成引擎第一次干活要现场准备（合成首句约 10 秒）。
    /// 趁人还没开口各发一个极小的请求，结果不要，第一句真用时就不用等冷启动
    func warmUp(target: String, voice: String, rate: Int) {
        translate(text: "你好", source: "zh", targets: [target], terms: false) { _ in }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self = self else { return }
            self.tts(text: ".", lang: target, voice: voice, rate: rate, terms: false, timeout: 30) { _ in }
        }
    }

    /// 后端有哪些日志能读（只读）
    func logsList(done: @escaping (Result<[String], Error>) -> Void) {
        send(authorizedRequest("/v1/logs/list", method: "GET", body: nil, timeout: 15)) { result in
            switch result {
            case .failure(let error):
                done(.failure(error))
            case .success(let data):
                guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let files = obj["files"] as? [[String: Any]] else {
                    done(.failure(BackendError.server("日志列表格式不对")))
                    return
                }
                let lines: [String] = files.map { item in
                    let name = item["name"] as? String ?? "?"
                    let label = item["label"] as? String ?? ""
                    let size = item["size"] as? Double ?? 0
                    return label + "  " + name + "  " + String(Int(size / 1024)) + " KB"
                }
                done(.success(lines))
            }
        }
    }

    /// 读后端日志的尾部（只读，任何有效 Key 都能读）
    func logsTail(name: String, lines: Int = 200, done: @escaping (Result<String, Error>) -> Void) {
        let escaped = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
        let path = "/v1/logs/tail?name=" + escaped + "&lines=" + String(lines)
        send(authorizedRequest(path, method: "GET", body: nil, timeout: 20)) { result in
            switch result {
            case .failure(let error):
                done(.failure(error))
            case .success(let data):
                guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let text = obj["text"] as? String else {
                    done(.failure(BackendError.server("日志返回的格式不对")))
                    return
                }
                done(.success(text))
            }
        }
    }

    /// 设置页的“保存并测试”：能通就返回服务器回的内容
    func health(done: @escaping (Result<String, Error>) -> Void) {
        send(authorizedRequest("/v1/health", method: "GET", body: nil, timeout: 10)) { result in
            switch result {
            case .failure(let error):
                done(.failure(error))
            case .success(let data):
                done(.success(String(data: data, encoding: .utf8) ?? ""))
            }
        }
    }

    /// 后端现在支持哪些音色（/v1/config 里的 voices）
    func config(done: @escaping (Result<[String: [String]], Error>) -> Void) {
        send(authorizedRequest("/v1/config", method: "GET", body: nil, timeout: 15)) { result in
            switch result {
            case .failure(let error):
                done(.failure(error))
            case .success(let data):
                guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let voices = obj["voices"] as? [String: [String]] else {
                    done(.failure(BackendError.server("音色列表格式不对")))
                    return
                }
                done(.success(voices))
            }
        }
    }

    /// 术语库全量读取（terms / context / settings，带 can_edit）
    func knowledge(done: @escaping (Result<[String: Any], Error>) -> Void) {
        send(authorizedRequest("/v1/knowledge", method: "GET", body: nil, timeout: 20)) { result in
            switch result {
            case .failure(let error):
                done(.failure(error))
            case .success(let data):
                guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    done(.failure(BackendError.server("术语库格式不对")))
                    return
                }
                done(.success(obj))
            }
        }
    }

    /// 整类保存（terms / context / hotwords），后端按分类清洗字段
    func knowledgeSave(category: String, items: Any,
                       done: @escaping (Result<String, Error>) -> Void) {
        let body: [String: Any] = ["category": category, "items": items]
        send(authorizedRequest("/v1/knowledge/save", method: "POST", body: body, timeout: 30)) { result in
            switch result {
            case .failure(let error):
                done(.failure(error))
            case .success(let data):
                if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                   obj["ok"] as? Bool == true {
                    done(.success("已保存"))
                } else {
                    done(.failure(BackendError.server("保存失败")))
                }
            }
        }
    }

    /// 关于页只读显示：后端版本 + 当前翻译模型
    func serverInfo(done: @escaping (String) -> Void) {        send(authorizedRequest("/v1/version", method: "GET", body: nil, timeout: 10)) { [weak self] result in
            var version = ""
            if case .success(let data) = result,
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let value = obj["version"] as? String {
                version = value
            }
            guard let self = self else { return }
            self.send(self.authorizedRequest("/v1/translate/models", method: "GET", body: nil, timeout: 15)) { result in
                var model = ""
                if case .success(let data) = result,
                   let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                   let current = obj["current"] as? String,
                   let items = obj["items"] as? [[String: Any]] {
                    model = items.first(where: { ($0["key"] as? String) == current })?["label"] as? String ?? current
                }
                var parts: [String] = []
                if !version.isEmpty { parts.append("后端 \(version)") }
                if !model.isEmpty { parts.append("翻译模型 \(model)") }
                done(parts.isEmpty ? "后端信息暂不可用" : parts.joined(separator: " · "))
            }
        }
    }
}
