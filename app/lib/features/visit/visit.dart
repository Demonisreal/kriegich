import '../../calendar/calendar.dart' show appDayOf;
import '../../data/db.dart';
import '../../data/visits.dart';
import '../../src/rust/api/food.dart' show nameKey;
import '../../src/rust/api/visit.dart';
import '../tasks/labels.dart';
import '../today/today.dart';

const visitHeading = 'Besuch';
const visitOff = 'Aus heißt: keine Besuche und keine Schritte davor. Was du eingetragen hast, bleibt gespeichert.';
const visitNote = 'Was vorher dran ist, in kleinen Schritten';
const noVisit = 'Kommt jemand? Trag es ein, Kriegich macht kleine Schritte daraus.';

const orderToo = 'Bestellen geht auch.';
String listedNote(String dish) => 'Zutaten für $dish stehen schon auf der Liste. Schau nach der Menge.';
const newDayNote = 'Ein neuer Tag hat angefangen. Ich habe neu verteilt.';

const repairer = 'Handwerker';
const visitWho = ['Familie', 'Freunde', 'Eltern', 'Nachbarn', repairer];
const visitSnacks = [
  'Kaffee',
  'Tee',
  'Milch',
  'Kuchen',
  'Kekse',
  'Mineralwasser',
  'Saft',
  'Obst',
  'Chips',
  'Brot und Käse',
];
const visitExtras = ['Getränke kalt stellen', 'Tisch decken', 'Musik aussuchen'];

const shopStep = 'Einkaufen';
const cookStep = 'Kochen';
const repairSpace = 'Platz zum Arbeiten freiräumen';
const bathStep = 'Bad kurz putzen';
const airStep = 'Lüften';

bool isRepair(String who) => nameKey(name: who) == nameKey(name: repairer);

// have sind die Schritte anderer Besuche am selben Tag
List<VisitTask> tasksFor(Treat serve, {required bool repair, Set<String> have = const {}}) => [
  for (final t in visitTasks(
    serve: switch (serve) {
      Treat.nothing || Treat.order => Serve.nothing,
      Treat.coffee => Serve.coffee,
      Treat.meal => Serve.meal,
    },
    repair: repair,
  ))
    if (!have.contains(t.title) || const {shopStep, cookStep, repairSpace, airStep}.contains(t.title)) t,
];

Area stepArea(String title) => title == shopStep || title == cookStep ? Area.essen : Area.haushalt;

String minutesText(int minutes) => '$minutes\u00a0min';

String guests(int n) => n == 1 ? '1 Gast' : '$n Gäste';

bool isOver(Visit v, DateTime now) => v.canceledAt != null || v.at.isBefore(now);

// in den nächsten Tagen reicht der Wochentag
String visitWhen(DateTime at, String today, int dayStartMin) {
  final local = at.toLocal();
  final day = local.toIso8601String().substring(0, 10);
  final n = daysFrom(today, appDayOf(at, dayStartMin));
  final name = n >= 0 && n < 7 ? weekdayOf(day) : '${shortDay(day)},';
  return '$name ${clock(local.hour * 60 + local.minute)}';
}

Future<String> visitStatus(AppDb db, DateTime now) async {
  final prefs = await db.prefs();
  if (!prefs.visitOn) return 'Aus';
  final next = (await db.liveVisits()).where((v) => !isOver(v, now)).firstOrNull;
  return next == null ? 'Nichts geplant' : visitWhen(next.at, await db.today(), prefs.dayStartMin);
}
