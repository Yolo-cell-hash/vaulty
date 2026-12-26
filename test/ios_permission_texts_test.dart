import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// What iOS shows when Vaulty asks for something. Photos sync with the vault
/// now, so none of it may say that they stay on the phone (#132).
void main() {
  test('no permission text says that photos or the vault stay on the phone', () {
    final plist = File('ios/Runner/Info.plist').readAsStringSync();
    final texts = {
      for (final m in RegExp(r'<key>(NS\w+UsageDescription)</key>\s*<string>([^<]*)</string>').allMatches(plist))
        m[1]!: m[2]!,
    };
    expect(texts.keys, containsAll(['NSCameraUsageDescription', 'NSPhotoLibraryUsageDescription']));
    for (final MapEntry(key: name, value: text) in texts.entries) {
      expect(text, isNot(matches(RegExp('never leave|on-device|stays? on', caseSensitive: false))), reason: name);
    }
  });
}
