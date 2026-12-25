import Flutter
import UIKit
import UserNotifications
import flutter_local_notifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Lets flutter_local_notifications present expiry alerts in the foreground.
    UNUserNotificationCenter.current().delegate = self as UNUserNotificationCenterDelegate
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  /// The plugin tells iOS a tap is dealt with before the Dart code that saves
  /// the new reminder has started, and iOS then freezes an app that isn't open.
  /// So ask for time to finish first.
  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    if response.actionIdentifier.hasPrefix("later_") { ReminderWake.stayAwake() }
    super.userNotificationCenter(center, didReceive: response, withCompletionHandler: completionHandler)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    // "Remind me tomorrow" on a reminder runs without opening the app, in an
    // engine of its own that needs the plugins too.
    FlutterLocalNotificationsPlugin.setPluginRegistrantCallback { registry in
      GeneratedPluginRegistrant.register(with: registry)
      if let registrar = registry.registrar(forPlugin: "ReminderWake") {
        ReminderWake.register(with: registrar)
      }
    }
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "CalendarBridge") {
      CalendarBridge.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "AppCover") {
      AppCover.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ShareBridge") {
      ShareBridge.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ClipboardBridge") {
      ClipboardBridge.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ReminderWake") {
      ReminderWake.register(with: registrar)
    }
  }
}

/// Keeps Vaulty awake while "Remind me later" is saved, and tells the app
/// whether it was started out of sight for that. The other side is
/// lib/services/reminder_wake.dart.
final class ReminderWake: NSObject, FlutterPlugin {
  /// One for each tap still being saved.
  private static var tasks: [UIBackgroundTaskIdentifier] = []

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "vaulty/reminders", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(ReminderWake(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "hidden":
      result(UIApplication.shared.applicationState == .background)
    case "done":
      result(nil)
      if let task = Self.tasks.first { Self.end(task) }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  static func stayAwake() {
    var task = UIBackgroundTaskIdentifier.invalid
    task = UIApplication.shared.beginBackgroundTask(withName: "Put off a reminder") { end(task) }
    if task != .invalid { tasks.append(task) }
  }

  private static func end(_ task: UIBackgroundTaskIdentifier) {
    guard let i = tasks.firstIndex(of: task) else { return }
    tasks.remove(at: i)
    UIApplication.shared.endBackgroundTask(task)
  }
}

/// Copies a secret for lib/services/private_clipboard.dart: iOS clears it after
/// the time Dart gives, and doesn't pass it on to the person's other devices.
final class ClipboardBridge: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "vaulty/clipboard", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(ClipboardBridge(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "copy" else { return result(FlutterMethodNotImplemented) }
    let args = call.arguments as? [String: Any] ?? [:]
    guard let text = args["text"] as? String else {
      return result(FlutterError(code: "ARGUMENT", message: "Text is required", details: nil))
    }
    var options: [UIPasteboard.OptionsKey: Any] = [.localOnly: true]
    if let seconds = args["seconds"] as? Int {
      options[.expirationDate] = Date().addingTimeInterval(TimeInterval(seconds))
    }
    UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: options)
    result(nil)
  }
}
