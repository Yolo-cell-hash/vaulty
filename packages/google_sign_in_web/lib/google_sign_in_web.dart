/// Google sign-in on the website: none. The real plugin loads a script from
/// accounts.google.com when the page starts, into a page that shows a
/// decrypted vault and never offers Google sign-in (#102).
///
/// `dependency_overrides` in the app's pubspec.yaml puts this in its place.
class NoGoogleSignIn {
  /// Called by Flutter's generated code for web plugins. Leaving
  /// `GoogleSignInPlatform.instance` alone means any call to Google sign-in in
  /// the website fails, instead of quietly loading the script.
  static void registerWith(Object registrar) {}
}
