import Foundation
import AVFoundation

/// 自动模式：一直听，按识别到的语言走播报路线。
/// 完全独立于手动 Engine，手动模式的回合、状态、翻译逻辑不受影响。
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
    private var inUtterance = false
    private var session: AsrSession?
    private var current: Turn?
    private var preRoll: [Data] = []
    private let preRollLimit = 25          // 0.5 秒预录，别把第一个字切掉
    private let silenceGap: TimeInterval = 1.2
    private let idlePause: TimeInterval = 120
    private let resultTimeout: TimeInterval = 12
    private var silenceWork: DispatchWorkItem?
    private var idleWork: DispatchWorkItem?
    private var resultWork: DispatchWorkItem?
    private var speechGuard: DispatchWorkItem?
    private var reconnectWork: DispatchWorkItem?
    private var player: AVAudioPlayer?
    /// 重播时记下播放前的状态；放完要回到待开始/暂停，而不是假装在监听
    private var replayRestore: State?
    /// TTS 放完后先闭嘴 0.45 秒，别把喇叭余音当成下一句
    private var listenAfter = Date()

    private override init() { super.init() }

    var canResume: Bool { listening && state == .paused }

    var targetLang: String {
        let value = Settings.shared.model.autoBroadcastTarget
        return value == "en" ? "en" : "ms"
    }

    // MARK: - 开关

    /// 进自动页时只准备，不录音；等用户点“开始自动”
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
        log("自动模式待开始")
    }

    func start() {
        guard !listening, state == .ready else { return }
        listening = true
        turns.removeAll()
        current = nil
        preRoll.removeAll()
        inUtterance = false
        session?.cancel()
        session = nil
        notice = ""
        state = .listening
        listenAfter = Date()
        onTurnsChange?()
        onStateChange?()
        onNotice?()
        Capture.setupSession()
        SoundBoard.shared.startKeepingAlive()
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
            SoundBoard.shared.stopKeepingAlive()
            Capture.shared.shutdown()
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            log("启动失败：\(error.localizedDescription)")
            onNotice?()
            onStateChange?()
            return
        }
        openSession()          // 先把识别连接预热，等真正说话时不用现连
        resetIdle()
        log("自动模式开始，中文→\(Engine.langName(targetLang))")
    }

    func stop() {
        cleanup()
        Capture.shared.shutdown()
        SoundBoard.shared.stopKeepingAlive()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        listening = false
        state = .ready
        notice = ""
        onPlayingChange?(false)
        onStateChange?()
        onNotice?()
        log("自动模式停止")
    }

    func pause() {
        guard listening, state != .paused, state != .ready else { return }
        cleanup()
        Capture.shared.stop()
        state = .paused
        notice = ""
        onPlayingChange?(false)
        onStateChange?()
        onNotice?()
        log("自动模式：2 分钟没人说话，暂停")
    }

    func resume() {
        guard canResume else { return }
        do {
            try Capture.shared.start(channel: 0, onPacket: { [weak self] data in
                DispatchQueue.main.async { self?.handlePacket(data) }
            }, onLevel: { [weak self] level in
                DispatchQueue.main.async { self?.handleLevel(level) }
            })
        } catch {
            state = .paused
            notice = "继续失败：\(error.localizedDescription)"
            onNotice?()
            onStateChange?()
            return
        }
        state = .listening
        notice = ""
        preRoll.removeAll()
        listenAfter = Date()
        openSession()
        onStateChange?()
        onNotice?()
        resetIdle()
        log("自动模式继续")
    }

    private func cleanup() {
        silenceWork?.cancel(); silenceWork = nil
        idleWork?.cancel(); idleWork = nil
        resultWork?.cancel(); resultWork = nil
        speechGuard?.cancel(); speechGuard = nil
        reconnectWork?.cancel(); reconnectWork = nil
        session?.cancel(); session = nil
        inUtterance = false
        current = nil
        preRoll.removeAll()
        player?.stop(); player = nil
        isPlaying = false
    }

    // MARK: - 预连接 / 重连

    private func openSession() {
        guard listening, session == nil else { return }
        let s = AsrSession()
        session = s
        s.start { [weak self] result in
            DispatchQueue.main.async { self?.handleResult(result) }
        }
        log("自动：预连接识别")
    }

    private func scheduleReconnect() {
        reconnectWork?.cancel()
        guard listening, session == nil, state != .paused, state != .ready else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.listening, self.session == nil else { return }
            self.openSession()
        }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    // MARK: - 听

    private func handleLevel(_ level: Float) {
        guard listening, Date() >= listenAfter else { return }
        if state == .listening || state == .recognizing {
            onLevel?(level)
        }
        if inUtterance {
            if level > Settings.shared.model.speechThreshold { scheduleSilence() }
            return
        }
        guard state == .listening else { return }
        if level > Settings.shared.model.speechThreshold {
            idleWork?.cancel(); idleWork = nil
            beginUtterance()
            scheduleSilence()
        }
    }

    private func handlePacket(_ data: Data) {
        guard listening, Date() >= listenAfter else { return }
        if inUtterance {
            session?.sendAudio(data)
        } else if state == .listening {
            preRoll.append(data)
            if preRoll.count > preRollLimit {
                preRoll.removeFirst(preRoll.count - preRollLimit)
            }
        }
    }

    private func beginUtterance() {
        guard !inUtterance, listening, state == .listening else { return }
        if session == nil { openSession() }
        guard let s = session else { return }
        inUtterance = true
        state = .recognizing
        notice = ""
        onStateChange?()
        onNotice?()
        let buffered = preRoll
        preRoll.removeAll()
        for packet in buffered { s.sendAudio(packet) }
        scheduleSilence()
        log("自动：听到声音，开始识别")
    }

    private func scheduleSilence() {
        silenceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.finishUtterance() }
        silenceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + silenceGap, execute: work)
    }

    private func finishUtterance() {
        guard inUtterance, let s = session else { return }
        inUtterance = false
        silenceWork?.cancel(); silenceWork = nil
        s.finish()
        resultWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.listening, self.state == .recognizing else { return }
            s.cancel()
            self.session = nil
            self.state = .listening
            self.notice = "识别超时，先继续听"
            self.onNotice?()
            self.onStateChange?()
            self.scheduleReconnect()
            self.resetIdle()
            self.log("自动：识别超时")
        }
        resultWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + resultTimeout, execute: work)
    }

    private func handleResult(_ result: Result<Transcription, Error>) {
        resultWork?.cancel(); resultWork = nil

        // 待机时预连接的会话失败：清掉，过两秒重连；不要影响下一次说话
        if state != .recognizing {
            session = nil
            guard listening, state != .paused, state != .ready else { return }
            notice = "识别连接断开，正在重连"
            onNotice?()
            onStateChange?()
            scheduleReconnect()
            log("自动：预连接失败，重连")
            return
        }

        silenceWork?.cancel(); silenceWork = nil
        inUtterance = false
        session = nil

        switch result {
        case .failure(let error):
            state = .listening
            notice = "识别失败：\(error.localizedDescription)"
            onNotice?()
            onStateChange?()
            scheduleReconnect()
            resetIdle()
            log("自动：识别失败 \(error.localizedDescription)")
        case .success(let transcription):
            let text = transcription.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let language = transcription.language.lowercased()
            guard !text.isEmpty, ["zh", "en", "ms"].contains(language) else {
                state = .listening
                notice = "没听清或语言不确定，先跳过"
                onNotice?()
                onStateChange?()
                scheduleReconnect()
                resetIdle()
                log("自动：没听清或语言不确定，跳过")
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
            openSession()          // 翻译/朗读期间把下一句的连接也预热
            log("自动听到（\(Engine.langName(language))）：\(text)")
            translate(turn)
        }
    }

    // MARK: - 翻译 / 朗读

    private func translate(_ turn: Turn) {
        let terms = Settings.shared.model.termsEnabled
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
                    self.log("自动：翻译失败 \(error.localizedDescription)")
                case .success(let translations):
                    guard let text = translations[turn.target], !text.isEmpty else {
                        self.state = .listening
                        self.notice = "后端没有返回译文"
                        self.onNotice?()
                        self.onStateChange?()
                        self.resetIdle()
                        return
                    }
                    turn.translation = text
                    self.onTurnsChange?()
                    self.requestSpeech(turn)
                }
            }
        }
    }

    private func requestSpeech(_ turn: Turn) {
        let wait: TimeInterval = turn.target == "ms" ? 20 : 45
        Backend.shared.tts(text: turn.translation, lang: turn.target,
                           voice: AutoEngine.voice(for: turn.target),
                           rate: AutoEngine.rate(for: turn.target),
                           terms: Settings.shared.model.termsEnabled,
                           timeout: wait) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.listening, self.current === turn else { return }
                switch result {
                case .failure(let error):
                    self.state = .listening
                    self.notice = "朗读失败：\(error.localizedDescription)"
                    self.onNotice?()
                    self.onStateChange?()
                    self.resetIdle()
                    self.log("自动：朗读失败 \(error.localizedDescription)")
                case .success(let speech):
                    turn.audio = speech.data
                    self.onTurnsChange?()
                    self.play(speech.data, restore: .listening)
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
        preRoll.removeAll()
        idleWork?.cancel(); idleWork = nil
        resultWork?.cancel(); resultWork = nil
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
            self.notice = "声音解码失败"
            self.onPlayingChange?(false)
            self.onNotice?()
            self.onStateChange?()
            self.resetIdle()
        }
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
