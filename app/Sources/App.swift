import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        CrashLog.install()
        return true
    }

    /// 窗口支持的方向由全局倒屏开关决定，避免 VC 层级默认排除倒置竖屏
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        DisplayOrientation.shared.mask
    }

    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options connectionOptions: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        window.tintColor = .ykAccent
        window.rootViewController = RootController()
        window.makeKeyAndVisible()
        self.window = window
        Engine.shared.start()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        // 从后台/锁屏回来时，若之前开着倒屏就重新锁回倒屏方向
        DisplayOrientation.shared.reapplyIfNeeded()
    }
}
