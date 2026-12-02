import AVFoundation

/// 管音频会话和录音：把任何输入（蓝牙耳机、插线的无线麦）变成 16k 单声道、每 20 毫秒一包
final class Capture {
    static let shared = Capture()

    private let engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "yikoudai.capture")
    private var running = false
    private var channel = 0
    private var inRate: Double = 16000
    private var pending: [Float] = []
    private var pos: Double = 0
    private var frame: [Int16] = []
    private var onPacket: ((Data) -> Void)?
    private var onLevel: ((Float) -> Void)?
    private let frameSamples = 320   // 16000Hz × 0.02 秒

    private init() {}

    // MARK: - 音频会话

    static func setupSession(useBluetoothMic: Bool) {
        let session = AVAudioSession.sharedInstance()
        var options: AVAudioSession.CategoryOptions = [.allowBluetoothA2DP, .defaultToSpeaker]
        // 用蓝牙耳机的麦就要打开通话通道；用插线的麦就不开，音箱的麦克风抢不走输入
        if useBluetoothMic { options.insert(.allowBluetooth) }
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: options)
        } catch {
            try? session.setCategory(.playAndRecord, mode: .default, options: [])
        }
        if !useBluetoothMic { preferWiredInput() }
        try? session.setActive(true, options: [])
    }

    /// 有插线的麦（无线麦的接收器）就用它，不用手机自带的
    @discardableResult
    static func preferWiredInput() -> Bool {
        let session = AVAudioSession.sharedInstance()
        guard let inputs = session.availableInputs else { return false }
        for input in inputs {
            let type = input.portType
            // 苹果给 USB 音频起的 Swift 名字换过一次，按类型名里带不带 USB 来判断，换系统版本也不怕
            let wired = type.rawValue.uppercased().contains("USB") || type == AVAudioSession.Port.headsetMic
            if !wired { continue }
            do {
                try session.setPreferredInput(input)
                return true
            } catch {
                return false
            }
        }
        return false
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

    /// channel 是听第几个声道：0 是我，1 是对方
    func start(channel: Int, onPacket: @escaping (Data) -> Void, onLevel: @escaping (Float) -> Void) throws {
        stop()
        let session = AVAudioSession.sharedInstance()
        try session.setActive(true, options: [])
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "yikoudai", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "拿不到麦克风：\(Self.inputDescription())"])
        }
        inRate = Double(format.sampleRate)
        self.channel = channel < Int(format.channelCount) ? channel : 0
        // 先等上一次 stop() 排的清理跑完，再挂新回调，否则新回调会被清掉
        queue.sync {
            pending.removeAll()
            frame.removeAll()
            pos = 0
            self.onPacket = onPacket
            self.onLevel = onLevel
        }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            self?.handle(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            engine.stop()
            throw error
        }
        running = true
    }

    func stop() {
        if running {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            running = false
        }
        queue.async { [weak self] in
            self?.onPacket = nil
            self?.onLevel = nil
        }
    }

    private func handle(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData else { return }
        let n = Int(buffer.frameLength)
        guard n > 0 else { return }
        let ch = channel < Int(buffer.format.channelCount) ? channel : 0
        let ptr = channels[ch]
        var mono = [Float](repeating: 0, count: n)
        var sum: Float = 0
        for i in 0..<n {
            let v = ptr[i]
            mono[i] = v
            sum += v * v
        }
        let level = (sum / Float(n)).squareRoot()
        queue.async { [weak self] in
            guard let self = self else { return }
            self.onLevel?(level)
            self.frame.append(contentsOf: self.resample(mono))
            while self.frame.count >= self.frameSamples {
                let chunk = Array(self.frame[0..<self.frameSamples])
                self.frame.removeFirst(self.frameSamples)
                self.onPacket?(Self.makePacket(chunk))
            }
        }
    }

    /// 线性插值重采样到 16k，输出 16 位小端整数
    private func resample(_ input: [Float]) -> [Int16] {
        pending.append(contentsOf: input)
        var out: [Int16] = []
        let ratio = inRate / 16000.0
        guard ratio > 0 else { return out }
        while Int(pos) + 1 < pending.count {
            let i0 = Int(pos)
            let frac = pos - Double(i0)
            let v = pending[i0] * Float(1.0 - frac) + pending[i0 + 1] * Float(frac)
            out.append(Self.toInt16(v))
            pos += ratio
        }
        let drop = Int(pos)
        if drop > 0 && drop <= pending.count {
            pending.removeFirst(drop)
            pos -= Double(drop)
        }
        return out
    }

    private static func toInt16(_ v: Float) -> Int16 {
        Int16(max(-1.0, min(1.0, Double(v))) * 32767)
    }

    /// 后端要的包：4 字节小端的说明长度 + JSON 说明 + 音频
    static func makePacket(_ samples: [Int16]) -> Data {
        let meta: [String: Any] = [
            "sampleRate": 16000,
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
