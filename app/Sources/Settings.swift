import Foundation

extension Notification.Name {
    static let yikoudaiSettingsChanged = Notification.Name("yikoudai.settingsChanged")
}

final class Settings {
    static let shared = Settings()

    struct Model: Codable {
        var apiBase = "https://livetranslatepro.szfreeusers.com"
        var apiKey = ""
        var clientName = "yikoudai"
        // 用户在“麦克风”页点过的那个设备；没点过就是空串，由 App 自动挑
        var preferredInputUID = ""
        // 记住那个设备的名字：蓝牙麦待命的 .playback 会话下系统不暴露输入，界面仍能显示选的是哪个
        var preferredInputName = ""
        // 一拖二无线麦到货后用：两只麦各占一路，我是第几路、对方是第几路（从 0 数）
        var myChannel = 0
        var theirChannel = 1
        var termsEnabled = true
        // 我说完、读完之后要不要自动接着听对方；默认关，每次由人触发
        var autoFollow = false
        // 设置文件版本，用来把老的默认值迁移过来
        var schemaVersion = 3
        // 播放走哪：auto = 跟着耳机/蓝牙音箱，speaker = 强制手机扬声器
        var outputMode = "auto"
        // 每种语言用的音色（后端 /v1/config 里的名字）
        var voiceZh = "huayan"
        var voiceEn = "lessac"
        var voiceMs = "idayu"
        // 手机把“手指双击 / 三击”识别成了哪个命令：playPause / next / previous
        var commandForDouble = "playPause"
        var commandForTriple = "next"
        // 手指手势各管哪一侧：me = 我说，them = 对方说，none = 不响应
        var gestureSingleAction = "none"   // 旧字段，只用于迁移
        var gestureDoubleAction = "me"
        var gestureTripleAction = "them"
        // 我方译文读哪种：auto 跟随对方上一句，或固定 ms / en
        var theirLanguage = "auto"
        // 自动模式：听到中文时播报成哪一种（只一个），ms / en；与手动模式互不影响
        var autoBroadcastTarget = "ms"
        // 语速：slow / normal / fast
        var speechRate = "normal"
        // 主页大字卡的字号倍数和文字颜色
        var cardFontScale: Double = 1.0
        var cardTextColor = "#EAF0FA"
        // 外放增强：把朗读音频的峰值拉到接近满刻度，车间用；默认开
        var loudBoost = true
        // 手机端实时降噪：off / rnnoise（后面可加 gtcrn）
        var denoiseMode = "off"
        // 是否允许蓝牙耳机/眼镜麦克风（HFP 通话通道）；默认关，避免抢占 A2DP 和媒体键
        var allowBluetoothMic = false
        // 上传省带宽：8 kHz 代替 16 kHz（服务器入口带宽只有约 25 KB/秒，16k 音频要 32 KB/秒）；默认关
        var upload8k = false
        // 离线模式：true = 本机识别/翻译/朗读（不连后端）；false = 原来的远端后端
        var offlineMode = false
        // 离线翻译模型：mlkit / nllb600 / nllb1300 / qwen15 / qwen3
        var offlineTranslationModel = "mlkit"
        // 离线朗读系统音色（AVSpeechSynthesisVoice.identifier），空串 = 系统默认
        var offlineVoiceZh = ""
        var offlineVoiceEn = ""
        var offlineVoiceMs = ""
        // 离线自动模式句尾静音判定时长（秒），设置页按毫秒输入；默认 900 毫秒
        var offlineAutoEndSilence: Double = 0.9
        // 离线自动模式是否自动朗读译文（关=只上屏）
        var offlineAutoSpeak = true
        // ===== 识别微调（设置 → 识别微调）=====
        // 在线手动（远程）可调参数，离线模式不受下面 6 项影响
        // 提示音后静音尾巴（毫秒）：默认 10，调大盖提示音回声，调小防吞第一字
        var remoteCueTailMs: Int = 10
        // 开录前补给后端的静音（毫秒）：默认 350
        var remoteLeadSilenceMs: Int = 350
        // 按停后补给后端的尾静音（毫秒）：默认 1350
        var remoteTailSilenceMs: Int = 1350
        // 后端静音断句阈值 postSpeechSilenceDuration（毫秒）：默认 1200
        var remotePostSpeechSilenceMs: Int = 1200
        // 收尾排空后再等多久发 stop（毫秒）：默认 150
        var remoteStopSettleMs: Int = 150
        // 听完按键后等多久结束（同时作为双击取消窗口，毫秒）：默认 350
        var manualKeyStopDelayMs: Int = 350
        // 离线自动本机 VAD：开口音量门槛（默认 0.012）与句尾至少保留静音（毫秒，默认 500）
        var offlineAutoStartFloor: Double = 0.012
        var offlineAutoKeepTailMs: Int = 500

        init() {}

        init(from decoder: Decoder) throws {
            self = Model()
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let v = try c.decodeIfPresent(String.self, forKey: .apiBase) { apiBase = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .apiKey) { apiKey = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .clientName) { clientName = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .preferredInputUID) { preferredInputUID = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .preferredInputName) { preferredInputName = v }
            if let v = try c.decodeIfPresent(Int.self, forKey: .myChannel) { myChannel = v }
            if let v = try c.decodeIfPresent(Int.self, forKey: .theirChannel) { theirChannel = v }
            if let v = try c.decodeIfPresent(Bool.self, forKey: .termsEnabled) { termsEnabled = v }
            if let v = try c.decodeIfPresent(Bool.self, forKey: .autoFollow) { autoFollow = v }
            if let v = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) { schemaVersion = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .outputMode) { outputMode = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .voiceZh) { voiceZh = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .voiceEn) { voiceEn = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .voiceMs) { voiceMs = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .gestureSingleAction) { gestureSingleAction = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .gestureDoubleAction) { gestureDoubleAction = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .gestureTripleAction) { gestureTripleAction = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .commandForDouble) { commandForDouble = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .commandForTriple) { commandForTriple = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .theirLanguage) { theirLanguage = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .autoBroadcastTarget) { autoBroadcastTarget = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .speechRate) { speechRate = v }
            if let v = try c.decodeIfPresent(Double.self, forKey: .cardFontScale) { cardFontScale = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .cardTextColor) { cardTextColor = v }
            if let v = try c.decodeIfPresent(Bool.self, forKey: .loudBoost) { loudBoost = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .denoiseMode) { denoiseMode = v }
            if let v = try c.decodeIfPresent(Bool.self, forKey: .allowBluetoothMic) { allowBluetoothMic = v }
            if let v = try c.decodeIfPresent(Bool.self, forKey: .upload8k) { upload8k = v }
            if let v = try c.decodeIfPresent(Bool.self, forKey: .offlineMode) { offlineMode = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .offlineTranslationModel) { offlineTranslationModel = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .offlineVoiceZh) { offlineVoiceZh = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .offlineVoiceEn) { offlineVoiceEn = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .offlineVoiceMs) { offlineVoiceMs = v }
            if let v = try c.decodeIfPresent(Double.self, forKey: .offlineAutoEndSilence) { offlineAutoEndSilence = v }
            if let v = try c.decodeIfPresent(Bool.self, forKey: .offlineAutoSpeak) { offlineAutoSpeak = v }
            if let v = try c.decodeIfPresent(Int.self, forKey: .remoteCueTailMs) { remoteCueTailMs = v }
            if let v = try c.decodeIfPresent(Int.self, forKey: .remoteLeadSilenceMs) { remoteLeadSilenceMs = v }
            if let v = try c.decodeIfPresent(Int.self, forKey: .remoteTailSilenceMs) { remoteTailSilenceMs = v }
            if let v = try c.decodeIfPresent(Int.self, forKey: .remotePostSpeechSilenceMs) { remotePostSpeechSilenceMs = v }
            if let v = try c.decodeIfPresent(Int.self, forKey: .remoteStopSettleMs) { remoteStopSettleMs = v }
            if let v = try c.decodeIfPresent(Int.self, forKey: .manualKeyStopDelayMs) { manualKeyStopDelayMs = v }
            if let v = try c.decodeIfPresent(Double.self, forKey: .offlineAutoStartFloor) { offlineAutoStartFloor = v }
            if let v = try c.decodeIfPresent(Int.self, forKey: .offlineAutoKeepTailMs) { offlineAutoKeepTailMs = v }
        }
    }

    var model: Model
    private let fileURL: URL

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("yikoudai-settings.json")
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(Model.self, from: data) {
            model = decoded
        } else {
            model = Model()
        }
        // 0.3.0 起：不再自动跳对方，老配置里开着的也关掉一次
        let startingVersion = model.schemaVersion
        if model.schemaVersion < 2 {
            model.autoFollow = false
            model.schemaVersion = 2
            save()
        }
        // 0.5.9 起：双击/三击按“手指”分，不再按耳机命令分
        // 0.5.8 的老配置是“单击命令 / 双击命令 / 三击命令”，映射到新的手指手势：
        //   老单击(播放暂停) = i2 的双击 -> 新双击动作
        //   老双击(下一曲)   = i2 的三击 -> 新三击动作
        if model.schemaVersion < 3 {
            if startingVersion >= 2 {
                let oldSingle = model.gestureSingleAction
                let oldDouble = model.gestureDoubleAction
                model.gestureDoubleAction = oldSingle
                model.gestureTripleAction = oldDouble
            } else {
                model.gestureDoubleAction = "me"
                model.gestureTripleAction = "them"
            }
            model.commandForDouble = "playPause"
            model.commandForTriple = "next"
            model.gestureSingleAction = "none"
            model.schemaVersion = 3
            save()
        }
    }

    var isConfigured: Bool {
        !model.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 去掉末尾斜杠的后端地址，用来拼接口路径
    var baseUrl: String {
        var s = model.apiBase.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// 只写文件，不通知任何人
    func save() {
        if let data = try? JSONEncoder().encode(model) {
            try? data.write(to: fileURL, options: [.atomic])
        }
    }
}
