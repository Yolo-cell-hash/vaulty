import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vaulty/services/reminder_wake.dart';

/// "Remind me later" on an iPhone while Vaulty isn't open.
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('vaulty/reminders');
  final messenger = binding.defaultBinaryMessenger;
  late List<String> calls;

  void answer(Object? Function(MethodCall call) reply) => messenger.setMockMethodCallHandler(channel, (call) async {
    calls.add(call.method);
    return reply(call);
  });

  Future<bool> opens(Future<void> gate) async {
    var open = false;
    unawaited(gate.then((_) => open = true));
    await pumpEventQueue();
    return open;
  }

  setUp(() {
    calls = [];
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    binding.resetInternalState();
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
    binding.resetInternalState();
  });

  test('started out of sight, the app waits until someone opens it', () async {
    answer((_) => true);
    var open = false;
    unawaited(ReminderWake.untilOpened().then((_) => open = true));
    await pumpEventQueue();
    expect(open, isFalse);

    // iOS reports this while the app is still out of sight.
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await pumpEventQueue();
    expect(open, isFalse, reason: 'still out of sight');

    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpEventQueue();
    expect(open, isTrue);
  });

  test('opened while iOS was still answering, it goes on', () async {
    final reply = Completer<bool>();
    messenger.setMockMethodCallHandler(channel, (_) => reply.future);
    var open = false;
    unawaited(ReminderWake.untilOpened().then((_) => open = true));
    await pumpEventQueue();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    reply.complete(true);
    await pumpEventQueue();
    expect(open, isTrue);
  });

  test('opened by hand, it starts at once', () async {
    answer((_) => false);
    expect(await opens(ReminderWake.untilOpened()), isTrue);
    expect(calls, ['hidden']);
  });

  test('an iPhone that gives no answer never keeps the app from starting', () async {
    expect(await opens(ReminderWake.untilOpened()), isTrue);
    answer((_) => throw PlatformException(code: 'NOPE'));
    expect(await opens(ReminderWake.untilOpened()), isTrue);
    await ReminderWake.done();
  });

  test('a saved reminder lets iOS put the app back to sleep', () async {
    answer((_) => null);
    await ReminderWake.done();
    expect(calls, ['done']);
  });

  test('Android is never asked', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    answer((_) => true);
    expect(await opens(ReminderWake.untilOpened()), isTrue);
    await ReminderWake.done();
    expect(calls, isEmpty);
  });
}
