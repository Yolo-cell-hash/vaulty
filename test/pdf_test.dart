import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:vaulty/data/memory_repository.dart';
import 'package:vaulty/data/vault_database.dart';
import 'package:vaulty/models/memory.dart';
import 'package:vaulty/screens/capture/capture_sheet.dart';
import 'package:vaulty/screens/capture/draft.dart';
import 'package:vaulty/screens/memory_detail_screen.dart';
import 'package:vaulty/services/attachment_store.dart';
import 'package:vaulty/services/auth_service.dart';
import 'package:vaulty/services/pdf_file.dart';
import 'package:vaulty/services/photo_sync.dart';
import 'package:vaulty/services/settings.dart';
import 'package:vaulty/services/vault_keys.dart';
import 'package:vaulty/state/vault_state.dart';
import 'package:vaulty/theme/app_theme.dart';
import 'package:vaulty/web/web_pdf.dart';
import 'package:vaulty/widgets/pdf_tile.dart';

/// PDFs in the vault: what's accepted, how they're named, stored and shown.
/// Drawing the pages needs PDFium, so that part is checked on devices.
void main() {
  Uint8List bytes(String start, [int length = 200]) => Uint8List(length)..setAll(0, start.codeUnits);

  group('a chosen file', () {
    PdfRefusal? refusal(Uint8List b) {
      try {
        PdfFile.check(b);
        return null;
      } on PdfRefused catch (e) {
        return e.why;
      }
    }

    test('is judged by what is in it', () {
      expect(refusal(bytes('%PDF-1.7')), isNull);
      expect(refusal(bytes('\n\n junk %PDF-1.4')), isNull, reason: 'readers accept a little before the header');
      expect(refusal(bytes('PK zip')), PdfRefusal.notAPdf);
      expect(refusal(Uint8List(0)), PdfRefusal.notAPdf);
      expect(refusal(Uint8List.fromList('%PDF-'.codeUnits)), isNull);
      expect(refusal(Uint8List(5000)..setAll(2000, '%PDF-'.codeUnits)), PdfRefusal.notAPdf);
    });

    test('can be as big as the account takes, and no bigger', () {
      expect(refusal(bytes('%PDF-1.7', PhotoSync.maxPhotoBytes)), isNull);
      expect(refusal(bytes('%PDF-1.7', PhotoSync.maxPhotoBytes + 1)), PdfRefusal.tooBig);
      expect(const PdfRefused(PdfRefusal.tooBig).message, contains('${PdfFile.maxBytes ~/ (1024 * 1024)} MB'));
    });
  });

  group('its name', () {
    test('loses folders and hidden characters, and keeps its ending when cut', () {
      expect(Attachment.cleanName('/tmp/x/Lease 2026.pdf'), 'Lease 2026.pdf');
      expect(Attachment.cleanName('a\u202Efdp\n.pdf'), 'a fdp .pdf');
      expect(Attachment.cleanName('Mietvertrag – Köln 🏠.pdf'), 'Mietvertrag – Köln 🏠.pdf');
      final long = Attachment.cleanName('${'🏠' * 300}.pdf')!;
      expect(long.characters.length, lessThanOrEqualTo(Attachment.maxNameLength));
      expect(long, endsWith('.pdf'));
      expect(Attachment.cleanName('  '), isNull);
    });

    test('becomes the title of a new item', () {
      expect(titleFromFile('car_insurance-2026.PDF'), 'Car insurance 2026');
      expect(titleFromFile('.pdf'), 'PDF document');
      expect(titleFromFile(null), 'PDF document');
    });
  });

  test('the files heading says what is there', () {
    const photo = Attachment(id: '1', filePath: 'a', mimeType: 'image/jpeg');
    const pdf = Attachment(id: '2', filePath: 'b', mimeType: Attachment.pdfType);
    expect(filesTitle([photo]), 'Photos');
    expect(filesTitle([pdf]), 'PDF');
    expect(filesTitle([pdf, pdf]), 'PDFs');
    expect(filesTitle([photo, pdf]), 'Photos & PDFs');
  });

  group('storage', () {
    sqfliteFfiInit();
    final factory = databaseFactoryFfi;
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('vaulty_pdf_test');
      AttachmentStore.supportDirectory = () async => root;
      AttachmentStore.useKeyForTesting(SecretKey(List.filled(32, 7)));
      AttachmentStore.clearCache();
    });

    tearDown(() async {
      AttachmentStore.useKeyForTesting(null);
      await root.delete(recursive: true);
    });

    test('a vault from before PDFs opens with its photos, and keeps a PDF’s name', () async {
      final path = p.join(root.path, 'v11.db');
      final v11 = await factory.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 11,
          onConfigure: VaultDatabase.onConfigure,
          onCreate: (db, _) async {
            await VaultDatabase.createV1(db);
            await VaultDatabase.onUpgrade(db, 1, 11);
            // The steps above always run to the newest version.
            await db.execute('ALTER TABLE memory_attachments DROP COLUMN name');
          },
        ),
      );
      final columns = await v11.rawQuery('PRAGMA table_info(memory_attachments)');
      expect(columns.map((c) => c['name']), isNot(contains('name')));
      await v11.insert('memories', {'id': 'm', 'title': 'Lease'});
      await v11.insert('memory_attachments', {
        'id': 'old',
        'memory_id': 'm',
        'file_path': 'old.vault',
        'mime_type': 'image/jpeg',
      });
      await v11.close();

      final db = await factory.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: VaultDatabase.schemaVersion,
          onConfigure: VaultDatabase.onConfigure,
          onCreate: VaultDatabase.onCreate,
          onUpgrade: VaultDatabase.onUpgrade,
          onOpen: VaultDatabase.onOpen,
        ),
      );
      addTearDown(db.close);
      VaultDatabase.useForTesting(db);
      const repo = MemoryRepository();
      final m = (await repo.loadAll()).single;
      expect((m.attachments.single.id, m.attachments.single.name), ('old', null));
      await repo.save(
        m.copyWith(
          attachments: [
            ...m.attachments,
            const Attachment(id: 'pdf', filePath: 'pdf.vault', mimeType: Attachment.pdfType, name: 'Lease.pdf'),
          ],
        ),
      );
      final saved = (await repo.loadAll()).single.attachments.firstWhere((a) => a.isPdf);
      expect(saved.name, 'Lease.pdf');
    });

    test('a large PDF is encrypted on disk and comes back whole', () async {
      final pdf = bytes('%PDF-1.7 SECRETWORDS', 3 * 1024 * 1024);
      final a = await AttachmentStore.importBytes(pdf, id: 'big', mimeType: Attachment.pdfType, name: 'Lease.pdf');
      expect((a.name, a.isPdf), ('Lease.pdf', true));
      final onDisk = await File(p.join(root.path, 'vault_media', 'big.vault')).readAsBytes();
      expect(String.fromCharCodes(onDisk.take(4096)), isNot(contains('SECRETWORDS')));
      AttachmentStore.clearCache();
      expect(await AttachmentStore.read(a), pdf);
    });

    test('files kept open in memory stay under a limit', () async {
      final limit = AttachmentStore.maxCachedBytes;
      addTearDown(() => AttachmentStore.maxCachedBytes = limit);
      expect(limit, greaterThan(PdfFile.maxBytes), reason: 'the largest PDF still fits');
      AttachmentStore.maxCachedBytes = 1000;
      Future<int> open(String id, int size) async {
        final a = await AttachmentStore.importBytes(bytes('%PDF-', size), id: id, mimeType: Attachment.pdfType);
        await AttachmentStore.read(a);
        return AttachmentStore.cachedBytes;
      }

      expect(await open('a', 400), 400);
      expect(await open('b', 400), 800);
      expect(await open('c', 400), 800, reason: 'the first one made room');
      expect(await open('d', 2000), 800, reason: 'too big to keep at all');
      AttachmentStore.clearCache();
      expect(AttachmentStore.cachedBytes, 0);
    });

    test('a large PDF opens again after sealing for the account', () async {
      final pdf = bytes('%PDF-1.7', 2 * 1024 * 1024);
      final key = VaultCrypto.newKey();
      final sealed = await VaultCrypto.sealPhoto(pdf, key, uid: 'u', photoId: 'x');
      expect(sealed.length, pdf.length + VaultCrypto.overhead);
      expect(await VaultCrypto.openPhoto(sealed, key, uid: 'u', photoId: 'x'), pdf);
      await expectLater(
        VaultCrypto.openPhoto(sealed, VaultCrypto.newKey(), uid: 'u', photoId: 'x'),
        throwsA(isA<SealError>()),
      );
    });
  });

  group('on the item page', () {
    Future<void> pump(WidgetTester tester, {bool hideValues = false, bool secret = false}) async {
      final now = DateTime.now();
      final lease = Memory(
        id: 'm',
        title: 'Flat',
        isSensitive: secret,
        createdAt: now,
        updatedAt: now,
        attachments: const [
          Attachment(id: 'x', filePath: 'x.vault', mimeType: Attachment.pdfType, name: 'Lease 2026.pdf'),
        ],
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsProvider.overrideWith(() => _Settings(hideValues)),
            vaultProvider.overrideWith(() => _Vault([lease])),
            tagsProvider.overrideWith((ref) async => const <Tag>[]),
            archivedProvider.overrideWith((ref) async => const <Memory>[]),
            biometricProvider.overrideWith((ref) async => Biometric.faceId),
          ],
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light),
            home: const MemoryDetailScreen(memoryId: 'm'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    Future<void> finish(WidgetTester tester) async {
      // Vo's blink waits on a plain delay; let it lapse once he's gone.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    }

    testWidgets('a PDF shows its name', (tester) async {
      await pump(tester);
      expect(find.byType(PdfTile), findsOneWidget);
      expect(find.text('Lease 2026.pdf'), findsOneWidget);
      expect(find.text('PDF'), findsOneWidget, reason: 'the heading');
      await finish(tester);
    });

    testWidgets('its name is hidden with the other details, also from screen readers', (tester) async {
      final handle = tester.ensureSemantics();
      for (final secret in [true, false]) {
        await pump(tester, hideValues: !secret, secret: secret);
        expect(find.textContaining('Lease 2026'), findsNothing);
        expect(find.bySemanticsLabel(RegExp('Lease 2026')), findsNothing);
        expect(find.bySemanticsLabel('Hidden PDF. Show'), findsOneWidget);
        await finish(tester);
      }
      handle.dispose();
    });
  });

  // Each platform shows messages its own way, and only one of them worked here
  // at first: on iPhone, "Add a PDF" did nothing at all.
  testWidgets('Add a PDF opens the picker, and says why a file was refused', (tester) async {
    final picker = _RefusingPicker();
    final before = FilePickerPlatform.instance;
    FilePickerPlatform.instance = picker;
    addTearDown(() => FilePickerPlatform.instance = before);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [settingsProvider.overrideWith(() => _Settings(false))],
        child: MaterialApp(
          theme: AppTheme.build(Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(onPressed: () => showCaptureSheet(context), child: const Text('go')),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add a PDF'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(picker.asked, ['pdf']);
    expect(find.text('New memory'), findsNothing, reason: 'the sheet closes');
    expect(find.text(const PdfRefused(PdfRefusal.notAPdf).message), findsOneWidget);
    await tester.pump(const Duration(seconds: 10)); // The message goes again.
    await tester.pumpAndSettle();
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('on the website, a PDF that doesn’t arrive can be tried again, and Escape closes it', (tester) async {
    var loads = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: Builder(
          builder: (context) => PdfTile(
            name: 'flat_lease-2026.pdf',
            onTap: () => showWebPdf(
              context,
              name: 'flat_lease-2026.pdf',
              load: () async {
                loads++;
                return null;
              },
            ),
          ),
        ),
      ),
    );
    expect(find.text('flat_\u200Blease-\u200B2026.pdf'), findsOneWidget, reason: 'breaks between words, not in .pdf');
    await tester.tap(find.byType(PdfTile));
    await tester.pumpAndSettle();
    expect(find.text('Couldn’t load this PDF'), findsOneWidget);
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(loads, 2);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Couldn’t load this PDF'), findsNothing);
  });
}

class _Settings extends SettingsNotifier {
  _Settings(this.hideValues);
  final bool hideValues;

  @override
  AppSettings build() => AppSettings(onboarded: true, name: 'Sam', hideValues: hideValues);
}

class _Vault extends VaultNotifier {
  _Vault(this._seed);
  final List<Memory> _seed;

  @override
  Future<List<Memory>> build() async => _seed;
}

/// A picker whose chosen file turns out not to be a PDF.
class _RefusingPicker extends FilePickerPlatform {
  List<String>? asked;

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    asked = allowedExtensions;
    throw const PdfRefused(PdfRefusal.notAPdf);
  }
}
