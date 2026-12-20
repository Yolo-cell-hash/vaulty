import 'dart:async';

import 'package:vaulty/data/photo_cache.dart';
import 'package:vaulty/services/attachment_store.dart';

/// Every test starts with the photo cache in memory: most tests have no
/// database open, and the cache's notes must not try to open the real one.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  AttachmentStore.cache = MemoryPhotoCache();
  await testMain();
}
