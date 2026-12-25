import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'analytics.dart' show ReminderButton;

/// A reminder someone put off: when it should come back, and for which date.
/// No title or detail: only the item's id says what it's about.
@immutable
class Snooze {
  const Snooze({required this.memoryId, required this.due, required this.at});

  final String memoryId;

  /// The due date the reminder was about.
  final DateTime due;

  /// Local wall-clock time to remind again.
  final DateTime at;
}

/// A "remind me later" tapped while the app was closed, for usage data.
typedef LaterTap = ({ReminderButton button, int daysLeft, bool snoozed});

/// What a reminder's buttons leave for the app to pick up.
///
/// "Remind me later" is handled without opening the app or the vault, in its
/// own isolate, and the vault is encrypted with a key that isolate shouldn't
/// touch. So it writes small files here instead, one per snooze and per tap:
/// two isolates never write the same file, and each file appears whole.
abstract final class ReminderStore {
  /// Swapped in tests.
  @visibleForTesting
  static Future<Directory> Function() supportDirectory = getApplicationSupportDirectory;

  static const _snooze = 'snooze-', _tap = 'tap-';

  static Future<Directory> _dir() async => Directory(p.join((await supportDirectory()).path, 'reminders'));

  static Future<void> _write(String name, Map<String, Object?> json) async {
    final dir = await _dir();
    await dir.create(recursive: true);
    final part = File(p.join(dir.path, '$name.part'));
    await part.writeAsString(jsonEncode(json), flush: true);
    await part.rename(p.join(dir.path, name));
  }

  static Future<List<(File, Map<String, dynamic>)>> _all(String prefix) async {
    final dir = await _dir();
    if (!await dir.exists()) return const [];
    final found = <(File, Map<String, dynamic>)>[];
    await for (final f in dir.list()) {
      final name = p.basename(f.path);
      if (f is! File || !name.startsWith(prefix) || name.endsWith('.part')) continue;
      try {
        found.add((f, jsonDecode(await f.readAsString()) as Map<String, dynamic>));
      } on Object catch (e) {
        debugPrint('reminder note unreadable: $e');
        await _delete(f);
      }
    }
    return found;
  }

  /// False when it was already gone or couldn't be deleted. True doesn't mean
  /// that no other call deleted it too: see [takeTaps].
  static Future<bool> _delete(File f) async {
    try {
      await f.delete();
      return true;
    } on FileSystemException {
      return false;
    }
  }

  static String _nameFor(String memoryId) => '$_snooze${Uri.encodeComponent(memoryId)}';

  /// One per item: putting a reminder off again replaces the last time.
  static Future<void> put(Snooze s) =>
      _write(_nameFor(s.memoryId), {'id': s.memoryId, 'due': s.due.toIso8601String(), 'at': s.at.toIso8601String()});

  static Future<List<Snooze>> snoozes() async {
    final out = <Snooze>[];
    for (final (file, json) in await _all(_snooze)) {
      final id = json['id'], due = DateTime.tryParse('${json['due']}'), at = DateTime.tryParse('${json['at']}');
      if (id is String && due != null && at != null) {
        out.add(Snooze(memoryId: id, due: due, at: at));
      } else {
        await _delete(file);
      }
    }
    return out;
  }

  static Future<void> drop(Snooze s) async {
    await _delete(File(p.join((await _dir()).path, _nameFor(s.memoryId))));
  }

  static Future<void> noteTap(LaterTap tap) => _write('$_tap${DateTime.now().microsecondsSinceEpoch}', {
    'button': tap.button.name,
    'days': tap.daysLeft,
    'snoozed': tap.snoozed,
  });

  static Future<void> _queue = Future.value();

  /// The taps since last time, which are then forgotten. Runs one at a time,
  /// so two calls at once can't both take the same tap: on Apple's file system
  /// several deletes of one file at the same moment can all succeed.
  static Future<List<LaterTap>> takeTaps() {
    final run = _queue.then((_) => _takeTaps());
    _queue = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  static Future<List<LaterTap>> _takeTaps() async {
    final buttons = ReminderButton.values.asNameMap();
    final out = <LaterTap>[];
    for (final (file, json) in await _all(_tap)) {
      // One that can't be deleted is still there next time, so it waits.
      if (!await _delete(file)) continue;
      final button = buttons[json['button']], days = json['days'];
      if (button != null && days is int) out.add((button: button, daysLeft: days, snoozed: json['snoozed'] == true));
    }
    return out;
  }

  static Future<void> clear() async {
    final dir = await _dir();
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}
