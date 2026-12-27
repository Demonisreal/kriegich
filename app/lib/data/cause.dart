import 'package:drift/isolate.dart' show DriftRemoteException;
import 'package:flutter/foundation.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import 'cipher.dart';

// nur Typ und Zahlencode, in der Meldung stehen SQL mit Einträgen oder der Schlüssel
String causeOf(Object e) => switch (e) {
  DriftRemoteException(:final remoteCause) => causeOf(remoteCause),
  SqliteException(:final extendedResultCode) => 'SqliteException $extendedResultCode',
  CipherBroken(:final code) => 'CipherBroken $code',
  _ => '${e.runtimeType}',
};

void logCause(String what, Object e) => debugPrint('$what: ${causeOf(e)}');

// sonst schreibt die Engine die ganze Meldung ins Log, samt SQL und Einträgen
void quietLog() {
  PlatformDispatcher.instance.onError = (e, stack) {
    debugPrintStack(stackTrace: stack, label: 'Nicht gefangen: ${causeOf(e)}');
    return true;
  };
  if (kReleaseMode) FlutterError.onError = (d) => logCause('Oberfläche', d.exception);
}
