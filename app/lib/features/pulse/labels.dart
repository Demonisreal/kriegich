import '../../data/db.dart';
import '../../data/pulse.dart';
import '../../data/pulse_tables.dart' show WorkoutKind;
import '../../src/rust/api/pulse.dart';
import '../../src/rust/api/tag.dart' show dayAt;
import '../sleep/labels.dart' show napText;
import '../today/today.dart' show dateLabel, dayAndMonth, daysBefore, weekdayOf;
import '../trips/trips.dart' show clockOf;

const moveHeading = 'Puls und Bewegung';
const pulseOff = 'Aus heißt: Kriegich liest nichts davon mehr. Was da ist, bleibt gespeichert.';
const beatName = 'Puls und Sauerstoff als Zahl';
const beatOff = 'Aus heißt: Die Zahlen sind überall weg, die Linien bleiben.';

const beatHeading = 'Puls heute';
const workoutsHeading = 'Bewegung';
const periodHeading = 'Puls über die Zeit';

const inviteText =
    'Kriegich kann Puls, Sauerstoff und Training von deiner Uhr übernehmen. Alles bleibt auf diesem Handy.';
const inviteHow = 'Android zeigt gleich Schalter für Puls, Sauerstoff und Training. Du kannst jeden einzeln auslassen.';
const askNoMore =
    'Android fragt nicht noch mal. Tippe in Health Connect auf die App-Berechtigungen und dann auf Kriegich.';
String notAllowed(String what) => 'Kriegich darf $what noch nicht lesen.';

const nothingEver = 'Noch nichts von der Uhr da. Oft fehlt nur ein Schalter in Samsung Health.';
const noBeatEver = 'Zum Puls kam noch nichts an.';
const littleNow = 'Gerade ist wenig da. Vielleicht lag die Uhr am Ladegerät.';
const readFailed = 'Health Connect antwortet gerade nicht. Was schon da ist, bleibt.';
const readingNow = 'Wird gelesen.';
const justNumbers = 'Das sind Messwerte deiner Uhr. Was sie bedeuten, klärst du mit deiner Praxis.';
const numbersHidden = 'Puls und Sauerstoff sind ausgeblendet.';
const workoutDropped = 'Das Training zählt nicht mehr.';
const nothingInWeek = 'In den letzten 7 Tagen steht nichts da. Wähl oben 30.';

const looseWatch = 'Sitzt die Uhr locker, misst sie ungenau.';
String beatAsleep(int bpm) => 'Puls im Schlaf etwa\u00a0$bpm';
String oxygenAsleep(int percent) => 'Sauerstoff im Schlaf etwa\u00a0$percent\u00a0%';
String pdfBeatAsleep(UsualBeat beat) => 'Puls im Schlaf meist etwa ${beat.bpm} (Uhr, aus ${beat.days} Nächten)';

const howHeading = 'So kommt es von der Uhr';
const howSteps = [
  'Öffne Samsung Health, dann „Einstellungen“ und „Health Connect“.',
  'Erlaube dort „Herzfrequenz“, „Blutsauerstoff“ und „Training“.',
  'Geh zurück auf die Startseite von Samsung Health und zieh sie einmal nach unten.',
  'Öffne Kriegich wieder.',
];
const howMore = [
  'Kommt weiter wenig an, misst die Uhr vielleicht nur auf Tipp. '
      'Stell dann auf der Uhr in Samsung Health beim Puls auf Dauermessung und beim Schlaf den Blutsauerstoff an.',
  'Der Puls kommt oft erst Stunden später an. Das ist normal und spart Akku.',
  'Kriegich wertet nichts aus und meldet sich nie wegen eines Werts. '
      'Geht es dir körperlich schlecht, zählt das und nicht die Zahl: Ruf deine Praxis an, im Notfall die 112.',
];

String workoutName(WorkoutKind kind) => switch (kind) {
  WorkoutKind.walk => 'Spazieren',
  WorkoutKind.hike => 'Wandern',
  WorkoutKind.run => 'Laufen',
  WorkoutKind.bike => 'Radfahren',
  WorkoutKind.ergometer => 'Ergometer',
  WorkoutKind.swim => 'Schwimmen',
  WorkoutKind.strength => 'Krafttraining',
  WorkoutKind.stretch => 'Dehnen',
  WorkoutKind.yoga => 'Yoga',
  WorkoutKind.dance => 'Tanzen',
  WorkoutKind.row => 'Rudern',
  WorkoutKind.stairs => 'Treppen',
  WorkoutKind.breath => 'Atemübung',
  WorkoutKind.interval => 'Intervalltraining',
  WorkoutKind.other => 'Training',
};

int workoutMinutes(WorkoutRow w) => w.endAt.difference(w.startAt).inMinutes;

String workoutLine(WorkoutRow w) => '${workoutName(w.kind)}, ${napText(workoutMinutes(w))}';

String workoutWhen(WorkoutRow w, String today) => '${_dayName(w.day, today)}, ${clockOf(w.startAt)}';

String _dayName(String day, String today) => switch (day) {
  _ when day == today => 'Heute',
  _ when day == daysBefore(today, 1) => 'Gestern',
  _ when day.compareTo(daysBefore(today, 7)) > 0 => weekdayOf(day),
  _ => dateLabel(day),
};

String weekText(WeekMoves week) => week.count == 1
    ? 'Diese Woche einmal, ${napText(week.minutes)}.'
    : 'Diese Woche ${week.count}-mal, zusammen ${napText(week.minutes)}.';

// null: weder am Tag noch im Schlaf reicht es für eine Zahl
String? usualText(PulsePeriod period) => switch (period) {
  PulsePeriod(:final awake?, :final asleep?) =>
    'Am Tag meist etwa\u00a0${awake.bpm}, im Schlaf meist etwa\u00a0${asleep.bpm}, aus ${awake.days}\u00a0Tagen.',
  PulsePeriod(:final awake?) => 'Am Tag meist etwa\u00a0${awake.bpm}, aus ${awake.days}\u00a0Tagen.',
  PulsePeriod(:final asleep?) => 'Im Schlaf meist etwa\u00a0${asleep.bpm}, aus ${asleep.days}\u00a0Nächten.',
  _ => null,
};

// für TalkBack, wenn über der Linie kein Satz mit Zahlen steht
String lineSpoken(PulsePeriod period, {required bool numbers}) {
  final worn = period.line.where((d) => d.awake != null || d.asleep != null).length;
  return 'Werte an $worn von ${period.line.length} Tagen.${numbers ? '' : ' Die Zahlen sind ausgeblendet.'}';
}

// Stand der Kachel und Zeile im Seitenkopf, nie eine Messzahl
Future<String> moveStatus(AppDb db, {required DateTime now}) async {
  final Setting(:pulseOn, :timeZone, :dayStartMin) = await db.prefs();
  if (!pulseOn) return 'Aus';
  final last = await db.lastWorkout();
  if (last == null) return 'Kommt von der Uhr';
  final today = dayAt(atMs: now.millisecondsSinceEpoch, timeZone: timeZone, dayStartMin: dayStartMin);
  final day = last.day;
  final on = day == today
      ? 'heute'
      : day == daysBefore(today, 1)
      ? 'gestern'
      : day.compareTo(daysBefore(today, 7)) > 0
      ? 'am ${weekdayOf(day)}'
      : 'am ${dayAndMonth(day)}';
  return 'Zuletzt: ${workoutName(last.kind)} $on';
}
