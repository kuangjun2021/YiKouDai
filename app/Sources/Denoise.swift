import Foundation

/// RNNoise 48k 单声道实时降噪。
/// 输入输出都是 48k 浮点（[-1, 1]）；内部按 480 样本（10ms）一帧处理，未满一帧先攒着。
///
/// 在手机里直接跑 RNNoise 实测过：
/// ① RNNoise 要的是 16 位 PCM 数值范围（±32768）的浮点，桥接里换算，不能再直接喂 [-1, 1]；
/// ② 它要听到约 100–140ms 才能确认“这是人在说话”，确认之前的语音会被当成噪声压到几乎无声
///    （中文第一个字常在这段里被吃掉）。
/// 所以这里输出晚 160ms（lookback 帧）：每帧看 RNNoise 的 VAD 概率，一旦确认刚进入说话，
/// 就把前面这 160ms 原先被压掉的帧换回原始声音（dry），之后的帧用降噪后的声音（wet）。
/// 纯噪声/安静时 VAD 不会触发，照样压噪。
final class RNNoiseDenoiser {
    private var state: UnsafeMutableRawPointer?
    private var frameSize: Int = 480
    private var pendingInput: [Float] = []
    private struct Frame {
        let dry: [Float]
        let wet: [Float]
        var useDry: Bool
    }
    private var frames: [Frame] = []
    private var inSpeech = false
    /// VAD 刚确认说话后，RNNoise 自己的增益还要 2 帧才完全爬上来（实测），这 3 帧也用原声
    private var onsetDryRemaining = 0
    /// 前瞻帧数：16 帧 = 160ms（实测 VAD 确认最多约 140ms，留一点余量）
    private let lookback = 16

    init?() {
        guard let created = ykd_rnnoise_create() else { return nil }
        let size = Int(ykd_rnnoise_frame_size())
        guard size > 0 else {
            ykd_rnnoise_destroy(created)
            return nil
        }
        state = created
        frameSize = size
        pendingInput.reserveCapacity(size * 4)
        frames.reserveCapacity(18)
    }

    deinit {
        if let state = state {
            ykd_rnnoise_destroy(state)
        }
    }

    func reset() {
        pendingInput.removeAll(keepingCapacity: true)
        frames.removeAll(keepingCapacity: true)
        inSpeech = false
        onsetDryRemaining = 0
        guard let old = state else { return }
        ykd_rnnoise_destroy(old)
        state = ykd_rnnoise_create()
    }

    func process(_ input: [Float]) -> [Float] {
        guard let state = state else { return input }
        pendingInput.append(contentsOf: input)
        var output: [Float] = []
        output.reserveCapacity(input.count)
        while pendingInput.count >= frameSize {
            let dry = Array(pendingInput[0..<frameSize])
            pendingInput.removeFirst(frameSize)
            var wet = dry
            var vad: Float = 0
            wet.withUnsafeMutableBufferPointer { buffer in
                if let base = buffer.baseAddress {
                    vad = ykd_rnnoise_process(state, base)
                }
            }
            if vad >= 0.5 && !inSpeech {
                // 刚确认进入说话：前面 lookback 帧很可能是被压掉的开头弱音，改回原始声音
                let start = max(0, frames.count - lookback)
                for i in start..<frames.count {
                    frames[i].useDry = true
                }
                inSpeech = true
                onsetDryRemaining = 3
            } else if vad < 0.2 {
                inSpeech = false
            }
            var useDry = false
            if onsetDryRemaining > 0 {
                useDry = true
                onsetDryRemaining -= 1
            }
            frames.append(Frame(dry: dry, wet: wet, useDry: useDry))
            // 始终留 lookback 帧在手里，等 VAD 确认后决定要不要换回原始声音
            while frames.count > lookback {
                let f = frames.removeFirst()
                output.append(contentsOf: f.useDry ? f.dry : f.wet)
            }
        }
        return output
    }

    /// 一句结束时把手里压着的尾巴（最多 lookback 帧 + 不足一帧的余量）全部交出来，
    /// 不然最后几个字会卡在缓冲里
    func flush() -> [Float] {
        var output: [Float] = []
        output.reserveCapacity((frames.count + 1) * frameSize)
        for f in frames {
            output.append(contentsOf: f.useDry ? f.dry : f.wet)
        }
        frames.removeAll(keepingCapacity: true)
        if !pendingInput.isEmpty {
            output.append(contentsOf: pendingInput)
            pendingInput.removeAll(keepingCapacity: true)
        }
        return output
    }

    /// 丢掉前瞻缓冲里还没吐出来的音频（自动模式朗读结束时清掉录进去的喇叭余音）
    func dropBuffered() {
        pendingInput.removeAll(keepingCapacity: true)
        frames.removeAll(keepingCapacity: true)
        inSpeech = false
        onsetDryRemaining = 0
    }
}
