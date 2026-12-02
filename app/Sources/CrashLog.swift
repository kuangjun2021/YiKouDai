import Foundation
import Darwin

/// 把闪退原因记到文件里，下次打开 App 在“诊断”页能看到
enum CrashLog {
    static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("yikoudai-crash.log")
    }

    private static let lock = NSLock()
    private static var signalFD: Int32 = -1
    private static let signalMessage = Data("崩溃信号：Swift 断言或系统信号\n".utf8)

    static func install() {
        _ = signalMessage
        signalFD = open(fileURL.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        NSSetUncaughtExceptionHandler(ykExceptionHandler)
        for sig in [SIGABRT, SIGILL, SIGSEGV, SIGFPE, SIGBUS, SIGTRAP] {
            signal(sig, ykCrashSignalHandler)
        }
    }

    static func handleSignal(_ sig: Int32) {
        if signalFD >= 0 {
            signalMessage.withUnsafeBytes { _ = Darwin.write(signalFD, $0.baseAddress, signalMessage.count) }
        }
        signal(sig, SIG_DFL)
        raise(sig)
    }

    static func write(_ text: String) {
        lock.lock()
        defer { lock.unlock() }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let body = "===== \(stamp) =====\n" + text + "\n\n"
        guard let data = body.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: fileURL) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    static func read() -> String {
        (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
    }

    static func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}

/// 信号处理必须是 C 函数，不能带捕获
private func ykCrashSignalHandler(_ sig: Int32) {
    CrashLog.handleSignal(sig)
}

/// 异常处理同样必须是 C 函数
private func ykExceptionHandler(_ exception: NSException) {
    let text = "异常：\(exception.name.rawValue)\n原因：\(exception.reason ?? "-")\n调用栈：\n"
        + exception.callStackSymbols.joined(separator: "\n")
    CrashLog.write(text)
}
