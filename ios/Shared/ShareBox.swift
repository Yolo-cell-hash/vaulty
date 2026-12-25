import CryptoKit
import Foundation

/// Where things shared to Vaulty wait until the app can add them. Used by both
/// the app and its share extension, through a folder only the two can open.
///
/// The extension runs outside the app's lock, so it can only put things in. It
/// encrypts each share to a public key the app left in the folder; the private
/// key stays in the app's own keychain (ShareBridge), and not even the extension
/// can open what it has written.
enum ShareBox {
  /// In both targets' entitlements, and registered with Apple for both.
  static let group = "group.com.apex.vaulty.vaulty"

  /// Sent to the app when something is put in. It says nothing but that.
  static let arrived = "\(group).arrived" as CFString

  // Android's limits are the same (ShareActivity.kt), and
  // test/share_inbox_test.dart holds all of them to the app's.
  static let maxFiles = 10
  static let maxPdfBytes = 25 * 1024 * 1024
  static let maxTotalBytes = 30 * 1024 * 1024
  static let maxText = 20000
  static let photoSide = 1600
  static let photoQuality = 0.8

  /// Shares kept waiting.
  static let maxWaiting = 20

  enum Failure: Error { case noFolder, notReady, notAShare }

  private static let version: UInt8 = 2

  /// Encrypted this much at a time. iOS closes an extension that uses much more
  /// than 100 MB, and a whole share sealed in one go takes four times its size.
  private static let blockBytes = 1024 * 1024
  private static let tagBytes = 16
  private static let publicKeyBytes = 32
  private static let fileExtension = "share"
  private static let purpose = Data("vaulty share inbox 1".utf8)

  static func folder() throws -> URL {
    guard let shared = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
      throw Failure.noFolder
    }
    var folder = shared.appendingPathComponent("ShareInbox", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    // Nothing in the vault goes into iCloud or computer backups; nor does this.
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try folder.setResourceValues(values)
    return folder
  }

  private static func keyFile() throws -> URL { try folder().appendingPathComponent("public.key") }

  static func publish(_ key: Curve25519.KeyAgreement.PublicKey) throws {
    let file = try keyFile()
    if (try? Data(contentsOf: file)) == key.rawRepresentation { return }
    try key.rawRepresentation.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }

  /// The shares waiting, oldest first. Their names start with the time.
  static func waiting() throws -> [String] {
    try FileManager.default.contentsOfDirectory(at: folder(), includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == fileExtension }
      .map { $0.deletingPathExtension().lastPathComponent }
      .filter(isId)
      .sorted()
  }

  /// [pieces] one after another make up the share.
  static func put(_ pieces: [Data]) throws {
    // Written by the app when it first opens. Until then there's no vault either.
    guard let raw = try? Data(contentsOf: keyFile()),
      let theirs = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw)
    else { throw Failure.notReady }
    let mine = Curve25519.KeyAgreement.PrivateKey()
    let key = try sharedKey(mine, theirs, sender: mine.publicKey)
    let id = String(format: "%013lld-%@", Int64(Date().timeIntervalSince1970 * 1000), UUID().uuidString.lowercased())
    // Somewhere else until it's all there, so a half-written share is never
    // picked up. iOS empties this folder if the extension is closed midway.
    let partial = FileManager.default.temporaryDirectory.appendingPathComponent(id)
    defer { try? FileManager.default.removeItem(at: partial) }
    try Data([version] + mine.publicKey.rawRepresentation).write(to: partial, options: .completeFileProtection)
    let out = try FileHandle(forWritingTo: partial)
    defer { try? out.close() }
    try out.seekToEnd()
    try seal(pieces, using: key) { try out.write(contentsOf: $0) }
    try out.synchronize()
    try FileManager.default.moveItem(at: partial, to: file(id))
    CFNotificationCenterPostNotification(
      CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(arrived), nil, nil, true)
  }

  static func read(_ id: String, with key: Curve25519.KeyAgreement.PrivateKey) throws -> Data {
    let sealed = try Data(contentsOf: file(id), options: .mappedIfSafe)
    guard sealed.count > 1 + publicKeyBytes, sealed.first == version else { throw Failure.notAShare }
    let sender = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: sealed.dropFirst().prefix(publicKeyBytes))
    return try open(sealed.dropFirst(1 + publicKeyBytes), using: sharedKey(key, sender, sender: sender))
  }

  private static func seal(_ pieces: [Data], using key: SymmetricKey, write: (Data) throws -> Void) throws {
    var left = pieces.reduce(0) { $0 + $1.count }
    var block = Data(capacity: blockBytes)
    var index: UInt64 = 0
    for piece in pieces {
      var rest = piece[...]
      while !rest.isEmpty {
        let part = rest.prefix(blockBytes - block.count)
        block.append(part)
        rest = rest.dropFirst(part.count)
        left -= part.count
        guard block.count == blockBytes || left == 0 else { continue }
        try autoreleasepool {
          let box = try AES.GCM.seal(block, using: key, nonce: nonce(index, last: left == 0))
          try write(box.ciphertext + box.tag)
        }
        block.removeAll(keepingCapacity: true)
        index += 1
      }
    }
  }

  private static func open(_ sealed: Data, using key: SymmetricKey) throws -> Data {
    var contents = Data(capacity: sealed.count)
    var rest = sealed
    var index: UInt64 = 0
    while !rest.isEmpty {
      let block = rest.prefix(blockBytes + tagBytes)
      guard block.count > tagBytes else { throw Failure.notAShare }
      rest = rest.dropFirst(block.count)
      try autoreleasepool {
        let box = try AES.GCM.SealedBox(
          nonce: nonce(index, last: rest.isEmpty), ciphertext: block.dropLast(tagBytes), tag: block.suffix(tagBytes))
        contents.append(try AES.GCM.open(box, using: key))
      }
      index += 1
    }
    return contents
  }

  /// Each share has a key of its own, so counting blocks never repeats a nonce.
  /// The count and the mark on the last one mean that blocks moved around, or a
  /// file cut short, won't open.
  private static func nonce(_ index: UInt64, last: Bool) throws -> AES.GCM.Nonce {
    var bytes = Data([0, 0, 0, last ? 1 : 0])
    withUnsafeBytes(of: index.bigEndian) { bytes.append(contentsOf: $0) }
    return try AES.GCM.Nonce(data: bytes)
  }

  static func remove(_ id: String) throws {
    let file = try file(id)
    if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
  }

  /// Everything waiting, and the public key: the app publishes a new one.
  static func clear() throws { try FileManager.default.removeItem(at: folder()) }

  private static func file(_ id: String) throws -> URL {
    guard isId(id) else { throw Failure.notAShare }
    return try folder().appendingPathComponent(id).appendingPathExtension(fileExtension)
  }

  private static func isId(_ name: String) -> Bool {
    name.range(of: "^[0-9]{13}-[0-9a-f-]{36}$", options: .regularExpression) != nil
  }

  private static func sharedKey(
    _ mine: Curve25519.KeyAgreement.PrivateKey,
    _ theirs: Curve25519.KeyAgreement.PublicKey,
    sender: Curve25519.KeyAgreement.PublicKey
  ) throws -> SymmetricKey {
    try mine.sharedSecretFromKeyAgreement(with: theirs).hkdfDerivedSymmetricKey(
      using: SHA256.self, salt: sender.rawRepresentation, sharedInfo: purpose, outputByteCount: 32)
  }
}
