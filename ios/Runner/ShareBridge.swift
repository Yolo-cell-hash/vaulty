import CryptoKit
import Flutter
import Foundation
import Security

/// The app's side of ShareBox, for lib/services/share_inbox.dart. Holds the
/// private key that opens what the share extension leaves.
final class ShareBridge: NSObject, FlutterPlugin {
  private let queue = DispatchQueue(label: "vaulty.share", qos: .userInitiated)
  private let channel: FlutterMethodChannel

  private init(channel: FlutterMethodChannel) {
    self.channel = channel
    super.init()
    // Sharing from Vaulty itself never leaves the app, so coming back to it
    // isn't enough to notice.
    CFNotificationCenterAddObserver(
      CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
      { _, bridge, _, _, _ in
        guard let bridge else { return }
        let channel = Unmanaged<ShareBridge>.fromOpaque(bridge).takeUnretainedValue().channel
        DispatchQueue.main.async { channel.invokeMethod("arrived", arguments: nil) }
      }, ShareBox.arrived, nil, .deliverImmediately)
  }

  deinit {
    CFNotificationCenterRemoveEveryObserver(
      CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque())
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "vaulty/share", binaryMessenger: registrar.messenger())
    let bridge = ShareBridge(channel: channel)
    registrar.addMethodCallDelegate(bridge, channel: channel)
    // So the extension can encrypt to it from the first launch on.
    bridge.queue.async {
      do { try ShareBox.publish(try Self.key().publicKey) } catch { NSLog("Vaulty: sharing isn't set up (\(type(of: error)))") }
    }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let id = call.arguments as? String ?? ""
    switch call.method {
    case "waiting": answer(result) { try ShareBox.waiting() }
    case "read": answer(result) { FlutterStandardTypedData(bytes: try ShareBox.read(id, with: Self.key())) }
    case "remove": answer(result) { try ShareBox.remove(id); return nil }
    case "clear":
      answer(result) {
        try ShareBox.clear()
        SecItemDelete(Self.item as CFDictionary)
        try ShareBox.publish(try Self.key().publicKey)
        return nil
      }
    default: result(FlutterMethodNotImplemented)
    }
  }

  private func answer(_ result: @escaping FlutterResult, _ work: @escaping () throws -> Any?) {
    queue.async {
      let value: Any?
      do {
        value = try work()
      } catch {
        // Damaged, or its key is gone: it will never open. Anything else, like a
        // locked phone, may only be for now.
        let broken = error is CryptoKitError || (error as? ShareBox.Failure) == .notAShare
        // The kind of failure only, never what was shared.
        value = FlutterError(code: broken ? "BROKEN" : "SHARE", message: "\(type(of: error))", details: nil)
      }
      DispatchQueue.main.async { result(value) }
    }
  }

  // MARK: - The key

  private struct KeychainFailure: Error { let status: OSStatus }

  private static let item: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "vaulty.share",
    kSecAttrAccount as String: "private_key",
  ]

  /// Makes a new key only when there is none. Any other failure, such as a
  /// phone not unlocked since it restarted, must not replace the one in use.
  private static func key() throws -> Curve25519.KeyAgreement.PrivateKey {
    var query = item
    query[kSecReturnData as String] = true
    var found: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &found)
    if status == errSecSuccess, let raw = found as? Data {
      return try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw)
    }
    guard status == errSecItemNotFound else { throw KeychainFailure(status: status) }
    let key = Curve25519.KeyAgreement.PrivateKey()
    var new = item
    new[kSecValueData as String] = key.rawRepresentation
    new[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    let added = SecItemAdd(new as CFDictionary, nil)
    guard added == errSecSuccess else { throw KeychainFailure(status: added) }
    return key
  }
}
