import AVFoundation

/// 提示音和后台保活。手机在口袋里看不到屏幕，状态全靠这里的几种声音告诉人。
final class SoundBoard {
    static let shared = SoundBoard()

    enum Tone {
        case startMe       // 一声短的高音：开始听我说
        case startThem     // 两声短的低音：开始听对方说
        case received      // 很轻的一声：听完了，去识别
        case error         // 低而长：没听清、网络断了
        case cancelled     // 轻响一下：这一句取消了
    }

    private var players: [Tone: AVAudioPlayer] = [:]
    private var keeper: AVAudioPlayer?
    private let rate: Int32 = 16000

    private init() {
        players[.startMe] = Self.makePlayer(notes: [1320], durations: [0.09], gap: 0, amplitude: 0.55, rate: rate)
        players[.startThem] = Self.makePlayer(notes: [440, 440], durations: [0.10, 0.10], gap: 0.09, amplitude: 0.6, rate: rate)
        players[.received] = Self.makePlayer(notes: [880], durations: [0.045], gap: 0, amplitude: 0.22, rate: rate)
        players[.error] = Self.makePlayer(notes: [220], durations: [0.42], gap: 0, amplitude: 0.7, rate: rate)
        players[.cancelled] = Self.makePlayer(notes: [660], durations: [0.05], gap: 0, amplitude: 0.18, rate: rate)
    }

    // MARK: - 播放

    /// 提示音本来有多长（秒）：给录音门控用，播放这段时间采集的采样要换成静音
    func duration(of tone: Tone) -> TimeInterval {
        players[tone]?.duration ?? 0
    }

    /// 在主线程调用。completion 在声音放完后回主线程
    func play(_ tone: Tone, completion: (() -> Void)? = nil) {
        guard let player = players[tone] else {
            if let completion = completion { DispatchQueue.main.async { completion() } }
            return
        }
        player.currentTime = 0
        player.play()
        if let completion = completion {
            DispatchQueue.main.asyncAfter(deadline: .now() + player.duration + 0.03) { completion() }
        }
    }

    // MARK: - 后台保活

    /// 循环播放一段听不见的静音。系统当 App 在放音乐，锁屏后不会把它冻住
    func startKeepingAlive() {
        if keeper?.isPlaying == true { return }
        let silent = [Int16](repeating: 0, count: Int(rate) * 2)
        guard let player = try? AVAudioPlayer(data: Self.wav(silent, rate: rate)) else { return }
        player.numberOfLoops = -1
        player.volume = 1.0
        player.prepareToPlay()
        player.play()
        keeper = player
    }

    /// 关掉保活：退出/省电时用，App 不再占着音频，也就不发热
    func stopKeepingAlive() {
        keeper?.stop()
        keeper = nil
    }

    // MARK: - 造声音

    private static func makePlayer(notes: [Int], durations: [Double], gap: Double, amplitude: Double, rate: Int32) -> AVAudioPlayer? {
        let samples = tone(notes: notes, durations: durations, gap: gap, amplitude: amplitude, rate: rate)
        let player = try? AVAudioPlayer(data: wav(samples, rate: rate))
        player?.prepareToPlay()
        return player
    }

    private static func tone(notes: [Int], durations: [Double], gap: Double, amplitude: Double, rate: Int32) -> [Int16] {
        var out: [Int16] = []
        let fade = Int(0.006 * Double(rate))
        for (i, freq) in notes.enumerated() {
            let n = Int(durations[i] * Double(rate))
            for k in 0..<n {
                var env = 1.0
                if k < fade { env = Double(k) / Double(fade) }
                if k > n - fade { env = Double(n - k) / Double(fade) }
                let v = sin(2.0 * Double.pi * Double(freq) * Double(k) / Double(rate)) * env * amplitude
                out.append(Int16(max(-1.0, min(1.0, v)) * 32767))
            }
            if i < notes.count - 1 {
                out.append(contentsOf: [Int16](repeating: 0, count: Int(gap * Double(rate))))
            }
        }
        return out
    }

    static func wav(_ samples: [Int16], rate: Int32) -> Data {
        var pcm = samples
        let byteCount = UInt32(pcm.count * 2)
        var d = Data()
        func append<T>(_ value: T) {
            var v = value
            d.append(Data(bytes: &v, count: MemoryLayout<T>.size))
        }
        d.append(contentsOf: Array("RIFF".utf8))
        append((UInt32(36) + byteCount).littleEndian)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8))
        append(UInt32(16).littleEndian)
        append(UInt16(1).littleEndian)                 // PCM
        append(UInt16(1).littleEndian)                 // 单声道
        append(rate.littleEndian)
        append((UInt32(rate) * 2).littleEndian)        // 每秒字节
        append(UInt16(2).littleEndian)                 // 每样本字节
        append(UInt16(16).littleEndian)                // 位深
        d.append(contentsOf: Array("data".utf8))
        append(byteCount.littleEndian)
        d.append(Data(bytes: &pcm, count: pcm.count * 2))
        return d
    }
}
