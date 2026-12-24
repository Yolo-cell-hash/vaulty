import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:vaulty/services/attachment_store.dart';
import 'package:vaulty/services/picked_files.dart';

/// Only the encrypted copy of a photo or a PDF stays on the phone (#106).
void main() {
  late Directory root, temp, support;

  setUp(() {
    root = Directory.systemTemp.createTempSync('vaulty_picked');
    temp = Directory(p.join(root.path, 'cache'))..createSync();
    support = Directory(p.join(root.path, 'files'))..createSync();
    PickedFiles.folder = () async => temp;
    AttachmentStore.supportDirectory = () async => support;
    AttachmentStore.useKeyForTesting(SecretKey(List.filled(32, 7)));
  });

  tearDown(() async {
    await PickedFiles.clear(all: true);
    AttachmentStore.useKeyForTesting(null);
    root.deleteSync(recursive: true);
  });

  final photo = Uint8List.fromList(List.generate(64, (i) => i));
  const uuid = '1f0c3a5e-9b1d-4a77-8f0e-2b6a5d3c9e10';

  File put(String path) => File(p.joinAll([temp.path, ...path.split('/')]))
    ..createSync(recursive: true)
    ..writeAsBytesSync(photo);

  List<String> left() => [
    for (final f in temp.listSync(recursive: true).whereType<File>())
      p.split(p.relative(f.path, from: temp.path)).join('/'),
  ]..sort();

  test('Android: the original goes at once, the smaller copy once it is in the vault', () async {
    put('$uuid/passport.jpg');
    final picked = await PickedFiles.take(put('scaled_passport.jpg'));
    expect(left(), ['scaled_passport.jpg']);

    final a = await AttachmentStore.importFile(picked);
    expect(left(), isEmpty);
    expect(await AttachmentStore.read(a), photo);
  });

  test('Android: a photo that is small already is its own original', () async {
    final picked = await PickedFiles.take(put('$uuid/passport.png'));
    expect(left(), ['$uuid/passport.png']);
    await AttachmentStore.importFile(picked);
    expect(left(), isEmpty);
  });

  test('iOS: found by name, however the folder is spelled', () async {
    put('image_picker_4F1A-111.jpg');
    put('image_picker_4F1A-222.jpg');
    // The same file, through another path to the folder.
    final picked = await PickedFiles.take(File(p.join(temp.path, '..', 'cache', 'image_picker_4F1A-222.jpg')));
    expect(left(), ['image_picker_4F1A-222.jpg']);
    await PickedFiles.discard(picked);
    expect(left(), isEmpty);
  });

  test('a photo that could not be saved goes too', () async {
    final picked = await PickedFiles.take(put('scaled_passport.jpg'));
    AttachmentStore.supportDirectory = () async => throw const FileSystemException('full');
    await expectLater(AttachmentStore.importFile(picked), throwsA(isA<FileSystemException>()));
    expect(left(), isEmpty);
  });

  test('the next pick clears what was left, but not a photo still being read', () async {
    final reading = await PickedFiles.take(put('scaled_visa.jpg'));
    put('scaled_forgotten.jpg');
    put('${uuid}1234567890.jpg');
    put('file_picker/17/policy.pdf');
    put('flutter_file_picker/$uuid/policy.pdf');
    await PickedFiles.take(put('scaled_passport.jpg'));
    expect(left(), ['scaled_passport.jpg', 'scaled_visa.jpg']);
    expect(reading.existsSync(), isTrue);
  });

  test('erasing the vault from this phone leaves no photo behind', () async {
    await PickedFiles.take(put('scaled_visa.jpg'));
    put('$uuid/passport.jpg');
    await AttachmentStore.wipe();
    expect(left(), isEmpty);
  });

  test('nothing else in the folder is touched', () async {
    const others = ['WebView/data', 'image_cache/1.bin', 'my_scaled_photo.jpg', 'report-$uuid.txt', 'video.mp4'];
    others.forEach(put);
    await PickedFiles.clear(all: true);
    expect(left(), [...others]..sort());
  });

  test('on a computer it does nothing: the folder is not ours alone', () async {
    PickedFiles.folder = () async => null;
    put('scaled_passport.jpg');
    await PickedFiles.clear(all: true);
    expect(left(), ['scaled_passport.jpg']);
  });
}
