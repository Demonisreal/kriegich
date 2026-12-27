import '../../calendar/calendar.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart' show calendarDay;
import '../../data/trips.dart';
import '../../src/rust/api/wall.dart';
import '../today/today.dart' show daysBefore, loadToday;
import '../trips/trips.dart' show tripFact, tripTimes;

// Titel von Terminen und Zielen kommen hier gar nicht erst hinein, eigene Aufgaben hält Rust zurück
Future<WallFactsIn> loadWallFacts(AppDb db, Calendars calendars, DateTime now) async {
  final prefs = await db.prefs();
  final midnight = DateTime(now.year, now.month, now.day);
  final day = calendarDay(midnight);
  return WallFactsIn(
    entries: await wallEntries(calendars, db, midnight, DateTime(now.year, now.month, now.day + 7)),
    meals:
        await _own(() async {
          if (!prefs.foodOn) return null;
          final plan = await db.planBetween(day, daysBefore(day, -6));
          return [for (final (row, dish) in plan) WallMeal(day: row.day, name: dish.name)];
        }) ??
        const [],
    leaveMs: await _own(() async {
      if (!prefs.tripsOn) return null;
      for (final trip in await db.tripsAfter(now)) {
        final leave = tripTimes(tripFact(trip), prefs.timeZone).leave;
        if (leave.isAfter(now)) return leave.millisecondsSinceEpoch;
      }
      return null;
    }),
    chore: await _own(() async {
      final today = await loadToday(db, await db.today(), now: () => now);
      return today.chore?.entry.task.title;
    }),
  );
}

// fehlt etwas, fehlt nur seine Zeile
Future<T?> _own<T>(Future<T?> Function() part) async {
  try {
    return await part();
  } catch (e) {
    logCause('Zeile für die Wand nicht geladen', e);
    return null;
  }
}
