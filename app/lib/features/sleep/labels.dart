import '../../data/db.dart' show NapRow, SleepRow, SleepSource;
import '../../data/naps.dart' show OldSleep, SleptDay, nappedDays;
import '../../src/rust/api/sleep_plan.dart';
import '../../src/rust/api/watch.dart' show SamsungTable;
import '../../watch/samsung.dart';
import '../history/evening_check.dart' show nightText;
import '../history/labels.dart' show monthLabel, restedWords, withNaps;
import '../tasks/labels.dart' show clock;
import '../today/today.dart' show dayAndMonth, weekdayOf;

const sleepOff =
    'Aus heißt: Deine Nächte stehen hier nicht, und der Abend-Check fragt nicht danach. '
    'Sie bleiben gespeichert.';
const lastNightHeading = 'Letzte Nacht';
const nightMissing = 'Für letzte Nacht steht noch nichts da.';
const changeNight = 'Nacht ändern';
const fetchNights = 'Schlaf von der Uhr holen';
const watchAlone = 'Neue Nächte kommen von allein von der Uhr, sobald du Kriegich öffnest.';
String watchLater(String last) =>
    'Meldet die Uhr noch etwas, steht es beim nächsten Öffnen da. Zuletzt kam die Nacht zum ${dayAndMonth(last)}.';
const nightsHeading = 'Die Nacht zum';
const nothingYet = 'Sobald Nächte da sind, siehst du hier die letzten 7\u00a0oder\u00a030.';
const nothingInSeven = 'In den letzten 7 Nächten steht nichts da. Wähl oben 30.';

const napsHeading = 'Nickerchen';
const seeNaps = 'Nickerchen ansehen';
const notCounted = 'Zählt nicht';
const napDropped = 'Das Nickerchen zählt nicht mehr.';
const noNightThere = 'Zu dieser Nacht steht nichts da.';

String napText(int minutes) => minutes < 60 ? '$minutes\u00a0min' : longText(minutes);

String napsBeside(SleptDay s) => 'Dazu ${napText(s.napped)} Nickerchen, zusammen ${longText(s.minutes)}';

String napsWithin(SleptDay s) => 'davon ${napText(s.napped)} Nickerchen';

String napsOnly(SleptDay s) => 'Nur Nickerchen, ${napText(s.napped)}';

// ab 18:00 zählt es zum nächsten Tag
String napLine(NapRow n) {
  final eve = '${n.startAt.toLocal()}'.substring(0, 10).compareTo(n.day) < 0;
  return '${_clockOf(n.startAt)} bis ${_clockOf(n.endAt)} · ${napText(n.minutes)}${eve ? ', am Abend davor' : ''}';
}

const olderNights = 'Ältere Nächte';
const seeOlder = 'Ältere Nächte ansehen';
const noOlderNights = 'Vor den letzten 30 Nächten steht nichts da.';
const readOld = 'Ältere Nächte einlesen';
const readOldHow =
    'Tipp in Samsung Health unter „Einstellungen“ auf „Persönliche Daten herunterladen“. '
    'Danach liegt auf deinem Handy ein Ordner, dessen Name mit „samsunghealth“ anfängt. '
    'Wähl ihn hier aus, Kriegich liest daraus nur deinen Schlaf.';
const oldReading = 'Kriegich liest deine Nächte. Bei einer großen ZIP-Datei dauert das etwas.';
const oldStopped = 'Abgebrochen. Es ist nichts eingetragen.';
const oldNothingNew = 'Nichts Neues dabei. Zu diesen Tagen steht schon etwas da, oder du hast die Nacht gelöscht.';
const oldNoNights = 'In der Datei steht keine Nacht.';
const oldWithoutStages = 'Wie lange du wach gelegen hast, fehlt in der Datei.';

String oldFound(OldSleep found) {
  if (found case (nights: [final only], naps: [])) {
    return 'Die Nacht zum ${dayAndMonth(only.day)} ${only.day.substring(0, 4)} fehlt noch.';
  }
  if (found case (nights: [], naps: [final only])) {
    return 'Ein Nickerchen vom ${dayAndMonth(only.day)} ${only.day.substring(0, 4)} fehlt noch.';
  }
  final first = [
    for (final n in found.nights.take(1)) n.day,
    for (final n in found.naps.take(1)) n.day,
  ].reduce((a, b) => a.compareTo(b) < 0 ? a : b);
  return '${_sleptCount(found)} seit ${monthLabel(first)} gefunden, die noch fehlen.';
}

String oldSaved(OldSleep added) => '${_sleptCount(added)} eingetragen.';

String _sleptCount(OldSleep s) => [
  if (s.nights.length case final n when n > 0) n == 1 ? 'Eine Nacht' : '$n Nächte',
  if (s.naps.length case final n when n > 0)
    n == 1 ? '${s.nights.isEmpty ? 'Ein' : 'ein'} Nickerchen' : '$n Nickerchen',
].join(' und ');

// Tage nur mit Nickerchen zählen nicht in den Schnitt
String monthLine(List<SleptDay> days) {
  final slept = [
    for (final s in days)
      if (s.night != null) s.minutes,
  ];
  if (slept.isEmpty) return 'Nur Nickerchen';
  if (slept.length == 1) return 'Eine Nacht';
  return '${averageText(slept, napped: nappedDays(days).isNotEmpty)}, ${slept.length} Nächte';
}

String averageText(List<int> slept, {required bool napped}) =>
    'Im Schnitt ${longText((slept.reduce((a, b) => a + b) / slept.length).round())}${napped ? ' $withNaps' : ''}';

String oldRefused(SamsungRefused e, SamsungFrom from) {
  final table = switch (e.table) {
    SamsungTable.sleep => 'Die Tabelle mit deinem Schlaf',
    SamsungTable.stages => 'Die Tabelle mit den Schlafphasen',
    null => from == SamsungFrom.zip ? 'Die ZIP-Datei' : 'Der Ordner',
  };
  return switch (e.why) {
    SamsungFault.missing when from == SamsungFrom.zip =>
      'In dieser Datei fehlt die Tabelle mit deinem Schlaf. '
          'Nimm die ZIP-Datei, in der der Ordner „samsunghealth“ steckt.',
    SamsungFault.missing =>
      'In diesem Ordner fehlt die Tabelle mit deinem Schlaf. '
          'Nimm den Ordner, dessen Name mit „samsunghealth“ anfängt.',
    SamsungFault.unfit => '$table sieht anders aus als erwartet. Es ist nichts eingetragen.',
    SamsungFault.tooBig => '$table ist zu groß. Es ist nichts eingetragen.',
    SamsungFault.unreadable => '$table ließ sich nicht lesen. Es ist nichts eingetragen. Versuch es noch mal.',
  };
}

const sleepPlanName = 'Schlafprogramm';
const sleepPlanOff = 'Aus heißt: keine Aufstehzeit und keine Wochenauswertung. Deine Nächte bleiben gespeichert.';
const notStarted = 'Nicht angefangen';

const planIntro =
    'Du legst eine Aufstehzeit fest und suchst dir ein paar Regeln aus. Einmal in der Woche siehst du, '
    'wie die Nächte waren. Ob du dadurch besser schläfst, kann niemand versprechen.';
const stayLonger = 'Du kannst immer länger liegen bleiben.';
const seeDoctor = 'Schlafprobleme gehören auch einmal ärztlich angesehen. Dahinter kann etwas Körperliches stecken.';
const watchKnows =
    'Die Uhr weiß, wann du geschlafen hast, nicht wann du ins Bett gegangen bist. '
    'Tipp deshalb ‚ins Bett‘ und ‚aufgestanden‘ selbst an.';
const nightThere = 'Die letzte Nacht hast du schon eingetragen.';
const addNight = 'Nacht eintragen';
const upQuestion = 'Wann willst du aufstehen?';
const ownTime = 'Eigene Zeit';
const notShorter = 'Deine Zeit im Bett wird dabei nicht gekürzt.';
const rulesQuestion = 'Regeln, wenn du magst';
const rulesHeading = 'Deine Regeln';
const noRules = 'Du hast keine ausgesucht. Das geht auch so.';
const rulesFull = 'Drei reichen. Nimm erst eine weg.';
const broodHeading = 'Wenn du nachts grübelst';
const broodText =
    'Nimm dir ein paar Stunden vor dem Bett 15 Minuten. Schreib auf, was dich beschäftigt, '
    'und einen nächsten Schritt dazu.';
const badNights = 'Schlechte Nächte gehören dazu.';
const lastWeekHeading = 'Letzte Woche';
const earlierWeeks = 'Frühere Wochen';
const planOver = 'Die 6 Wochen sind um.';
const planLonger = 'Noch 6 Wochen';
const diaryNeeded = 'Dafür braucht es das Schlaftagebuch.';

const praxisHeading = 'Wann in die Praxis';
const praxisSoon = 'Sprich das bald an, ohne die 6 Wochen abzuwarten:';
const praxisSigns = [
  'Dir sagt jemand, dass du nachts Atempausen hast oder sehr laut schnarchst.',
  'Dir fallen tagsüber die Augen zu, beim Fahren oder an Maschinen. Dann bitte nicht fahren.',
  'Deine Beine lassen dich nicht zur Ruhe kommen.',
  'Du tust nachts Dinge, an die du dich nicht erinnerst.',
];
const praxisLimits =
    'Kriegich sieht nur, was eingetragen ist. Kommt kein Hinweis, heißt das nicht, dass alles gut ist.';
const praxisAsk = 'In der Praxis kannst du fragen, welche Behandlung es für den Schlaf gibt.';

String reasonText(PraxisReason reason) => switch (reason) {
  PraxisReason.shortNights => 'Mehrere Nächte in der letzten Woche waren sehr kurz. Sprich das in der Praxis an, am besten in den nächsten Tagen.',
  PraxisReason.longStretch =>
    'Die Nächte sind seit etwa drei Monaten oft schwer. Sprich das in der Praxis an. Dafür gibt es Behandlung.',
  PraxisReason.noChange =>
    'Nach 6 Wochen sind viele Nächte noch schwer. Das liegt nicht an dir. Sprich das in der Praxis an.',
  PraxisReason.unrested => 'Du wachst seit Wochen meist wenig erholt auf. Sprich das in der Praxis an.',
};

// Minuten ab 12:00 des Vortags
String upClock(int fromNoon) => clock((fromNoon + 12 * 60) % (24 * 60));

// geschützt, sonst steht „15“ allein in der nächsten Zeile
String longText(int minutes) => nightText(minutes).replaceAll(' ', '\u00a0');

// mit today steht bei einem anderen Jahr die Jahreszahl dabei
String nightTo(String day, [String? today]) {
  final year = day.substring(0, 4);
  return 'Nacht zum ${weekdayOf(day)}, ${dayAndMonth(day)}${today?.startsWith(year) ?? true ? '' : ' $year'}';
}

String? nightSpan(SleepRow n) => switch (n) {
  SleepRow(:final bedAt?, :final upAt?) => '${_clockOf(bedAt)} bis ${_clockOf(upAt)}',
  _ => null,
};

String _clockOf(DateTime at) => clock(at.hour * 60 + at.minute);

String sourceText(SleepSource source) => switch (source) {
  SleepSource.watch => 'von der Uhr',
  SleepSource.diary => 'aus dem Schlaftagebuch',
  SleepSource.manual => 'aus dem Abend-Check',
};

// 0 kommt auch von Nächten, zu denen die Uhr keine Phasen hat
String? awakeText(int? minutes) => switch (minutes) {
  null || 0 => null,
  < 60 => '$minutes min wach gelegen',
  _ => '${longText(minutes)} wach gelegen',
};

String nightsCounted(int nights, {required bool gaps}) =>
    'Aus $nights Nächten.${gaps ? ' Lücken sind Nächte ohne Eintrag.' : ''}';

String nightsSpoken(int places, int nights, int low, int high) => [
  'Diagramm der letzten $places Nächte.',
  '$nights davon mit Eintrag, ${low == high ? '' : 'von ${longText(low)} bis '}${longText(high)}.',
  'Darunter stehen die Nächte einzeln.',
].join(' ');

String nightsMissing(int n) => 'Noch ${n == 1 ? 'eine Nacht' : '$n Nächte'} mit deinen Zeiten, dann kann es losgehen.';

String usualText(int up, int inBed) =>
    'Zuletzt bist du meist um ${upClock(up)} aufgestanden und warst ${longText(inBed)} im Bett.';

String notEarlier(int usual, int floor) =>
    'Früher als ${upClock(usual)} geht hier nicht, damit du mindestens ${longText(floor)} im Bett bist.';

String upFrom(int min) => 'Aufstehen ab ${clock(min)}';

String lateBed(int floor) => 'Später ins Bett? Dann bleib länger liegen, bis du ${longText(floor)} im Bett warst.';

String earlyAlarm(int alarm, int up) => 'Dein Wecker klingelt um ${clock(alarm)}, früher als ${clock(up)}.';

String newAlarm(int up) => 'Wecker für ${upClock(up)} anlegen';

String planWeekText(int week, int weeks) => 'Woche $week von $weeks';

String nothingNew(int up) => 'Hier ist länger nichts dazugekommen. Die Zeit bleibt bei ${upClock(up)}.';

String _nights(int n) => n == 1 ? 'eine Nacht' : '$n Nächte';

String _asPlanned(int days) => 'an ${days == 1 ? 'einem Tag' : '$days Tagen'} wie geplant aufgestanden';

String _cap(String s) => '${s[0].toUpperCase()}${s.substring(1)}.';

// was keine Einträge hat, fehlt
List<String> weekLines(PlanWeek w) => [
  if (w.nights > 0) _cap('${_nights(w.nights)} eingetragen'),
  if (w.onTime > 0) _cap(_asPlanned(w.onTime)),
  if ([
        if (w.inBed case final min?) 'im Bett meist ${longText(min)}',
        if (w.slept case final min?) 'geschlafen meist ${longText(min)}',
      ]
      case final times when times.isNotEmpty)
    _cap(times.join(', ')),
  if (w.bad > 0) _cap('${_nights(w.bad)} mit langem Wachliegen oder wenig Erholung'),
  if (w.rested case final level?) 'Erholung im Schnitt: ${restedWords[level - 1]}.',
];

String? weekNote(WeekNote note, int floor) => switch (note) {
  WeekNote.thin => 'Aus dieser Woche lässt sich nichts sagen. Das ist in Ordnung.',
  WeekNote.belowFloor =>
    'An einigen Tagen warst du weniger als ${longText(floor)} im Bett. Bleib morgens ruhig länger liegen.',
  WeekNote.plain => null,
};

// ein Satz im Wochenrückblick
String? reviewSleepText(PlanWeek w) =>
    w.nights == 0 ? null : 'Schlaf: ${[_nights(w.nights), if (w.onTime > 0) _asPlanned(w.onTime)].join(', ')}.';
