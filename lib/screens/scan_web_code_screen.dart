import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../services/web_access.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import '../widgets/glyphs.dart';

/// The camera, until it sees a Vaulty website code. Pops with the code's text.
class ScanWebCodeScreen extends StatefulWidget {
  const ScanWebCodeScreen({super.key});

  @override
  State<ScanWebCodeScreen> createState() => _ScanWebCodeScreenState();
}

class _ScanWebCodeScreenState extends State<ScanWebCodeScreen> {
  final _camera = MobileScannerController(formats: const [BarcodeFormat.qrCode]);
  bool _done = false;

  @override
  void dispose() {
    _camera.dispose();
    super.dispose();
  }

  void _seen(BarcodeCapture capture) {
    if (_done) return;
    for (final code in capture.barcodes) {
      final text = code.rawValue;
      if (text != null && text.startsWith('${WebLinkCode.prefix}:')) {
        _done = true;
        Navigator.of(context).pop(text);
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _camera,
            onDetect: _seen,
            errorBuilder: (context, error) => Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  error.errorCode == MobileScannerErrorCode.permissionDenied
                      ? 'Vaulty needs the camera to scan the code. Allow it in Settings, then try again.'
                      : 'The camera didn’t start. Try again in a moment.',
                  style: context.type.body.copyWith(color: Colors.white),
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  VIconButton(G.close, label: 'Close', color: Colors.white, onTap: () => Navigator.of(context).pop()),
                  const Spacer(),
                  Text(
                    'Point the camera at the code on your computer.',
                    style: context.type.body.copyWith(color: Colors.white),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
