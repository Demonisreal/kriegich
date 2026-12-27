import '../../data/db.dart';
import '../../data/outing_pages.dart';
import '../../data/outings.dart';
import '../../src/rust/api/outing.dart' show outingAsksForPage;
import '../../weather/weather.dart';
import '../today/today.dart' show daysBefore;
import 'outing.dart';

const outingWords = ['Gute Luft', 'Schöner Blick', 'War anstrengend, war gut', 'Kurz, aber draußen'];

// ohne Weg gibt es keine Rückkehr, dann zählt der ganze Tag
DateTime homeFrom(OutingRow o, Trip? trip, String zone, {int? setS}) => trip == null
    ? DateTime.parse(daysBefore(o.day, -1))
    : DateTime.fromMillisecondsSinceEpoch(planOf(o, trip, zone, setS: setS).homeMs);

// der jüngste Ausflug, zu dem die Seite noch fragt
Future<OutingRow?> askingOuting(AppDb db, DateTime now, {Weather? weather}) => db.transaction(() async {
  final prefs = await db.prefs();
  if (!prefs.outingsOn) return null;
  for (final o in (await db.liveOutings()).reversed) {
    if (o.wentAt != null || await db.outingPageClosed(o)) continue;
    final trip = o.tripId == null ? null : await db.liveTrip(o.tripId!);
    final home = homeFrom(o, trip, prefs.timeZone, setS: weather?.dayAhead(o.day)?.setS).millisecondsSinceEpoch;
    if (outingAsksForPage(homeMs: home, nowMs: now.millisecondsSinceEpoch)) return o;
  }
  return null;
});

// das erste groß, dann abwechselnd zwei nebeneinander und eins breit; pairs ist bei großer Schrift aus
List<List<T>> photoRows<T>(List<T> photos, {bool pairs = true}) {
  final rows = <List<T>>[];
  var i = 0;
  while (i < photos.length) {
    final two = pairs && rows.length.isOdd && i + 1 < photos.length;
    rows.add(photos.sublist(i, i + (two ? 2 : 1)));
    i += two ? 2 : 1;
  }
  return rows;
}
