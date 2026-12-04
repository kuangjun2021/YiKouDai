import Foundation

/// RNNoise 48k 单声道实时降噪。
/// 输入输出都是 48k 浮点；内部按 480 样本（10ms）一帧处理，未满一帧先攒着。
final class RNNoiseDenoiser {
    private var state: UnsafeMutableRawPointer?
    private var pending: [Float] = []
    private var frameSize: Int = 480

    init?() {
        guard let created = ykd_rnnoise_create() else { return nil }
        let size = Int(ykd_rnnoise_frame_size())
        guard size > 0 else {
            ykd_rnnoise_destroy(created)
            return nil
        }
        state = created
        frameSize = size
        pending.reserveCapacity(size * 4)
    }

    deinit {
        if let state = state {
            ykd_rnnoise_destroy(state)
        }
    }

    func reset() {
        pending.removeAll(keepingCapacity: true)
        guard let old = state else { return }
        ykd_rnnoise_destroy(old)
        state = ykd_rnnoise_create()
    }

    func process(_ input: [Float]) -> [Float] {
        guard let state = state else { return input }
        pending.append(contentsOf: input)
        var output: [Float] = []
        output.reserveCapacity(input.count)
        while pending.count >= frameSize {
            var frame = Array(pending[0..<frameSize])
            pending.removeFirst(frameSize)
            frame.withUnsafeMutableBufferPointer { buffer in
                if let base = buffer.baseAddress {
                    ykd_rnnoise_process(state, base)
                }
            }
            output.append(contentsOf: frame)
        }
        return output
    }
}
