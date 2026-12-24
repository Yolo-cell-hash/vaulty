import UIKit

/// "Vaulty" in other apps' share sheets. Takes photos, PDFs and text, and leaves
/// them encrypted for the app, which adds them once it's unlocked.
///
/// It can't show, read or change anything in the vault, and iOS doesn't let it
/// open the app, so it says to.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let heading = UILabel()
  private let detail = UILabel()
  private let button = UIButton(type: .system)
  private var adding: Task<Void, Never>?

  override func viewDidLoad() {
    super.viewDidLoad()
    layOut()
    say("Adding to Vaulty…", nil)
    adding = Task { @MainActor [weak self] in
      let things = await SharedThings((self?.extensionContext?.inputItems as? [NSExtensionItem]) ?? [])
      if !Task.isCancelled { self?.finish(things) }
    }
  }

  @MainActor private func finish(_ things: SharedThings) {
    spinner.stopAnimating()
    button.configuration = Self.look("Done", background: ink, words: onInk)
    if things.isEmpty {
      return say("Couldn’t add that", Self.why(things.refused))
    }
    do {
      guard try ShareBox.waiting().count < ShareBox.maxWaiting else {
        return say("Vaulty has plenty to add", "Open Vaulty to finish what you’ve already shared, then try again.")
      }
      try ShareBox.put(things.encoded())
      say("Ready in Vaulty", "Open Vaulty to check the details and save it.")
    } catch ShareBox.Failure.notReady {
      say("Set up Vaulty first", "Open Vaulty once, then share this again.")
    } catch {
      say("Couldn’t add that", "Try again.")
    }
  }

  private static func why(_ refused: [SharedThings.Refusal]) -> String {
    if refused.contains(.pdfTooBig) { return "That PDF is over 10 MB, the most Vaulty can keep in one file." }
    if refused.contains(.unreadable) { return "Vaulty couldn’t open it. The file may be damaged." }
    return "Vaulty takes photos, PDFs and text."
  }

  /// Done, or Cancel while it's still adding: then nothing is kept.
  @objc private func close() {
    adding?.cancel()
    extensionContext?.completeRequest(returningItems: nil)
  }

  private func say(_ title: String, _ more: String?) {
    heading.text = title
    detail.text = more
    detail.isHidden = more == nil
    UIAccessibility.post(notification: .screenChanged, argument: heading)
  }

  // MARK: - Looks

  private static func color(_ light: Int, _ dark: Int) -> UIColor {
    UIColor { traits in
      let hex = traits.userInterfaceStyle == .dark ? dark : light
      return UIColor(
        red: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255,
        alpha: 1)
    }
  }

  // The app's colors (lib/theme/app_theme.dart).
  private let surface = color(0xFFFFFF, 0x17161F)
  private let ink = color(0x151419, 0xF3F1EC)
  private let inkSoft = color(0x45424D, 0xBDB9C6)
  private let onInk = color(0xF6F4EF, 0x111114)

  private static func look(_ title: String, background: UIColor, words: UIColor) -> UIButton.Configuration {
    var look = UIButton.Configuration.filled()
    look.title = title
    look.cornerStyle = .capsule
    look.baseBackgroundColor = background
    look.baseForegroundColor = words
    look.contentInsets = .init(top: 14, leading: 24, bottom: 14, trailing: 24)
    return look
  }

  /// A card at the bottom, over the app something is shared from.
  private func layOut() {
    view.backgroundColor = .clear

    heading.font = .preferredFont(forTextStyle: .title2, weight: .bold)
    heading.textColor = ink
    detail.font = .preferredFont(forTextStyle: .body)
    detail.textColor = inkSoft
    for label in [heading, detail] {
      label.numberOfLines = 0
      label.textAlignment = .center
      label.adjustsFontForContentSizeCategory = true
    }
    heading.accessibilityTraits = .header

    spinner.color = ink
    spinner.startAnimating()

    button.configuration = Self.look("Cancel", background: .clear, words: ink)
    button.addTarget(self, action: #selector(close), for: .touchUpInside)

    let stack = UIStackView(arrangedSubviews: [spinner, heading, detail, button])
    stack.axis = .vertical
    stack.spacing = 12
    stack.setCustomSpacing(24, after: detail)

    let card = UIView()
    card.backgroundColor = surface
    card.layer.cornerRadius = 28
    card.layer.cornerCurve = .continuous
    card.addSubview(stack)
    view.addSubview(card)

    stack.translatesAutoresizingMaskIntoConstraints = false
    card.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 28),
      stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 24),
      stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -24),
      stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -24),
      card.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
      card.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
      card.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
      card.topAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
    ])
  }
}

extension UIFont {
  fileprivate static func preferredFont(forTextStyle style: TextStyle, weight: Weight) -> UIFont {
    let size = UIFontDescriptor.preferredFontDescriptor(
      withTextStyle: style, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)
    ).pointSize
    return UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: size, weight: weight))
  }
}
