import UIKit

/// 整页倒屏（给对面看/底部麦克风朝向对方）的全局方向开关。
/// 采用系统界面方向锁定而不是只旋转某个 view：状态栏、卡片、按钮、弹窗、下拉、软键盘、
/// 安全区、触控坐标和滚动方向都由系统一起转，并且不会被手机重力感应来回切。
final class DisplayOrientation: NSObject {
    static let shared = DisplayOrientation()
    static let didChange = Notification.Name("yikoudai.displayOrientationChanged")

    private(set) var upsideDown = false
    private var requestGeneration = 0
    private var fallbackTransformApplied = false

    private override init() {
        super.init()
        // 兼容旋转生效后若键盘等新窗口出现，也保持一致方向
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(windowDidBecomeVisible(_:)),
                                               name: UIWindow.didBecomeVisibleNotification,
                                               object: nil)
    }

    /// 只允许当前这一种方向，从系统层面锁死自动旋转
    var mask: UIInterfaceOrientationMask {
        upsideDown ? .portraitUpsideDown : .portrait
    }

    private var targetOrientation: UIInterfaceOrientation {
        upsideDown ? .portraitUpsideDown : .portrait
    }

    func toggle() {
        setUpsideDown(!upsideDown)
    }

    func setUpsideDown(_ value: Bool) {
        guard upsideDown != value else { return }
        upsideDown = value
        Engine.shared.note("倒屏模式：\(value ? "开" : "关")")
        apply()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// 重新声明支持方向并请求系统旋转整个窗口场景
    func apply() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.requestGeneration += 1
            let generation = self.requestGeneration
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }

            // 回正屏时先撤掉兼容旋转，避免等系统回调期间屏幕还倒着
            if !self.upsideDown && self.fallbackTransformApplied {
                self.applyFallback(scene: scene, on: false)
            }

            for window in scene.windows {
                guard let root = window.rootViewController else { continue }
                root.setNeedsUpdateOfSupportedInterfaceOrientations()
                root.setNeedsStatusBarAppearanceUpdate()
                if let nav = root as? UINavigationController {
                    nav.topViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
                    nav.topViewController?.setNeedsStatusBarAppearanceUpdate()
                }
                var presented = root.presentedViewController
                while let p = presented {
                    p.setNeedsUpdateOfSupportedInterfaceOrientations()
                    p.setNeedsStatusBarAppearanceUpdate()
                    presented = p.presentedViewController
                }
            }

            // 再等一轮 runloop，让系统先刷新完成 supportedInterfaceOrientations
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.requestGeneration == generation else { return }
                self.requestGeometryUpdate(on: scene, generation: generation)
            }
        }
    }

    private func requestGeometryUpdate(on scene: UIWindowScene, generation: Int) {
        guard #available(iOS 16.0, *) else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self = self, self.requestGeneration == generation else { return }
                self.applyFallback(scene: scene, on: self.upsideDown)
            }
            return
        }
        let prefs = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: mask)
        scene.requestGeometryUpdate(prefs) { [weak self] error in
            DispatchQueue.main.async {
                guard let self = self, self.requestGeneration == generation else { return }
                Engine.shared.note("倒屏系统方向请求失败：\(error.localizedDescription)")
                self.verify(scene: scene, generation: generation, delay: 0.08)
            }
        }
        verify(scene: scene, generation: generation, delay: 0.5)
    }

    private func verify(scene: UIWindowScene, generation: Int, delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self, self.requestGeneration == generation else { return }
            if scene.interfaceOrientation == self.targetOrientation {
                if self.fallbackTransformApplied {
                    self.applyFallback(scene: scene, on: false)
                }
                return
            }
            if self.upsideDown {
                if !self.fallbackTransformApplied {
                    Engine.shared.note("倒屏系统旋转未生效，改用兼容旋转")
                }
                self.applyFallback(scene: scene, on: true)
                // 若系统旋转稍后才完成，撤掉兼容旋转，避免叠成 360°
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    guard let self = self, self.requestGeneration == generation else { return }
                    if scene.interfaceOrientation == self.targetOrientation && self.fallbackTransformApplied {
                        self.applyFallback(scene: scene, on: false)
                    }
                }
            } else if self.fallbackTransformApplied {
                self.applyFallback(scene: scene, on: false)
            }
        }
    }

    /// 系统几何请求未生效时的兜底：把窗口整体转 180°，保证整页可见可点
    private func applyFallback(scene: UIWindowScene, on: Bool) {
        fallbackTransformApplied = on
        let windows = scene.windows.filter { !$0.isHidden }
        for window in windows {
            window.transform = on ? CGAffineTransform(rotationAngle: .pi) : .identity
            if window.rootViewController is RootController {
                if on {
                    // 倒置后原顶部刘海安全区会落到物理底部；把刘海余量补到新底部，避免物理顶部被遮挡
                    let top = window.safeAreaInsets.top
                    let bottom = window.safeAreaInsets.bottom
                    window.rootViewController?.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 0, bottom: max(0, top - bottom), right: 0)
                } else {
                    window.rootViewController?.additionalSafeAreaInsets = .zero
                }
                window.rootViewController?.setNeedsStatusBarAppearanceUpdate()
            }
        }
    }

    @objc private func windowDidBecomeVisible(_ note: Notification) {
        guard fallbackTransformApplied, let window = note.object as? UIWindow else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.fallbackTransformApplied else { return }
            window.transform = CGAffineTransform(rotationAngle: .pi)
            if window.rootViewController is RootController {
                let top = window.safeAreaInsets.top
                let bottom = window.safeAreaInsets.bottom
                window.rootViewController?.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 0, bottom: max(0, top - bottom), right: 0)
            }
        }
    }

    /// 从后台/锁屏回来时重新确认一次（系统可能把方向恢复）
    func reapplyIfNeeded() {
        guard upsideDown || fallbackTransformApplied else { return }
        apply()
    }
}
