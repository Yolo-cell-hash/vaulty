import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func sceneDidEnterBackground(_ scene: UIScene) {
    super.sceneDidEnterBackground(scene)
    // iOS takes its picture for the app switcher once this returns.
    AppCover.put(over: scene)
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    AppCover.liftIfForgotten()
  }
}

/// Hides what was open from the app switcher while App lock is on. Flutter
/// draws a cover of its own, but the side button leaves it no time to (#129).
/// The other side is lib/services/app_cover.dart, which says when Flutter has
/// drawn again and this can go.
final class AppCover: NSObject, FlutterPlugin {
  private static var on = false
  private static var window: UIWindow?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "vaulty/cover", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(AppCover(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "use":
      Self.on = call.arguments as? Bool ?? false
      result(nil)
    case "lift":
      Self.lift()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// The launch screen, which shows nothing of the vault. It has a window of
  /// its own, as the keyboard comes back above the app's, with the last word
  /// typed in its suggestions.
  static func put(over scene: UIScene) {
    guard on, window == nil, let scene = scene as? UIWindowScene,
      let screen = UIStoryboard(name: "LaunchScreen", bundle: nil).instantiateInitialViewController()
    else { return }
    let cover = UIWindow(windowScene: scene)
    cover.rootViewController = screen
    cover.windowLevel = UIWindow.Level(rawValue: .greatestFiniteMagnitude)
    cover.isHidden = false
    cover.layoutIfNeeded()
    window = cover
  }

  /// Should Dart never answer, the app can still be used.
  static func liftIfForgotten() {
    guard let waiting = window else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
      if window === waiting { lift() }
    }
  }

  private static func lift() {
    // Away again since Dart asked: the next return takes it off.
    guard let cover = window, UIApplication.shared.applicationState != .background else { return }
    window = nil
    UIView.animate(withDuration: 0.15, animations: { cover.alpha = 0 }) { _ in cover.isHidden = true }
  }
}
