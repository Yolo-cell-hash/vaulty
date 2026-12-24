import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image_picker/image_picker.dart';

import 'auth_service.dart';
import 'picked_files.dart';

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

  /// Asks for a photo. The file is a readable copy: hand it to
  /// AttachmentStore.importFile, or to [PickedFiles.discard].
  static Future<File?> pickImage(ImageSource source) async {
    final XFile? x;
    try {
      x = await AuthService.guardExternal(
        () => _picker.pickImage(source: source, maxWidth: maxSide, maxHeight: maxSide, imageQuality: quality),
      );
    } on Object {
      await PickedFiles.clear();
      rethrow;
    }
    if (x == null) return null;
    return PickedFiles.take(File(x.path));
  }

  static Future<String> recognize(File image) => _read(InputImage.fromFilePath(image.path));

  /// Reads a photo held in memory, without it ever becoming a file.
  static Future<String> recognizePhoto(Uint8List photo) async {
    final codec = await ui.instantiateImageCodec(photo);
    final image = (await codec.getNextFrame()).image;
    codec.dispose();
    try {
      final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (rgba == null) return '';
      return await recognizePixels(rgba.buffer.asUint8List(), width: image.width, height: image.height);
    } finally {
      image.dispose();
    }
  }

  /// Reads a picture held in memory, as raw RGBA: a scanned PDF's page is
  /// drawn and read without ever becoming a file.
  static Future<String> recognizePixels(Uint8List rgba, {required int width, required int height}) =>
      _read(InputImage.fromBitmap(bitmap: rgba, width: width, height: height));

  static Future<String> _read(InputImage image) async {
    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final result = await recognizer.processImage(image);
      return result.blocks.map((b) => b.lines.map((l) => l.text).join('\n')).join('\n');
    } finally {
      await recognizer.close();
    }
  }
}
