import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/widgets/encrypted_image.dart';

/// A photo synced from another phone shows as a placeholder until it has
/// downloaded, without trying to read a file that isn't there yet.
void main() {
  testWidgets('a photo still downloading shows a labelled placeholder', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: const Scaffold(
          body: SizedBox.square(
            dimension: 120,
            child: EncryptedImage(
              attachment: Attachment(id: 'p1', filePath: '', mimeType: 'image/jpeg'),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(find.bySemanticsLabel('Photo still downloading'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
