import Foundation

/// 把后端朗读音频的峰值拉到接近满刻度，让手机外放尽量响。
/// 只处理 16 位 PCM 的 WAV，别的格式原样返回，不动。
/// MP3 增强不了：请求时已经把「外放增强」开关告诉后台（normalize），
/// 由后台在编码前放大，这里只需要如实说明，免得诊断日志看起来像没生效。
enum Loudness {
    struct Result {
        let data: Data
        /// 原始峰值，0...1
        let peak: Float
        /// 实际放大倍数
        let gain: Float
        /// 写给诊断日志的一句话
        let note: String
    }

    static func boost(_ data: Data, enabled: Bool) -> Result {
        guard enabled else {
            return Result(data: data, peak: 0, gain: 1, note: "外放增强关，原样播放")
        }
        guard let info = wavInfo(data) else {
            if isMP3(data) {
                return Result(data: data, peak: 0, gain: 1, note: "MP3：增强已由后台在编码前完成")
            }
            return Result(data: data, peak: 0, gain: 1, note: "不是 PCM WAV，原样播放")
        }
        guard info.format == 1, info.bits == 16, info.channels >= 1,
              info.blockAlign == info.channels * 2 else {
            return Result(data: data, peak: 0, gain: 1,
                          note: "WAV 是 \(info.format) 格式 / \(info.bits) 位 / \(info.channels) 声道，没加增强")
        }
        let count = info.dataSize / 2
        guard count > 0 else {
            return Result(data: data, peak: 0, gain: 1, note: "WAV 没有音频数据")
        }

        var peak = 0
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            for i in 0..<count {
                let offset = info.dataOffset + i * 2
                let lo = Int(base.load(fromByteOffset: offset, as: UInt8.self))
                let hi = Int(base.load(fromByteOffset: offset + 1, as: UInt8.self))
                let value = Int(Int16(bitPattern: UInt16(lo | (hi << 8))))
                peak = max(peak, abs(value))
            }
        }
        guard peak > 0 else {
            return Result(data: data, peak: 0, gain: 1, note: "WAV 是静音")
        }
        let peakRatio = Float(peak) / 32768.0
        let gain = min(4.0, 0.98 / peakRatio)
        guard gain > 1.03 else {
            return Result(data: data, peak: peakRatio, gain: 1,
                          note: String(format: "峰值 %.0f%%，已经够满，不再放大", peakRatio * 100))
        }

        var out = data
        out.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            for i in 0..<count {
                let offset = info.dataOffset + i * 2
                let lo = Int(base.load(fromByteOffset: offset, as: UInt8.self))
                let hi = Int(base.load(fromByteOffset: offset + 1, as: UInt8.self))
                let value = Int(Int16(bitPattern: UInt16(lo | (hi << 8))))
                let scaled = max(-32768, min(32767, Int((Float(value) * gain).rounded())))
                let bits = UInt16(bitPattern: Int16(scaled))
                base.storeBytes(of: UInt8(bits & 0xFF), toByteOffset: offset, as: UInt8.self)
                base.storeBytes(of: UInt8((bits >> 8) & 0xFF), toByteOffset: offset + 1, as: UInt8.self)
            }
        }
        return Result(data: out, peak: peakRatio, gain: gain,
                      note: String(format: "峰值 %.0f%%，放大 %.1f 倍", peakRatio * 100, gain))
    }

    private struct Info {
        var format: Int
        var channels: Int
        var bits: Int
        var blockAlign: Int
        var dataOffset: Int
        var dataSize: Int
    }

    private static func wavInfo(_ data: Data) -> Info? {
        guard data.count >= 44 else { return nil }

        func text(_ offset: Int) -> String? {
            guard offset >= 0, offset + 4 <= data.count else { return nil }
            let start = data.startIndex + offset
            return String(data: data.subdata(in: start..<(start + 4)), encoding: .ascii)
        }
        func u16(_ offset: Int) -> Int? {
            guard offset >= 0, offset + 2 <= data.count else { return nil }
            let b0 = Int(data[data.startIndex + offset])
            let b1 = Int(data[data.startIndex + offset + 1])
            return b0 | (b1 << 8)
        }
        func u32(_ offset: Int) -> Int? {
            guard offset >= 0, offset + 4 <= data.count else { return nil }
            let b0 = Int(data[data.startIndex + offset])
            let b1 = Int(data[data.startIndex + offset + 1])
            let b2 = Int(data[data.startIndex + offset + 2])
            let b3 = Int(data[data.startIndex + offset + 3])
            return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
        }

        guard text(0) == "RIFF", text(8) == "WAVE" else { return nil }
        var format = 0
        var channels = 0
        var bits = 0
        var blockAlign = 0
        var dataOffset = -1
        var dataSize = 0
        var offset = 12
        while offset + 8 <= data.count {
            guard let id = text(offset), let size = u32(offset + 4) else { break }
            let body = offset + 8
            if id == "fmt " {
                guard let f = u16(body), let c = u16(body + 2),
                      let a = u16(body + 12), let b = u16(body + 14) else { return nil }
                // 0xFFFE 是扩展格式，前两个字节的 GUID 才是真正的格式（1 = PCM）
                if f == 0xFFFE, size >= 40, let sub = u16(body + 24) {
                    format = sub
                } else {
                    format = f
                }
                channels = c
                blockAlign = a
                bits = b
            } else if id == "data" {
                dataOffset = body
                dataSize = min(size, data.count - body)
                if format != 0 { break }
            }
            offset = body + size + (size & 1)
        }
        guard format != 0, dataOffset >= 0, dataSize > 0 else { return nil }
        return Info(format: format, channels: channels, bits: bits,
                    blockAlign: blockAlign, dataOffset: dataOffset, dataSize: dataSize)
    }

    /// MP3 文件头：要么是 ID3 标签（"ID3"），要么直接是帧同步 0xFF Ex。
    private static func isMP3(_ data: Data) -> Bool {
        guard data.count >= 3 else { return false }
        let bytes = [UInt8](data.prefix(3))
        if bytes == [0x49, 0x44, 0x33] { return true }           // "ID3"
        return bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0
    }
}
