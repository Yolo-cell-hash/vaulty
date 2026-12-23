import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:pdfrx/pdfrx.dart';

import '../models/memory.dart';
import 'auth_service.dart';
import 'ocr_service.dart';
import 'pdf_file.dart';

/// A PDF chosen from the phone's files, held in memory only.
class PickedPdf {
  const PickedPdf({required this.bytes, required this.name});

  final Uint8List bytes;
  final String? name;
}

/// What Vaulty could read in a PDF.
class PdfReading {
  const PdfReading({this.text = '', this.locked = false, this.scanned = false});

  final String text;

  /// It needs a password to open, so nothing was read. It can still be kept.
  final bool locked;

  /// Its pages are pictures, and the text came from reading those.
  final bool scanned;

  /// The start of [text], for the item's notes: enough to search by without
  /// burying the notes under a whole policy.
  String get notes {
    if (text.length <= _notesLength) return text;
    final cut = text.substring(0, _notesLength);
    final line = cut.lastIndexOf('\n');
    return '${(line > _notesLength ~/ 2 ? cut.substring(0, line) : cut).trimRight()}…';
  }

  static const _notesLength = 2000;
}

/// Picks PDFs and reads their text, all on this phone.
abstract final class PdfService {
  /// Pages read for text. Dates and numbers sit at the front of a policy or a
  /// ticket, and the rest is mostly terms.
  static const _textPages = 5;
  static const _scannedPages = 2;
  static const _maxText = 20000;

  /// Longest side of a page drawn to be read, in pixels.
  static const _scanSide = 2000.0;

  /// Asks for one PDF. Null when nothing was picked; throws [PdfRefused] for
  /// a file that can't be kept.
  ///
  /// The picker leaves a readable copy in the app's temporary folder, so it's
  /// deleted as soon as the bytes are in memory, whatever happened.
  static Future<PickedPdf?> pick() async {
    try {
      final file = await AuthService.guardExternal(
        () => FilePicker.pickFile(type: FileType.custom, allowedExtensions: const ['pdf']),
      );
      if (file == null) return null;
      final size = await file.length();
      if (size != null && size > PdfFile.maxBytes) throw const PdfRefused(PdfRefusal.tooBig);
      final bytes = await file.readAsBytes();
      PdfFile.check(bytes);
      return PickedPdf(bytes: bytes, name: Attachment.cleanName(file.name));
    } finally {
      try {
        await FilePicker.clearTemporaryFiles();
      } on Object catch (e) {
        debugPrint('picker files not cleared: $e');
      }
    }
  }

  /// Reads the text of the first pages. A scan has none, so its pages are
  /// drawn and read like a photo. Throws when the file is damaged.
  static Future<PdfReading> read(Uint8List bytes) async {
    await pdfrxFlutterInitialize();
    final PdfDocument doc;
    try {
      doc = await PdfDocument.openData(bytes);
    } on PdfPasswordException {
      return const PdfReading(locked: true);
    }
    try {
      final text = StringBuffer();
      for (final page in doc.pages.take(_textPages)) {
        final part = (await page.loadText())?.fullText.trim() ?? '';
        if (part.isNotEmpty) text.writeln(part);
        if (text.length >= _maxText) break;
      }
      if (text.toString().trim().isNotEmpty) return PdfReading(text: _tidy(text.toString()));

      for (final page in doc.pages.take(_scannedPages)) {
        text.writeln(await _readPicture(page));
      }
      return PdfReading(text: _tidy(text.toString()), scanned: true);
    } finally {
      await doc.dispose();
    }
  }

  static Future<String> _readPicture(PdfPage page) async {
    final scale = _scanSide / (page.width > page.height ? page.width : page.height);
    final drawn = await page.render(
      fullWidth: page.width * scale,
      fullHeight: page.height * scale,
      backgroundColor: 0xffffffff,
    );
    if (drawn == null) return '';
    try {
      final image = await drawn.createImage();
      try {
        final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (rgba == null) return '';
        return await OcrService.recognizePixels(rgba.buffer.asUint8List(), width: image.width, height: image.height);
      } finally {
        image.dispose();
      }
    } finally {
      drawn.dispose();
    }
  }

  static String _tidy(String text) {
    final tidy = text
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        // Soft hyphens, and the marker PDFium leaves for a hyphen at a line's end.
        .replaceAll(RegExp('[\u00ad\ufffe\u0000]'), '')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
    return tidy.length > _maxText ? tidy.substring(0, _maxText) : tidy;
  }
}
