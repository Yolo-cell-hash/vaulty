import 'dart:io';
import 'dart:typed_data';

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'auth_service.dart';

/// On-device text recognition with Google ML Kit's bundled Latin model on
/// both iOS and Android. Images never leave the device.
class OcrService {
  OcrService._();

  static final _picker = ImagePicker();

  /// Longest side of a stored photo, in pixels. Text on a card or a document
  /// stays sharp, and a photo comes to about 200–500 KB, so storage holds
  /// more of them (PhotoSync.defaultQuota counts what's stored).
  static const maxSide = 1600.0;

  /// JPEG quality of a stored photo.
  static const quality = 80;

  static Future<File?> pickImage(ImageSource source) async {
    final x = await AuthService.guardExternal(
      () => _picker.pickImage(source: source, maxWidth: maxSide, maxHeight: maxSide, imageQuality: quality),
    );
    return x == null ? null : File(x.path);
  }

  /// Reads a photo held in memory. The recognizer only takes files, so there's
  /// one for as long as that takes.
  static Future<String> recognizeBytes(Uint8List jpeg) async {
    final file = File(p.join((await getTemporaryDirectory()).path, '${const Uuid().v4()}.jpg'));
    try {
      await file.writeAsBytes(jpeg, flush: true);
      return await recognize(file);
    } finally {
      if (await file.exists()) await file.delete();
    }
  }

  static Future<String> recognize(File image) async {
    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final result = await recognizer.processImage(InputImage.fromFilePath(image.path));
      return result.blocks.map((b) => b.lines.map((l) => l.text).join('\n')).join('\n');
    } finally {
      await recognizer.close();
    }
  }
}
