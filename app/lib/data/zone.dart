import 'package:drift/drift.dart';
import 'package:flutter_timezone/flutter_timezone.dart';

import '../src/rust/api/tag.dart';
import 'db.dart';
import 'journeys.dart';

Future<void> refreshZone(AppDb db) async {
  final String zone;
  try {
    zone = (await FlutterTimezone.getLocalTimezone()).identifier;
    // wirft, wenn chrono-tz den Namen nicht kennt
    todayLocal(timeZone: zone, dayStartMin: 0);
  } catch (_) {
    // dann bleibt die gespeicherte Zone, beim ersten Start Europe/Berlin
    return;
  }
  if ((await db.prefs()).timeZone != zone) {
    await db.transaction(() async {
      await db.savePrefs(SettingsCompanion(timeZone: Value(zone)));
      await (db.update(
        db.alarms,
      )..where((a) => a.tripId.isNotNull())).write(const AlarmsCompanion(tripStart: Value(null)));
      await db.resetLeaves();
    });
  }
}
