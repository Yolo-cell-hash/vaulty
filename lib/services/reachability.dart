import 'dart:async';
import 'dart:io';

/// Whether this phone can reach the internet at all, to tell someone who
/// must sign in, and can't yet, why not. A name lookup is enough: it fails at
/// once in airplane mode or with no network.
abstract final class Reachability {
  /// Swapped in tests.
  static Future<bool> Function() check = _lookup;

  static Future<bool> _lookup() async {
    try {
      final found = await InternetAddress.lookup('firebase.google.com').timeout(const Duration(seconds: 4));
      return found.isNotEmpty && found.first.rawAddress.isNotEmpty;
    } on SocketException {
      return false;
    } on TimeoutException {
      return false;
    }
  }
}
