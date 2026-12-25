import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Collects the photos, PDFs and text in a share, and lays them out the way
/// lib/services/share_inbox.dart reads them.
struct SharedThings {
  enum Refusal: String { case pdfTooBig, tooMany, unsupported, unreadable }

  private(set) var refused: [Refusal] = []
  private var words: [String] = []
  private var files: [(type: String, name: String?, bytes: Data)] = []

  var isEmpty: Bool { files.isEmpty && text.isEmpty }

  private var text: String {
    String(words.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines).prefix(ShareBox.maxText))
  }

  private var total: Int { files.reduce(0) { $0 + $1.bytes.count } }

  init(_ items: [NSExtensionItem]) async {
    let providers = items.flatMap { $0.attachments ?? [] }
    var opened = 0
    for provider in providers {
      if let type = provider.type(of: .pdf) {
        opened += 1
        guard opened <= ShareBox.maxFiles else { refuse(.tooMany); continue }
        switch await provider.pdf(type) {
        case .success(let pdf): add("application/pdf", pdf.name, pdf.bytes)
        case .failure(let why): refuse(why)
        }
      } else if provider.type(of: .image) != nil || provider.canLoadObject(ofClass: UIImage.self) {
        opened += 1
        guard opened <= ShareBox.maxFiles else { refuse(.tooMany); continue }
        if let bytes = await provider.photo() {
          add("image/jpeg", provider.suggestedName, bytes)
        } else {
          refuse(.unreadable)
        }
      } else if provider.type(of: .plainText) != nil {
        if let text = await provider.words() { words.append(text) }
      } else if provider.type(of: .url) == nil {
        // A link next to a photo or some text is only where it came from.
        refuse(.unsupported)
      }
    }
    // Some apps put the text on the share itself.
    if words.isEmpty { words = items.compactMap { $0.attributedContentText?.string } }
  }

  private mutating func refuse(_ why: Refusal) {
    if !refused.contains(why) { refused.append(why) }
  }

  private mutating func add(_ type: String, _ name: String?, _ bytes: Data) {
    guard total + bytes.count <= ShareBox.maxTotalBytes else { return refuse(.tooMany) }
    files.append((type, name.map { String($0.prefix(120)) }, bytes))
  }

  /// One after another, these make up the share. Kept apart, because joining
  /// them would need as much memory again.
  func pieces() throws -> [Data] {
    let header = try JSONSerialization.data(withJSONObject: [
      "version": 1,
      "text": text,
      "files": files.map { file -> [String: Any] in
        var entry: [String: Any] = ["type": file.type, "size": file.bytes.count]
        entry["name"] = file.name
        return entry
      },
      "refused": refused.map(\.rawValue),
    ])
    var size = UInt32(header.count).bigEndian
    return [Data(bytes: &size, count: 4), header] + files.map(\.bytes)
  }
}

extension SharedThings.Refusal: Error {}

extension NSItemProvider {
  /// The exact type offered that is a kind of [type], if any.
  func type(of type: UTType) -> String? {
    registeredTypeIdentifiers.first { UTType($0)?.conforms(to: type) ?? false }
  }

  /// The file only exists until [read] returns.
  private func file<T>(_ type: String, _ read: @escaping (URL) -> T?) async -> T? {
    await withCheckedContinuation { done in
      loadFileRepresentation(forTypeIdentifier: type) { url, _ in done.resume(returning: url.flatMap(read)) }
    }
  }

  fileprivate func pdf(_ type: String) async -> Result<(name: String?, bytes: Data), SharedThings.Refusal> {
    let suggested = suggestedName
    return await file(type) { url -> Result<(name: String?, bytes: Data), SharedThings.Refusal>? in
      let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
      if size > ShareBox.maxPdfBytes { return .failure(.pdfTooBig) }
      guard let bytes = try? Data(contentsOf: url) else { return nil }
      // By what's in the file, never its name. Readers accept a little junk
      // before the header, so the app does too.
      guard bytes.prefix(1024).range(of: Data("%PDF-".utf8)) != nil else { return .failure(.unreadable) }
      return .success((Self.pdfName(suggested, url), bytes))
    } ?? .failure(.unreadable)
  }

  /// What the PDF is called. Files and Mail suggest no name, but hand over a
  /// file that has it. An app with only bytes to give may make up an ID, which
  /// says nothing.
  private static func pdfName(_ suggested: String?, _ url: URL) -> String? {
    let own = url.deletingPathExtension().lastPathComponent
    guard let name = [suggested, own].compactMap({ $0 }).first(where: { !$0.isEmpty && UUID(uuidString: $0) == nil })
    else { return nil }
    return name.lowercased().hasSuffix(".pdf") ? name : "\(name).pdf"
  }

  /// The photo as the app stores one: upright, no side over 1600, and without
  /// the place and time a camera writes into it.
  fileprivate func photo() async -> Data? {
    if let type = type(of: .image), let bytes = await file(type, { url in Self.smaller(CGImageSourceCreateWithURL(url as CFURL, nil)) }) {
      return bytes
    }
    // A picture that never was a file, like a screenshot still being marked up.
    let image: UIImage? = await withCheckedContinuation { done in
      guard canLoadObject(ofClass: UIImage.self) else { return done.resume(returning: nil) }
      _ = loadObject(ofClass: UIImage.self) { image, _ in done.resume(returning: image as? UIImage) }
    }
    return image?.pngData().flatMap { Self.smaller(CGImageSourceCreateWithData($0 as CFData, nil)) }
  }

  /// Never opens the photo at full size: an extension has little memory.
  private static func smaller(_ source: CGImageSource?) -> Data? {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: ShareBox.photoSide,
    ]
    guard let source, let photo = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    let bounds = CGRect(x: 0, y: 0, width: photo.width, height: photo.height)
    return UIGraphicsImageRenderer(bounds: bounds, format: format).jpegData(withCompressionQuality: ShareBox.photoQuality) {
      // JPEG has no transparency, and would turn it black.
      UIColor.white.setFill()
      $0.fill(bounds)
      UIImage(cgImage: photo).draw(in: bounds)
    }
  }

  fileprivate func words() async -> String? {
    await withCheckedContinuation { done in
      guard canLoadObject(ofClass: NSString.self) else { return done.resume(returning: nil) }
      _ = loadObject(ofClass: NSString.self) { text, _ in done.resume(returning: text as? String) }
    }
  }
}
