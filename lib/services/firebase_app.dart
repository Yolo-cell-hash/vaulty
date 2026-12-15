import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import 'firebase_ios.dart';

Future<FirebaseApp>? _starting;

/// Starts Firebase the first time something needs it: usage data after a yes,
/// or an account. Never at launch for everyone, because on iOS starting it is
/// enough to register the install with Google (see firebase_ios.dart).
Future<FirebaseApp> startFirebase() =>
    _starting ??= Firebase.initializeApp(options: defaultTargetPlatform == TargetPlatform.iOS ? firebaseIos : null)
        .catchError((Object e) {
          // Let the next caller try again.
          _starting = null;
          throw e;
        });
