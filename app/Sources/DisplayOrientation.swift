import UIKit

/// 整页倒屏（给对面看/底部麦克风朝向对方）的全局方向开关。
/// 采用系统界面方向锁定而不是旋转某个 view：状态栏、卡片、按钮、弹窗、下拉、软键盘、
/// 安全区、触控坐标和滚动方向都由系统一起转，并且不会被手机重力感应来回切。
final class DisplayOrientation {
    static let shared = DisplayOrientation()
    static let didChange = Notification.Name("yikoudai.displayOrientationChanged")

    private(set) var upsideDown = false
    private init() {}

    /// 只允许当前这一种方向，从系统层面锁死自动旋转
    var mask: UIInterfaceOrientationMask {
        upsideDown ? .portraitUpsideDown : .portrait
    }

    func toggle() {
        setUpsideDown(!upsideDown)
    }

    func setUpsideDown(_ value: Bool) {
        guard upsideDown != value else { return }
        upsideDown = value
        apply()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// 重新声明支持方向并请求系统旋转整个窗口场景
    func apply() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
            for window in scene.windows {
                guard let root = window.rootViewController else { continue }
                root.setNeedsUpdateOfSupportedInterfaceOrientations()
                root.setNeedsStatusBarAppearanceUpdate()
                var presented = root.presentedViewController
                while let p = presented {
                    p.setNeedsUpdateOfSupportedInterfaceOrientations()
                    p.setNeedsStatusBarAppearanceUpdate()
                    presented = p.presentedViewController
                }
            }
            if #available(iOS 16.0, *) {
                let prefs = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: self.mask)
                scene.requestGeometryUpdate(prefs) { error in
                    DispatchQueue.main.async {
                        Engine.shared.note("倒屏方向切换失败：\(error.localizedDescription)")
                    }
                }
            }
        }
    }

    /// 从后台/锁屏回来时重新确认一次（系统可能把方向恢复）
    func reapplyIfNeeded() {
        guard upsideDown else { return }
        apply()
    }
}
