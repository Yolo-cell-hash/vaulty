import 'package:flutter/foundation.dart';
import 'package:share_plus/share_plus.dart';

import 'server_call.dart';

/// Inviting a friend: both accounts get twice the free room, once each, when
/// the friend has saved a few memories (INVITES.md). The server decides
/// (functions/invites.js); the app shows the code and enters a friend's.
abstract final class Invite {
  /// Memories a friend saves before it counts. Must match INVITE_ITEMS in
  /// functions/invites.js.
  static const memories = 3;

  /// Where the message sends a friend to get the app.
  static final site = Uri.parse('https://vaulty-e33af.web.app/');

  /// The server. Tests swap in a fake.
  static InviteServer server = const FirebaseInviteServer();

  /// The phone's share sheet. Tests swap in a fake.
  static Future<void> Function(ShareParams params) share = _share;
  static Future<void> _share(ShareParams params) async => SharePlus.instance.share(params);

  static const _letters = '[BCDFGHJKMNPQRSTVWXYZ2-9]';
  static final _code = RegExp('(?<![A-Z0-9])($_letters{4})[ -]?($_letters{4})(?![A-Z0-9])');

  /// The code in what someone typed or pasted, the whole message included;
  /// null when there's none. Codes have no vowels, so no word is taken for one.
  static String? tidy(String typed) {
    final found = _code.firstMatch(typed.toUpperCase());
    return found == null ? null : '${found[1]}${found[2]}';
  }

  /// "BCDF-2345", easier to read out and type.
  static String pretty(String code) => code.length == 8 ? '${code.substring(0, 4)}-${code.substring(4)}' : code;

  static String message(String code) =>
      'I keep my documents and dates in Vaulty. Sign up with my code ${pretty(code)} '
      'and we both get twice the space for photos: $site';
}

/// Where an account stands with invitations, kept by the server.
@immutable
class InviteStatus {
  const InviteStatus({this.code, this.until, this.used});

  /// The account's own code; null until it's first asked for.
  final String? code;

  /// The last day this account can enter a friend's code.
  final DateTime? until;

  /// The friend's code this account entered; null for none.
  final InviteUse? used;
}

/// Whether an entered code has paid out.
enum InviteUse {
  /// Entered. It counts once [Invite.memories] are saved.
  waiting,
  done,
}

/// Why a friend's code didn't work.
enum InviteRefusal {
  /// No such code.
  unknown,

  /// It's this account's own.
  own,

  /// This account has had its extra room, or entered another code before.
  used,

  /// The account isn't new any more.
  late,

  /// The server couldn't be asked. Worth trying again.
  unreachable,
}

class InviteRefused implements Exception {
  const InviteRefused(this.reason);
  final InviteRefusal reason;

  @override
  String toString() => 'InviteRefused(${reason.name})';
}

abstract interface class InviteServer {
  /// Makes this account's own code, if it has none. It arrives with the
  /// account's storage record.
  Future<void> makeCode();

  /// Enters a friend's code. Throws [InviteRefused].
  Future<InviteUse> use(String code);
}

/// `invite` in functions/index.js.
class FirebaseInviteServer implements InviteServer {
  const FirebaseInviteServer();

  @override
  Future<void> makeCode() async {
    try {
      await ServerCall.call('invite', const {});
    } on ServerError catch (e) {
      throw InviteRefused(refusalFor(e));
    }
  }

  @override
  Future<InviteUse> use(String code) async {
    try {
      final answer = await ServerCall.call('invite', {'code': code});
      return answer['status'] == 'done' ? InviteUse.done : InviteUse.waiting;
    } on ServerError catch (e) {
      throw InviteRefused(refusalFor(e));
    }
  }

  @visibleForTesting
  static InviteRefusal refusalFor(ServerError e) => e.status == 'FAILED_PRECONDITION'
      ? InviteRefusal.values.asNameMap()[e.message] ?? InviteRefusal.unreachable
      : InviteRefusal.unreachable;
}
