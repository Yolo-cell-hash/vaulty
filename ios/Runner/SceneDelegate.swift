import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func sceneDidEnterBackground(_ scene: UIScene) {
    super.sceneDidEnterBackground(scene)
    // iOS takes its picture for the app switcher once this returns.
    AppCover.put(over: window)
  }

  override func sceneWillEnterForeground(_ scene: UIScene) {
    AppCover.closeKeyboard(in: window)
    super.sceneWillEnterForeground(scene)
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
  private static var view: UIView?
  private static var leftAt = Date()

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

  /// The launch screen, which shows nothing of the vault.
  static func put(over window: UIWindow?) {
    guard on else { return }
    // Also when the last cover is still there: this is a new time away.
    leftAt = Date()
    guard view == nil, let window,
      let cover = UIStoryboard(name: "LaunchScreen", bundle: nil).instantiateInitialViewController()?.view
    else { return }
    cover.frame = window.bounds
    cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    window.addSubview(cover)
    window.layoutIfNeeded()
    view = cover
  }

  /// iOS brings the keyboard back above any cover, with the last word typed in
  /// its suggestions. So it goes first when the lock screen is about to go up:
  /// after 20 seconds away (`AppLock.grace`), and a second to be sure.
  static func closeKeyboard(in window: UIWindow?) {
    if view != nil, Date().timeIntervalSince(leftAt) > 19 { window?.endEditing(true) }
  }

  /// Should Dart never answer, the app can still be used. Leaving again in the
  /// meantime starts this over, on the next return.
  static func liftIfForgotten() {
    let left = leftAt
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
      if leftAt == left { lift() }
    }
  }

  private static func lift() {
    // Away again since Dart asked: the next return takes it off.
    guard let cover = view, UIApplication.shared.applicationState != .background else { return }
    view = nil
    UIView.animate(withDuration: 0.15, animations: { cover.alpha = 0 }) { _ in cover.removeFromSuperview() }
  }
}
