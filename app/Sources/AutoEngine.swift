import Foundation
import AVFoundation

/// 自动模式：一次运行只开一条连续 ASR 流。
/// 后端静音会自动切段并继续 streaming，这里按 1.2 秒把 final 聚成一句再翻译。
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
    private var session: AsrSession?
    private var current: Turn?
    private var pendingText = ""
    private var pendingLanguage = ""
    private var pendingProbability: Double = 0
    private let groupGap: TimeInterval = 0.5
    private let idlePause: TimeInterval = 120
    /// ASR 长连接保新：服务器约 1 分钟就踢长连接，20 秒没语音就主动换一条新流，别让说话撞上被踢
    private let streamMaxIdle: TimeInterval = 20
    private var groupWork: DispatchWorkItem?
    private var idleWork: DispatchWorkItem?
    private var speechGuard: DispatchWorkItem?
    private var reconnectWork: DispatchWorkItem?
    private var reconnectAttempts = 0
    /// 本句第一个字听到的时刻，用来在日志里打点各阶段耗时
    private var turnStartedAt: Double = 0
    /// 上一句音频放完的时刻；放完也算“有人声活动”，别把聊天间隙当成流闲置
    private var lastVoiceActivity: Double = 0
    /// 当前这条 ASR 流建立的时刻，配合闲置判定
    private var streamStartedAt: Double = 0
    /// ASR 流定期保新的计时
    private var streamRotateWork: DispatchWorkItem?
    private var player: AVAudioPlayer?
    private var replayRestore: State?
    /// TTS 放完后先闭嘴 0.45 秒，别把喇叭余音当成下一句
    private var listenAfter = Date()
    /// 手机本地断句：不靠后端 0.55 秒静音，车间噪音下也能切段
    private let localVad = LocalVad()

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
        log("录入采样率 \(Int(status.rate)) Hz（E13 蓝牙麦应为 16000）")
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
        turnStartedAt = 0
        streamRotateWork?.cancel(); streamRotateWork = nil
        session?.cancel(); session = nil
        pendingText = ""
        pendingLanguage = ""
        pendingProbability = 0
        current = nil
        player?.stop(); player = nil
        isPlaying = false
        replayRestore = nil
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
                if self.notice == "识别服务断开，重连中" {
                    self.notice = ""
                    self.onNotice?()
                }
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
        streamStartedAt = Date().timeIntervalSince1970
        scheduleStreamRotate()
    }

    /// 服务器约 1 分钟踢一次长连接：20 秒没语音就趁安静主动换一条新流，别让说话撞上被踢
    private func scheduleStreamRotate() {
        streamRotateWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.listening, self.session != nil else { return }
            let now = Date().timeIntervalSince1970
            let idle = now - max(self.lastVoiceActivity, self.streamStartedAt)
            if idle >= self.streamMaxIdle && (self.state == .listening || self.state == .ready || self.state == .paused) {
                self.log("自动：流闲置 \(Int(idle)) 秒，主动换新流防踢")
                self.session?.cancel()
                self.session = nil
                self.localVad.reset()
                self.openSession()
            } else {
                self.scheduleStreamRotate()
            }
        }
        streamRotateWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + streamMaxIdle, execute: work)
    }

    private func scheduleReconnect() {
        reconnectWork?.cancel()
        guard listening, session == nil, state != .paused, state != .ready else { return }
        reconnectAttempts += 1
        // 首次断线 0.5 秒秒回；连续失败逐步退避到 1.5s / 3s，避免断网狂刷
        let delay: TimeInterval = reconnectAttempts == 1 ? 0.5 : (reconnectAttempts == 2 ? 1.5 : 3.0)
        log(String(format: "%.1f 秒后自动重连（第 %d 次）", delay, reconnectAttempts))
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.listening, self.session == nil else { return }
            self.openSession()
        }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func handleSegment(_ transcription: Transcription) {
        guard listening else { return }
        guard state == .listening || state == .recognizing else { return }
        // 后端已经切出一段，本地 VAD 不要在下一拍再补一刀
        localVad.noteFinal()
        let text = transcription.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let language = transcription.language.lowercased()
        guard !text.isEmpty, ["zh", "en", "ms"].contains(language) else { return }
        idleWork?.cancel(); idleWork = nil
        if !pendingText.isEmpty {
            pendingText += language == "zh" ? "" : " "
        }
        pendingText += text
        pendingLanguage = language
        pendingProbability = max(pendingProbability, transcription.probability)
        if turnStartedAt == 0 { turnStartedAt = Date().timeIntervalSince1970 }
        state = .recognizing
        notice = ""
        onStateChange?()
        onNotice?()
        scheduleGroup()
        log("自动听到（\(Engine.langName(language))，+\(Int(Date().timeIntervalSince1970 - (turnStartedAt)))s)：\(text)")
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
        let elapsed = Int(Date().timeIntervalSince1970 - turnStartedAt)
        log("自动成句（\(Engine.langName(language))，距首个字 \(elapsed)s）：\(text)")
        turnStartedAt = 0
        translate(turn)
    }

    private func handleSessionFailure(_ error: Error) {
        guard listening else { return }
        session = nil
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
        log("识别服务断开：\(error.localizedDescription)")
    }

    private func handleWarning(_ message: String) {
        guard listening else { return }
        notice = "识别服务：\(message)"
        onNotice?()
        log("识别服务警告：\(message)")
    }

    // MARK: - 翻译 / 朗读

    private func translate(_ turn: Turn) {
        let terms = Settings.shared.model.termsEnabled
        let started = Date().timeIntervalSince1970
        Backend.shared.translate(text: turn.text, source: turn.source,
                                 targets: [turn.target], terms: terms) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.listening, self.current === turn else { return }
                switch result {
                case .failure(let error):
                    self.state = .listening
                    self.notice = "翻译失败：\(error.localizedDescription)"
                    self.onNotice?()
                    self.onStateChange?()
                    self.resetIdle()
                    self.log("自动：翻译失败 \(error.localizedDescription)（耗时 \(Int(Date().timeIntervalSince1970 - started))s）")
                case .success(let translations):
                    guard let text = translations[turn.target], !text.isEmpty else {
                        self.state = .listening
                        self.notice = "后端没有返回译文"
                        self.onNotice?()
                        self.onStateChange?()
                        self.resetIdle()
                        return
                    }
                    let cost = Int(Date().timeIntervalSince1970 - started)
                    self.log("自动：译文（\(cost)s）：\(text)")
                    turn.translation = text
                    self.onTurnsChange?()
                    // 译文先上屏，TTS 紧跟着合成；合成好直接播，失败就回监听不卡流程
                    Backend.shared.tts(text: text, lang: turn.target,
                                       voice: AutoEngine.voice(for: turn.target),
                                       rate: AutoEngine.rate(for: turn.target),
                                       terms: terms, timeout: 45) { [weak self] ttsResult in
                        DispatchQueue.main.async {
                            guard let self = self, self.listening, self.current === turn else { return }
                            switch ttsResult {
                            case .failure(let error):
                                self.log("自动：朗读失败 \(error.localizedDescription)，直接回监听")
                                self.state = .listening
                                self.notice = ""
                                self.onNotice?()
                                self.onStateChange?()
                                self.resetIdle()
                            case .success(let speech):
                                turn.audio = speech.data
                                self.onTurnsChange?()
                                self.play(speech.data, restore: .listening)
                            }
                        }
                    }
                }
            }
        }
    }

    private func play(_ data: Data, restore: State) {
        guard let player = try? AVAudioPlayer(data: data) else {
            state = restore
            notice = "这段声音放不出来"
            onNotice?()
            onStateChange?()
            resetIdle()
            return
        }
        idleWork?.cancel(); idleWork = nil
        replayRestore = restore
        player.delegate = self
        player.prepareToPlay()
        player.play()
        self.player = player
        isPlaying = true
        state = .speaking
        onPlayingChange?(true)
        onStateChange?()
        let limit = Double(data.count) / 32000.0 + 8.0
        let work = DispatchWorkItem { [weak self, weak player] in
            guard let self = self, let player = player,
                  self.player === player, self.state == .speaking else { return }
            self.player = nil
            self.isPlaying = false
            player.stop()
            self.listenAfter = Date().addingTimeInterval(0.45)
            let back = self.replayRestore ?? .listening
            self.replayRestore = nil
            self.state = back
            self.localVad.reset()
            self.onPlayingChange?(false)
            self.onStateChange?()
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
            listenAfter = Date().addingTimeInterval(0.35)
            let back = replayRestore ?? .listening
            replayRestore = nil
            state = back
            localVad.reset()
            onPlayingChange?(false)
            onStateChange?()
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
            self.listenAfter = Date().addingTimeInterval(0.45)
            let back = self.replayRestore ?? .listening
            self.replayRestore = nil
            self.state = back
            self.localVad.reset()
            self.onPlayingChange?(false)
            self.onStateChange?()
            self.resetIdle()
        }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.player === player else { return }
            self.player = nil
            self.isPlaying = false
            self.speechGuard?.cancel(); self.speechGuard = nil
            self.listenAfter = Date().addingTimeInterval(0.35)
            let back = self.replayRestore ?? .listening
            self.replayRestore = nil
            self.state = back
            self.localVad.reset()
            self.notice = "声音解码失败"
            self.onPlayingChange?(false)
            self.onNotice?()
            self.onStateChange?()
            self.resetIdle()
        }
    }

    // MARK: - 音频

    private func handleLevel(_ level: Float) {
        guard listening, Date() >= listenAfter else { return }
        guard state == .listening || state == .recognizing else { return }
        onLevel?(level)
        if level > 0.02 { lastVoiceActivity = Date().timeIntervalSince1970 }
        if localVad.update(level) {
            flushLocalSpeech()
        }
    }

    /// 本地判到“说完了”：同一条 ASR 流 stop 一下，让后端立刻 final；final 后自动 start
    private func flushLocalSpeech() {
        guard listening, state == .listening || state == .recognizing else { return }
        guard let session = session else { return }
        localVad.markFlushed()
        log("自动：本地静音，切段")
        session.flushContinuous()
    }

    private func handlePacket(_ data: Data) {
        guard listening, Date() >= listenAfter else { return }
        guard state == .listening || state == .recognizing else { return }
        session?.sendAudio(data)
    }

    // MARK: - 闲置

    private func resetIdle() {
        idleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.listening, self.state == .listening else { return }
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

/// 手机本地断句：只判断“开始说话/说完了”，不做降噪。
/// 先听 0.6 秒取噪声底，之后高于阈值 0.12 秒算开口；
/// 低于结束阈值连续 1.0 秒算说完；连续说超过 12 秒也强制切段，
/// 防止车间噪音把 VAD 一直撑住，重演后端 30 秒才切的问题。
private final class LocalVad {
    private var noiseFloor: Float = 0.01
    private var calibrating = true
    private var calibrationUntil: TimeInterval = 0
    private var calibrationSamples: [Float] = []
    private var speaking = false
    private var aboveSince: TimeInterval?
    private var speechStartedAt: TimeInterval = 0
    private var lastSpeechAt: TimeInterval = 0
    private var ignoreUntil: TimeInterval = 0

    private let calibrationSeconds: TimeInterval = 0.6
    private let startDelay: TimeInterval = 0.12
    private let minSpeech: TimeInterval = 0.30
    /// 说完 0.6 秒静音就切段（车间实测 1.0 秒太拖节奏；0.6 秒够分句又不切碎）
    private let endSilence: TimeInterval = 0.6
    private let maxSpeech: TimeInterval = 12.0

    func reset(now: TimeInterval = Date().timeIntervalSince1970) {
        noiseFloor = 0.01
        calibrating = true
        calibrationUntil = now + calibrationSeconds
        calibrationSamples.removeAll(keepingCapacity: true)
        speaking = false
        aboveSince = nil
        speechStartedAt = 0
        lastSpeechAt = 0
        ignoreUntil = 0
    }

    /// 后端已经切出一段：本地状态归零，别在同一句上补第二刀
    func noteFinal(now: TimeInterval = Date().timeIntervalSince1970) {
        finishCalibrationIfNeeded(now)
        speaking = false
        aboveSince = nil
        lastSpeechAt = now
        ignoreUntil = now + 0.2
    }

    /// 已经发过切段：先闭嘴一小会，等 start 回来
    func markFlushed(now: TimeInterval = Date().timeIntervalSince1970) {
        speaking = false
        aboveSince = nil
        ignoreUntil = now + 0.4
    }

    func update(_ level: Float, now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        if calibrating {
            calibrationSamples.append(max(0, level))
            if now < calibrationUntil { return false }
            finishCalibrationIfNeeded(now)
        }
        guard now >= ignoreUntil else { return false }

        let startThreshold = max(0.03, noiseFloor * 2.2 + 0.005)
        let endThreshold = max(0.02, noiseFloor * 1.5 + 0.004)

        if !speaking {
            if level >= startThreshold {
                if aboveSince == nil { aboveSince = now }
                if now - (aboveSince ?? now) >= startDelay {
                    speaking = true
                    speechStartedAt = aboveSince ?? now
                    lastSpeechAt = now
                }
            } else {
                aboveSince = nil
                // 只在安静时慢慢跟环境，避免把一句话的尾音当成噪声底
                noiseFloor = min(0.04, noiseFloor * 0.97 + max(level, 0.001) * 0.03)
            }
            return false
        }

        if level >= endThreshold { lastSpeechAt = now }
        let speechAge = now - speechStartedAt
        if speechAge >= minSpeech {
            if now - lastSpeechAt >= endSilence || speechAge >= maxSpeech {
                speaking = false
                aboveSince = nil
                ignoreUntil = now + 0.35
                return true
            }
        }
        return false
    }

    private func finishCalibrationIfNeeded(_ now: TimeInterval) {
        guard calibrating else { return }
        calibrating = false
        guard !calibrationSamples.isEmpty else {
            noiseFloor = 0.01
            return
        }
        // 取 20% 分位，避免把偶尔一声咳嗽当成环境噪声
        let sorted = calibrationSamples.sorted()
        let idx = min(sorted.count - 1, max(0, sorted.count / 5))
        noiseFloor = min(0.04, max(0.003, sorted[idx]))
        calibrationSamples.removeAll(keepingCapacity: true)
    }
}
