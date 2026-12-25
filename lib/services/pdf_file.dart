import 'dart:typed_data';

import 'photo_sync.dart' show PhotoSync;

/// What makes a file a PDF Vaulty can keep. The app and the website share it.
abstract final class PdfFile {
  /// The largest PDF kept: what an account can store in one file, so a PDF is
  /// never on this phone only.
  static const maxBytes = PhotoSync.maxPhotoBytes;

  /// Throws [PdfRefused] for a file that can't be kept.
  static void check(Uint8List bytes) {
    if (bytes.length > maxBytes) throw const PdfRefused(PdfRefusal.tooBig);
    if (!looksRight(bytes)) throw const PdfRefused(PdfRefusal.notAPdf);
  }

  /// Goes by what's in the file, never its name. Readers accept a little junk
  /// before the header, so it's looked for in the first kilobyte.
  static bool looksRight(Uint8List bytes) {
    const header = [0x25, 0x50, 0x44, 0x46, 0x2d]; // %PDF-
    final end = (bytes.length < 1024 ? bytes.length : 1024) - header.length;
    for (var i = 0; i <= end; i++) {
      var same = true;
      for (var j = 0; j < header.length && same; j++) {
        same = bytes[i + j] == header[j];
      }
      if (same) return true;
    }
    return false;
  }
}

/// Why a chosen file can't be kept.
enum PdfRefusal { tooBig, notAPdf }

class PdfRefused implements Exception {
  const PdfRefused(this.why);

  final PdfRefusal why;

  /// What to tell the person.
  String get message => switch (why) {
    PdfRefusal.tooBig => 'That PDF is over ${PhotoSync.maxPhotoMb} MB, the most Vaulty can keep in one file.',
    PdfRefusal.notAPdf => 'That file isn’t a PDF.',
  };
}
