import Foundation
import AVFoundation
import MediaPlayer
import UIKit

/// 状态机：按键 → 听谁 → 识别 → 翻译 → 朗读 → 待命。所有状态都在主线程改
final class Engine: NSObject, AVAudioPlayerDelegate {
    static let shared = Engine()

    enum State: String {
        case idle = "待命"
        case listeningMe = "在听我说"
        case listeningThem = "在听对方说"
        case transcribing = "识别中"
        case translating = "翻译中"
        case speaking = "朗读中"
    }

    enum Who { case me, them }
    enum Key { case me, them, aux }
    /// 单耳机键的三种手势；各管哪一侧由 设置 → 耳机手势 决定
    enum Gesture {
        case single, double, triple
        var label: String {
            switch self {
            case .single: return "单击"
            case .double: return "双击"
            case .triple: return "三击"
            }
        }
    }

    final class Turn {
        let who: Who
        var source = ""
        var text = ""
        var translations: [String: String] = [:]
        var spokenLang = ""
        /// 这一句合成好的朗读音频；每一栏各存各的，点自己那栏的 ▶ 就放自己的
        var audio: Data?
        init(who: Who) { self.who = who }
    }

    private(set) var state: State = .idle
    private(set) var turns: [Turn] = []
    private(set) var logs: [String] = []

    var onStateChange: ((State) -> Void)?
    var onLevel: ((Float) -> Void)?
    var onLog: (() -> Void)?
    /// 哪一栏正在放声音；nil = 没在放。页面用它切换 ▶/■
    private(set) var playingWho: Who?
    var onPlaybackChange: ((Who?) -> Void)?

    private var current: Turn?
    private var asr: AsrSession?
    /// 离线模式录下的 16k 采样（线程安全）
    private let offlineCollector = OfflineAudioCollector()
    private var speaker: AVAudioPlayer?
    private var announcer: AVAudioPlayer?
    private var lastTheirLanguage = "ms"
    private var lastEvent: [Key: Double] = [:]
    private var lastPress: [Key: Double] = [:]
    private var pendingWork: DispatchWorkItem?
    private var routeWork: DispatchWorkItem?
    private var speakGuard: DispatchWorkItem?
    private var started = false
    /// 点过“退出”以后就是停止状态：不占音频、不响应按键
    private(set) var isDormant = false
    /// 蓝牙麦手动模式：空闲时是否已退回 A2DP 媒体待命（等单击耳机键；下一句开始再切回 HFP 麦）
    private var bluetoothStandbyActive = false
    /// 设置页显示用：现在选的是不是蓝牙麦、是否在蓝牙媒体待命
    var bluetoothMicSelected: Bool { usesBluetoothMic }
    var isBluetoothStandby: Bool { bluetoothStandbyActive }
    /// 人在自动模式页时手动引擎整体让位：媒体键不唤醒手动，转给自动模式处理
    var suspendedForAuto = false
    /// 自动模式把“播放/暂停”接过去了；置 nil 表示手动引擎自己处理
    var autoMediaKeyHandler: ((String) -> Void)?

    private override init() { super.init() }

    // MARK: - 启动

    func start() {
        guard !started else { return }
        started = true
        applySession()
        if Settings.shared.model.offlineMode {
            // 手动离线也提前预热识别和翻译模型，避免第一句冷启动
            OfflineASR.shared.prewarm()
            OfflineTranslationService.shared.prewarm()
        }
        Capture.requestMicPermission { [weak self] granted in
            guard let self = self else { return }
            if granted {
                // 权限刚给：再配一次，把热麦点着；万一之前已经空转过，重装一遍
                self.applySession()
                Capture.shared.restartEngine()
            } else {
                self.log("麦克风权限没开：设置 → 隐私与安全性 → 麦克风 → 译口袋")
            }
        }
        registerKeys()
        if bluetoothStandbyActive {
            publishNowPlaying(subtitle: "译口袋 · 按耳机键开始")
        } else {
            publishNowPlaying()
        }

        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let self = self else { return }
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            switch type {
            case .began:
                if self.state != .idle {
                    self.abort(tone: nil)
                    self.log("被打断了（来电之类），回到待命")
                }
            case .ended:
                if !self.isDormant {
                    self.applySession()
                    self.publishNowPlaying()
                    self.log("打断结束，音频恢复了")
                }
            @unknown default:
                break
            }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            // 插拔麦/蓝牙切换会连着来几条通知，合一次处理；按新格式重装 tap。
            // 手动休眠时也要处理：自动模式正开着录音，蓝牙 HFP 握手完成切路由后必须重装，
            // 否则自动模式一直拿着切换前的旧路由（iPhone 麦）录。
            let autoRunning = self.autoMediaKeyHandler != nil && self.suspendedForAuto
            guard !self.isDormant || autoRunning else { return }
            self.routeWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                guard !self.isDormant || (self.suspendedForAuto && self.autoMediaKeyHandler != nil) else { return }
                Capture.shared.restartEngine()
                self.log("音频设备变了：" + Capture.inputDescription())
            }
            self.routeWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        }
        center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            self.applySession()
            SoundBoard.shared.startKeepingAlive()
        }
        if bluetoothStandbyActive {
            log("已启动。蓝牙麦待命（A2DP 媒体通道），开始时自动切回 HFP 麦")
        } else {
            log("已启动。麦克风：" + Capture.inputDescription())
        }
    }

    /// 设置改了以后重新配一遍音频会话
    func applySession() {
        guard !isDormant else { return }
        Capture.setupSession()
        // 选的是蓝牙麦：空闲时不占 HFP 麦（占着它 E13 固件会把单击当成挂断自己吞掉），退回 A2DP 媒体待命
        if usesBluetoothMic && state == .idle {
            enterBluetoothStandby("空闲")
            return
        }
        bluetoothStandbyActive = false
        SoundBoard.shared.startKeepingAlive()
        // 前台时把麦克风点着：后台按键才能直接接上，不用新开录音
        let hot = Capture.shared.arm()
        log(hot ? "麦克风已保持待命（后台按键可用）" : "麦克风待命没开起来（可能是后台或没给权限）")
    }

    /// 现在选的录入麦是不是蓝牙 HFP 麦。
    /// 待命退回 .playback 后 availableInputs/currentRoute 都没有输入，只能靠上次配会话记下的；
    /// 那次没记到（比如启动时眼镜还没连上）就看设置里选的 UID（HFP 麦 UID 形如 xx:xx-tsco）。
    private var usesBluetoothMic: Bool {
        guard Settings.shared.model.allowBluetoothMic else { return false }
        if Capture.selectedIsBluetoothMic { return true }
        if Capture.currentRouteIsBluetoothInput() { return true }
        // 待命退回 .playback 后 availableInputs 可能查不到输入；按实际选中的端口类型判断，不猜 UID 字符串
        return Capture.isBluetoothPort(Capture.pickedInput())
    }

    /// 蓝牙麦手动模式待命：退回 A2DP（.playback，不占 HFP 麦）+ 静音保活 + NowPlaying。
    /// 占着 HFP 时 E13 固件把单击当成“挂断”自己吞掉，单击镜腿没反应；退回音乐态才能收到“播放/暂停”
    private func enterBluetoothStandby(_ reason: String) {
        let already = bluetoothStandbyActive
        bluetoothStandbyActive = true
        speakGuard?.cancel()
        Capture.shared.shutdown()
        Capture.setupAutoStandbySession()
        SoundBoard.shared.startKeepingAlive()
        publishNowPlaying(subtitle: "译口袋 · 按耳机键开始")
        if !already { log("蓝牙麦待命（\(reason)）：退回 A2DP 媒体通道，单击耳机键开始") }
    }

    /// 一句结束后回到蓝牙媒体待命；休眠、自动模式页让位、非蓝牙麦时不切
    private func settleBluetoothStandby() {
        guard !isDormant, !suspendedForAuto, usesBluetoothMic else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self = self, !self.isDormant, !self.suspendedForAuto,
                  self.state == .idle, self.usesBluetoothMic else { return }
            self.enterBluetoothStandby("一句结束")
        }
    }

    /// 设置页改了声音设备/麦克风之后调用：手动模式按新配置重配会话；自动模式页维持原逻辑
    func audioSettingsChanged() {
        if suspendedForAuto {
            Capture.setupSession()
            Capture.shared.restartEngine()
            return
        }
        guard !isDormant else {
            Capture.setupSession()
            return
        }
        if state != .idle {
            // 正在一句里：先更新会话和热麦，等这一句结束再按新配置落到待命
            Capture.setupSession()
            Capture.shared.restartEngine()
            return
        }
        let wasRunning = Capture.shared.isHotRunning
        applySession()
        // 切麦克风/改设置时热麦已经在跑：立刻按新输入重装 tap，不用等路由通知那 0.4 秒
        if wasRunning { Capture.shared.restartEngine() }
    }

    /// 设置页“试音 5 秒”：蓝牙麦待命时音频会话是 .playback，试音前临时切回录音会话（HFP）
    func prepareForTest() {
        guard !suspendedForAuto, !isDormant, state == .idle else { return }
        Capture.setupSession()
        bluetoothStandbyActive = false
    }

    /// 试音结束：蓝牙麦模式退回 A2DP 待命，别把眼镜留在通话态
    func finishTest() {
        guard !suspendedForAuto, !isDormant, state == .idle else { return }
        Capture.shared.shutdown()
        if usesBluetoothMic {
            enterBluetoothStandby("试音结束")
        } else {
            applySession()
        }
    }

    /// 按需启动：用完点“退出”，把后台保活关掉，手机不再发热
    func sleep() {
        guard !isDormant else { return }
        isDormant = true
        bluetoothStandbyActive = false
        abort(tone: nil)
        SoundBoard.shared.stopKeepingAlive()
        // 先把热麦关掉，再放开音频会话
        Capture.shared.shutdown()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        // 放开 Now Playing，耳机键回到系统音乐那边（老爹点退出后按键能放歌，就是这个状态）
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        log("已停止，后台保活关掉了。再用请点右上角『恢复』")
        onStateChange?(state)
    }

    func wake() {
        guard isDormant else { return }
        isDormant = false
        SoundBoard.shared.startKeepingAlive()
        if usesBluetoothMic {
            // 选了蓝牙麦：恢复后也退回 A2DP 媒体待命，单击耳机键才会送进来；开始时自动切回 HFP 麦
            enterBluetoothStandby("已恢复")
            log("已恢复，蓝牙媒体待命，可以按耳机键了")
            onStateChange?(state)
            return
        }
        bluetoothStandbyActive = false
        Capture.setupSession()
        let hot = Capture.shared.arm()
        if !hot {
            // 麦克风没起来：回到未开启，别让界面假装已开启，也避免在半坏状态下闪退
            isDormant = true
            SoundBoard.shared.stopKeepingAlive()
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            log("开启失败：麦克风没起来，先回到未开启；请到诊断页看日志")
            onStateChange?(state)
            return
        }
        publishNowPlaying()
        log("已恢复，麦克风保持待命，可以按耳机键了")
        onStateChange?(state)
    }

    private func registerKeys() {
        // 老接口也打开：锁屏或后台时媒体键更稳
        UIApplication.shared.beginReceivingRemoteControlEvents()
        let center = MPRemoteCommandCenter.shared()
        func bind(_ command: MPRemoteCommand, _ commandID: String, _ name: String) {
            command.isEnabled = true
            command.addTarget { [weak self] _ in
                DispatchQueue.main.async {
                    self?.log("耳机键：收到\(name)")
                    self?.handleRemoteCommand(commandID, name: name)
                }
                return .success
            }
        }
        bind(center.togglePlayPauseCommand, "playPause", "播放/暂停")
        bind(center.playCommand, "playPause", "播放")
        bind(center.pauseCommand, "playPause", "暂停")
        bind(center.nextTrackCommand, "next", "下一曲")
        bind(center.previousTrackCommand, "previous", "上一曲")
    }

    // MARK: - 耳机手势 / 校准

    private var calibrationHandler: ((String) -> Void)?
    private(set) var isCalibrating = false

    func startGestureCalibration(_ handler: @escaping (String) -> Void) {
        calibrationHandler = handler
        isCalibrating = true
        log("手势校准：请按耳机…")
    }

    func cancelGestureCalibration() {
        calibrationHandler = nil
        isCalibrating = false
    }

    /// 耳机发来的命令 → 设置里校准的“手指手势” → 我说/对方说/不响应
    private func handleRemoteCommand(_ commandID: String, name: String) {
        if isCalibrating {
            log("手势校准：收到 \(name)")
            calibrationHandler?(commandID)
            return
        }
        // 自动模式页在前台：媒体键绝不唤醒手动引擎，整个转给自动模式
        if suspendedForAuto {
            log("耳机键：\(name)（转给自动模式）")
            autoMediaKeyHandler?(commandID)
            return
        }
        let model = Settings.shared.model
        let gesture: Gesture
        if commandID == model.commandForDouble {
            gesture = .double
        } else if commandID == model.commandForTriple {
            gesture = .triple
        } else if (commandID == "previous" || commandID == "next"),
                  (model.commandForTriple == "next" || model.commandForTriple == "previous") {
            // 左右耳切歌有时一侧发上一曲、一侧发下一曲；未单独分配给双击时，统一按三击/切歌侧处理
            gesture = .triple
            log("耳机键：\(name)（按三击/切歌处理）")
        } else {
            log("耳机键：\(name)（没有分配手势）")
            return
        }
        let action: String
        switch gesture {
        case .double: action = model.gestureDoubleAction
        case .triple: action = model.gestureTripleAction
        case .single: action = "none"
        }
        guard action != "none" else {
            log("耳机手势：\(gesture.label) → 不响应")
            return
        }
        let who: Who = action == "them" ? .them : .me
        log("耳机手势：\(gesture.label) → \(who == .me ? "我说" : "对方说")")
        keyPressed(who == .me ? .me : .them)
    }

    /// 让系统把这个 App 当成“正在放音乐的 App”，锁屏后耳机的媒体键才会送到这里
    func publishNowPlaying(subtitle: String = "播放/暂停 我说 · 下一曲 对方说") {
        let info: [String: Any] = [
            MPMediaItemPropertyTitle: "译口袋",
            MPMediaItemPropertyArtist: subtitle,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = .playing
    }

    // MARK: - 按键

    /// 听完再按一下后等多久结束（同一次等待也用来区分双击取消），可在 设置 → 识别微调 里调
    private var keyStopDelay: TimeInterval {
        Double(max(150, min(800, Settings.shared.model.manualKeyStopDelayMs))) / 1000.0
    }

    func keyPressed(_ key: Key) {
        // 自动模式页在前台：手动引擎完全让位，键给自动模式
        if suspendedForAuto {
            autoMediaKeyHandler?(key == .me ? "playPause" : "next")
            return
        }
        if isDormant {
            // 按了就自动开启，别让人再去找“开启”按钮
            wake()
        }
        let now = Date().timeIntervalSince1970
        // 同一下键系统偶尔会连发两次（比如“播放”和“播放/暂停”各来一次），吞掉
        if let last = lastEvent[key], now - last < 0.12 { return }
        lastEvent[key] = now

        // 朗读中按任意键：先停朗读
        if state == .speaking { stopSpeaking(); return }

        // 按键结束等待时间内连按两下：取消
        if let last = lastPress[key], now - last < keyStopDelay {
            lastPress[key] = 0
            pendingWork?.cancel()
            doublePressed(key)
            return
        }
        lastPress[key] = now

        switch state {
        case .idle where key == .aux:
            // 待命时辅助键要等一下，看是不是想连按两下切换对方语言
            scheduleSingle(key)
        case .idle, .transcribing, .translating:
            singlePressed(key)
        default:
            // 正在听：等一小会儿，分清“说完了”和“取消”
            scheduleSingle(key)
        }
    }

    private func scheduleSingle(_ key: Key) {
        pendingWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.singlePressed(key) }
        pendingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + keyStopDelay, execute: work)
    }

    private func singlePressed(_ key: Key) {
        switch state {
        case .idle:
            if key == .aux { replayLast() } else { beginTurn(key == .them ? .them : .me, auto: false) }
        case .listeningMe, .listeningThem:
            finishListening()
        case .transcribing, .translating:
            abort(tone: .cancelled)
        case .speaking:
            break
        }
    }

    private func doublePressed(_ key: Key) {
        switch state {
        case .listeningMe, .listeningThem, .transcribing, .translating:
            abort(tone: .cancelled)
        case .idle:
            if key == .aux { cycleTheirLanguage() }
        case .speaking:
            break
        }
    }

    // MARK: - 一个回合

    private func beginTurn(_ who: Who, auto: Bool) {
        guard state == .idle else { return }
        guard Settings.shared.model.offlineMode || Settings.shared.isConfigured else {
            log("还没填 Key，先到 设置 → 连接 里填")
            SoundBoard.shared.play(.error)
            return
        }
        // 上一回合的识别对象已经用完，先清掉，免得提示音期间点结束时拿到旧连接
        asr = nil
        let listening: State = who == .me ? State.listeningMe : State.listeningThem
        let turn = Turn(who: who)
        current = turn
        turns.append(turn)
        if turns.count > 50 { turns.removeFirst(turns.count - 50) }
        // 先只改内部状态：界面刷新（两栏对话区按历史重建）放到开麦之后，
        // 手快时开头一两个音节才不会漏在界面刷新那段时间里
        state = listening
        bluetoothStandbyActive = false

        let announce: () -> Void = { [weak self] in
            guard let self = self else { return }
            self.onStateChange?(listening)
            if !self.isDormant { self.publishNowPlaying() }
        }
        // 蓝牙麦待命时先切回 HFP 并等路由到位（最多 2 秒），再开麦；内置麦立即通过
        let begin: (Bool) -> Void = { [weak self] needAnnounce in
            guard let self = self, self.current === turn, self.state == listening else { return }
            // 先把麦克风开起来（Capture.start 在前、界面刷新在后），再刷新界面、响提示音
            self.openMic(who, turn: turn)
            guard self.current === turn, self.state == listening else { return }
            self.log(auto ? "自动接着听对方" : (who == .me ? "开始听我说" : "开始听对方说"))
            if needAnnounce { announce() }
            let tone: SoundBoard.Tone = who == .me ? .startMe : .startThem
            // 电脑版同款：提示音照放，但播放期间采集到的声音换成静音，不让“嘀”声进识别音频。
            // 离线手动保持 0.15 秒不变；在线手动用 设置 → 识别微调 里的值（默认 10 毫秒），
            // 避免提示音刚结束就开口时把第一个字抹掉。
            let cueTail: TimeInterval
            if Settings.shared.model.offlineMode {
                cueTail = 0.15
            } else {
                let ms = max(0, min(300, Settings.shared.model.remoteCueTailMs))
                cueTail = Double(ms) / 1000.0
            }
            Capture.shared.gateCue(seconds: SoundBoard.shared.duration(of: tone), extraTail: cueTail)
            SoundBoard.shared.play(tone)
        }
        if usesBluetoothMic {
            log("切回蓝牙麦（HFP）…")
            announce() // 蓝牙切换最多 2 秒，界面先更新不干等；begin 里不再重复刷新
            Capture.prepareForStart { begin(false) }
        } else {
            begin(true)
        }
    }

    private func openMic(_ who: Who, turn: Turn) {
        let settings = Settings.shared.model
        let channel = who == .me ? settings.myChannel : settings.theirChannel
        if settings.offlineMode {
            offlineCollector.reset()
            do {
                try Capture.shared.start(
                    channel: channel,
                    onPacket: { _ in },
                    onLevel: { [weak self] level in DispatchQueue.main.async { self?.onLevel?(level) } },
                    onSamples: { [weak self] samples in self?.offlineCollector.append(samples) })
            } catch {
                log("录音启动失败：\(error.localizedDescription)")
                abort(tone: .error)
                return
            }
            log("麦克风（离线）：" + Capture.inputDescription())
            return
        }
        let session = AsrSession()
        asr = session
        // 电脑版同款：手动一轮在 start 后先补一段纯静音，再送真实麦克风声音。
        // 后端录音器按块判断起录/预卷，没有干净的静音前导会吃掉开头几个字；
        // 毫秒数在 设置 → 识别微调 里可调（默认 350 毫秒）。
        let leadMs = max(0, min(2000, Settings.shared.model.remoteLeadSilenceMs))
        session.sendSilence(seconds: Double(leadMs) / 1000.0)
        do {
            // 先开麦（Capture.start 几条语句内把麦克风点着），再去连识别服务；
            // 连接期间录到的包会排在 AsrSession 的发送队列里，连上后按顺序补发
            try Capture.shared.start(
                channel: channel,
                onPacket: { data in session.sendAudio(data) },
                onLevel: { [weak self] level in DispatchQueue.main.async { self?.onLevel?(level) } })
        } catch {
            log("录音启动失败：\(error.localizedDescription)")
            abort(tone: .error)
            return
        }
        session.start { [weak self, weak session] result in
            DispatchQueue.main.async {
                guard let self = self, let session = session, self.asr === session else { return }
                self.handleResult(result)
            }
        }
        log("麦克风：" + Capture.inputDescription())
    }

    /// 屏幕按钮松开（按住说话）：立刻结束这一句，不等双击窗口
    func endTurnNow() {
        pendingWork?.cancel()
        if state == .listeningMe || state == .listeningThem {
            finishListening()
        }
    }

    /// 说完了：停录音，等识别结果。有没有听到内容交给后端判断（final 或 turn_end）
    private func finishListening() {
        if Settings.shared.model.offlineMode {
            finishListeningOffline()
            return
        }
        // 先把攒着不够一包的尾巴（最多半秒）交出去，再停麦，最后一个字不会卡在半包里
        if let tail = Capture.shared.takePartialPacket() { asr?.sendAudio(tail) }
        Capture.shared.stop()
        guard let session = asr else {
            abort(tone: .cancelled)
            return
        }
        // 电脑版同款：stop 前补尾静音，让后端录音器把最后几个字完整收尾；
        // 毫秒数在 设置 → 识别微调 里可调（默认 1350 毫秒）。
        let tailMs = max(0, min(5000, Settings.shared.model.remoteTailSilenceMs))
        session.sendSilence(seconds: Double(tailMs) / 1000.0)
        setState(.transcribing)
        SoundBoard.shared.play(.received)
        session.finish()
    }

    /// 离线手动模式：停麦后把整段 16k 音频交给 Whisper 识别
    private func finishListeningOffline() {
        // 先把队列里已采到的音频块和 RNNoise 前瞻尾巴全部交出来，再停采，避免最后几个字被截掉
        Capture.shared.finishSamples()
        setState(.transcribing)
        SoundBoard.shared.play(.received)
        guard let turn = current else {
            abort(tone: .cancelled)
            return
        }
        let samples = offlineCollector.snapshot()
        offlineCollector.reset()
        guard samples.count >= 1600 else {
            log("离线识别：没听到声音")
            abort(tone: .error)
            return
        }
        if samples.count >= 16000 * 30 {
            log("离线录音已到 30 秒上限，后面的内容没有录进去")
        }
        log(String(format: "离线识别中（%.1f 秒音频）…", Double(samples.count) / 16000.0))
        // “我说”按设计是中文，用中文提示+热词提高准确度；
        // “对方说”和远端模式一致，不固定语种，由 Whisper 自动识别中文/英语/马来语
        let hint: String? = turn.who == .me ? "zh" : nil
        OfflineASR.shared.transcribe(samples: samples, language: hint,
                                     prompt: OfflineTerms.shared.whisperPrompt(languageHint: hint)) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.current === turn,
                      self.state == .transcribing else { return }
                switch result {
                case .failure(let error):
                    self.log("离线识别失败：\(error.localizedDescription)")
                    self.abort(tone: .error)
                case .success(let out):
                    let rawText = out.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !rawText.isEmpty else {
                        self.log("没听清")
                        self.abort(tone: .error)
                        return
                    }
                    let detected: String
                    if let hint = hint {
                        detected = hint
                    } else {
                        detected = OfflineLanguage.normalize(out.language,
                                                             fallback: turn.who == .me ? "zh" : self.lastTheirLanguage)
                    }
                    turn.source = detected
                    turn.text = OfflineTerms.shared.applyRecognition(rawText, language: detected)
                    if turn.who == .them && !out.language.isEmpty && detected != "zh" {
                        self.lastTheirLanguage = detected
                    }
                    self.log("离线听到（\(Self.langName(turn.source))）：\(turn.text)")
                    self.setState(.translating)
                    self.translateOffline(turn)
                }
            }
        }
    }

    private func handleResult(_ result: Result<Transcription, Error>) {
        switch result {
        case .failure(let error):
            log("识别失败：\(error.localizedDescription)")
            abort(tone: .error)
        case .success(let transcription):
            guard let turn = current else { return }
            guard state == .listeningMe || state == .listeningThem || state == .transcribing else { return }
            Capture.shared.stop()
            let text = transcription.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                log("没听清")
                abort(tone: .error)
                return
            }
            turn.text = text
            let detected = transcription.language.lowercased()
            turn.source = ["zh", "en", "ms"].contains(detected) ? detected : (turn.who == .me ? "zh" : lastTheirLanguage)
            if turn.who == .them && !detected.isEmpty && detected != "zh" { lastTheirLanguage = detected }
            log("听到（\(Self.langName(turn.source))）：\(text)")
            setState(.translating)
            translate(turn)
        }
    }

    /// 合并接口 /v1/speak：一次公网往返先拿译文、紧接着带回声音（老后端/无音频时回退老两步）
    private func translate(_ turn: Turn, attempt: Int = 1) {
        if Settings.shared.model.offlineMode {
            translateOffline(turn)
            return
        }
        let settings = Settings.shared.model
        let terms = settings.termsEnabled
        let targets = turn.who == .me ? ["en", "ms"] : ["zh"]
        let spoken = spokenLang(for: turn)
        Backend.shared.speak(
            text: turn.text, source: turn.source, targets: targets, spoken: [spoken],
            voices: [spoken: Self.voice(for: spoken)], rates: [spoken: Self.rate(for: spoken)],
            terms: terms, ttsTerms: terms, normalize: settings.loudBoost,
            onTranslations: { [weak self] tr in
                DispatchQueue.main.async {
                    guard let self = self, self.state == .translating, self.current === turn else { return }
                    turn.translations = tr.translations
                    turn.spokenLang = spoken
                    self.setState(.speaking)
                }
            },
            onAudio: { [weak self] lang, data in
                DispatchQueue.main.async {
                    guard let self = self, self.state == .speaking, self.current === turn else { return }
                    turn.spokenLang = lang
                    turn.audio = data
                    self.log("合并接口直接带回声音（\(data.count / 1024) KB）")
                    self.play(data, who: turn.who)
                }
            },
            done: { [weak self] outcome in
                DispatchQueue.main.async {
                    guard let self = self, self.current === turn else { return }
                    switch outcome {
                    case .completed:
                        if self.state == .translating {
                            // 只有音频行、没收到译文行（协议异常）：保险起见走老两步
                            self.log("合并响应缺少译文，改走分开翻译")
                            self.translateLegacy(turn)
                        }
                    case .noAudio:
                        if self.state == .speaking {
                            // 译文已上屏但没带回声音：用译文走原来的 /v1/tts 补
                            self.log("合并接口没带回声音，补要 /v1/tts")
                            self.speakFallback(turn, lang: spoken)
                        } else if self.state == .translating {
                            self.translateLegacy(turn)
                        }
                    case .unsupported:
                        guard self.state == .translating else { return }
                        self.log("后端不支持 /v1/speak，改走分开翻译")
                        self.translateLegacy(turn)
                    case .failedBeforeTranslation(let error):
                        guard self.state == .translating else { return }
                        if attempt < 3, AsrSession.isQuickNetworkGlitch(error) {
                            self.log("合并请求没要回来（\(error.localizedDescription)），再试一次")
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                                guard let self = self, self.current === turn, self.state == .translating else { return }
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

    /// 离线翻译：按设置选择 ML Kit / NLLB / Qwen，结果结构保持和远端一样；随后用系统 TTS 朗读
    private func translateOffline(_ turn: Turn) {
        let targets = turn.who == .me ? ["en", "ms"] : ["zh"]
        let started = Date()
        let modelTitle = OfflineTranslationService.shared.selectedModel.title
        OfflineTranslationService.shared.translate(text: turn.text, source: turn.source, targets: targets) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.current === turn, self.state == .translating else { return }
                switch result {
                case .failure(let error):
                    self.log("离线翻译失败：\(error.localizedDescription)")
                    self.abort(tone: .error)
                case .success(let translations):
                    turn.translations = translations
                    self.log("离线翻译（\(modelTitle)）用了 \(String(format: "%.2f", Date().timeIntervalSince(started))) 秒")
                    self.speakOffline(turn)
                }
            }
        }
    }

    private func offlineSpeechGoal(for turn: Turn) -> (lang: String, text: String) {
        if turn.who == .me {
            let lang = spokenLanguage()
            let text = turn.translations[lang] ?? turn.translations["ms"] ?? turn.translations["en"] ?? ""
            return (lang, text)
        }
        return ("zh", turn.translations["zh"] ?? "")
    }

    private func speakOffline(_ turn: Turn) {
        let goal = offlineSpeechGoal(for: turn)
        guard !goal.text.isEmpty else {
            log("没有可读的译文")
            setState(.idle)
            settleBluetoothStandby()
            return
        }
        turn.spokenLang = goal.lang
        playingWho = turn.who
        onPlaybackChange?(turn.who)
        setState(.speaking)
        log("离线朗读（\(Self.langName(goal.lang))）")
        OfflineTTS.shared.speak(text: goal.text, lang: goal.lang, rate: Self.rate(for: goal.lang)) { [weak self, weak turn] in
            DispatchQueue.main.async {
                guard let self = self, let turn = turn, self.current === turn, self.state == .speaking else { return }
                self.playingWho = nil
                self.onPlaybackChange?(nil)
                self.setState(.idle)
                self.afterSpeaking()
                self.settleBluetoothStandby()
            }
        }
    }

    /// 这一回合要播的语言：我说按设置，对方说中文；不能和源语言相同（/v1/speak 会过滤掉源语言）
    private func spokenLang(for turn: Turn) -> String {
        if turn.who == .them { return "zh" }
        let preferred = spokenLanguage()
        if preferred != turn.source { return preferred }
        return preferred == "en" ? "ms" : "en"
    }

    /// 老两步：POST /v1/translate 拿译文 → 再 /v1/tts 要声音（老后端或 /v1/speak 不可用时的回退）
    private func translateLegacy(_ turn: Turn) {
        let terms = Settings.shared.model.termsEnabled
        let targets = turn.who == .me ? ["en", "ms"] : ["zh"]
        Backend.shared.translate(text: turn.text, source: turn.source, targets: targets, terms: terms) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.state == .translating, self.current === turn else { return }
                switch result {
                case .failure(let error):
                    self.log("翻译失败：\(error.localizedDescription)")
                    self.abort(tone: .error)
                case .success(let translations):
                    turn.translations = translations
                    self.speak(turn)
                }
            }
        }
    }

    /// 已经有译文、只缺声音（合并接口没带回音频时）：用译文走原来的 /v1/tts
    private func speakFallback(_ turn: Turn, lang: String) {
        let terms = Settings.shared.model.termsEnabled
        let text: String
        if turn.who == .me {
            text = turn.translations[lang] ?? turn.translations["ms"] ?? turn.translations["en"] ?? ""
        } else {
            text = turn.translations["zh"] ?? ""
        }
        guard !text.isEmpty else {
            log("没有可读的译文")
            setState(.idle)
            settleBluetoothStandby()
            return
        }
        turn.spokenLang = lang
        setState(.speaking)
        requestSpeech(text: text, lang: lang, terms: terms, turn: turn, attempt: 1)
    }

    /// 我说的话读“对方语言”那一种；对方说的话读中文
    private func speak(_ turn: Turn) {
        let terms = Settings.shared.model.termsEnabled
        let lang: String
        let text: String
        if turn.who == .me {
            lang = spokenLanguage()
            text = turn.translations[lang] ?? turn.translations["ms"] ?? turn.translations["en"] ?? ""
        } else {
            lang = "zh"
            text = turn.translations["zh"] ?? ""
        }
        guard !text.isEmpty else {
            log("没有可读的译文")
            setState(.idle)
            settleBluetoothStandby()
            return
        }
        turn.spokenLang = lang
        setState(.speaking)
        requestSpeech(text: text, lang: lang, terms: terms, turn: turn, attempt: 1)
    }

    /// 向后端要声音。没要回来就再要一次；还不行，我说的话改读英语，让对方至少听得见
    private func requestSpeech(text: String, lang: String, terms: Bool, turn: Turn, attempt: Int) {
        // 马来语在远端容易卡住，只等 20 秒，卡了就改读英语；中文英语给 45 秒
        let wait: TimeInterval = lang == "ms" ? 20 : 45
        Backend.shared.tts(text: text, lang: lang, voice: Self.voice(for: lang), rate: Self.rate(for: lang), terms: terms, timeout: wait) { [weak self, weak turn] result in
            DispatchQueue.main.async {
                guard let self = self, let turn = turn, self.state == .speaking, self.current === turn else { return }
                switch result {
                case .failure(let error):
                    // 马来语卡住就别再等第二次，直接改读英语
                    if attempt == 1 && lang != "ms" {
                        self.log("\(Self.langName(lang))朗读没要回来（\(error.localizedDescription)），再试一次")
                        self.requestSpeech(text: text, lang: lang, terms: terms, turn: turn, attempt: 2)
                        return
                    }
                    if lang != "en", let english = turn.translations["en"], !english.isEmpty {
                        self.log("\(Self.langName(lang))朗读失败，改读英语")
                        self.requestSpeech(text: english, lang: "en", terms: terms, turn: turn, attempt: 3)
                        return
                    }
                    self.log("朗读失败：\(error.localizedDescription)")
                    self.setState(.idle)
                    self.settleBluetoothStandby()
                case .success(let speech):
                    self.log("后端合成\(Self.langName(lang))声音用了 \(String(format: "%.1f", speech.seconds)) 秒")
                    turn.audio = speech.data
                    self.play(speech.data, who: turn.who)
                }
            }
        }
    }

    private func play(_ data: Data, who: Who?) {
        let boosted = Loudness.boost(data, enabled: Settings.shared.model.loudBoost)
        log("朗读音频：" + boosted.note)
        guard let player = try? AVAudioPlayer(data: boosted.data) else {
            log("朗读的声音放不出来")
            setState(.idle)
            playingWho = nil
            onPlaybackChange?(nil)
            settleBluetoothStandby()
            return
        }
        player.delegate = self
        player.prepareToPlay()
        player.play()
        speaker = player
        playingWho = who
        onPlaybackChange?(who)
        log("开始播放 \(String(format: "%.1f", player.duration)) 秒的声音，音量 \(String(format: "%.1f", player.volume))")
        // 兜底：按播放器算出来的真实时长再留 4 秒（MP3 体积小，按 WAV 字节估算会把长句提前掐断）
        let limit = Double(player.duration) + 4.0
        let work = DispatchWorkItem { [weak self, weak player] in
            guard let self = self, let player = player, self.speaker === player, self.state == .speaking else { return }
            self.log("朗读没有正常结束，回到待命")
            player.stop()
            self.speaker = nil
            self.setState(.idle)
            self.playingWho = nil
            self.onPlaybackChange?(nil)
            self.settleBluetoothStandby()
        }
        speakGuard = work
        DispatchQueue.main.asyncAfter(deadline: .now() + limit, execute: work)
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { [weak self, weak player] in
            guard let self = self, let player = player, self.speaker === player, self.state == .speaking else { return }
            self.speakGuard?.cancel()
            self.speaker = nil
            self.setState(.idle)
            self.playingWho = nil
            self.onPlaybackChange?(nil)
            self.afterSpeaking()
            self.settleBluetoothStandby()
        }
    }

    /// 音频数据坏了放不出来时，记下来，别只在屏幕上“假装在朗读”
    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.log("声音解码失败：\(error?.localizedDescription ?? "未知原因")")
            if self.speaker === player {
                self.speakGuard?.cancel()
                self.speaker = nil
                self.setState(.idle)
                self.playingWho = nil
                self.onPlaybackChange?(nil)
                self.settleBluetoothStandby()
            }
        }
    }

    /// 我说完、读完之后，自动接着听对方几秒
    private func afterSpeaking() {
        guard let turn = current, turn.who == .me, !turn.spokenLang.isEmpty,
              Settings.shared.model.autoFollow else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self = self, self.state == .idle else { return }
            self.beginTurn(.them, auto: true)
        }
    }

    func stopSpeaking() {
        speakGuard?.cancel()
        OfflineTTS.shared.cancel()
        speaker?.stop()
        speaker = nil
        if state == .speaking { setState(.idle) }
        playingWho = nil
        onPlaybackChange?(nil)
        settleBluetoothStandby()
    }

    /// 这一回合不要了：停录音、停识别，回到待命。tone 传 nil 就不出声
    private func abort(tone: SoundBoard.Tone?) {
        if let player = speaker {
            speakGuard?.cancel()
            player.stop()
            speaker = nil
        }
        OfflineTTS.shared.cancel()
        offlineCollector.reset()
        playingWho = nil
        onPlaybackChange?(nil)
        Capture.shared.stop()
        asr?.cancel()
        asr = nil
        if let turn = current, turn.translations.isEmpty, turns.last === turn {
            turns.removeLast()
        }
        setState(.idle)
        if let tone = tone { SoundBoard.shared.play(tone) }
        settleBluetoothStandby()
    }

    // MARK: - 辅助键和页面会调的操作

    /// 再读一遍上一句（耳机“上一曲”用）：最近一条有声音的回合
    func replayLast() {
        guard state == .idle else { return }
        if Settings.shared.model.offlineMode {
            guard let turn = turns.last(where: { !offlineSpeechGoal(for: $0).text.isEmpty }) else {
                log("还没有可重读的句子")
                return
            }
            speakOffline(turn)
            return
        }
        guard let turn = turns.last(where: { $0.audio != nil }), let data = turn.audio else {
            log("还没有可重读的句子")
            return
        }
        setState(.speaking)
        play(data, who: turn.who)
    }

    /// 屏幕每栏右上角的 ▶/■：正在放这一栏就停；否则放这一栏最新一条
    func togglePlayback(who: Who) {
        if state == .speaking, playingWho == who {
            stopSpeaking()
            return
        }
        guard state == .idle || state == .speaking else {
            log("重播失败：这一句还在处理")
            return
        }
        if Settings.shared.model.offlineMode {
            guard let turn = turns.last(where: { $0.who == who }),
                  !offlineSpeechGoal(for: turn).text.isEmpty else {
                log("重播失败：\(who == .me ? "我" : "对方")这一句还没有声音")
                return
            }
            if state == .speaking { stopSpeaking() }
            speakOffline(turn)
            return
        }
        guard let turn = turns.last(where: { $0.who == who }), let data = turn.audio else {
            log("重播失败：\(who == .me ? "我" : "对方")这一句还没有声音")
            return
        }
        if state == .speaking { stopSpeaking() }
        setState(.speaking)
        play(data, who: who)
    }

    private func cycleTheirLanguage() {
        let order = ["auto", "ms", "en"]
        let index = order.firstIndex(of: Settings.shared.model.theirLanguage) ?? 0
        Settings.shared.model.theirLanguage = order[(index + 1) % order.count]
        Settings.shared.save()
        announceLanguage()
    }

    /// 用对应的嗓音报一声现在读的是哪种语言
    private func announceLanguage() {
        let lang = Settings.shared.model.theirLanguage
        log("对方语言改为：\(Self.langName(lang))")
        let spoken: (text: String, lang: String)
        switch lang {
        case "ms": spoken = (text: "Bahasa Melayu", lang: "ms")
        case "en": spoken = (text: "English", lang: "en")
        default: spoken = (text: "自动跟随对方的语言", lang: "zh")
        }
        if Settings.shared.model.offlineMode {
            OfflineTTS.shared.speak(text: spoken.text, lang: spoken.lang, rate: Self.rate(for: spoken.lang)) {}
            return
        }
        guard Settings.shared.isConfigured else { return }
        Backend.shared.tts(text: spoken.text, lang: spoken.lang, voice: Self.voice(for: spoken.lang),
                           rate: Self.rate(for: spoken.lang), terms: false) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, case .success(let speech) = result else { return }
                let boosted = Loudness.boost(speech.data, enabled: Settings.shared.model.loudBoost)
                self.log("报语言音频：" + boosted.note)
                guard let player = try? AVAudioPlayer(data: boosted.data) else { return }
                self.announcer = player
                player.prepareToPlay()
                player.play()
            }
        }
    }

    /// “朗读”页的试听：要一小段声音放出来，把结果和后端耗时告诉页面
    func previewSpeech(lang: String, done: @escaping (String) -> Void) {
        let phrases = ["zh": "你好，这是译口袋的中文朗读。",
                       "en": "Hello, this is the English voice.",
                       "ms": "Helo, ini suara Bahasa Melayu."]
        let text = phrases[lang] ?? "Hello"
        if Settings.shared.model.offlineMode {
            if isDormant {
                done("已停止（省电）。先点主页右上角『恢复』")
                return
            }
            let started = Date()
            OfflineTTS.shared.speak(text: text, lang: lang, rate: Self.rate(for: lang)) { [weak self] in
                DispatchQueue.main.async {
                    let waited = String(format: "%.1f", Date().timeIntervalSince(started))
                    self?.log("离线试听朗读完成（\(waited) 秒）")
                    done("离线朗读已播放（\(waited) 秒）")
                }
            }
            return
        }
        guard Settings.shared.isConfigured else {
            done("还没填 Key，先到 设置 → 连接 里填")
            return
        }
        if isDormant {
            done("已停止（省电）。先点主页右上角『恢复』")
            return
        }
        let started = Date()
        Backend.shared.tts(text: text, lang: lang, voice: Self.voice(for: lang), rate: Self.rate(for: lang), terms: false, timeout: lang == "ms" ? 20 : 30) { [weak self] result in
            DispatchQueue.main.async {
                let waited = String(format: "%.1f", Date().timeIntervalSince(started))
                switch result {
                case .failure(let error):
                    done("失败（等了 \(waited) 秒）：\(Self.describe(error))")
                case .success(let speech):
                    let boosted = Loudness.boost(speech.data, enabled: Settings.shared.model.loudBoost)
                    self?.log("试听音频：" + boosted.note)
                    if let player = try? AVAudioPlayer(data: boosted.data) {
                        self?.announcer = player
                        player.prepareToPlay()
                        player.play()
                        done(String(format: "出声了，后端 %.1f 秒，送回来共 %.1f 秒", speech.seconds, Date().timeIntervalSince(started)))
                    } else {
                        done(String(format: "后端 %.1f 秒回了数据，但这段声音放不出来", speech.seconds))
                    }
                }
            }
        }
    }

    /// 把错误说得具体点：超时、连不上、还是服务器返回了什么
    private static func describe(_ error: Error) -> String {
        let ns = error as NSError
        return "\(error.localizedDescription) [\(ns.domain) \(ns.code)]"
    }

    func clearHistory() {
        stopSpeaking()
        turns.removeAll()
        current = nil
        setState(.idle)
        settleBluetoothStandby()
    }

    func clearLogs() {
        logs.removeAll()
        Self.clearPersistedLogs()
        onLog?()
    }

    // MARK: - 给页面看的

    /// 我的话现在会读成哪种语言
    func spokenLanguage() -> String {
        switch Settings.shared.model.theirLanguage {
        case "ms": return "ms"
        case "en": return "en"
        default: return lastTheirLanguage
        }
    }

    /// 最近一句话的原文和译文
    func statusInfo() -> String {
        var lines: [String] = []
        if let turn = turns.last {
            if turn.text.isEmpty {
                lines.append(turn.who == .me ? "我：正在听…" : "对方：正在听…")
            } else if turn.who == .me {
                lines.append("我：\(turn.text)")
                if let en = turn.translations["en"] { lines.append("英语  \(en)") }
                if let ms = turn.translations["ms"] { lines.append("马来语  \(ms)") }
            } else {
                lines.append("对方（\(Self.langName(turn.source))）：\(turn.text)")
                if let zh = turn.translations["zh"] { lines.append("中文  \(zh)") }
            }
        } else {
            lines.append("还没开始。按耳机上的播放/暂停开始。")
        }
        let language = Self.langName(Settings.shared.model.theirLanguage)
        lines.append("对方语言：\(language)")
        return lines.joined(separator: "\n")
    }

    static func langName(_ code: String) -> String {
        switch code {
        case "zh": return "中文"
        case "en": return "英语"
        case "ms": return "马来语"
        case "auto": return "自动跟随"
        default: return code
        }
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

    private func setState(_ new: State) {
        state = new
        onStateChange?(new)
        // 状态一变就刷新 Now Playing，锁屏/后台的媒体键才一直认我们这个 App
        if !isDormant { publishNowPlaying() }
    }

    /// 给设置页写一条诊断日志
    func note(_ line: String) { log(line) }

    private func log(_ line: String) {
        let entry = "[\(Self.clock.string(from: Date()))] \(line)"
        logs.append(entry)
        if logs.count > 300 { logs.removeFirst(logs.count - 300) }
        Self.persist(entry)
        onLog?()
    }

    // MARK: - 日志落盘

    /// 诊断页一屏看不完、旧日志还会被挤掉，所以同时写文件（最多留约 400 KB，超了只留后面一半）
    private static let diagFile: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("yikoudai-diag.log")
    }()
    private static let diagLock = NSLock()
    private static var diagHandle: FileHandle?
    private static var diagWrites = 0

    private static func persist(_ entry: String) {
        diagLock.lock()
        defer { diagLock.unlock() }
        if diagHandle == nil {
            if !FileManager.default.fileExists(atPath: diagFile.path) {
                FileManager.default.createFile(atPath: diagFile.path, contents: nil)
            }
            diagHandle = try? FileHandle(forWritingTo: diagFile)
        }
        guard let handle = diagHandle, let data = (entry + "\n").data(using: .utf8) else { return }
        _ = handle.seekToEndOfFile()
        try? handle.write(contentsOf: data)
        diagWrites += 1
        if diagWrites % 300 == 0, let size = try? handle.offset(), size > 400_000,
           let all = try? String(contentsOf: diagFile, encoding: .utf8) {
            try? handle.close()
            diagHandle = nil
            try? String(all.suffix(200_000)).data(using: .utf8)?.write(to: diagFile, options: .atomic)
        }
    }

    private static func clearPersistedLogs() {
        diagLock.lock()
        defer { diagLock.unlock() }
        try? diagHandle?.close()
        diagHandle = nil
        try? FileManager.default.removeItem(at: diagFile)
    }

    /// 落盘的完整日志（诊断页“完整日志”用）
    func persistedLogs() -> [String] {
        Self.diagLock.lock()
        defer { Self.diagLock.unlock() }
        let all = (try? String(contentsOf: Self.diagFile, encoding: .utf8)) ?? ""
        return all.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}
