import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import 'firebase_app.dart';

/// A function on Vaulty's server said no, or couldn't be asked.
class ServerError implements Exception {
  const ServerError(this.status, [this.message = '']);

  /// No connection, no answer in time, or nobody signed in.
  static const unreachable = ServerError('UNREACHABLE');

  /// The function's own word for it: 'PERMISSION_DENIED', 'UNAVAILABLE'.
  final String status;
  final String message;

  @override
  String toString() => 'ServerError($status, $message)';
}

/// Calls the functions in functions/index.js as the signed-in account, over
/// plain HTTPS. Firebase's own library for this would add Google's push
/// messaging to the Android app, with its permission and one more ID for the
/// phone.
abstract final class ServerCall {
  static const _patience = Duration(seconds: 40);

  /// The function's answer to [data]. Throws [ServerError], and nothing else.
  static Future<Map<String, Object?>> call(String function, Map<String, Object?> data) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final app = await startFirebase();
      final signedIn = await FirebaseAuth.instance.currentUser?.getIdToken();
      if (signedIn == null) throw ServerError.unreachable;
      final fromApp = await _appCheck();
      final (status, body) = await () async {
        final request = await client.postUrl(address(app.options.projectId, function));
        request.headers
          ..contentType = ContentType.json
          ..set(HttpHeaders.authorizationHeader, 'Bearer $signedIn');
        if (fromApp != null) request.headers.set('X-Firebase-AppCheck', fromApp);
        request.add(utf8.encode(jsonEncode({'data': data})));
        final response = await request.close();
        return (response.statusCode, await response.transform(utf8.decoder).join());
      }().timeout(_patience);
      return answer(status, body);
    } on ServerError {
      rethrow;
    } on Exception catch (e) {
      debugPrint('$function not asked: ${e.runtimeType}');
      throw ServerError.unreachable;
    } finally {
      client.close(force: true);
    }
  }

  /// Proof the request comes from the app. The server does without until
  /// enforcement is on (APP_CHECK.md).
  static Future<String?> _appCheck() async {
    try {
      return await FirebaseAppCheck.instance.getToken();
    } on Exception catch (e) {
      debugPrint('no App Check token: ${e is FirebaseException ? e.code : e.runtimeType}');
      return null;
    }
  }

  @visibleForTesting
  static Uri address(String projectId, String function) =>
      Uri.https('asia-south1-$projectId.cloudfunctions.net', '/$function');

  /// Reads a reply: `{result: …}`, or `{error: {status, message}}`. Anything
  /// else, a web page from something in between, say, is no answer.
  @visibleForTesting
  static Map<String, Object?> answer(int status, String body) {
    final Object? reply;
    try {
      reply = jsonDecode(body);
    } on FormatException {
      throw ServerError.unreachable;
    }
    if (reply case {'result': final Map<String, Object?> result} when status == 200) return result;
    if (reply case {'error': {'status': final String status, 'message': final String message}}) {
      throw ServerError(status, message);
    }
    throw ServerError.unreachable;
  }
}
