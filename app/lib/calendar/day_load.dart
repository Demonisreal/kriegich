import '../data/cause.dart';
import '../data/db.dart';
import '../features/today/today.dart' show nextDay;
import '../src/rust/api/calendar.dart';
import '../src/rust/api/remind.dart' show Busy;
import '../src/rust/api/week.dart' show DayBusy;
import 'calendar.dart';

// belegte Minuten und Zahl der Termine je App-Tag
typedef DayLoad = ({List<DayBusy> busy, Map<String, int> count});

const DayLoad noLoad = (busy: [], count: {});

// null, wenn der Kalender aus ist oder sich nicht lesen lässt
Future<DayLoad?> dayLoad(AppDb db, Calendars calendars, Setting prefs, String from, String to) async {
  final ids = prefs.calendarOn ? readIds(prefs) : const <String>[];
  try {
    if (ids.isEmpty || !await calendars.permitted()) return null;
    final start = prefs.dayStartMin;
    final spans = await busy(calendars, db, ids, dayStart(from, start), dayStart(nextDay(to), start));
    final days = await busyDays(
      events: [
        for (final (begin, end) in spans) Busy(fromMs: begin.millisecondsSinceEpoch, toMs: end.millisecondsSinceEpoch),
      ],
      timeZone: prefs.timeZone,
      dayStartMin: start,
    );
    final count = <String, int>{};
    for (final (begin, end) in spans) {
      var day = appDayOf(begin, start);
      do {
        count.update(day, (n) => n + 1, ifAbsent: () => 1);
        day = nextDay(day);
      } while (day.compareTo(to) <= 0 && dayStart(day, start).isBefore(end));
    }
    return (busy: [for (final d in days) DayBusy(day: d.day, minutes: d.minutes)], count: count);
  } catch (e) {
    logCause('Kalender für die Woche nicht gelesen', e);
    return null;
  }
}
