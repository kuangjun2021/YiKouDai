import AVFoundation

/// 管音频会话和录音：把任何输入（蓝牙耳机、插线的无线麦）变成 16k/8k 单声道、每 500 毫秒一包
final class Capture {
    static let shared = Capture()

    private var engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "yikoudai.capture")
    private var running = false
    /// “开启”状态：麦克风引擎保持点着，后台按键才不用新开录音（iOS 不允许后台新开）
    private var hot = false
    /// 当前这一句是否在收音频；待命时引擎照转，但音频直接丢掉
    private var active = false
    /// 提示音播放期间要抹成静音的音频时间窗（uptime 秒）：提示音照放，只是不让“嘀”声进识别音频
    private var cueStart: Double = 0
    private var cueEnd: Double = 0
    private var channel = 0
    private var inRate: Double = 16000
    private var inChannels: AVAudioChannelCount = 1
    private var pending: [Float] = []
    private var pos: Double = 0
    private var frame: [Int16] = []
    private var onPacket: ((Data) -> Void)?
    private var onLevel: ((Float) -> Void)?
    private var denoiser: RNNoiseDenoiser?
    /// 上一次配会话时选中的麦是不是蓝牙 HFP 麦。待命退回 .playback 后 availableInputs 就查不到输入了，靠这里记住
    private(set) static var selectedIsBluetoothMic = false

    /// 一包 100 毫秒。后端的断句是按“喂进去的一整块”判断有没有人说话的：
    /// 实测同一句 8 秒语音，20 和 100 毫秒一包识别完整，200 和 500 毫秒一包开头几个字会被吃掉
    /// （0.5.40 用过 500 毫秒，手动模式整句只剩“嗯。”）。别再改大。
    private var packetSamples: Int { 100 * Self.currentUploadRate() / 1000 }
    /// 降到 8k 用的抽取器状态：最近 3 个 16k 样本 + 相位
    private var dec1: Float = 0
    private var dec2: Float = 0
    private var dec3: Float = 0
    private var decPhase = 0

    private init() {}

    /// 上传采样率：默认 16k；开了“上传省带宽”就降到 8k（带宽减半，识别会略受影响）
    static func currentUploadRate() -> Int {
        Settings.shared.model.upload8k ? 8000 : 16000
    }

    // MARK: - 音频会话

    /// 判断某个音频端口是不是蓝牙输入/输出（HFP / A2DP / LE）
    static func isBluetoothPort(_ port: AVAudioSessionPortDescription?) -> Bool {
        port?.portType.rawValue.uppercased().contains("BLUETOOTH") ?? false
    }

    /// 配好声音怎么进、怎么出：出声走音箱，进声走“麦克风”页选的那个设备
    static func setupSession() {
        let session = AVAudioSession.sharedInstance()
        let allowBT = Settings.shared.model.allowBluetoothMic
        // 关键：iOS 上同时传 .allowBluetooth 和 .allowBluetoothA2DP 时，系统会优先把同一副蓝牙耳机
        // 留在 A2DP(tacl 只放音) 通道，导致无法切进 HFP(tsco) 而输入掉空（CUR_IN=0）。
        // 所以打开“允许蓝牙耳机麦（HFP）”时必须去掉 .allowBluetoothA2DP；关掉时恢复纯 A2DP 高音质放音。
        let options: AVAudioSession.CategoryOptions = allowBT
            ? [.allowBluetooth, .defaultToSpeaker]
            : [.allowBluetoothA2DP, .defaultToSpeaker]
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: options)
        } catch {
            try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        }
        // 先清掉旧的扬声器强制覆写，避免切 HFP 时被系统踢回内置麦
        try? session.overrideOutputAudioPort(.none)
        try? session.setActive(true, options: [])
        let picked = pickInput(from: inputOptions())
        let isBluetoothMic = isBluetoothPort(picked)
        Self.selectedIsBluetoothMic = isBluetoothMic
        // RNNoise 只吃 48k；蓝牙 HFP 麦优先按 16k（mSBC）协商，直接和 ASR 对齐
        try? session.setPreferredSampleRate(isBluetoothMic ? 16_000 : 48_000)
        // 先定输出路由，再设首选输入：overrideOutputAudioPort(.speaker) 会把系统“首选输入”
        // 清空并把输入退回内置麦（2026-12-18 实测：先 setPreferredInput(USB) 再 override speaker
        // → 输入变 iPhone 麦克风；先 override speaker 再 setPreferredInput → USB 输入+手机扬声器同时成立）。
        // 选了蓝牙麦时不能调 overrideOutputAudioPort(.speaker)（否则系统会把蓝牙麦踢回内置麦）
        if !isBluetoothMic && Settings.shared.model.outputMode == "speaker" {
            try? session.overrideOutputAudioPort(.speaker)
        } else {
            try? session.overrideOutputAudioPort(.none)
        }
        if let picked = picked {
            do {
                try session.setPreferredInput(picked)
            } catch {
                Engine.shared.note("设置首选麦克风失败（\(picked.portName())）：\(error.localizedDescription)")
            }
            // 设置完核对一次：路由要半拍才落到位时记一条诊断，方便换麦排查
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                let cur = AVAudioSession.sharedInstance().currentRoute.inputs.first
                if let cur = cur, cur.uid != picked.uid {
                    Engine.shared.note("首选麦克风没生效：想用 \(picked.portName())，系统当前 \(cur.portName())")
                }
            }
        }
    }

    /// 手机现在能给的麦克风
    static func inputOptions() -> [AVAudioSessionPortDescription] {
        AVAudioSession.sharedInstance().availableInputs ?? []
    }

    /// 自动页待命/暂停时的轻量音频会话：只走 .playback（A2DP 音乐态），不占 HFP 麦，
    /// 让蓝牙耳机/眼镜退回音乐态并保持 NowPlaying 活跃，确保单击镜腿 100% 路由进译口袋。
    static func setupAutoStandbySession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [])
        } catch {
            try? session.setCategory(.playback, options: [])
        }
        try? session.setActive(true, options: [])
    }

    /// 当前路由的输入是不是蓝牙（HFP）
    static func currentRouteIsBluetoothInput() -> Bool {
        isBluetoothPort(AVAudioSession.sharedInstance().currentRoute.inputs.first)
    }

    /// 自动模式启动前先把音频会话配好，若选了蓝牙麦则等蓝牙 HFP 路由真正切到位（最多 2 秒）。
    /// 蓝牙 SCO 握手约需 1 秒；不等它，AVAudioEngine 会抓着切换前的 iPhone 麦开录。
    /// 选手机麦时立即通过，不白等 2 秒；只用 currentRoute 判断（避免 availableInputs 卡主线程）。
    static func prepareForStart(done: @escaping () -> Void) {
        setupSession()
        // 只有真的选了蓝牙 HFP 麦才等路由握手；USB 麦/有线麦/手机麦立即通过，不白等 2 秒
        guard Settings.shared.model.allowBluetoothMic,
              let picked = pickedInput(), isBluetoothPort(picked) else {
            done()
            return
        }
        let deadline = Date().addingTimeInterval(2.0)
        func poll() {
            if currentRouteIsBluetoothInput() || Date() >= deadline {
                done()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: poll)
        }
        poll()
    }

    /// 用户点哪个就用哪个，记住这个选择
    static func selectInput(_ input: AVAudioSessionPortDescription) {
        Settings.shared.model.preferredInputUID = input.uid
        Settings.shared.save()
        Engine.shared.note("选用麦克风：\(input.portName())")
        setupSession()
    }

    /// 现在定下来用哪个：用户点过就用点的；没点过就自动挑一个
    static func pickedInput() -> AVAudioSessionPortDescription? {
        pickInput(from: inputOptions())
    }

    /// 当前选用麦克风实际有几路声音（1 = 单声道/一拖二混成一路；2+ = 可分开的多声道）
    static func pickedChannelCount() -> Int {
        if let n = pickedInput()?.channels?.count, n > 0 { return n }
        if let cur = AVAudioSession.sharedInstance().currentRoute.inputs.first,
           let n = cur.channels?.count, n > 0 { return n }
        return 0
    }

    /// 热麦是否在跑（设置页切麦后立刻重装 tap 判断用）
    var isHotRunning: Bool { hot && running && engine.isRunning }

    private static func pickInput(from inputs: [AVAudioSessionPortDescription]) -> AVAudioSessionPortDescription? {
        let wanted = Settings.shared.model.preferredInputUID
        if !wanted.isEmpty, let hit = inputs.first(where: { $0.uid == wanted }) {
            return hit
        }
        return inputs.min { rank($0) < rank($1) }
    }

    /// 自动挑的顺序：插线的无线麦接收器优先，其次有线耳机、手机自带麦，最后才是蓝牙耳机麦
    private static func rank(_ input: AVAudioSessionPortDescription) -> Int {
        let type = input.portType.rawValue.uppercased()
        if type.contains("USB") { return 0 }
        if input.portType == .headsetMic { return 1 }
        if input.portType == .builtInMic { return 2 }
        if type.contains("BLUETOOTH") { return 4 }
        return 3
    }

    /// 现在用的是哪个输入、有几个声道，给设置页看
    static func inputDescription() -> String {
        let inputs = AVAudioSession.sharedInstance().currentRoute.inputs
        guard let input = inputs.first else { return "没有输入设备" }
        let channels = input.channels ?? []
        let names = channels.map { $0.channelName }.joined(separator: " | ")
        return "\(input.portName)，\(channels.count) 个声道" + (names.isEmpty ? "" : "：\(names)")
    }

    static func availableInputNames() -> [String] {
        (AVAudioSession.sharedInstance().availableInputs ?? []).map { $0.portName }
    }

    static func requestMicPermission(_ done: @escaping (Bool) -> Void) {
        AVAudioSession.sharedInstance().requestRecordPermission { granted in
            DispatchQueue.main.async { done(granted) }
        }
    }

    // MARK: - 录音

    /// 前台时先把引擎点着。后台不允许新开录音，只能接着已经在跑的
    @discardableResult
    func arm() -> Bool {
        hot = true
        if running && engine.isRunning { return true }
        do {
            try beginEngine()
            return true
        } catch {
            hot = false
            print("热麦启动失败：\(error)")
            return false
        }
    }

    /// 真正关掉：退出/省电时用
    func shutdown() {
        hot = false
        active = false
        queue.sync {
            onPacket = nil
            onLevel = nil
            pending.removeAll()
            frame.removeAll()
            pos = 0
            denoiser = nil
        }
        stopEngine()
    }

    /// 路由变了（插拔麦、蓝牙切换）：按新格式重装 tap，别让引擎断掉
    func restartEngine() {
        guard hot else { return }
        let wasActive = active
        stopEngine()
        // 采样率可能变（蓝牙 16k ↔ 内置 48k）：清掉旧格式的重采样残留，降噪器按新采样率重建
        queue.sync {
            pending.removeAll()
            frame.removeAll()
            pos = 0
            inRate = 16000
            refreshDenoiserLocked()
        }
        do {
            try beginEngine()
            active = wasActive
        } catch {
            print("重开麦克风失败：\(error)")
        }
    }

    private func beginEngine() throws {
        // 旧引擎和 tap 全部拆掉，再用一个全新的 AVAudioEngine；
        // 复用旧引擎 + 路由在 i2/iPhone 麦之间切换，很容易触发 AVAudioEngine 断言把 App 打崩
        stopEngine()
        engine = AVAudioEngine()
        let input = engine.inputNode
        guard AVAudioSession.sharedInstance().isInputAvailable else {
            throw NSError(domain: "yikoudai", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "麦克风不可用：\(Self.inputDescription())"])
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "yikoudai", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "拿不到麦克风：\(Self.inputDescription())"])
        }
        inRate = Double(format.sampleRate)
        inChannels = format.channelCount
        queue.sync { refreshDenoiserLocked() }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, when in
            self?.handle(buffer, when: when)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            engine.stop()
            running = false
            throw error
        }
        running = true
    }

    private func stopEngine() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running = false
    }

    /// 开始收这一句的音频。引擎没点着才现场开（只应在前台发生）
    func start(channel: Int, onPacket: @escaping (Data) -> Void, onLevel: @escaping (Float) -> Void) throws {
        hot = true
        // 热麦已经在跑：不要再 setActive/重开引擎，后台做这些会被 iOS 拒
        if !running || !engine.isRunning {
            try AVAudioSession.sharedInstance().setActive(true, options: [])
            try beginEngine()
        }
        self.channel = channel < Int(inChannels) ? channel : 0
        // 先等上一次 stop() 排的清理跑完，再挂新回调，否则新回调会被清掉
        queue.sync {
            pending.removeAll()
            frame.removeAll()
            pos = 0
            dec1 = 0; dec2 = 0; dec3 = 0
            decPhase = 0
            self.onPacket = onPacket
            self.onLevel = onLevel
            refreshDenoiserLocked()
            denoiser?.reset()
        }
        active = true
        let rate = Int(inRate)
        let denoiseText: String
        if Settings.shared.model.denoiseMode != "rnnoise" {
            denoiseText = "降噪关"
        } else if denoiser != nil {
            denoiseText = "RNNoise 生效"
        } else if abs(inRate - 48_000) >= 1 {
            denoiseText = "RNNoise 未生效（输入 \(rate) Hz，需要 48k）"
        } else {
            denoiseText = "RNNoise 初始化失败"
        }
        Engine.shared.note("麦克风采样率 \(rate) Hz；上传 \(Self.currentUploadRate() / 1000)k，每包 100 毫秒；\(denoiseText)")
    }

    /// 一个音频包里有几个采样。包格式：4 字节小端的说明长度 + JSON 说明 + 16 位 PCM
    static func sampleCount(ofPacket packet: Data) -> Int {
        guard packet.count > 4 else { return 0 }
        let header = Int(UInt32(packet[0]) | UInt32(packet[1]) << 8
                         | UInt32(packet[2]) << 16 | UInt32(packet[3]) << 24)
        let body = packet.count - 4 - header
        return header > 0 && body > 0 ? body / 2 : 0
    }

    /// 一个音频包里声音的强弱（均方根）
    static func rms(ofPacket packet: Data) -> Float {
        guard packet.count > 4 else { return 0 }
        let header = Int(UInt32(packet[0]) | UInt32(packet[1]) << 8
                         | UInt32(packet[2]) << 16 | UInt32(packet[3]) << 24)
        let start = 4 + header
        guard header > 0, start < packet.count else { return 0 }
        var sum: Double = 0
        var n = 0
        var i = start
        while i + 1 < packet.count {
            let v = Int16(bitPattern: UInt16(packet[i]) | UInt16(packet[i + 1]) << 8)
            let f = Double(v) / 32768
            sum += f * f
            n += 1
            i += 2
        }
        return n > 0 ? Float((sum / Double(n)).squareRoot()) : 0
    }

    /// 同样长度的静音包
    static func silentPacket(like packet: Data) -> Data {
        makePacket([Int16](repeating: 0, count: sampleCount(ofPacket: packet)))
    }

    /// 把攒着不够一包的尾巴（最多 100 毫秒）交出来。说完那一刻调用，最后一个字才不会卡在半包里。
    /// 开了 RNNoise 时它手里还压着约 160ms 前瞻缓冲，先把这段放出来再取尾巴
    func takePartialPacket() -> Data? {
        queue.sync { () -> Data? in
            guard active else { return nil }
            if let denoiser = denoiser {
                appendLocked(denoiser.flush())
            }
            guard !frame.isEmpty else { return nil }
            let chunk = frame
            frame.removeAll(keepingCapacity: true)
            return Self.makePacket(chunk)
        }
    }

    /// 开了 RNNoise 时它晚 160ms 吐音频：自动模式朗读结束时调一下，
    /// 把前瞻缓冲里录进去的喇叭余音丢掉，别在朗读刚结束时又当成说话传上去
    func dropDenoiseBuffered() {
        queue.async { [weak self] in
            guard let self = self, let denoiser = self.denoiser else { return }
            denoiser.dropBuffered()
            self.pending.removeAll()
            self.frame.removeAll()
            self.pos = 0
        }
    }

    /// 设置页一改开关就重建，不用等下一句
    func applyDenoiseSetting() {
        queue.sync { refreshDenoiserLocked() }
    }

    /// 开始提示音播放前调用：从现在起（算上当前输出延迟）到提示音放完，采集到的采样换成同样长的静音。
    /// 和电脑版一样：提示音照常给耳朵听，但不能混进送到后端的识别音频里
    func gateCue(seconds: TimeInterval) {
        let latency = max(0, min(0.3, AVAudioSession.sharedInstance().outputLatency))
        let now = Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
        cueStart = now + latency
        cueEnd = cueStart + max(0, seconds) + 0.01
    }

    private func refreshDenoiserLocked() {
        if Settings.shared.model.denoiseMode == "rnnoise", abs(inRate - 48_000) < 1 {
            if denoiser == nil { denoiser = RNNoiseDenoiser() }
        } else {
            denoiser = nil
        }
    }

    /// 给设置页显示：当前输入采样率、RNNoise 是否真的接上了、引擎是否在跑
    func inputStatus() -> (rate: Double, denoise: Bool, running: Bool) {
        queue.sync { (inRate, denoiser != nil, running) }
    }

    /// 这一句结束：只停收音频，引擎保持点着（后台按键还要用）
    func stop() {
        active = false
        queue.async { [weak self] in
            self?.onPacket = nil
            self?.onLevel = nil
            self?.pending.removeAll()
            self?.frame.removeAll()
            self?.pos = 0
        }
    }

    private func handle(_ buffer: AVAudioPCMBuffer, when: AVAudioTime) {
        guard active else { return }
        guard let channels = buffer.floatChannelData else { return }
        let n = Int(buffer.frameLength)
        guard n > 0 else { return }
        let ch = channel < Int(buffer.format.channelCount) ? channel : 0
        let ptr = channels[ch]
        var mono = [Float](repeating: 0, count: n)
        for i in 0..<n {
            mono[i] = ptr[i]
        }
        // 提示音播放期间录到的采样换成静音（按缓冲时间戳样本级抹掉，不改长度）
        if cueEnd > cueStart {
            let rate = max(1, inRate)
            let base: Double
            if when.isHostTimeValid {
                base = AVAudioTime.seconds(forHostTime: when.hostTime)
            } else {
                base = Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 - Double(n) / rate
            }
            let sampleDur = 1.0 / rate
            let a = max(base, cueStart)
            let b = min(base + Double(n) * sampleDur, cueEnd)
            if b > a {
                let i0 = max(0, Int((a - base) / sampleDur))
                let i1 = min(n, Int(((b - base) / sampleDur).rounded(.up)))
                if i0 < i1 {
                    for i in i0..<i1 { mono[i] = 0 }
                }
            }
        }
        queue.async { [weak self] in
            guard let self = self, self.active else { return }
            let processed = self.denoiser?.process(mono) ?? mono
            self.appendLocked(processed)
        }
    }

    /// 把处理后的输入采样算电平、重采样、攒成 100 毫秒一包（必须在 queue 上调用）
    private func appendLocked(_ processed: [Float]) {
        guard !processed.isEmpty else { return }
        // 电平按 20 毫秒一小块算：本地断句要细；蓝牙 16k 输入时一次回调就是 128 毫秒，太粗
        let step = max(1, Int(inRate * 0.02))
        var start = 0
        while start < processed.count {
            let end = min(processed.count, start + step)
            var sum: Float = 0
            for k in start..<end {
                sum += processed[k] * processed[k]
            }
            onLevel?((sum / Float(end - start)).squareRoot())
            start = end
        }
        frame.append(contentsOf: toUpload(resampleTo16k(processed)))
        let size = packetSamples
        while frame.count >= size {
            let chunk = Array(frame[0..<size])
            frame.removeFirst(size)
            onPacket?(Self.makePacket(chunk))
        }
    }

    /// 线性插值重采样到 16k 浮点
    private func resampleTo16k(_ input: [Float]) -> [Float] {
        pending.append(contentsOf: input)
        var out: [Float] = []
        let ratio = inRate / 16000.0
        guard ratio > 0 else { return out }
        while Int(pos) + 1 < pending.count {
            let i0 = Int(pos)
            let frac = pos - Double(i0)
            out.append(pending[i0] * Float(1.0 - frac) + pending[i0 + 1] * Float(frac))
            pos += ratio
        }
        let drop = Int(pos)
        if drop > 0 && drop <= pending.count {
            pending.removeFirst(drop)
            pos -= Double(drop)
        }
        return out
    }

    /// 16k 浮点 → 上传样本。没开“省带宽”直接转 16 位整数；开了就 4 抽头低通后隔一取一降到 8k
    private func toUpload(_ x: [Float]) -> [Int16] {
        guard Settings.shared.model.upload8k else { return x.map(Self.toInt16) }
        var out = [Int16]()
        out.reserveCapacity(x.count / 2 + 1)
        for v in x {
            let y = (dec1 + 3 * dec2 + 3 * dec3 + v) / 8
            dec1 = dec2
            dec2 = dec3
            dec3 = v
            if decPhase == 0 { out.append(Self.toInt16(y)) }
            decPhase ^= 1
        }
        return out
    }

    private static func toInt16(_ v: Float) -> Int16 {
        Int16(max(-1.0, min(1.0, Double(v))) * 32767)
    }

    /// 生成一段纯静音包（和实时音频同格式同采样率，每包最多 100 毫秒，遵守后端包大小规矩）
    static func silencePackets(seconds: Double) -> [Data] {
        let rate = currentUploadRate()
        var remaining = Int((max(0, seconds) * Double(rate)).rounded())
        let chunk = 100 * rate / 1000
        var packets: [Data] = []
        while remaining > 0 {
            let n = min(chunk, remaining)
            packets.append(makePacket([Int16](repeating: 0, count: n)))
            remaining -= n
        }
        return packets
    }

    /// 后端要的包：4 字节小端的说明长度 + JSON 说明 + 音频
    static func makePacket(_ samples: [Int16]) -> Data {
        let meta: [String: Any] = [
            "sampleRate": currentUploadRate(),
            "channels": 1,
            "format": "pcm_s16le",
            "frames": samples.count,
            "sentAt": Date().timeIntervalSince1970,
        ]
        let metaData = (try? JSONSerialization.data(withJSONObject: meta)) ?? Data()
        var packet = Data(capacity: 4 + metaData.count + samples.count * 2)
        var len = UInt32(metaData.count).littleEndian
        packet.append(Data(bytes: &len, count: 4))
        packet.append(metaData)
        var pcm = samples
        packet.append(Data(bytes: &pcm, count: samples.count * 2))
        return packet
    }
}
