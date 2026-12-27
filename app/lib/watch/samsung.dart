import 'package:flutter/services.dart';

import '../data/db.dart';
import '../data/naps.dart';
import '../src/rust/api/watch.dart';

enum SamsungFrom { folder, zip }

enum SamsungFault { missing, unfit, tooBig, unreadable }

class SamsungRefused implements Exception {
  const SamsungRefused(this.why, [this.table]);

  final SamsungFault why;
  // null: Ordner oder ZIP als Ganzes
  final SamsungTable? table;
}

typedef SamsungFile = ({Uint8List sleep, Uint8List? stages});

abstract class SamsungSource {
  // null: nichts gewählt oder gestoppt; wirft SamsungRefused
  Future<SamsungFile?> pick(SamsungFrom from);

  Future<void> stop();
}

class SamsungHealth implements SamsungSource {
  const SamsungHealth();

  static const _android = MethodChannel('schritt/samsung');

  @override
  Future<SamsungFile?> pick(SamsungFrom from) async {
    try {
      final tables = await _android.invokeMapMethod<String, Uint8List>(from.name);
      return tables == null ? null : (sleep: tables['sleep']!, stages: tables['stages']);
    } on PlatformException catch (e) {
      throw SamsungRefused(
        SamsungFault.values.asNameMap()[e.code] ?? SamsungFault.unreadable,
        SamsungTable.values.asNameMap()[e.details],
      );
    }
  }

  @override
  Future<void> stop() => _android.invokeMethod('stop');
}

// missing ist der Schlaf, der noch nicht dasteht, all zählt alles aus der Datei
typedef OldNights = ({OldSleep missing, int all, bool staged});

Future<OldNights?> readOldNights(AppDb db, SamsungSource source, SamsungFrom from, {required DateTime now}) async {
  final file = await source.pick(from);
  if (file == null) return null;
  final prefs = await db.prefs();
  final SamsungSleep(sleep: WatchSleep(:nights, :naps), :unfit) = await samsungSleep(
    sleep: file.sleep,
    stages: file.stages,
    timeZone: prefs.timeZone,
    dayStartMin: prefs.dayStartMin,
    nowMs: now.millisecondsSinceEpoch,
  );
  if (unfit != null) throw SamsungRefused(SamsungFault.unfit, unfit);
  return (
    missing: await db.missingSleep((nights: nights, naps: naps)),
    all: nights.length + naps.length,
    staged: file.stages != null,
  );
}
