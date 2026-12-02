import Foundation

extension Notification.Name {
    static let yikoudaiSettingsChanged = Notification.Name("yikoudai.settingsChanged")
}

final class Settings {
    static let shared = Settings()

    struct Model: Codable {
        var apiBase: String = "https://livetranslatepro.szfreeusers.com"
        var apiKey: String = ""
        var clientName: String = "yikoudai"
        // 测试期用蓝牙耳机的麦克风；插线的无线麦到了改成 false
        var useBluetoothMic: Bool = true
        // 两只麦各占一个声道：我是第几个、对方是第几个（从 0 数）
        var myChannel: Int = 0
        var theirChannel: Int = 1
        var termsEnabled: Bool = true
        // 我说完、音箱读完之后，自动接着听对方几秒
        var autoFollow: Bool = true
        // 判断“有人开始说话了”的能量门限
        var speechThreshold: Float = 0.03
        // 按键后多久没人说话就取消（秒）
        var idleTimeout: Double = 10
        // 我方译文读哪种：auto 跟随对方上一句，或固定 ms / en
        var theirLanguage: String = "auto"

        init() {}

        init(from decoder: Decoder) throws {
            self = Model()
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let v = try c.decodeIfPresent(String.self, forKey: .apiBase) { apiBase = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .apiKey) { apiKey = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .clientName) { clientName = v }
            if let v = try c.decodeIfPresent(Bool.self, forKey: .useBluetoothMic) { useBluetoothMic = v }
            if let v = try c.decodeIfPresent(Int.self, forKey: .myChannel) { myChannel = v }
            if let v = try c.decodeIfPresent(Int.self, forKey: .theirChannel) { theirChannel = v }
            if let v = try c.decodeIfPresent(Bool.self, forKey: .termsEnabled) { termsEnabled = v }
            if let v = try c.decodeIfPresent(Bool.self, forKey: .autoFollow) { autoFollow = v }
            if let v = try c.decodeIfPresent(Float.self, forKey: .speechThreshold) { speechThreshold = v }
            if let v = try c.decodeIfPresent(Double.self, forKey: .idleTimeout) { idleTimeout = v }
            if let v = try c.decodeIfPresent(String.self, forKey: .theirLanguage) { theirLanguage = v }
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

    /// 只写文件。要不要通知页面刷新，由调用的人决定
    func save() {
        if let data = try? JSONEncoder().encode(model) {
            try? data.write(to: fileURL, options: [.atomic])
        }
    }
}
