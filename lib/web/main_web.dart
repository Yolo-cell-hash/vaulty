import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import '../services/account_service.dart';
import 'viewer_app.dart';
import 'viewer_controller.dart';
import 'viewer_server.dart';

/// The website's vault page. Build it on its own:
///
/// ```
/// flutter build web -t lib/web/main_web.dart --dart-define=ACCOUNTS=true
/// ```
///
/// It shares the key code and the look with the app, and nothing else: no
/// database, no keychain, nothing written to the browser's storage.
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  enableScreenReaders();
  final controller = ViewerController(
    server: FirestoreViewerServer(),
    enabled: AccountService.enabled,
    label: browserLabel(defaultTargetPlatform),
  )..start();
  runApp(ViewerApp(controller: controller));
}

/// Flutter's web default hides the page from screen readers until a hidden
/// "Enable accessibility" button is pressed. This turns them on from the
/// start, for as long as the page is open.
void enableScreenReaders() => _semantics ??= SemanticsBinding.instance.ensureSemantics();
SemanticsHandle? _semantics;

/// What the phone shows for this browser. Only the system, which the browser
/// reports about itself.
String browserLabel(TargetPlatform platform) => switch (platform) {
  TargetPlatform.macOS => 'Browser on a Mac',
  TargetPlatform.windows => 'Browser on Windows',
  TargetPlatform.linux => 'Browser on Linux',
  TargetPlatform.android => 'Browser on Android',
  TargetPlatform.iOS => 'Browser on iPhone or iPad',
  TargetPlatform.fuchsia => 'A browser',
};
