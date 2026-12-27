import '../../data/db.dart' show Diagnose, DiaryField, DiaryKind, DoseChange, Med;
import '../../data/med_plan.dart';
import '../../src/rust/api/motivation.dart' show DayStatus;
import '../../src/rust/api/questionnaire.dart' show QRow;
import '../../src/rust/api/stats.dart';
import '../../src/rust/api/therapy.dart';
import '../meds/med_editor_screen.dart' show pieceText, planText;
import 'evening_check.dart';
import '../tasks/labels.dart' show clock;
import '../today/today.dart' show dayAndMonth, daysBefore, monthNames, weekdayOf;
import 'history.dart';

const emptyHistory = 'Hier erscheint dein Verlauf, sobald ein paar Tage zusammengekommen sind.';

const rangeNames = {
  HistoryRange.week: '7 Tage',
  HistoryRange.month: '30 Tage',
  HistoryRange.quarter: '90 Tage',
  HistoryRange.all: 'Alles',
};

const moodHeading = 'Stimmung';
const driveName = 'Antrieb';
const doneHeading = 'Erledigt';
const hintsHeading = 'Hinweise';
const waitsHeading = 'Wartet oft länger';
const waitsHint = 'Ein kleinerer erster Schritt kann helfen.';
const medsHeading = 'Medikamente';
const sleepHeading = 'Schlaf';
const checkOff = 'Stimmung und Schlaf sind aus. Einschalten kannst du sie in den Einstellungen unter „Bereiche“.';
const noAppt = 'Kein Termin geplant.';
const historyFailed = 'Der Verlauf lässt sich gerade nicht berechnen. Deine Einträge sind gespeichert.';
const pdfFailed = 'Das PDF ließ sich gerade nicht erstellen.';
const pdfUnseen = 'Das PDF lässt sich hier gerade nicht anzeigen. Teilen geht trotzdem.';
const pdfTomorrow = 'Ab morgen gibt es hier einen ganzen Tag zum Teilen.';
const noAppts = 'Noch keine Termine.';
const apptGone = 'Der Termin ist inzwischen gelöscht.';
String effectsAdded(int n) => n == 1 ? '1 Nebenwirkung eingetragen.' : '$n Nebenwirkungen eingetragen.';

// fürs Vorlesen, wenn unter dem Diagramm kein Wochensatz steht; die Überschrift liest TalkBack davor
String lastEntryLabel(String start) => 'Letzter Eintrag in der Woche ab ${dayAndMonth(start)}';

const _dayParts = {
  DayPart.morning: ('morgens', '4–10 Uhr'),
  DayPart.midday: ('mittags', '10–14 Uhr'),
  DayPart.afternoon: ('nachmittags', '14–18 Uhr'),
  DayPart.evening: ('abends', '18–22 Uhr'),
  DayPart.night: ('nachts', '22–4 Uhr'),
};

String decimal(double x) => x.toStringAsFixed(1).replaceFirst('.', ',');

String _short(double x) => decimal(x).replaceFirst(',0', '');

// kaufmännisch: 3,5 ist „gut“
String moodWord(double mean) => moodWords[(mean + 0.5).floor().clamp(1, 5) - 1];

String moodWeekText(double mean, {required bool thisWeek}) =>
    'Im Schnitt ${thisWeek ? 'diese' : 'letzte'} Woche: ${moodWord(mean)}.';

String linkText(String task, double diff) =>
    'An Tagen mit $task war deine Stimmung im Schnitt ${decimal(diff)} höher. Das zeigt nur, was zusammen vorkam.';

String timeOfDayText(DayPart part) {
  final (name, span) = _dayParts[part]!;
  return 'Am meisten schaffst du $name ($span).';
}

String waitLine(String task, int left, int due) => '$task · $left von $due\u00a0Mal';

String adherenceText(String med, int taken, int due) => '$med: $taken von $due Einnahmen abgehakt';

String neededText(String med, int count) => '$med, bei Bedarf, ${_times(count)} eingetragen';

String medWithDose(String med, String dose) => dose.isEmpty ? med : '$med $dose';

// mit Jahr, sobald es denselben Tag zweimal geben kann
String dayIn(String day, {required String from, required String to}) {
  final first = day.compareTo(from) < 0 ? day : from;
  final yearBefore = '${int.parse(to.substring(0, 4)) - 1}${to.substring(4)}';
  return first.compareTo(yearBefore) <= 0 ? _dated(day) : dayAndMonth(day);
}

// eine Kette ist eine Zeile: „Losartan 50 mg (25 mg bis 5. März), Pause 6. bis 20. März“
String chainText(
  String rootId,
  Map<String, Med> meds,
  List<ChainDose> doses,
  List<MedPause> pauses, {
  required String from,
  required String to,
  required bool everyChange,
}) {
  // ein Nachtrag kann vor dem ersten Tag liegen, dann hat die Kette hier noch keine Dosis
  final chain = doses.where((d) => d.rootId == rootId).firstOrNull;
  if (chain == null) return meds[rootId]!.name;
  final (:now, :older) = doseTexts(chain, from: from, to: to, everyChange: everyChange);
  final med = medWithDose(meds[chain.latestId]!.name, now);
  return [
    older.isEmpty ? med : '$med (${older.join(', ')})',
    ...chainPauses(rootId, pauses, from: from, to: to),
  ].join(', ');
}

// ohne `everyChange` fehlt ein Wechsel ohne Wiederaufnahme, er steht dort schon unter „Dosis-Änderungen“
({String now, List<String> older}) doseTexts(
  ChainDose chain, {
  required String from,
  required String to,
  required bool everyChange,
}) {
  final older = everyChange || chain.rootId != chain.latestId ? chain.older : const <OldDose>[];
  // sonst läse sich „25 mg bis 5. März“ bei zwei Stück wie die halbe Dosis
  final count =
      chain.pieces != 1 || chain.plan.isNotEmpty || chain.older.any((o) => o.pieces != 1 || o.plan.isNotEmpty);
  String amount(String dose, double n, MedPlan plan) =>
      [if (dose.isNotEmpty) dose, if (count) plan.isEmpty ? pieceText(n) : planText(plan)].join(', ');
  return (
    now: amount(chain.dose, chain.pieces, chain.plan),
    older: [
      for (final o in older)
        '${o.dose.isEmpty && !count ? 'ohne Angabe' : amount(o.dose, o.pieces, o.plan)} bis ${dayIn(o.lastDay, from: from, to: to)}',
    ],
  );
}

List<String> chainPauses(String rootId, List<MedPause> pauses, {required String from, required String to}) {
  String day(String d) => dayIn(d, from: from, to: to);
  return [
    for (final p in pauses)
      if (p.rootId == rootId) p.from == p.to ? 'Pause am ${day(p.from)}' : 'Pause ${day(p.from)} bis ${day(p.to)}',
  ];
}

// Dosis-Änderungen: nur Zahlen nebeneinander, die Deutung trifft die Praxis

const doseMarkName = 'Dosis-Änderung';
const doseDayHint = 'Der Tag gilt nur für den Verlauf. Der Bestand ändert sich dadurch nicht.';

// „50 mg“ soll bei großer Schrift nicht zwischen Zahl und Einheit umbrechen
String _whole(String dose) => dose.replaceAll(RegExp(r'(?<=\d) '), '\u00a0');

String doseStep({
  required String from,
  required String to,
  required double fromPieces,
  required double toPieces,
  MedPlan fromPlan = const [],
  MedPlan toPlan = const [],
}) {
  final before = evenPieces(fromPlan) ?? fromPieces;
  final after = evenPieces(toPlan) ?? toPieces;
  final split = isSplit(fromPlan) || isSplit(toPlan);
  String side(String dose, double n, MedPlan plan) => [
    if (from != to) dose.isEmpty ? 'ohne Angabe' : _whole(dose),
    if (split) planText(plan) else if (before != 1 || after != 1) pieceText(n),
  ].join(', ');
  return '${side(from, before, fromPlan)} auf ${side(to, after, toPlan)}';
}

({MedPlan from, MedPlan to}) plansOf(DoseChange c) => (
  from: c.fromPlan == null ? const [] : readPlan(c.fromPlan!),
  to: c.toPlan == null ? const [] : readPlan(c.toPlan!),
);

String doseChangeStep(DoseChange c) {
  final plans = plansOf(c);
  return doseStep(
    from: c.fromDose,
    to: c.toDose,
    fromPieces: c.fromPerIntake,
    toPieces: c.toPerIntake,
    fromPlan: plans.from,
    toPlan: plans.to,
  );
}

String doseChangeText(String med, DoseChange c) => '$med: ${doseChangeStep(c)} am ${dayAndMonth(c.day)}';

// das Danach endet gestern, am Tag der Änderung selbst ist es noch leer
String doseWindowText(
  DoseWindow w, {
  required String today,
  required bool mood,
  required bool sleep,
  bool nappedBefore = false,
  bool nappedAfter = false,
}) {
  final before = _windowText(w.before, mood: mood, sleep: sleep, napped: nappedBefore);
  final after = w.day.compareTo(today) < 0
      ? _windowText(w.after, mood: mood, sleep: sleep, napped: nappedAfter)
      : 'noch keine Tage';
  return 'Vor der Änderung: $before.\nDanach: $after.';
}

String _windowText(Window w, {required bool mood, required bool sleep, required bool napped}) {
  const few = 'zu wenige Einträge';
  final felt = mood ? w.mood : null;
  final slept = sleep ? w.sleepMin : null;
  if ((mood || sleep) && felt == null && slept == null && w.sideEffects == 0) return few;
  return [
    if (mood) felt == null ? '$few zur Stimmung' : 'Stimmung im Schnitt ‚${moodWord(felt)}‘',
    if (sleep) slept == null ? '$few zum Schlaf' : 'Schlaf ${_hours(slept)}${napped ? ' $withNaps' : ''}',
    switch (w.sideEffects) {
      0 => 'keine Nebenwirkung eingetragen',
      1 => '1 Nebenwirkung',
      final n => '$n Nebenwirkungen',
    },
  ].join(', ');
}

// geschützte Leerzeichen wie in sleepWeekText
String _hours(int minutes) =>
    minutes % 60 == 0 ? '${minutes ~/ 60}\u00a0h' : '${minutes ~/ 60}\u00a0h\u00a0${minutes % 60}';

String overlapText(List<(String, DoseChange)> others) =>
    'In diesem Zeitraum auch: '
    '${[for (final (med, c) in others) '$med ${doseChangeStep(c)} am ${dayAndMonth(c.day)}'].join('; ')}.';

String doneText(int days, int done) =>
    'In $days ${days == 1 ? 'Tag' : 'Tagen'} $done ${done == 1 ? 'Aufgabe' : 'Aufgaben'} erledigt.';

const withNaps = 'mit Nickerchen';

String sleepWeekText(int minutes, {required bool thisWeek, bool napped = false}) =>
    'Im Schnitt ${thisWeek ? 'diese' : 'letzte'} Woche: ${hoursText(minutes)}${napped ? ' $withNaps' : ''}.';

String watchNightsText(int nights) =>
    nights == 1 ? 'Eine Nacht davon ist von der Uhr.' : '$nights Nächte davon sind von der Uhr.';

// geschützte Leerzeichen, damit „7 h“ bei großer Schrift nicht auseinanderbricht
String hoursText(int minutes) {
  final h = minutes ~/ 60;
  final m = minutes % 60;
  return m == 0 ? '$h\u00a0h' : '$h\u00a0h\u00a0$m\u00a0min';
}

// Tagesfelder, im Abend-Check und im Verlauf

const consumptionHeading = 'Konsum';
const symptomsHeading = 'Beschwerden';
const bodyHeading = 'Appetit und Gewicht';
const appetiteWords = ['kaum', 'wenig', 'normal', 'mehr', 'viel'];
const restedWords = ['gar nicht', 'wenig', 'etwas', 'gut', 'sehr gut'];
const substanceNames = {Substance.caffeine: 'Koffein', Substance.alcohol: 'Alkohol', Substance.nicotine: 'Nikotin'};
const substanceFields = {
  Substance.caffeine: 'Koffein in Tassen',
  Substance.alcohol: 'Alkohol in Gläsern',
  Substance.nicotine: 'Nikotin in Zigaretten',
};
const complaintNames = {
  Complaint.head: 'Kopf',
  Complaint.stomach: 'Magen',
  Complaint.heart: 'Herzrasen',
  Complaint.tremor: 'Zittern',
};

String _amount(Substance kind, int n) {
  final (one, many) = switch (kind) {
    Substance.caffeine => ('Tasse', 'Tassen'),
    Substance.alcohol => ('Glas', 'Gläser'),
    Substance.nicotine => ('Zigarette', 'Zigaretten'),
  };
  return '$n\u00a0${n == 1 ? one : many}';
}

String consumptionText(Map<Substance, int> amounts) => [
  for (final kind in Substance.values)
    if (amounts[kind] case final n?) n == 0 ? 'kein ${substanceNames[kind]}' : _amount(kind, n),
].join(', ');

String consumptionWeekText(ConsumptionWeek w) => [
  for (final (kind, n) in [
    (Substance.caffeine, w.caffeine),
    (Substance.alcohol, w.alcohol),
    (Substance.nicotine, w.nicotine),
  ])
    if (n != null) '${substanceNames[kind]}: ${n == 0 ? 'nichts' : _amount(kind, n)}',
].join(', ');

String symptomsText(Map<Complaint, int> strengths) {
  final felt = [
    for (final kind in Complaint.values)
      if (strengths[kind] case final n? when n > 0) '${complaintNames[kind]} ${strengthNames[n - 1]}',
  ];
  return felt.isEmpty ? 'keine' : felt.join(', ');
}

String symptomWeekText(SymptomWeek w) {
  final days = [
    for (final (i, n) in [w.light, w.middle, w.strong].indexed)
      if (n > 0) '${_onDays(n)} ${strengthNames[i]}',
  ];
  return '${complaintNames[w.kind]}: ${days.isEmpty ? 'keine' : days.join(', ')}';
}

// geschütztes Leerzeichen, damit die Zahl nicht allein am Zeilenende steht
String _onDays(int n) => 'an $n\u00a0${n == 1 ? 'Tag' : 'Tagen'}';

// kaufmännisch wie moodWord
String _wordFor(double mean, List<String> words) => words[(mean + 0.5).floor().clamp(1, words.length) - 1];

String appetiteWeekText(double mean) => 'Appetit im Schnitt ${_wordFor(mean, appetiteWords)}';

String diaryWeekText(DiaryWeek w) => [
  if (w.latencyMin case final min?) 'Einschlafen im Schnitt $min\u00a0min',
  if (w.rested case final mean?) 'Erholung im Schnitt ${_wordFor(mean, restedWords)}',
].join(', ');

String weekFrom(String start) => 'Woche ab ${dayAndMonth(start)}';

String kiloText(int grams) => '${decimal(grams / 1000)}\u00a0kg';

String lastWeight(String day, int grams) => 'Zuletzt ${kiloText(grams)} am ${dayAndMonth(day)}.';

// Termine und Vorbereitung

const apptsHeading = 'Termine';
const notesHeading = 'Ansprechen';
const nextSessionHeading = 'Für die nächste Stunde';
const sinceHeading = 'Seit dem letzten Termin';
const monthHeading = 'Letzter Monat';
const strengthNames = ['leicht', 'mittel', 'stark'];
const apptKindNames = {
  ApptKind.psychiatry: 'Psychiater',
  ApptKind.therapy: 'Psychotherapie',
  ApptKind.other: 'Sonstiges',
};

String openNotesText(int n) => n == 0 ? 'Nichts zum Ansprechen notiert.' : 'Ansprechen: $n offen';

String effectLine(String day, String med, String what, int strength) =>
    '${dayAndMonth(day)} · $med: $what, ${strengthNames[strength - 1]}';

// Therapie

const sessionHeading = 'Nach der Stunde';
const sessionsHeading = 'Stunden';
const sessionQuestion = 'Wie war die Stunde?';
const sessionWords = ['gar nicht', 'wenig', 'teils', 'ziemlich', 'ganz'];
const sessionStatements = [
  'Ich habe mich verstanden gefühlt.',
  'Es ging um meine Themen.',
  'Das Vorgehen hat für mich gepasst.',
  'Insgesamt war die Stunde gut für mich.',
];
const takeawayQuestion = 'Was nehme ich mit?';
const homeworkHeading = 'Hausaufgaben';
const homeworkQuestion = 'Wie lief es?';
const situationsHeading = 'Situationen';
const ratingsHeading = 'Bewältigung und Freude';
const masteryName = 'Bewältigung';
const pleasureName = 'Freude';

String _times(int n) => n == 1 ? 'einmal' : '$n-mal';

String homeworkText(String title, int done) => '$title: ${_times(done)} erledigt.';

String homeworkBrief(int done, int notes) => [
  done == 0 ? 'kein Eintrag in den letzten 30 Tagen' : '${_times(done)} erledigt',
  if (notes > 0) notes == 1 ? '1\u00a0Notiz' : '$notes\u00a0Notizen',
].join(', ');

String withoutNote(int times) => '${_times(times)} ohne Notiz';

String feelingText(String? feeling, int? strength) =>
    [?feeling, if (strength != null) 'Stärke\u00a0$strength'].join(', ');

String ratingText(int? mastery, int? pleasure) =>
    [if (mastery != null) '$masteryName $mastery', if (pleasure != null) '$pleasureName $pleasure'].join(', ');

String ratingMeanText(RatingSummary r) => [
  if (r.mastery case final mean?) '$masteryName ${_short(mean)}',
  if (r.pleasure case final mean?) '$pleasureName ${_short(mean)}',
].join(', ');

// DBT-Werkzeuge

const dbtName = 'DBT-Werkzeuge';
const dbtOff = 'Aus heißt: keine Spannung auf der Hilfe-Seite, keine Tagebuchkarte am Abend.';
const tensionHeading = 'Spannung';
const addTensionText = 'Spannung eintragen';
const skillsHeading = 'Skills';
const highSkills = 'Ab der Schwelle';
const lowSkills = 'Darunter';
const diaryHeading = 'Tagebuchkarte';
const diaryScale = '0 gar nicht, 5 sehr stark';
const diaryKindNames = {DiaryKind.feeling: 'Gefühle', DiaryKind.urge: 'Drang'};
const actedWord = 'gehandelt';
const usedSkills = 'Genutzte Skills';
const offerText = 'Magst du deine Skills ansehen oder jemanden anrufen?';

String tensionDayText(TensionDay d) => d.count == 1 ? '${d.max}' : 'höchster Wert ${d.max}, ${d.count} Einträge';

String skillsBrief(int high, int low) =>
    high + low == 0 ? 'Noch keine eingetragen' : '$high ab der Schwelle, $low darunter';

// je Art der Felder eine Zeile, in der Reihenfolge der Karte
List<String> diaryWeekLines(Iterable<DiaryFieldWeek> week, List<DiaryField> fields) => [
  for (final kind in DiaryKind.values)
    if ([
          for (final f in fields)
            if (f.kind == kind)
              for (final w in week)
                if (w.fieldId == f.id) _diaryText(f.label, w),
        ]
        case final parts when parts.isNotEmpty)
      parts.join('\u00a0· '),
];

String _diaryText(String label, DiaryFieldWeek w) => [
  if (w.mean case final mean?) '$label\u00a0${_short(mean)}' else label,
  if (w.actedDays > 0) '$actedWord ${_onDays(w.actedDays)}',
].join(', ');

// PDF für die Praxis: sachlich, mit Prozent und mit nicht erreichten Tagen

const pdfTitle = 'Kriegich · Verlauf';

String _days(int n) => n == 1 ? '1 Tag' : '$n Tagen';

String pdfSpan(String from, String to) => 'Zeitraum: ${_dated(from)} bis ${_dated(to)}';

String pdfMade(String day) => 'Erstellt am ${_dated(day)}';

String pdfEffectsUntil(String day) => 'bis einschließlich $day';

String _dated(String day) => '${dayAndMonth(day)} ${day.substring(0, 4)}';

String pdfDays(StatusCounts c) {
  final total = c.reached + c.rescued + c.rest + c.pause + c.free + c.missed;
  final parts = [
    if (c.reached > 0) 'Ziel erreicht an ${_days(c.reached)}',
    if (c.rescued > 0) 'gerettet an ${_days(c.rescued)}',
    if (c.rest + c.pause > 0) 'Ruhetag oder Pause an ${_days(c.rest + c.pause)}',
    if (c.free > 0) 'nichts fällig an ${_days(c.free)}',
    if (c.missed > 0) 'Ziel nicht erreicht an ${_days(c.missed)}',
  ];
  return 'In ${total == 1 ? '1 Tag' : '$total Tagen'}: ${parts.join(', ')}.';
}

String pdfAdherence(String med, int taken, int due) {
  return '$med: $taken von $due Einnahmen (${(taken * 100 / due).round()} %)';
}

const pdfPsychTitle = 'Kriegich · Für den Psychiater';
const pdfTherapyTitle = 'Kriegich · Für die Psychotherapie';
const pdfTopicsHeading = 'Themen';
const pdfSessionsHeading = 'Stundenrückblicke';
const pdfSessionHeads = ['Stunde', 'Verstanden gefühlt', 'Meine Themen', 'Vorgehen passte', 'Insgesamt gut'];
const pdfSessionScale = 'Eigene Fragen, Stufen von 1 (gar nicht) bis 5 (ganz).';
const pdfTherapyHint =
    'Enthält Stimmung, Hausaufgaben und Notizen zum Ansprechen, auch deine Situationen '
    'und wie du die Stunden bewertet hast.';
const pdfNotesHint = 'Enthält auch deine offenen Punkte zum Ansprechen.';
const pdfDiaryHint =
    'Auch dabei ist deine Tagebuchkarte je Woche: Gefühle, Drang (zum Beispiel Suizidgedanken) '
    'und an wie vielen Tagen du „gehandelt“ angetippt hast.';
const pdfDiaryScale = 'Stufen von 0 (gar nicht) bis 5 (sehr stark), im Schnitt über die Tage mit Eintrag.';
const pdfDiaryHeads = ['Woche ab', 'Feld', 'Schnitt', 'Tage mit „gehandelt“'];
const pdfRatingScale = 'Stufen von 0 bis 10, ein Schnitt erst ab 3 Bewertungen.';
const pdfDosesHeading = 'Dosis-Änderungen';
const pdfEffectsHeading = 'Nebenwirkungen';
const pdfNothing = 'Für diesen Zeitraum ist hier nichts aufgeführt.';

// abgehakt zählt nur, was abgeschlossen ist, also einen Tag weniger
String? pdfEntriesUntil(
  String day, {
  required String checked,
  required bool meds,
  required bool boegen,
  required bool needed,
}) {
  if (!meds && !boegen) return null;
  final until = pdfEffectsUntil(day);
  if (!meds) return 'Fragebögen $until';
  final areas = boegen
      ? 'Medikamente, Dosis-Änderungen, Nebenwirkungen und Fragebögen'
      : 'Medikamente, Dosis-Änderungen und Nebenwirkungen';
  return '$areas $until, „Abgehakt“ ${needed ? 'bei festen Zeiten ' : ''}nur bis $checked';
}

// Stimmung zählt nur abgeschlossene Tage, alles andere bis heute
String pdfTherapyUntil(String day, String mood) =>
    'Einträge ${pdfEffectsUntil(day)}, Stimmung und Antrieb nur bis $mood';

String pdfDiagnosis(Diagnose d) {
  final about = [if (d.suspected) 'Verdacht', if (d.icd.isNotEmpty) d.icd].join(', ');
  return about.isEmpty ? d.label : '${d.label} ($about)';
}

String pdfDiagnosesText(List<String> shown, int more) => ['Diagnosen: ${shown.join('; ')}', ?pdfMore(more)].join(' ');

String? pdfMore(int n, {String one = 'weitere'}) => n <= 0 ? null : 'und $n ${n == 1 ? one : 'weitere'}';

String? pdfMorePoints(int n, {required bool cut}) {
  final parts = [
    if (n > 0) 'und $n ${n == 1 ? 'älterer Punkt' : 'ältere Punkte'}',
    if (cut) 'bei „…“ ist der Text gekürzt',
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

const pdfMoodHeading = 'Stimmung und Antrieb je Woche';

String? pdfMoreWeeks(int n) => n <= 0 ? null : 'und $n frühere ${n == 1 ? 'Woche' : 'Wochen'}';

// der Schnitt steht je Spalte nur auf den Tagen, an denen genau das eingetragen ist
String pdfMoodDays(int days, int mood, int drive) =>
    mood == 0 || drive == 0 || mood == drive && mood == days ? '$days' : 'Stimmung $mood, Antrieb $drive';

const pdfWeeksMissing = 'Wochen ohne Eintrag fehlen.';

// eine starke darf die Kürzung nicht verschlucken
String? pdfMoreEffects(int n, int strong) {
  final more = pdfMore(n);
  if (more == null || strong == 0) return more;
  return n == 1 ? '$more, stark' : '$more, davon $strong stark';
}

String pdfAnxiety(int count, double mean) => 'Angst: ${anxietyCount(count, mean)} von 10';

// einen hohen Wert bei Frage 9 darf die Kürzung nicht verschlucken
String? pdfMoreFills(int n, int marked, String question) {
  final more = pdfMore(n, one: 'weiterer');
  if (more == null || marked == 0) return more;
  return n == 1 ? '$more mit $question über 0' : '$more, davon $marked mit $question über 0';
}

// weeks null: ein kürzerer Zeitraum hat weniger Wochen
String pdfSleepHeading(int? weeks, {bool watched = false, bool napped = false}) => [
  sleepHeading,
  if (weeks != null) 'letzte $weeks Wochen',
  if (watched) 'teils Uhr',
  if (napped) withNaps,
].join(', ');

String pdfSleepBefore(int weeks) => 'In den letzten $weeks Wochen keine Einträge, früher im Zeitraum schon.';

// die neuesten stehen da, der Rest wenigstens als Zahl
String pdfOlderDoses(List<String> older, {int keep = 2}) {
  final rest = older.length - keep;
  if (rest <= 0) return older.join(', ');
  return '${older.sublist(rest).join(', ')} und ${rest == 1 ? 'eine frühere Dosis' : '$rest frühere Dosen'}';
}

String pdfElevated(int days) => 'Ungewöhnlich aufgedreht: ${days == 0 ? 'an keinem Tag' : _onDays(days)}';

String pdfMorePauses(int n) => n == 1 ? 'eine weitere Pause' : '$n weitere Pausen';

String pdfStopped(String day) => 'abgesetzt am $day';

String pdfTaken(int taken, int due) => '$taken von $due (${(taken * 100 / due).round()} %)';

String pdfNeeded(int count) => count == 0 ? 'nichts eingetragen' : '${_times(count)} eingetragen';

// letzte Antwort auf die Sicherheitsfrage, dazu die höchste, wenn sie darüber lag
String pdfSafety(QRow r) =>
    [for (final (_, last, top) in r.safety) top > last ? '$last, zuerst $top' : '$last'].join(' · ');

// Rückblick, Wochenrückblick und Meilensteine

const weekHeading = 'Diese Woche';
const lastWeekName = 'Letzte Woche';
const lookBackHeading = 'Rückblick';
const weekRowText = 'Deine Woche ist rum. Ansehen?';
const weekReviewOff = 'Aus heißt: kein Wochenrückblick, auch nicht im Verlauf.';
const apptsOff = 'Aus heißt: keine Vorbereitung und kein Hinweis vor Terminen.';
const activitiesOff = 'Aus heißt: keine Nachher-Frage am Abend.';
const weekdayShort = ['Mo', 'Di', 'Mi', 'Do', 'Fr', 'Sa', 'So'];
const cellNames = ['erreicht', 'gerettet', 'Ruhetag oder Pause', 'frei'];

// TalkBack je Woche; Tage ohne erreichtes Ziel und Teile mit 0 fehlen
String weekLabel(String monday, List<DayStatus?> days) {
  int count(Set<DayStatus> of) => days.where(of.contains).length;
  final counts = [
    count({DayStatus.reached}),
    count({DayStatus.rescued}),
    count({DayStatus.rest, DayStatus.pause}),
    count({DayStatus.free}),
  ];
  final parts = [
    for (final (i, n) in counts.indexed)
      if (n > 0) '$n ${cellNames[i]}',
  ];
  final head = weekFrom(monday);
  return parts.isEmpty ? head : '$head: ${parts.join(', ')}';
}

const yesterdayLate = 'Gestern nachtragen';
const doneYesterday = 'Gestern gemacht';
const takenYesterday = 'Gestern genommen';
const dayDone = 'Gemacht';
const dayTaken = 'Genommen';
const alsoDone = 'Auch gemacht?';
const alsoTaken = 'Auch genommen?';
const dayEmpty = 'Für diesen Tag ist nichts eingetragen.';
const unfoldLate = 'Doch etwas abhaken';
const lateTakenHint = 'Hak nur ab, was du gestern wirklich genommen hast.';
const lateLeaflet = 'Was bei einer vergessenen Einnahme gilt, steht in der Packungsbeilage. Deine Apotheke hilft auch.';
const tokenBack = 'Das Token von gestern ist wieder da.';
// days hat das Token gerettet, sonst sagt back, ob es wieder da ist; pause ist die freie Pause der Woche
String restGone(List<String> days, {required bool pause, bool back = false}) => [
  pause ? 'Heute ist jetzt Pause statt Ruhetag.' : 'Heute ist kein Ruhetag mehr.',
  if (days.isNotEmpty)
    '${days.length == 1 ? 'Das Token ist' : 'Die Token sind'} jetzt für '
        '${days.map((d) => 'den ${dayAndMonth(d)}').join(' und ')} da.'
  else if (back)
    'Das Token dafür ist wieder da.',
].join(' ');
const lateNewDay = 'Inzwischen ist ein neuer Tag. Nachtragen geht nur für gestern.';
const countQuestion = 'Vor oder nach dem Zählen genommen?';
const beforeCount = 'Vor dem Zählen';
const afterCount = 'Nach dem Zählen';

String dayTitle(String day, String today) => day == today
    ? 'Heute'
    : day == daysBefore(today, 1)
    ? 'Gestern'
    : fullDay(day, today);

String fullDay(String day, String today) => '${weekdayOf(day)}, ${dayIn(day, from: day, to: today)}';

// null, wenn das Ziel nicht erreicht oder der Tag noch offen ist: dann steht dort nichts
String? statusWord(DayStatus? status) => switch (status) {
  DayStatus.reached => cellNames[0],
  DayStatus.rescued => cellNames[1],
  DayStatus.rest || DayStatus.pause => cellNames[2],
  DayStatus.free => cellNames[3],
  _ => null,
};

// TalkBack je Kästchen
String dayLabel(String day, DayStatus? status) =>
    ['${weekdayOf(day)}, ${dayAndMonth(day)}', ?statusWord(status)].join(', ');

String lateEntered(String name) => 'Für gestern eingetragen: $name';

String todayTaken(List<String> times) => 'Heute schon eingetragen: ${times.join(' und ')}.';

String checkEntry({required bool mood, required bool sleep}) => switch ((mood, sleep)) {
  (true, true) => 'Stimmung und Schlaf eintragen',
  (true, false) => 'Stimmung eintragen',
  (false, true) => 'Schlaf eintragen',
  _ => 'Abend-Check eintragen',
};

String weekSpan(String monday) => '${dayAndMonth(monday)} bis ${dayAndMonth(daysBefore(monday, -6))}';

String monthLabel(String day) => '${monthNames[int.parse(day.substring(5, 7)) - 1]} ${day.substring(0, 4)}';

String weekMoodText(String monday, List<int?> moods) =>
    'Stimmung: ${[for (final (i, m) in moods.indexed)
      if (m != null) '${weekdayOf(daysBefore(monday, -i))} ${moodWords[m - 1]}'].join(', ')}.';

String weekDoneText(int done) => done == 1 ? '1 Aufgabe erledigt.' : '$done Aufgaben erledigt.';

String goodMomentText(String day, String word) => 'Ein guter Moment: ${weekdayOf(day)}, ‚$word‘.';

String milestoneTitle(int total) => '$total Tage geschafft.';

String rewardText(String reward) => 'Deine Belohnung: $reward';

String milestoneLine(int total, String day) => '$total Tage geschafft am ${_dated(day)}.';

// Angst-Protokoll und Aktivitäten

const anxietyHeading = 'Angst';
const activitiesHeading = 'Aktivitäten';
const nowQuestion = 'Wie geht es dir jetzt?';
const noActivities = 'Noch keine Aktivität. Leg eine an, die dir manchmal guttut.';
const activitiesHint = 'Tipp eine an, bevor du anfängst. Am Abend kommt die Frage, wie es dir danach geht.';

String anxietyCount(int n, double mean) =>
    '${n == 1 ? '1 Eintrag' : '$n Einträge'}, Stärke im Schnitt ${decimal(mean)}';

String triggerText(TriggerStat t) => '${t.word}: ${_times(t.count)}, Stärke im Schnitt ${_short(t.meanStrength)}';

String helpText(HelpStat h) => '${h.word}: danach im Schnitt ${_short(h.meanDrop)} weniger';

const betterAfterLead = 'Danach meist besser:';
String betterAfter(String name, double diff) => '$name (+${decimal(diff)})';

String afterQuestion(String name) => '$name: $nowQuestion';

String momentText(DateTime at) =>
    '${dayAndMonth(at.toIso8601String().substring(0, 10))}, ${clock(at.hour * 60 + at.minute)}';

// Auslöser und Hilfen stehen je zeilenweise in ihrer Spalte, Rust zählt sie genauso
List<String> wordsOf(String? saved) => saved?.split('\n') ?? const [];

const addToEntry = 'Tipp auf einen Eintrag, um ihn zu ergänzen.';

// Stärke ohne Wort, nur die Zahl; Dauer und Stichwörter nur, wenn eingetragen
String anxietyLine(DateTime at, int strength, int? minutes, String? trigger, {int? after, String? helped}) => [
  momentText(at),
  after == null ? 'Stärke $strength' : 'Stärke $strength, danach $after',
  if (minutes != null) '$minutes min',
  if (trigger != null) wordsOf(trigger).join(', '),
  if (helped != null) 'geholfen: ${wordsOf(helped).join(', ')}',
].join(' · ');

String goodActivityText(String day, String name, int before, int after) =>
    'Ein guter Moment: ${weekdayOf(day)}, $name (vorher $before, nachher $after).';
