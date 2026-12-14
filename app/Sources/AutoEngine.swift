import Foundation
import AVFoundation

/// 自动模式：一条常驻的连续识别流，但音频只在“听到有人说话”时才上传。
/// 服务器入口带宽只有约 25 KB/秒，16k 音频要 32 KB/秒，连着传会越传越堵（话早说完了，音频还在路上）；
/// 所以本地先判断：开口才发（带上刚攒的 1 秒预卷），说完切一段，安静时每 2 秒只发一个静音包保活。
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
    /// 本地判断有人在说话、正在往后端上传
    private(set) var uploading = false

    var onStateChange: (() -> Void)?
    var onTurnsChange: (() -> Void)?
    var onPlayingChange: ((Bool) -> Void)?
    var onNotice: (() -> Void)?
    var onLevel: ((Float) -> Void)?

    private var listening = false
    private var session: AsrSession?
    private var current: Turn?
    private var pendingText = ""
    private var pendingLanguage = ""
    private var pendingProbability: Double = 0
    private let groupGap: TimeInterval = 0.5
    private let idlePause: TimeInterval = 120
    private var groupWork: DispatchWorkItem?
    private var idleWork: DispatchWorkItem?
    private var speechGuard: DispatchWorkItem?
    private var reconnectWork: DispatchWorkItem?
    private var reconnectAttempts = 0
    private var keepAliveWork: DispatchWorkItem?
    /// 保活、闲置计时器的代号：重新计时就让旧计时器作废
    private var keepAliveGen = 0
    private var idleGen = 0
    private var player: AVAudioPlayer?
    private var replayRestore: State?
    /// 朗读放完后先闭嘴 0.45 秒，别把喇叭余音当成下一句
    private var listenAfter = Date()
    /// 手机本地断句 + 上传闸门
    private let localVad = LocalVad()

    /// 说话前攒着没发的包（100 毫秒一包，最多留 1.5 秒）：开口时从新往旧挑有声音的一段补发，第一个字不丢
    private var unsent: [Data] = []
    /// 翻译/朗读那几秒又说完的句子，先排着，回到监听再按顺序处理，不丢话
    private var deferred: [Transcription] = []
    /// 打点：本段开口、发出切段的时刻
    private var speechStartedAt: Double = 0
    private var flushSentAt: Double = 0
    /// 轻响作废之后的一小会儿：后端可能已经把那段送去识别了，回来的结果不要
    private var ignoreSegmentsUntil: Double = 0

    private override init() { super.init() }

    var canResume: Bool { listening && state == .paused }

    var targetLang: String {
        let value = Settings.shared.model.autoBroadcastTarget
        return value == "en" ? "en" : "ms"
    }

    // MARK: - 开关

    /// 进自动页时只准备，不录音；保持轻量 A2DP 待命 + NowPlaying，让耳机单击 100% 送进译口袋
    func prepare() {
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
        log("自动模式待开始（已保活媒体键）")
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
        pendingText = ""
        pendingLanguage = ""
        pendingProbability = 0
        notice = ""
        state = .listening
        listenAfter = Date()
        localVad.reset()
        onPlayingChange?(false)
        onTurnsChange?()
        onStateChange?()
        onNotice?()
        // 先等蓝牙 HFP 路由切到位再放提示音和开录音，保证一开录就是 E13 16k（内置麦时立即通过）
        Capture.prepareForStart { [weak self] in
            guard let self = self, self.listening, self.state == .listening else { return }
            SoundBoard.shared.startKeepingAlive()
            Engine.shared.publishNowPlaying(subtitle: "自动模式监听中")
            SoundBoard.shared.play(.startMe) { [weak self] in
                guard let self = self, self.listening, self.state == .listening else { return }
                self.beginCapture()
            }
        }
    }

    /// 提示音放完才真正开录，别把提示音录进去
    private func beginCapture() {
        guard listening, state == .listening else { return }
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
        resetIdle()
        log("自动模式开始，中文→\(Engine.langName(targetLang))；麦克风：" + Capture.inputDescription())
        let status = Capture.shared.inputStatus()
        log("录入采样率 \(Int(status.rate)) Hz；上传 \(Capture.currentUploadRate() / 1000)k，只在听到说话时上传")
        // 预热：翻译模型和合成引擎第一次干活要现场准备（合成首句约 10 秒）。
        // 趁人还没开口各发一个极小的请求，第一句真用时不用等冷启动
        Backend.shared.warmUp(target: targetLang, voice: AutoEngine.voice(for: targetLang),
                               rate: AutoEngine.rate(for: targetLang))
    }

    func stop(leavingPage: Bool = false) {
        let wasActive = listening || state != .ready
        cleanup()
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
        }
        log("自动模式停止")
    }

    func pause() {
        guard listening, state != .paused, state != .ready else { return }
        cleanup()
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
        notice = ""
        pendingText = ""
        pendingLanguage = ""
        pendingProbability = 0
        listenAfter = Date()
        localVad.reset()
        onStateChange?()
        onNotice?()
        // 先等路由到位，再放提示音，放完才开录
        Capture.prepareForStart { [weak self] in
            guard let self = self, self.listening, self.state == .listening else { return }
            SoundBoard.shared.startKeepingAlive()
            Engine.shared.publishNowPlaying(subtitle: "自动模式监听中")
            SoundBoard.shared.play(.startMe) { [weak self] in
                guard let self = self, self.listening, self.state == .listening else { return }
                self.resumeCapture()
            }
        }
    }

    private func resumeCapture() {
        guard listening, state == .listening else { return }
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
        resetIdle()
        log("自动模式继续；麦克风：" + Capture.inputDescription())
    }

    private func cleanup() {
        groupWork?.cancel(); groupWork = nil
        idleWork?.cancel(); idleWork = nil
        speechGuard?.cancel(); speechGuard = nil
        reconnectWork?.cancel(); reconnectWork = nil
        reconnectAttempts = 0
        keepAliveWork?.cancel(); keepAliveWork = nil
        keepAliveGen += 1
        idleGen += 1
        session?.cancel(); session = nil
        pendingText = ""
        pendingLanguage = ""
        pendingProbability = 0
        current = nil
        player?.stop(); player = nil
        isPlaying = false
        replayRestore = nil
        deferred.removeAll()
        unsent.removeAll()
        uploading = false
        flushSentAt = 0
        localVad.reset()
    }

    // MARK: - 连续识别

    private func openSession() {
        guard listening, session == nil else { return }
        let s = AsrSession()
        session = s
        let isReconnect = reconnectAttempts > 0
        s.startContinuous(onReady: { [weak self, weak s] in
            DispatchQueue.main.async {
                guard let self = self, let s = s, self.session === s, self.listening else { return }
                let wasReconnecting = self.reconnectAttempts > 0
                self.reconnectAttempts = 0
                self.notice = ""
                self.onNotice?()
                self.log(wasReconnecting ? "连续识别已重连就绪" : "连续识别已就绪")
                // 重连那几秒说的话都攒在 unsent 里：连上了先按顺序补发
                if self.uploading {
                    let backlog = self.unsent
                    self.unsent.removeAll()
                    for packet in backlog { self.session?.sendAudio(packet) }
                    if !backlog.isEmpty { self.log("重连后补发 \(backlog.count) 包") }
                } else if self.localVad.speaking {
                    self.beginUpload()
                }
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
        startKeepAlive()
    }

    /// 安静时不发真音频，每 2 秒发一个静音包：服务器 90 秒没消息会关流，这样既保活又不占带宽
    private func startKeepAlive() {
        keepAliveWork?.cancel()
        keepAliveGen += 1
        let gen = keepAliveGen
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, gen == self.keepAliveGen, self.listening else { return }
            if !self.uploading, self.session != nil {
                let zeros = [Int16](repeating: 0, count: 100 * Capture.currentUploadRate() / 1000)
                self.session?.sendAudio(Capture.makePacket(zeros))
            }
            self.startKeepAlive()
        }
        keepAliveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    private func scheduleReconnect() {
        reconnectWork?.cancel()
        guard listening, session == nil, state != .paused, state != .ready else { return }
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
            guard let self = self, self.listening, self.session == nil else { return }
            self.openSession()
        }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func handleSegment(_ transcription: Transcription) {
        guard listening else { return }
        // 后端已经切出一段：这一段算传完了，回到“听到说话才传”；本地判断也归零，别在同一段上补一刀
        localVad.noteFinal()
        uploading = false
        let text = transcription.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let language = transcription.language.lowercased()
        guard !text.isEmpty, ["zh", "en", "ms"].contains(language) else { return }
        if Date().timeIntervalSince1970 < ignoreSegmentsUntil || AsrSession.isFillerOnly(text) {
            log("忽略这一段（轻响）：\(text)")
            return
        }
        guard state == .listening || state == .recognizing else {
            // 正在翻译/朗读：这句先排着，等回到监听再处理，别丢
            if deferred.count < 6 { deferred.append(transcription) }
            return
        }
        idleWork?.cancel(); idleWork = nil
        if !pendingText.isEmpty {
            pendingText += language == "zh" ? "" : " "
        }
        pendingText += text
        pendingLanguage = language
        pendingProbability = max(pendingProbability, transcription.probability)
        state = .recognizing
        notice = ""
        onStateChange?()
        onNotice?()
        // 是我们自己切段切出来的：人已经停了 0.6 秒，不用再等聚句，直接翻译
        let sinceFlush = Date().timeIntervalSince1970 - flushSentAt
        if flushSentAt > 0 && sinceFlush < 4 {
            log(String(format: "出字（切段后 %.1f 秒）：%@", sinceFlush, text))
            flushGroup()
        } else {
            log("出字：\(text)")
            scheduleGroup()
        }
    }

    private func scheduleGroup() {
        groupWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flushGroup() }
        groupWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + groupGap, execute: work)
    }

    private func flushGroup() {
        guard listening else { return }
        groupWork?.cancel(); groupWork = nil
        let text = pendingText.trimmingCharacters(in: .whitespacesAndNewlines)
        let language = pendingLanguage
        pendingText = ""
        pendingLanguage = ""
        pendingProbability = 0
        guard !text.isEmpty, ["zh", "en", "ms"].contains(language) else {
            state = .listening
            onStateChange?()
            resetIdle()
            return
        }
        let who: Engine.Who = language == "zh" ? .me : .them
        let target = who == .me ? targetLang : "zh"
        let turn = Turn(who: who, source: language, target: target)
        turn.text = text
        current = turn
        turns.append(turn)
        if turns.count > 50 { turns.removeFirst(turns.count - 50) }
        state = .translating
        onTurnsChange?()
        onStateChange?()
        let elapsed = speechStartedAt > 0 ? Date().timeIntervalSince1970 - speechStartedAt : 0
        log(String(format: "成句（开口到现在 %.1f 秒）：%@", elapsed, text))
        translate(turn)
    }

    private func handleSessionFailure(_ error: Error) {
        guard listening else { return }
        let closeInfo = session?.lastCloseInfo ?? ""
        session = nil
        uploading = false
        groupWork?.cancel(); groupWork = nil
        pendingText = ""
        pendingLanguage = ""
        pendingProbability = 0
        localVad.reset()
        if state != .speaking && state != .translating {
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

    // MARK: - 翻译 / 朗读

    private func translate(_ turn: Turn, attempt: Int = 1) {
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
                            self.translate(turn, attempt: attempt + 1)
                        }
                        return
                    }
                    self.notice = "翻译失败：\(error.localizedDescription)"
                    self.onNotice?()
                    self.restore(.listening)
                    self.resetIdle()
                    self.log("翻译失败 \(error.localizedDescription)（耗时 \(Int(Date().timeIntervalSince1970 - started)) 秒）")
                case .success(let translations):
                    guard let text = translations[turn.target], !text.isEmpty else {
                        self.notice = "后端没有返回译文"
                        self.onNotice?()
                        self.restore(.listening)
                        self.resetIdle()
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
                    self.resetIdle()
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
            handleSegment(deferred.removeFirst())
            return
        }
        state = back
        onStateChange?()
    }

    private func play(_ data: Data, restore back: State) {
        guard let player = try? AVAudioPlayer(data: data) else {
            self.restore(back)
            notice = "这段声音放不出来"
            onNotice?()
            resetIdle()
            return
        }
        idleWork?.cancel(); idleWork = nil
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
            self.listenAfter = Date().addingTimeInterval(0.2)
            let back = self.replayRestore ?? .listening
            self.replayRestore = nil
            self.localVad.reset()
            self.onPlayingChange?(false)
            self.restore(back)
            self.resetIdle()
        }
        speechGuard = work
        DispatchQueue.main.asyncAfter(deadline: .now() + limit, execute: work)
    }

    func togglePlayback() {
        if isPlaying {
            player?.stop()
            player = nil
            speechGuard?.cancel(); speechGuard = nil
            isPlaying = false
            listenAfter = Date().addingTimeInterval(0.2)
            let back = replayRestore ?? .listening
            replayRestore = nil
            localVad.reset()
            onPlayingChange?(false)
            restore(back)
            resetIdle()
            return
        }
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
            self.listenAfter = Date().addingTimeInterval(0.2)
            let back = self.replayRestore ?? .listening
            self.replayRestore = nil
            self.localVad.reset()
            self.onPlayingChange?(false)
            self.restore(back)
            self.resetIdle()
        }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.player === player else { return }
            self.player = nil
            self.isPlaying = false
            self.speechGuard?.cancel(); self.speechGuard = nil
            self.listenAfter = Date().addingTimeInterval(0.2)
            let back = self.replayRestore ?? .listening
            self.replayRestore = nil
            self.localVad.reset()
            self.notice = "声音解码失败"
            self.onPlayingChange?(false)
            self.onNotice?()
            self.restore(back)
            self.resetIdle()
        }
    }

    // MARK: - 音频

    private func handleLevel(_ level: Float) {
        guard listening, Date() >= listenAfter else { return }
        guard state == .listening || state == .recognizing || state == .translating else { return }
        onLevel?(level)
        switch localVad.update(level) {
        case .some(.started): beginUpload()
        case .some(.ended): flushLocalSpeech()
        case .none: break
        }
    }

    private func handlePacket(_ data: Data) {
        guard listening else { return }
        // 朗读中：喇叭余音不收
        if state == .speaking { return }
        // 朗读刚放完的一小会儿不急着判断说话，但包要攒着：等会儿开口时从这里补发，开头才不丢
        if Date() < listenAfter {
            unsent.append(data)
            if unsent.count > 15 { unsent.removeFirst(unsent.count - 15) }
            return
        }
        guard state == .listening || state == .recognizing || state == .translating else { return }
        if uploading {
            if let session = session {
                session.sendAudio(data)
            } else {
                // 断线重连期间说的话先攒着（最多 3 秒），连上后补发
                unsent.append(data)
                if unsent.count > 30 { unsent.removeFirst(unsent.count - 30) }
            }
        } else {
            // 没人说话：留着最近 1.5 秒当预卷，不占带宽
            unsent.append(data)
            if unsent.count > 15 { unsent.removeFirst(unsent.count - 15) }
        }
    }

    /// 开口：把刚攒着没发的 1 秒先补发（第一个字不丢），然后改成实时上传
    private func beginUpload() {
        guard !uploading else { return }
        // 还在重连：先不切到上传，包继续攒着，连上以后由“就绪”那里再开
        guard session != nil else { return }
        uploading = true
        speechStartedAt = Date().timeIntervalSince1970
        let preRoll = unsent
        unsent.removeAll()
        // 从最新的包往回挑“有声音的连续一段”（最多 6 包 = 600 毫秒），更早不要：
        // 实测预卷里带一长段环境噪声，识别引擎会把第一个词当噪声吃掉；而开口说的头一两个字
        // 往往轻声（低于开口门限），要往回多看一点才补得回来。安静包（底噪的 1.8 倍以下）一律不要。
        let gate = max(localVad.noiseFloor * 1.8, 0.004)
        var keep: [Data] = []
        for packet in preRoll.reversed() {
            if Capture.rms(ofPacket: packet) >= gate {
                keep.insert(packet, at: 0)
                if keep.count >= 6 { break }
            } else {
                break
            }
        }
        for packet in keep { session?.sendAudio(packet) }
        resetIdle()
        log(String(format: "开口（电平 %.3f，底噪 %.3f），开始上传，补发 %ld 包（攒了 %ld 包）",
                   localVad.lastLevel, localVad.noiseFloor, keep.count, preRoll.count))
    }

    /// 本地判到“说完了”：够响的一段让后端立刻出字；只是轻响的一段直接作废，不去识别
    private func flushLocalSpeech() {
        guard listening, uploading else { return }
        uploading = false
        let wasWeak = localVad.segmentIsWeak
        let peak = localVad.segPeak
        localVad.markFlushed()
        // 隔一拍再切：让已经排队的那一包先发出去，尾巴才不会插到它前面
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.listening else { return }
            let sentAt = Date().timeIntervalSince1970
            if let session = self.session {
                if wasWeak {
                    session.cancelContinuous()
                    self.ignoreSegmentsUntil = sentAt + 0.8
                    self.log(String(format: "轻响了一下（峰值 %.3f），这段不要", peak))
                    return
                }
                if let tail = Capture.shared.takePartialPacket() { session.sendAudio(tail) }
                session.flushContinuous()
                self.flushSentAt = sentAt
                self.log(String(format: "说完（这段 %.1f 秒，峰值 %.3f），切段", sentAt - self.speechStartedAt, peak))
            }
        }
    }

    // MARK: - 闲置

    private func resetIdle() {
        idleWork?.cancel(); idleWork = nil
        idleGen += 1
        let gen = idleGen
        // 带上代号：cancel() 拦不住已经排进队列的旧计时器，旧的那条到点时代号对不上就不执行
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, gen == self.idleGen, self.listening,
                  self.state == .listening, !self.uploading else { return }
            self.pause()
        }
        idleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + idlePause, execute: work)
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

/// 手机本地断句 + 上传闸门：只看能量，按 20 毫秒一块判断“开口 / 说完了”。
/// 阈值跟着环境底噪走（底噪 × 4 算开口，下限 0.012），按实测的 E13 电平定的；峰值不到开口门限 1.8 倍的段当轻响作废；
/// 连说超过 12 秒不停，多半是持续的机器噪声：照切不误，并把底噪抬到这段的平均水平，免得一直误触发。
private final class LocalVad {
    enum Event { case started, ended }

    private(set) var noiseFloor: Float = 0.003
    private var speechDuringCalibration = false
    private(set) var speaking = false
    private(set) var lastLevel: Float = 0
    private var calibrating = true
    private var calibrationUntil: TimeInterval = 0
    private var calibrationSamples: [Float] = []
    private var aboveSince: TimeInterval?
    private var speechStartedAt: TimeInterval = 0
    private var lastSpeechAt: TimeInterval = 0
    private var ignoreUntil: TimeInterval = 0
    private var segSum: Float = 0
    private var segCount = 0

    private let calibrationSeconds: TimeInterval = 0.6
    private let startDelay: TimeInterval = 0.12
    private let minSpeech: TimeInterval = 0.25
    /// 说完 0.6 秒静音就切段
    private let endSilence: TimeInterval = 0.6
    private let maxSpeech: TimeInterval = 12.0

    // 实测 E13：底噪 0.002～0.003，正常说话 0.07；以前下限压到 0.005，一点轻响（0.008）就误触发
    var startThreshold: Float { max(0.009, noiseFloor * 3 + 0.003) }
    private var endThreshold: Float { max(0.008, noiseFloor * 2 + 0.003) }
    /// 这一段够不够响：峰值不到开口门限的 1.8 倍，就算轻响
    var segmentIsWeak: Bool { segPeak < startThreshold * 1.8 }
    private(set) var segPeak: Float = 0

    func reset(now: TimeInterval = Date().timeIntervalSince1970) {
        // 不回到 0.01 重新盲等：沿用上一次量到的底噪，校准改成“边听边校准”。
        // 朗读刚放完、会话刚开始时老爹经常马上接话，以前这 0.6 秒不判断说话，开头就丢了。
        calibrating = true
        speechDuringCalibration = false
        calibrationUntil = now + calibrationSeconds
        calibrationSamples.removeAll(keepingCapacity: true)
        speaking = false
        aboveSince = nil
        speechStartedAt = 0
        lastSpeechAt = 0
        ignoreUntil = 0
        segSum = 0
        segCount = 0
        segPeak = 0
    }

    /// 后端已经切出一段：本地状态归零，别在同一段上补第二刀
    func noteFinal(now: TimeInterval = Date().timeIntervalSince1970) {
        finishCalibrationIfNeeded(now)
        speaking = false
        aboveSince = nil
        lastSpeechAt = now
        ignoreUntil = now + 0.1
    }

    /// 已经发过切段：先闭嘴一小会，等 start 回来
    func markFlushed(now: TimeInterval = Date().timeIntervalSince1970) {
        speaking = false
        aboveSince = nil
        ignoreUntil = now + 0.2
    }

    func update(_ level: Float, now: TimeInterval = Date().timeIntervalSince1970) -> Event? {
        lastLevel = level
        if calibrating {
            // 校准期间照常判断有没有人说话；有人说话的帧不算底噪，超过 0.6 秒就收工
            if level >= startThreshold {
                speechDuringCalibration = true
                finishCalibrationIfNeeded(now)
            } else {
                calibrationSamples.append(max(0, level))
                if now < calibrationUntil { return nil }
                finishCalibrationIfNeeded(now)
            }
        }
        guard now >= ignoreUntil else { return nil }

        if !speaking {
            if level >= startThreshold {
                if aboveSince == nil { aboveSince = now }
                if now - (aboveSince ?? now) >= startDelay {
                    speaking = true
                    speechStartedAt = aboveSince ?? now
                    lastSpeechAt = now
                    segSum = 0
                    segCount = 0
                    segPeak = level
                    return .started
                }
            } else {
                aboveSince = nil
                // 没人说话时跟着环境走：底噪升了阈值跟着升，降了也跟着降
                noiseFloor = min(0.06, max(0.002, noiseFloor * 0.95 + max(level, 0.0005) * 0.05))
            }
            return nil
        }

        segSum += level
        segCount += 1
        if level > segPeak { segPeak = level }
        if level >= endThreshold { lastSpeechAt = now }
        let speechAge = now - speechStartedAt
        guard speechAge >= minSpeech else { return nil }
        if now - lastSpeechAt >= endSilence {
            speaking = false
            aboveSince = nil
            ignoreUntil = now + 0.35
            return .ended
        }
        if speechAge >= maxSpeech {
            speaking = false
            aboveSince = nil
            ignoreUntil = now + 0.35
            if segCount > 0 {
                noiseFloor = max(noiseFloor, min(0.06, (segSum / Float(segCount)) * 0.8))
            }
            return .ended
        }
        return nil
    }

    private func finishCalibrationIfNeeded(_ now: TimeInterval) {
        guard calibrating else { return }
        calibrating = false
        // 校准期间听到有人说话：样本被说话占了，别拿它当底噪，沿用原来的底噪
        if speechDuringCalibration {
            calibrationSamples.removeAll(keepingCapacity: true)
            return
        }
        guard !calibrationSamples.isEmpty else { return }
        // 取 20% 分位，避免把偶尔一声咳嗽当成环境噪声
        let sorted = calibrationSamples.sorted()
        let idx = min(sorted.count - 1, max(0, sorted.count / 5))
        noiseFloor = min(0.04, max(0.003, sorted[idx]))
        calibrationSamples.removeAll(keepingCapacity: true)
    }
}
