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
    // 手动收尾：先把队列里的音频按节奏送完，再留一点时间发 stop；不能把积压和 stop 一把冲给后端
    private var stopSent = false
    private var stopScheduled = false
    private var stopDrainTick = 0
    private var stopSlowDrain = false
    // 自动模式用：一条流连续收多段 final，不每句 stop/重连
    private var continuous = false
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
            // 最多攒 30 秒（100 毫秒一包，300 包），再多的丢掉最旧的。
            // 锁屏/后台第一次建 ASR 连接偶尔要好几秒，15 秒上限会把长句开头挤掉；后端单会话上限也是 30 秒。
            if s.outgoing.count > 300 { s.outgoing.removeFirst(s.outgoing.count - 300) }
        }
    }

    /// 手动模式在开头/结尾补一段纯静音（电脑版同款，每包最多 100 毫秒）
    func sendSilence(seconds: Double) {
        for packet in Capture.silencePackets(seconds: seconds) {
            sendAudio(packet)
        }
    }

    /// 说完了：不把积压音频和 stop 一把甩给后端，交给 drain 定时器按节奏排空后再发 stop
    func finish() {
        onQueue { s in
            guard !s.stopping else { return }
            s.stopping = true
            guard s.ready else {
                // 还在连接/等 ready：记下来，ready 以后按节奏补发再 stop
                s.pendingFinish = true
                return
            }
            s.beginStopAfterDrain()
        }
    }

    /// 进入收尾排空：drainTimer 已经在跑（ready 时启动），这里只设置节奏和标志。
    /// 正常情况下尾部只有十来个 100ms 静音包，按原来的 20ms/包发完再等 150ms 发 stop；
    /// 后台建连慢时可能积压几十个包，改成 40ms/包，避免后端 audio_queue（约 4 秒）溢出丢音频。
    private func beginStopAfterDrain() {
        guard !stopSent else { return }
        stopDrainTick = 0
        stopScheduled = false
        stopSlowDrain = outgoing.count > 25
        if outgoing.isEmpty { scheduleStopAfterSettle() }
    }

    private func drainWhileStopping() {
        guard !stopSent else { return }
        if !outgoing.isEmpty {
            // 如果点击结束后又晚到了包，先取消之前的 settle 计划，继续排空
            stopScheduled = false
            stopDrainTick += 1
            let intervalTicks = stopSlowDrain ? 2 : 1
            if stopDrainTick % intervalTicks == 0 {
                sendRaw(.data(outgoing.removeFirst()))
            }
            return
        }
        scheduleStopAfterSettle()
    }

    private func scheduleStopAfterSettle() {
        guard !stopSent, !stopScheduled else { return }
        stopScheduled = true
        let settleMs = max(0, min(1000, Settings.shared.model.remoteStopSettleMs))
        queue.asyncAfter(deadline: .now() + Double(settleMs) / 1000.0) { [weak self] in
            guard let self = self, !self.finished, self.stopping, !self.stopSent else { return }
            guard self.outgoing.isEmpty else {
                self.stopScheduled = false
                return
            }
            self.sendStop()
        }
    }

    private func sendStop() {
        guard !stopSent, !finished else { return }
        stopSent = true
        stopScheduled = false
        drainTimer?.cancel()
        // 理论上 outgoing 已空；若还有零头也一并按顺序送完再 stop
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
            if continuous {
                sendRaw(.string(#"{"type":"start"}"#))
            } else {
                // 手动模式一句一次会话：默认静音 1.2 秒算这一段说完（可在 设置 → 识别微调 里改）；
                // 长句被切多段时由收尾握手（每段 final 后再发 stop、turn_end 结束）把多段收齐
                let psMs = max(300, min(5000, Settings.shared.model.remotePostSpeechSilenceMs))
                sendRaw(.string(Self.json(["type": "start",
                                           "postSpeechSilenceDuration": Double(psMs) / 1000.0])))
            }
            startDrain()
            if continuous {
                startPing()
                onReady?()
            }
            if pendingFinish {
                pendingFinish = false
                beginStopAfterDrain()
            }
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
                return
            }
            if !text.isEmpty {
                segments.append((text: text, language: language, probability: probability))
            }
            if stopping {
                // 一轮里后端可能切出多段（停顿、超过 20 秒被强制切段，或收尾时还有排队中的录音）：
                // 已经发过第一记 stop 时，每收到一段再补一记 stop；后端确认没有待转录内容时会回
                // turn_end，那时才算真正结束。如果还在排空积压音频（stop 尚未发出），不能提前发 stop。
                if stopSent {
                    sendRaw(.string(#"{"type":"stop"}"#))
                    arm(6.0, "识别") { $0.complete() }
                }
            }
        case "warning":
            if continuous {
                onWarning?(obj["message"] as? String ?? "识别服务警告")
            }
        case "turn_end":
            if continuous {
                break
            } else if stopping {
                // 手动模式：后端明确说这轮没内容，别等 20 秒超时
                if segments.isEmpty {
                    fail(BackendError.noSpeech)
                } else {
                    complete()
                }
            }
        case "error":
            let where_ = obj["where"] as? String ?? ""
            let code = obj["code"] as? String ?? ""
            let message = obj["message"] as? String ?? "识别出错"
            if code == "empty_final" || (where_ == "final" && message.contains("returned no text")) {
                // 录音器自己收尾但没识别出文字：只是“这段没内容”的通知，连接没断。
                // 以前把所有 error 都当连接失败，会主动断开重连，白白丢话
                if continuous { onWarning?("这一段没有识别出文字") }
                return
            }
            fail(BackendError.server(message))
        default:
            break
        }
    }

    /// 每 20 毫秒发一次。说话中攒得多就一次发 5 包追上去；收尾（stopping）时改为按节奏排空
    private func startDrain() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.02, repeating: 0.02, leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in
            guard let self = self, self.ready, !self.finished else { return }
            if self.stopping {
                self.drainWhileStopping()
                return
            }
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

    /// 自动模式每 25 秒发一次 WebSocket ping + 一条文本 ping：
    /// 协议 ping 保活反代/网关并第一时间发现断线；文本 ping 让 API 桥的“90 秒没客户端消息就关流”不会误关待命中的预热连接
    private func startPing() {
        pingTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 25, repeating: 25, leeway: .seconds(1))
        timer.setEventHandler { [weak self] in
            guard let self = self, !self.finished else { return }
            self.sendRaw(.string(#"{"type":"ping"}"#))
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

    /// 快速返回的网络抖动（握手失败、连接被丢等）；超时不在此列——超时了再反复重试会拖很久
    static func isQuickNetworkGlitch(_ error: Error) -> Bool {
        if let urlError = error as? URLError, urlError.code == .timedOut { return false }
        return isNetworkGlitch(error)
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

    private func send(_ request: URLRequest?, fresh: Bool = false, done: @escaping (Result<Data, Error>) -> Void) {
        guard let request = request else {
            done(.failure(BackendError.notConfigured))
            return
        }
        let handle: (Data?, URLResponse?, Error?) -> Void = { data, response, error in
            if let error = error { done(.failure(error)); return }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard let data = data else { done(.failure(BackendError.empty)); return }
            guard (200..<300).contains(code) else {
                done(.failure(BackendError.http(code, String(data: data, encoding: .utf8) ?? "")))
                return
            }
            done(.success(data))
        }
        if fresh {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 20
            config.timeoutIntervalForResource = 25
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            let session = URLSession(configuration: config)
            session.dataTask(with: request) { data, response, error in
                session.finishTasksAndInvalidate()
                handle(data, response, error)
            }.resume()
        } else {
            URLSession.shared.dataTask(with: request) { data, response, error in
                handle(data, response, error)
            }.resume()
        }
    }

    /// 返回各目标语言的译文，例如 ["en": "...", "ms": "..."]
    func translate(text: String, source: String, targets: [String], terms: Bool,
                   done: @escaping (Result<[String: String], Error>) -> Void) {
        translate(text: text, source: source, targets: targets, terms: terms, fresh: false, done: done)
    }

    private func translate(text: String, source: String, targets: [String], terms: Bool, fresh: Bool,
                           done: @escaping (Result<[String: String], Error>) -> Void) {
        let body: [String: Any] = [
            "text": text,
            "source": source,
            "segmentId": String(Int(Date().timeIntervalSince1970 * 1000)),
            "terms": terms,
            "targets": targets,
        ]
        var request = authorizedRequest("/v1/translate", method: "POST", body: body, timeout: 20)
        if fresh { request?.setValue("close", forHTTPHeaderField: "Connection") }
        send(request, fresh: fresh) { [weak self] result in
            if case .failure(let error) = result, !fresh, AsrSession.isQuickNetworkGlitch(error) {
                DispatchQueue.main.async { Engine.shared.note("翻译请求网络断了，换新连接重试") }
                self?.translate(text: text, source: source, targets: targets, terms: terms, fresh: true, done: done)
                return
            }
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
        // 老问题是“走代理时复用连接偶尔卡住不动/SSL 断掉”，所以派一个 6 秒看门狗，
        // 卡住或网络错就改用一条全新的连接（Connection: close）再要一次
        let retryFresh: (String) -> Void = { [weak self] reason in
            guard let self = self else { return }
            DispatchQueue.main.async { Engine.shared.note(reason) }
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
        ttsAttempt(baseRequest, timeout: timeout, fresh: false) { outcome in
            switch outcome {
            case .ok(let data):
                done(.success(Speech(data: data, seconds: Date().timeIntervalSince(started))))
            case .failed(let error):
                if AsrSession.isQuickNetworkGlitch(error) {
                    retryFresh("合成请求网络断了（\(error.localizedDescription)），换新连接重试")
                } else {
                    done(.failure(error))
                }
            case .stalled:
                retryFresh("合成连接卡住了，换新连接重试")
            }
        }
    }

    /// 一次合成请求的结果：成功、失败，或者“复用的那条连接 6 秒都不动”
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
            DispatchQueue.global().asyncAfter(deadline: .now() + 6.0) {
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

    // MARK: - 合并接口 /v1/speak（一次公网往返：先回译文，紧接着回音频）

    /// 合并接口第 1 行/整包里的译文
    struct SpeakTranslation {
        let source: String
        let translations: [String: String]
    }

    /// 合并接口的最终结果；老后端/异常时调用方据此回退到 /v1/translate + /v1/tts，不丢内容
    enum SpeakOutcome {
        case unsupported                      // 后端没有 /v1/speak（≤1.5.8）或响应不是预期格式 → 走老两步
        case completed                        // 译文 + 音频都拿到了
        case noAudio                          // 译文拿到了，但音频缺失/流断了/解码失败 → 用译文补 /v1/tts
        case failedBeforeTranslation(Error)   // 还没拿到译文就失败
    }

    /// 翻译 + 朗读合并请求：`stream:true` 时后端按 NDJSON 分两行回——第 1 行译文、第 2 行音频（base64）。
    /// 第 1 行一到就回调 onTranslations（可先上屏），第 2 行到了解码后回调 onAudio；
    /// 最后用 done 告知完整结果，老后端/断流/无音频时由调用方回退老流程。
    func speak(text: String, source: String, targets: [String], spoken: [String],
               voices: [String: String], rates: [String: Int], terms: Bool, ttsTerms: Bool,
               normalize: Bool, timeout: TimeInterval = 25,
               onTranslations: @escaping (SpeakTranslation) -> Void,
               onAudio: @escaping (String, Data) -> Void,
               done: @escaping (SpeakOutcome) -> Void) {
        let body: [String: Any] = [
            "text": text,
            "source": source,
            "segmentId": String(Int(Date().timeIntervalSince1970 * 1000)),
            "terms": terms,
            "targets": targets,
            "spoken": spoken,
            "voices": voices,
            "rates": rates,
            "format": "mp3",
            "normalize": normalize,
            "ttsTerms": ttsTerms,
            "stream": true,
        ]
        guard var request = authorizedRequest("/v1/speak", method: "POST", body: body, timeout: timeout) else {
            DispatchQueue.main.async { done(.failedBeforeTranslation(BackendError.notConfigured)) }
            return
        }
        // 不压缩：NDJSON 要两行分别到达（译文先上屏），压缩/攒包会把两行攒到一起
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        beginSpeak(request: request, spoken: spoken, fresh: false, retried: false,
                   onTranslations: onTranslations, onAudio: onAudio, done: done)
    }

    /// 启动一次 /v1/speak 尝试：第一次走复用连接（SpeakStreamer.shared）；
    /// 等译文超时或连接类错误时，用 ephemeral 新连接 + Connection: close 重试一次。
    private func beginSpeak(request: URLRequest, spoken: [String], fresh: Bool, retried: Bool,
                            onTranslations: @escaping (SpeakTranslation) -> Void,
                            onAudio: @escaping (String, Data) -> Void,
                            done: @escaping (SpeakOutcome) -> Void) {
        var req = request
        if fresh { req.setValue("close", forHTTPHeaderField: "Connection") }
        let attempt = SpeakAttempt(request: req, spoken: spoken, fresh: fresh,
                                   onTranslations: onTranslations, onAudio: onAudio) { [weak self] result in
            switch result {
            case .final(let outcome):
                done(outcome)
            case .retryFresh(let error):
                guard let self = self else {
                    done(.failedBeforeTranslation(error))
                    return
                }
                if retried {
                    done(.failedBeforeTranslation(error))
                } else {
                    DispatchQueue.main.async { Engine.shared.note("合并接口卡住或断线，换新连接重试") }
                    self.beginSpeak(request: request, spoken: spoken, fresh: true, retried: true,
                                    onTranslations: onTranslations, onAudio: onAudio, done: done)
                }
            }
        }
        if fresh {
            attempt.startFresh()
        } else {
            SpeakStreamer.shared.start(req, attempt: attempt)
        }
    }

    /// 预热：翻译模型和合成引擎第一次干活要现场准备（合成首句约 10 秒）。
    /// 趁人还没开口各发一个极小的请求，结果不要，第一句真用时就不用等冷启动
    func warmUp(target: String, voice: String, rate: Int) {
        translate(text: "你好", source: "zh", targets: [target], terms: false) { _ in }
        // 1.5.11 起纯标点走静音捷径、不会加载音色；预热必须用真实短句
        let warmText: String
        switch target {
        case "zh": warmText = "你好。"
        case "ms": warmText = "Halo."
        default: warmText = "Hello."
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self = self else { return }
            self.tts(text: warmText, lang: target, voice: voice, rate: rate, terms: false, timeout: 30) { _ in }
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

// MARK: - /v1/speak 流式读取（可取消、空闲超时、换新连接重试）

private enum SpeakAttemptResult {
    case final(Backend.SpeakOutcome)
    case retryFresh(Error)
}

/// 长期存在的 /v1/speak 会话：复用健康连接；每条 task 路由到对应的 SpeakAttempt。
private final class SpeakStreamer: NSObject, URLSessionDataDelegate {
    static let shared = SpeakStreamer()
    private var session: URLSession!
    private let lock = NSLock()
    private var attempts: [Int: SpeakAttempt] = [:]

    override init() {
        super.init()
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 120
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func start(_ request: URLRequest, attempt: SpeakAttempt) {
        let task = session.dataTask(with: request)
        lock.lock()
        attempts[task.taskIdentifier] = attempt
        lock.unlock()
        attempt.begin(task: task)
        task.resume()
    }

    private func attempt(for task: URLSessionTask) -> SpeakAttempt? {
        lock.lock()
        defer { lock.unlock() }
        return attempts[task.taskIdentifier]
    }

    private func remove(_ task: URLSessionTask) {
        lock.lock()
        attempts.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let a = attempt(for: dataTask) {
            a.handleResponse(response, completionHandler: completionHandler)
        } else {
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        attempt(for: dataTask)?.handleData(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let a = attempt(for: task)
        remove(task)
        a?.handleComplete(error: error)
    }
}

/// 单次 /v1/speak 尝试：每收到一块数据就重置 8 秒空闲计时；
/// 第一次尝试超时/断线可要求上层换 ephemeral 新连接重试一次，第二次后给最终结果。
private final class SpeakAttempt: NSObject, URLSessionDataDelegate {
    private enum Phase {
        case waitingTranslation
        case waitingAudio
        case waitingWholeBody
    }

    private let request: URLRequest
    private let spoken: [String]
    private let fresh: Bool
    private let onTranslations: (Backend.SpeakTranslation) -> Void
    private let onAudio: (String, Data) -> Void
    private var onResult: ((SpeakAttemptResult) -> Void)?
    private let queue = DispatchQueue(label: "yikoudai.speak.attempt")
    private var task: URLSessionDataTask?
    private var ownSession: URLSession?
    private var idleWork: DispatchWorkItem?
    private var phase: Phase = .waitingTranslation
    private var lineBuffer = Data()
    private var rawBody = Data()
    private var statusCode = 0
    private var isNDJSON = false
    private var gotTranslations = false
    private var gotAudio = false
    private var finished = false

    init(request: URLRequest, spoken: [String], fresh: Bool,
         onTranslations: @escaping (Backend.SpeakTranslation) -> Void,
         onAudio: @escaping (String, Data) -> Void,
         onResult: @escaping (SpeakAttemptResult) -> Void) {
        self.request = request
        self.spoken = spoken
        self.fresh = fresh
        self.onTranslations = onTranslations
        self.onAudio = onAudio
        self.onResult = onResult
    }

    func begin(task: URLSessionDataTask) {
        queue.async { [weak self] in
            guard let self = self, !self.finished else { return }
            self.task = task
            self.armIdle()
        }
    }

    func startFresh() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 35
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        let task = session.dataTask(with: request)
        queue.async {
            guard !self.finished else { return }
            self.ownSession = session
            self.task = task
            self.armIdle()
        }
        task.resume()
    }

    // 复用会话（SpeakStreamer）把回调转发到这里；必须强持有 self 到队列块执行，
    // 否则 didComplete 把 attempts 字典里唯一的强引用移除后，弱引用会变 nil、收尾逻辑被丢掉
    func handleResponse(_ response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        queue.async {
            self.processResponse(response, completionHandler: completionHandler)
        }
    }

    func handleData(_ data: Data) {
        queue.async {
            self.processData(data)
        }
    }

    func handleComplete(error: Error?) {
        queue.async {
            self.processComplete(error: error)
        }
    }

    // 新连接（ephemeral）的 URLSessionDataDelegate 回调
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        handleResponse(response, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        handleData(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        handleComplete(error: error)
    }

    private func armIdle(_ seconds: TimeInterval = 8.0) {
        idleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.idleFired() }
        idleWork = work
        queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func idleFired() {
        guard !finished else { return }
        if statusCode != 0 && !(200..<300).contains(statusCode) {
            finishHTTPError(cancelTask: true)
            return
        }
        if phase == .waitingAudio {
            finish(.final(.noAudio), cancelTask: true)
            return
        }
        let error = BackendError.timeout("合并")
        if fresh {
            finish(.final(.failedBeforeTranslation(error)), cancelTask: true)
        } else {
            finish(.retryFresh(error), cancelTask: true)
        }
    }

    private func processResponse(_ response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard !finished else {
            completionHandler(.cancel)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish(.final(.unsupported), cancelTask: true)
            return
        }
        statusCode = http.statusCode
        if statusCode == 404 || statusCode == 405 || statusCode == 501 {
            completionHandler(.cancel)
            finish(.final(.unsupported), cancelTask: true)
            return
        }
        if !(200..<300).contains(statusCode) {
            completionHandler(.allow)
            armIdle()
            return
        }
        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        isNDJSON = contentType.contains("ndjson")
        phase = isNDJSON ? .waitingTranslation : .waitingWholeBody
        completionHandler(.allow)
        armIdle()
    }

    private func processData(_ data: Data) {
        guard !finished else { return }
        armIdle()
        if statusCode != 0 && !(200..<300).contains(statusCode) {
            let remain = 8192 - rawBody.count
            if remain > 0 {
                rawBody.append(contentsOf: data.prefix(remain))
            }
            if rawBody.count >= 8192 {
                finishHTTPError(cancelTask: true)
            }
            return
        }
        if isNDJSON {
            lineBuffer.append(data)
            drainLines()
        } else {
            if rawBody.count + data.count > 8 * 1024 * 1024 {
                finish(.final(.failedBeforeTranslation(BackendError.server("朗读返回的内容太大"))), cancelTask: true)
                return
            }
            rawBody.append(data)
        }
    }

    private func drainLines() {
        while !finished, let idx = lineBuffer.firstIndex(of: 0x0A) {
            let lineData = lineBuffer.subdata(in: lineBuffer.startIndex..<idx)
            let next = lineBuffer.index(after: idx)
            lineBuffer.removeSubrange(lineBuffer.startIndex..<next)
            if let line = String(data: lineData, encoding: .utf8) {
                handleLine(line)
            }
        }
    }

    private func handleLine(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        if (obj["ok"] as? Bool) == false {
            let message = (obj["error"] as? String) ?? "朗读失败"
            if gotTranslations {
                // 译文已经上屏了：按没带回声音处理，让上层用译文补 /v1/tts
                finish(.final(.noAudio), cancelTask: true)
            } else {
                finish(.final(.failedBeforeTranslation(BackendError.server(message))), cancelTask: true)
            }
            return
        }
        if let source = obj["source"] as? String,
           let translations = obj["translations"] as? [String: String], !gotTranslations {
            gotTranslations = true
            phase = .waitingAudio
            armIdle()
            onTranslations(Backend.SpeakTranslation(source: source, translations: translations))
        }
        if let audios = obj["audios"] as? [String: Any], !gotAudio {
            let keys = spoken.filter { audios[$0] != nil } + audios.keys.filter { !spoken.contains($0) }
            for lang in keys {
                guard let entry = audios[lang] as? [String: Any],
                      let b64 = entry["base64"] as? String,
                      let audioData = Data(base64Encoded: b64), !audioData.isEmpty else { continue }
                gotAudio = true
                onAudio(lang, audioData)
                finish(.final(.completed), cancelTask: false)
                return
            }
            // 音频行到了但一个可用音频都没有（比如源语言==目标语言，后端会回 {"audios":{}}）：
            // 马上按“没带回声音”交卷，让上层用已有译文补 /v1/tts，不要等流结束
            finish(.final(.noAudio), cancelTask: false)
        }
    }

    private func processComplete(error: Error?) {
        let session = ownSession
        ownSession = nil
        session?.finishTasksAndInvalidate()
        guard !finished else { return }
        idleWork?.cancel()
        idleWork = nil
        if statusCode != 0 && !(200..<300).contains(statusCode) {
            finishHTTPError(cancelTask: false)
            return
        }
        if isNDJSON {
            drainLines()
            if finished { return }
            if !lineBuffer.isEmpty {
                if let tail = String(data: lineBuffer, encoding: .utf8) {
                    handleLine(tail)
                }
                lineBuffer.removeAll()
                if finished { return }
            }
            if let error = error {
                if gotTranslations {
                    finish(.final(gotAudio ? .completed : .noAudio), cancelTask: false)
                } else if !fresh, AsrSession.isQuickNetworkGlitch(error) {
                    finish(.retryFresh(error), cancelTask: false)
                } else {
                    finish(.final(.failedBeforeTranslation(error)), cancelTask: false)
                }
                return
            }
            if gotTranslations {
                finish(.final(gotAudio ? .completed : .noAudio), cancelTask: false)
            } else {
                finish(.final(.failedBeforeTranslation(BackendError.server("朗读返回的格式不对"))), cancelTask: false)
            }
            return
        }
        // 整包 JSON（stream 不生效或老后端）
        if let error = error {
            if !fresh, AsrSession.isQuickNetworkGlitch(error) {
                finish(.retryFresh(error), cancelTask: false)
            } else {
                finish(.final(.failedBeforeTranslation(error)), cancelTask: false)
            }
            return
        }
        parseWholeBody()
    }

    private func parseWholeBody() {
        guard let obj = (try? JSONSerialization.jsonObject(with: rawBody)) as? [String: Any] else {
            finish(.final(.failedBeforeTranslation(BackendError.server("朗读返回的格式不对"))), cancelTask: false)
            return
        }
        if (obj["ok"] as? Bool) == false {
            let message = (obj["error"] as? String) ?? "朗读失败"
            finish(.final(.failedBeforeTranslation(BackendError.server(message))), cancelTask: false)
            return
        }
        if let source = obj["source"] as? String,
           let translations = obj["translations"] as? [String: String] {
            gotTranslations = true
            onTranslations(Backend.SpeakTranslation(source: source, translations: translations))
        }
        if let audios = obj["audios"] as? [String: Any] {
            let keys = spoken.filter { audios[$0] != nil } + audios.keys.filter { !spoken.contains($0) }
            for lang in keys {
                guard let entry = audios[lang] as? [String: Any],
                      let b64 = entry["base64"] as? String,
                      let audioData = Data(base64Encoded: b64), !audioData.isEmpty else { continue }
                gotAudio = true
                onAudio(lang, audioData)
                break
            }
        }
        if gotTranslations {
            finish(.final(gotAudio ? .completed : .noAudio), cancelTask: false)
        } else {
            finish(.final(.unsupported), cancelTask: false)
        }
    }

    private func finishHTTPError(cancelTask: Bool) {
        let msg = String(data: rawBody, encoding: .utf8) ?? ""
        finish(.final(.failedBeforeTranslation(BackendError.http(statusCode, msg))), cancelTask: cancelTask)
    }

    private func finish(_ result: SpeakAttemptResult, cancelTask: Bool) {
        guard !finished else { return }
        finished = true
        idleWork?.cancel()
        idleWork = nil
        if cancelTask { task?.cancel() }
        let callback = onResult
        onResult = nil
        callback?(result)
    }
}
