import Foundation
import AVFoundation

/// 自动模式：一条常驻的连续识别流。
/// 手机这边不再做“本地判断有没有人说话 / 传不传 / 哪段作废 / 预卷挑哪几包”这些人为干预：
/// 麦克风音频一直往后端传，后端自己的 VAD 断句、回 final 就翻译朗读；
/// 只有朗读时喇叭的声音会被麦克风录进去，这一小段不传（改传等长静音保持连接）。
/// 完全独立于手动 Engine，手动模式仍然是一句一次会话。
final class AutoEngine: NSObject, AVAudioPlayerDelegate {
    static let shared = AutoEngine()

    enum State {
        case ready
        case listening
        case recognizing
        case translating
        case speaking
        case paused

        var label: String {
            switch self {
            case .ready: return "待开始"
            case .listening: return "自动监听"
            case .recognizing: return "识别中"
            case .translating: return "翻译中"
            case .speaking: return "朗读中"
            case .paused: return "已暂停"
            }
        }
    }

    final class Turn {
        let who: Engine.Who
        let source: String
        let target: String
        var text = ""
        var translation = ""
        var audio: Data?

        init(who: Engine.Who, source: String, target: String) {
            self.who = who
            self.source = source
            self.target = target
        }
    }

    private(set) var state: State = .ready
    private(set) var turns: [Turn] = []
    private(set) var isPlaying = false
    private(set) var notice = ""

    var onStateChange: (() -> Void)?
    var onTurnsChange: (() -> Void)?
    var onPlayingChange: ((Bool) -> Void)?
    var onNotice: (() -> Void)?
    var onLevel: ((Float) -> Void)?

    private var listening = false
    /// 自动页在屏幕上（待开始/暂停时也允许把识别连接预热着）
    private var pageActive = false
    private var session: AsrSession?
    private var current: Turn?
    /// 断线重连那几秒录到的包（100 毫秒一包，最多留 3 秒），连上后按顺序补发
    private var pendingAudio: [Data] = []
    /// 翻译/朗读那几秒后端又切出来的句子，先排着，回到监听再按顺序处理，不丢话
    private var deferred: [Transcription] = []
    private var speechGuard: DispatchWorkItem?
    private var reconnectWork: DispatchWorkItem?
    private var reconnectAttempts = 0
    private var player: AVAudioPlayer?
    private var replayRestore: State?
    /// 离线模式的本地 VAD 断句和朗读轮次
    private let offlineVAD = OfflineVAD()
    private var offlineSpeakToken = 0
    /// 离线识别/翻译请求代数：暂停、停止、重开时作废旧回调，避免旧结果混进新会话
    private var offlineGeneration = 0
    /// 识别/翻译处理期间先进来的人声先缓存，回到监听后补喂给 VAD，避免整句丢失
    private var offlineHeldSamples: [Float] = []
    private let offlineHeldLimit = 16000 * 20

    private override init() { super.init() }

    var canResume: Bool { listening && state == .paused }

    var targetLang: String {
        let value = Settings.shared.model.autoBroadcastTarget
        return value == "en" ? "en" : "ms"
    }

    // MARK: - 开关

    /// 进自动页时只准备，不录音；保持轻量 A2DP 待命 + NowPlaying，让耳机单击 100% 送进译口袋。
    /// 同时先把识别连接预热好（不传音频），点“开始自动”就不用再等 2–3 秒握手
    func prepare() {
        pageActive = true
        cleanup()
        listening = false
        turns.removeAll()
        state = .ready
        notice = ""
        onPlayingChange?(false)
        onTurnsChange?()
        onStateChange?()
        onNotice?()
        enterStandbyMediaRoute()
        if Settings.shared.model.offlineMode {
            log("自动模式待开始（离线模式）")
            OfflineASR.shared.prepare { [weak self] error in
                DispatchQueue.main.async {
                    guard let self = self, self.pageActive else { return }
                    if let error = error {
                        self.log("离线模型准备失败：\(error.localizedDescription)")
                    } else {
                        self.log("离线模型已就绪")
                    }
                }
            }
            return
        }
        log("自动模式待开始（已保活媒体键）")
        openSession()
    }

    /// 设置里切换远端/离线引擎后调用：待命就按新模式重新准备，正在跑就停下，避免继续沿用旧引擎
    func modeDidChange() {
        guard pageActive else { return }
        if listening || state != .ready {
            stop(leavingPage: false)
        } else {
            prepare()
        }
    }

    /// 从设置页等返回自动页时，若仍处于待开始/已暂停，确保退回 A2DP 媒体键待命态
    func refreshStandbyIfIdle() {
        guard state == .ready || state == .paused else { return }
        enterStandbyMediaRoute()
    }

    /// 待开始 / 暂停时切回 .playback（不占 HFP 麦）+ 静音保活 + NowPlaying，确保单击镜腿稳稳触发
    private func enterStandbyMediaRoute() {
        guard Engine.shared.suspendedForAuto else { return }
        Capture.shared.shutdown()
        Capture.setupAutoStandbySession()
        SoundBoard.shared.startKeepingAlive()
        Engine.shared.publishNowPlaying(subtitle: "自动模式 · 单击开始")
    }

    func start() {
        guard !listening, state == .ready else { return }
        listening = true
        turns.removeAll()
        current = nil
        state = .listening
        onPlayingChange?(false)
        onTurnsChange?()
        onStateChange?()
        onNotice?()
        // 先等蓝牙 HFP 路由切到位再开录音，保证一开录就是 E13 16k（内置麦时立即通过）
        Capture.prepareForStart { [weak self] in
            guard let self = self, self.listening, self.state == .listening else { return }
            SoundBoard.shared.startKeepingAlive()
            Engine.shared.publishNowPlaying(subtitle: "自动模式监听中")
            self.beginCapture()
            if self.state == .listening {
                if Settings.shared.model.offlineMode {
                    Capture.shared.gateCue(seconds: SoundBoard.shared.duration(of: .startMe), extraTail: 0.15)
                }
                SoundBoard.shared.play(.startMe)
            }
        }
    }

    /// 开麦直接持续上传；提示音同时响（实测开头这声“嘀”后端会忽略，不影响识别）
    private func beginCapture() {
        guard listening, state == .listening else { return }
        if Settings.shared.model.offlineMode {
            do {
                try Capture.shared.start(channel: 0, onPacket: { _ in }, onLevel: { [weak self] level in
                    DispatchQueue.main.async { self?.handleLevel(level) }
                }, onSamples: { [weak self] samples in
                    DispatchQueue.main.async { self?.handleOfflineSamples(samples) }
                })
            } catch {
                listening = false
                state = .ready
                notice = "麦克风启动失败：\(error.localizedDescription)"
                enterStandbyMediaRoute()
                log("启动失败：\(error.localizedDescription)")
                onNotice?()
                onStateChange?()
                return
            }
            offlineVAD.reset()
            log("自动模式开始（离线），中文→\(Engine.langName(targetLang))；麦克风：" + Capture.inputDescription())
            log("离线模型预热中…")
            OfflineASR.shared.prewarm { [weak self] error in
                DispatchQueue.main.async {
                    guard let self = self, self.listening else { return }
                    if let error = error {
                        self.log("离线识别模型预热失败：\(error.localizedDescription)")
                    } else {
                        self.log("离线识别模型已就绪")
                    }
                }
            }
            OfflineTranslationService.shared.prewarm { [weak self] in
                DispatchQueue.main.async {
                    guard let self = self, self.listening else { return }
                    if let warning = OfflineTranslationService.shared.selectedModel.memoryWarning {
                        self.log("离线翻译模型未预热：\(warning)")
                    } else {
                        self.log("离线翻译模型已预热")
                    }
                }
            }
            return
        }
        do {
            try Capture.shared.start(channel: 0, onPacket: { [weak self] data in
                DispatchQueue.main.async { self?.handlePacket(data) }
            }, onLevel: { [weak self] level in
                DispatchQueue.main.async { self?.handleLevel(level) }
            })
        } catch {
            listening = false
            state = .ready
            notice = "麦克风启动失败：\(error.localizedDescription)"
            enterStandbyMediaRoute()
            log("启动失败：\(error.localizedDescription)")
            onNotice?()
            onStateChange?()
            return
        }
        openSession()
        log("自动模式开始，中文→\(Engine.langName(targetLang))；麦克风：" + Capture.inputDescription())
        let status = Capture.shared.inputStatus()
        log("录入采样率 \(Int(status.rate)) Hz；上传 \(Capture.currentUploadRate() / 1000)k，持续上传")
        // 预热：翻译模型和合成引擎第一次干活要现场准备（合成首句约 10 秒）。
        // 趁人还没开口各发一个极小的请求，第一句真用时不用等冷启动
        Backend.shared.warmUp(target: targetLang, voice: AutoEngine.voice(for: targetLang),
                               rate: AutoEngine.rate(for: targetLang))
    }

    func stop(leavingPage: Bool = false) {
        let wasActive = listening || state != .ready
        if leavingPage { pageActive = false }
        cleanup(keepSession: !leavingPage && pageActive)
        Capture.shared.shutdown()
        listening = false
        state = .ready
        notice = ""
        onPlayingChange?(false)
        onStateChange?()
        onNotice?()
        if leavingPage {
            SoundBoard.shared.stopKeepingAlive()
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        } else {
            // 先切回 A2DP 待命保活再放提示音：既保证提示音能响出来，又让 E13 立刻退回音乐态以便下次单击开始
            enterStandbyMediaRoute()
            if wasActive { SoundBoard.shared.play(.cancelled) }
            // 留在自动页：保持预热连接，下次“开始自动”不用再等握手
            openSession()
        }
        log("自动模式停止")
    }

    func pause() {
        guard listening, state != .paused, state != .ready else { return }
        // 暂停时保留预热连接（不占麦、不传音频），继续听时秒接上
        cleanup(keepSession: pageActive)
        state = .paused
        notice = ""
        onPlayingChange?(false)
        onStateChange?()
        onNotice?()
        // 暂停时释放 HFP 麦回到 A2DP 待命 + NowPlaying，让老爹随时单击镜腿就能继续
        enterStandbyMediaRoute()
        SoundBoard.shared.play(.cancelled)
        log("自动模式已暂停（退回媒体待命，单击可继续）")
    }

    func resume() {
        guard canResume else { return }
        state = .listening
        onStateChange?()
        onNotice?()
        // 先等路由到位再开录音；提示音同时响；预热连接还在就直接用
        Capture.prepareForStart { [weak self] in
            guard let self = self, self.listening, self.state == .listening else { return }
            SoundBoard.shared.startKeepingAlive()
            Engine.shared.publishNowPlaying(subtitle: "自动模式监听中")
            self.resumeCapture()
            if self.state == .listening {
                if Settings.shared.model.offlineMode {
                    Capture.shared.gateCue(seconds: SoundBoard.shared.duration(of: .startMe), extraTail: 0.15)
                }
                SoundBoard.shared.play(.startMe)
            }
        }
    }

    private func resumeCapture() {
        guard listening, state == .listening else { return }
        if Settings.shared.model.offlineMode {
            do {
                try Capture.shared.start(channel: 0, onPacket: { _ in }, onLevel: { [weak self] level in
                    DispatchQueue.main.async { self?.handleLevel(level) }
                }, onSamples: { [weak self] samples in
                    DispatchQueue.main.async { self?.handleOfflineSamples(samples) }
                })
            } catch {
                state = .paused
                notice = "继续失败：\(error.localizedDescription)"
                enterStandbyMediaRoute()
                onNotice?()
                onStateChange?()
                return
            }
            offlineVAD.reset()
            log("自动模式继续（离线）；麦克风：" + Capture.inputDescription())
            return
        }
        do {
            try Capture.shared.start(channel: 0, onPacket: { [weak self] data in
                DispatchQueue.main.async { self?.handlePacket(data) }
            }, onLevel: { [weak self] level in
                DispatchQueue.main.async { self?.handleLevel(level) }
            })
        } catch {
            state = .paused
            notice = "继续失败：\(error.localizedDescription)"
            enterStandbyMediaRoute()
            onNotice?()
            onStateChange?()
            return
        }
        openSession()
        log("自动模式继续；麦克风：" + Capture.inputDescription())
    }

    /// 清理回放/排队状态；keepSession=true 时保留预热连接（待命/暂停时用，重连逻辑也继续跑）
    private func cleanup(keepSession: Bool = false) {
        speechGuard?.cancel(); speechGuard = nil
        offlineGeneration += 1
        offlineSpeakToken += 1
        OfflineTTS.shared.cancel()
        offlineVAD.reset()
        offlineHeldSamples.removeAll()
        current = nil
        player?.stop(); player = nil
        isPlaying = false
        replayRestore = nil
        deferred.removeAll()
        pendingAudio.removeAll()
        guard !keepSession else { return }
        reconnectWork?.cancel(); reconnectWork = nil
        reconnectAttempts = 0
        session?.cancel(); session = nil
    }

    // MARK: - 连续识别

    private func openSession() {
        guard pageActive, session == nil, !Settings.shared.model.offlineMode else { return }
        reconnectWork?.cancel(); reconnectWork = nil
        let s = AsrSession()
        session = s
        // 先把断线期间攒下的音频按顺序塞给它（sendAudio 会排到连接就绪后再发）
        if !pendingAudio.isEmpty {
            let backlog = pendingAudio
            pendingAudio.removeAll()
            for packet in backlog { s.sendAudio(packet) }
            log("重连后补发 \(backlog.count) 包")
        }
        let isReconnect = reconnectAttempts > 0
        s.startContinuous(onReady: { [weak self, weak s] in
            DispatchQueue.main.async {
                guard let self = self, let s = s, self.session === s, self.pageActive else { return }
                let wasReconnecting = self.reconnectAttempts > 0
                self.reconnectAttempts = 0
                self.notice = ""
                self.onNotice?()
                self.log(wasReconnecting ? "连续识别已重连就绪" : "连续识别已就绪")
            }
        }, onSegment: { [weak self] transcription in
            DispatchQueue.main.async { self?.handleSegment(transcription) }
        }, onFailure: { [weak self] error in
            DispatchQueue.main.async { self?.handleSessionFailure(error) }
        }, onWarning: { [weak self] message in
            DispatchQueue.main.async { self?.handleWarning(message) }
        })
        log(isReconnect ? "连续识别重连中…" : "连续识别连接中…")
        notice = "连接识别服务中…"
        onNotice?()
    }

    private func scheduleReconnect() {
        reconnectWork?.cancel()
        guard pageActive, session == nil, !Settings.shared.model.offlineMode else { return }
        reconnectAttempts += 1
        // 头几次几乎立刻重连（走代理时握手偶尔会失败一下），连续失败再逐步放慢到 3 秒
        var delay: TimeInterval = 3.0
        switch reconnectAttempts {
        case 1: delay = 0.3
        case 2: delay = 0.5
        case 3: delay = 1.0
        case 4: delay = 1.5
        default: break
        }
        log(String(format: "%.1f 秒后自动重连（第 %ld 次）", delay, reconnectAttempts))
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.pageActive, self.session == nil else { return }
            self.openSession()
        }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// 后端切出一段（final）：只跳过纯空文本，其他一律收下
    private func handleSegment(_ transcription: Transcription) {
        guard listening else { return }
        let text = transcription.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // 正在翻译/朗读上一句：这句先排着，等回到监听再处理
        if state == .translating || state == .speaking {
            deferred.append(transcription)
            return
        }
        guard state == .listening || state == .recognizing else { return }
        let language = transcription.language.lowercased()
        let who: Engine.Who = language == "zh" ? .me : .them
        let target = who == .me ? targetLang : "zh"
        let source = language.isEmpty ? (who == .me ? "zh" : targetLang) : language
        let turn = Turn(who: who, source: source, target: target)
        turn.text = text
        current = turn
        turns.append(turn)
        if turns.count > 50 { turns.removeFirst(turns.count - 50) }
        state = .translating
        onTurnsChange?()
        onStateChange?()
        log("成句：\(text)")
        translate(turn)
    }

    private func handleSessionFailure(_ error: Error) {
        guard pageActive else { return }
        let closeInfo = session?.lastCloseInfo ?? ""
        session = nil
        if state != .speaking && state != .translating && state != .paused && state != .ready {
            state = .listening
            onStateChange?()
        }
        notice = "识别服务断开，重连中"
        onNotice?()
        scheduleReconnect()
        log("识别服务断开：\(error.localizedDescription)" + (closeInfo.isEmpty ? "" : "［\(closeInfo)］"))
    }

    private func handleWarning(_ message: String) {
        guard listening else { return }
        log("识别服务提示：\(message)")
    }

    // MARK: - 离线连续识别（本地 VAD + Whisper）

    private func handleOfflineSamples(_ samples: [Float]) {
        guard listening, pageActive else { return }
        if state == .listening, !isPlaying {
            if !offlineHeldSamples.isEmpty {
                offlineHeldSamples.append(contentsOf: samples)
                trimOfflineHeldSamples()
                drainOfflineHeldSamples()
            } else if let segment = offlineVAD.append(samples) {
                handleOfflineSegment(segment)
            }
            return
        }
        // 识别/翻译处理期间先说进来的人声先存着，避免整句丢掉；朗读时可能混入喇叭回声，不存
        if (state == .recognizing || state == .translating) && !isPlaying {
            offlineHeldSamples.append(contentsOf: samples)
            trimOfflineHeldSamples()
        }
    }

    private func trimOfflineHeldSamples() {
        if offlineHeldSamples.count > offlineHeldLimit {
            offlineHeldSamples.removeFirst(offlineHeldSamples.count - offlineHeldLimit)
        }
    }

    private func drainOfflineHeldSamples() {
        guard state == .listening, !isPlaying, !offlineHeldSamples.isEmpty else { return }
        while !offlineHeldSamples.isEmpty && state == .listening && !isPlaying {
            let chunk = Array(offlineHeldSamples.prefix(3200))
            offlineHeldSamples.removeFirst(chunk.count)
            if let segment = offlineVAD.append(chunk) {
                handleOfflineSegment(segment)
                return
            }
        }
    }

    private func handleOfflineSegment(_ samples: [Float]) {
        guard listening, pageActive, state == .listening else { return }
        offlineVAD.reset()
        offlineGeneration += 1
        let generation = offlineGeneration
        state = .recognizing
        notice = ""
        onNotice?()
        onStateChange?()
        log(String(format: "离线识别中（%.1f 秒）…", Double(samples.count) / 16000.0))
        OfflineASR.shared.transcribe(samples: samples, language: nil,
                                     prompt: OfflineTerms.shared.whisperPrompt(languageHint: nil)) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.listening, self.pageActive,
                      self.offlineGeneration == generation, self.state == .recognizing else { return }
                switch result {
                case .failure(let error):
                    self.log("离线识别失败：\(error.localizedDescription)")
                    self.notice = "离线识别失败：\(error.localizedDescription)"
                    self.onNotice?()
                    self.offlineVAD.reset()
                    self.restore(.listening)
                case .success(let out):
                    let rawText = out.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !rawText.isEmpty else {
                        self.log("离线：没听清")
                        self.offlineVAD.reset()
                        self.restore(.listening)
                        return
                    }
                    let source = OfflineLanguage.normalize(out.language, fallback: self.targetLang)
                    let text = OfflineTerms.shared.applyRecognition(rawText, language: source)
                    let who: Engine.Who = source == "zh" ? .me : .them
                    let target = who == .me ? self.targetLang : "zh"
                    let turn = Turn(who: who, source: source, target: target)
                    turn.text = text
                    self.current = turn
                    self.turns.append(turn)
                    if self.turns.count > 50 { self.turns.removeFirst(self.turns.count - 50) }
                    self.state = .translating
                    self.onTurnsChange?()
                    self.onStateChange?()
                    self.log("离线成句（\(Engine.langName(source))）：\(text)")
                    self.translateOffline(turn, generation: generation)
                }
            }
        }
    }

    private func translateOffline(_ turn: Turn, generation: Int) {
        let started = Date()
        let modelTitle = OfflineTranslationService.shared.selectedModel.title
        OfflineTranslationService.shared.translate(text: turn.text, source: turn.source, targets: [turn.target]) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.listening, self.pageActive,
                      self.offlineGeneration == generation, self.current === turn else { return }
                switch result {
                case .failure(let error):
                    self.notice = "翻译失败：\(error.localizedDescription)"
                    self.onNotice?()
                    self.log("离线翻译失败：\(error.localizedDescription)")
                    self.offlineVAD.reset()
                    self.restore(.listening)
                case .success(let translations):
                    let text = translations[turn.target] ?? ""
                    guard !text.isEmpty else {
                        self.notice = "没有译文"
                        self.onNotice?()
                        self.offlineVAD.reset()
                        self.restore(.listening)
                        return
                    }
                    self.log("离线译文（\(modelTitle)，\(String(format: "%.1f", Date().timeIntervalSince(started))) 秒）：\(text)")
                    turn.translation = text
                    self.onTurnsChange?()
                    if self.state == .translating {
                        self.state = .speaking
                        self.onStateChange?()
                    }
                    self.speakOffline(turn, restore: .listening)
                }
            }
        }
    }

    private func speakOffline(_ turn: Turn, restore back: State) {
        guard pageActive else { return }
        guard !turn.translation.isEmpty else {
            offlineVAD.reset()
            restore(back)
            return
        }
        guard Settings.shared.model.offlineAutoSpeak else {
            // 设置里关了离线自动朗读：只上屏，不播报
            offlineVAD.reset()
            restore(back)
            return
        }
        offlineSpeakToken += 1
        let token = offlineSpeakToken
        OfflineTTS.shared.cancel()
        replayRestore = back
        isPlaying = true
        state = .speaking
        onPlayingChange?(true)
        onStateChange?()
        OfflineTTS.shared.speak(text: turn.translation, lang: turn.target,
                                rate: AutoEngine.rate(for: turn.target)) { [weak self] in
            DispatchQueue.main.async {
                guard let self = self, self.pageActive, self.offlineSpeakToken == token else { return }
                self.isPlaying = false
                self.onPlayingChange?(false)
                Capture.shared.dropDenoiseBuffered()
                self.offlineVAD.reset()
                let back = self.replayRestore ?? .listening
                self.replayRestore = nil
                self.restore(back)
            }
        }
    }

    // MARK: - 翻译 / 朗读

    /// 合并接口 /v1/speak：第 1 行译文先上屏，声音随后到；老后端/无音频回退老两步
    private func translate(_ turn: Turn, attempt: Int = 1) {
        if Settings.shared.model.offlineMode {
            translateOffline(turn, generation: offlineGeneration)
            return
        }
        let settings = Settings.shared.model
        let terms = settings.termsEnabled
        let started = Date().timeIntervalSince1970
        let spoken = turn.target
        Backend.shared.speak(
            text: turn.text, source: turn.source, targets: [turn.target], spoken: [spoken],
            voices: [spoken: AutoEngine.voice(for: spoken)], rates: [spoken: AutoEngine.rate(for: spoken)],
            terms: terms, ttsTerms: terms, normalize: settings.loudBoost,
            onTranslations: { [weak self] tr in
                DispatchQueue.main.async {
                    guard let self = self, self.listening, self.current === turn else { return }
                    let text = tr.translations[turn.target] ?? ""
                    guard !text.isEmpty else {
                        self.notice = "后端没有返回译文"
                        self.onNotice?()
                        self.restore(.listening)
                        return
                    }
                    let cost = Date().timeIntervalSince1970 - started
                    self.log(String(format: "译文（%.1f 秒）：%@", cost, text))
                    turn.translation = text
                    self.onTurnsChange?()
                    if self.state == .translating {
                        self.state = .speaking
                        self.onStateChange?()
                    }
                }
            },
            onAudio: { [weak self] _, data in
                DispatchQueue.main.async {
                    guard let self = self, self.listening, self.current === turn,
                          self.state == .speaking || self.state == .translating else { return }
                    self.log(String(format: "声音合成（合并接口，%.1f 秒），开始播放", Date().timeIntervalSince1970 - started))
                    turn.audio = data
                    self.onTurnsChange?()
                    self.play(data, restore: .listening)
                }
            },
            done: { [weak self] outcome in
                DispatchQueue.main.async {
                    guard let self = self, self.listening, self.current === turn else { return }
                    switch outcome {
                    case .completed:
                        if self.state == .translating && turn.translation.isEmpty {
                            // 只有音频行、没收到译文行（协议异常）：走老两步
                            self.log("合并响应缺少译文，改走分开翻译")
                            self.translateLegacy(turn)
                        }
                    case .noAudio:
                        guard self.state == .speaking || self.state == .translating else { return }
                        if !turn.translation.isEmpty {
                            self.log("合并接口没带回声音，补要 /v1/tts")
                            self.requestSpeech(turn, text: turn.translation, terms: terms, started: started, attempt: 1)
                        } else {
                            self.translateLegacy(turn)
                        }
                    case .unsupported:
                        guard self.state == .translating || self.state == .speaking else { return }
                        self.log("后端不支持 /v1/speak，改走分开翻译")
                        self.translateLegacy(turn)
                    case .failedBeforeTranslation(let error):
                        guard self.state == .translating || self.state == .speaking else { return }
                        if attempt < 3, AsrSession.isQuickNetworkGlitch(error) {
                            self.log("合并请求没要回来（\(error.localizedDescription)），再试一次")
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                                guard let self = self, self.listening, self.current === turn else { return }
                                self.translate(turn, attempt: attempt + 1)
                            }
                            return
                        }
                        self.log("合并请求失败（\(error.localizedDescription)），改走分开翻译")
                        self.translateLegacy(turn)
                    }
                }
            })
    }

    /// 老两步：POST /v1/translate 拿译文 → 再 /v1/tts 要声音（老后端或 /v1/speak 不可用时的回退）
    private func translateLegacy(_ turn: Turn, attempt: Int = 1) {
        let terms = Settings.shared.model.termsEnabled
        let started = Date().timeIntervalSince1970
        Backend.shared.translate(text: turn.text, source: turn.source,
                                 targets: [turn.target], terms: terms) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.listening, self.current === turn else { return }
                switch result {
                case .failure(let error):
                    // 网络抖一下（握手失败、连接被丢）就隔 0.3 秒再试，最多 3 次；服务器明确报错的不重试
                    if attempt < 3, AsrSession.isNetworkGlitch(error) {
                        self.log("翻译没要回来（\(error.localizedDescription)），再试一次")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                            guard let self = self, self.listening, self.current === turn else { return }
                            self.translateLegacy(turn, attempt: attempt + 1)
                        }
                        return
                    }
                    self.notice = "翻译失败：\(error.localizedDescription)"
                    self.onNotice?()
                    self.restore(.listening)
                    self.log("翻译失败 \(error.localizedDescription)（耗时 \(Int(Date().timeIntervalSince1970 - started)) 秒）")
                case .success(let translations):
                    guard let text = translations[turn.target], !text.isEmpty else {
                        self.notice = "后端没有返回译文"
                        self.onNotice?()
                        self.restore(.listening)
                        return
                    }
                    let cost = Date().timeIntervalSince1970 - started
                    self.log(String(format: "译文（%.1f 秒）：%@", cost, text))
                    turn.translation = text
                    self.onTurnsChange?()
                    // 译文先上屏，声音紧跟着合成；合成好直接播，失败就回监听不卡流程
                    self.requestSpeech(turn, text: text, terms: terms, started: Date().timeIntervalSince1970, attempt: 1)
                }
            }
        }
    }

    private func requestSpeech(_ turn: Turn, text: String, terms: Bool, started: Double, attempt: Int) {
        Backend.shared.tts(text: text, lang: turn.target,
                           voice: AutoEngine.voice(for: turn.target),
                           rate: AutoEngine.rate(for: turn.target),
                           terms: terms, timeout: 45) { [weak self] ttsResult in
            DispatchQueue.main.async {
                guard let self = self, self.listening, self.current === turn else { return }
                switch ttsResult {
                case .failure(let error):
                    if attempt < 3, AsrSession.isNetworkGlitch(error) {
                        self.log("声音没要回来（\(error.localizedDescription)），再试一次")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                            guard let self = self, self.listening, self.current === turn else { return }
                            self.requestSpeech(turn, text: text, terms: terms, started: started, attempt: attempt + 1)
                        }
                        return
                    }
                    self.log("朗读失败 \(error.localizedDescription)，直接回监听")
                    self.notice = ""
                    self.onNotice?()
                    self.restore(.listening)
                case .success(let speech):
                    self.log(String(format: "声音合成 %.1f 秒，开始播放", Date().timeIntervalSince1970 - started))
                    turn.audio = speech.data
                    self.onTurnsChange?()
                    self.play(speech.data, restore: .listening)
                }
            }
        }
    }

    /// 回到某个状态。要回监听、而翻译/朗读期间又排着说完的句子时，先按顺序把排着的处理掉
    private func restore(_ back: State) {
        if back == .listening, !deferred.isEmpty {
            state = .listening
            onStateChange?()
            while !deferred.isEmpty {
                let next = deferred.removeFirst()
                if next.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                handleSegment(next)
                if state != .listening { break }
            }
            return
        }
        state = back
        onStateChange?()
        if back == .listening {
            drainOfflineHeldSamples()
        }
    }

    private func play(_ data: Data, restore back: State) {
        guard let player = try? AVAudioPlayer(data: data) else {
            self.restore(back)
            notice = "这段声音放不出来"
            onNotice?()
            return
        }
        replayRestore = back
        player.delegate = self
        player.prepareToPlay()
        player.play()
        self.player = player
        isPlaying = true
        state = .speaking
        onPlayingChange?(true)
        onStateChange?()
        // 按播放器算出来的真实时长兜底（MP3 体积小，以前按 WAV 字节估算会把长句提前掐断）
        let limit = Double(player.duration) + 2.5
        let work = DispatchWorkItem { [weak self, weak player] in
            guard let self = self, let player = player,
                  self.player === player, self.state == .speaking else { return }
            self.player = nil
            self.isPlaying = false
            player.stop()
            Capture.shared.dropDenoiseBuffered()
            let back = self.replayRestore ?? .listening
            self.replayRestore = nil
            self.onPlayingChange?(false)
            self.restore(back)
        }
        speechGuard = work
        DispatchQueue.main.asyncAfter(deadline: .now() + limit, execute: work)
    }

    func togglePlayback() {
        if Settings.shared.model.offlineMode {
            if isPlaying {
                offlineSpeakToken += 1
                OfflineTTS.shared.cancel()
                isPlaying = false
                onPlayingChange?(false)
                Capture.shared.dropDenoiseBuffered()
                offlineVAD.reset()
                let back = replayRestore ?? .listening
                replayRestore = nil
                restore(back)
                return
            }
            if state == .speaking { return }
            guard let turn = turns.last(where: { !$0.translation.isEmpty }) else { return }
            let back: State = (state == .ready || state == .paused) ? state : .listening
            speakOffline(turn, restore: back)
            return
        }
        if isPlaying {
            player?.stop()
            player = nil
            speechGuard?.cancel(); speechGuard = nil
            isPlaying = false
            Capture.shared.dropDenoiseBuffered()
            let back = replayRestore ?? .listening
            replayRestore = nil
            onPlayingChange?(false)
            restore(back)
            return
        }
        // 译文已上屏、声音还在路上（state == .speaking 但还没出声）：等当前声音，别拿上一句来放
        if state == .speaking { return }
        guard let turn = turns.last(where: { $0.audio != nil }), let data = turn.audio else { return }
        let back: State = (state == .ready || state == .paused) ? state : .listening
        play(data, restore: back)
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { [weak self, weak player] in
            guard let self = self, let player = player,
                  self.player === player, self.state == .speaking else { return }
            self.player = nil
            self.isPlaying = false
            self.speechGuard?.cancel(); self.speechGuard = nil
            Capture.shared.dropDenoiseBuffered()
            let back = self.replayRestore ?? .listening
            self.replayRestore = nil
            self.onPlayingChange?(false)
            self.restore(back)
        }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.player === player else { return }
            self.player = nil
            self.isPlaying = false
            self.speechGuard?.cancel(); self.speechGuard = nil
            Capture.shared.dropDenoiseBuffered()
            let back = self.replayRestore ?? .listening
            self.replayRestore = nil
            self.notice = "声音解码失败"
            self.onPlayingChange?(false)
            self.onNotice?()
            self.restore(back)
        }
    }

    // MARK: - 音频

    private func handleLevel(_ level: Float) {
        guard listening else { return }
        guard state == .listening || state == .recognizing else { return }
        onLevel?(level)
    }

    private func handlePacket(_ data: Data) {
        guard listening else { return }
        // 朗读时喇叭的声音会被麦克风录进去：这一段不传麦克风音频，改传等长静音保持连接。
        // 注意按 isPlaying 判断而不是 state == .speaking：译文先上屏后状态就进 .speaking 等声音，
        // 那时还没出声，麦克风音频要照常上传
        if isPlaying {
            session?.sendAudio(Capture.silentPacket(like: data))
            return
        }
        guard let session = session else {
            // 断线重连期间说的话先攒着（最多 3 秒），连上后按顺序补发
            pendingAudio.append(data)
            if pendingAudio.count > 30 { pendingAudio.removeFirst(pendingAudio.count - 30) }
            return
        }
        session.sendAudio(data)
    }

    private func log(_ line: String) {
        Engine.shared.note(line.hasPrefix("自动") ? line : "自动：" + line)
    }

    private static func voice(for lang: String) -> String {
        let model = Settings.shared.model
        switch lang {
        case "zh": return model.voiceZh.isEmpty ? "huayan" : model.voiceZh
        case "ms": return model.voiceMs.isEmpty ? "idayu" : model.voiceMs
        default: return model.voiceEn.isEmpty ? "lessac" : model.voiceEn
        }
    }

    private static func rate(for lang: String) -> Int {
        let base: Double = lang == "ms" ? 80 : 100
        let factor: Double
        switch Settings.shared.model.speechRate {
        case "slow": factor = 0.85
        case "fast": factor = 1.15
        default: factor = 1.0
        }
        return Int(base * factor)
    }
}
