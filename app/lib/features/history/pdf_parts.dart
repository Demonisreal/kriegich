import 'dart:convert';
import 'dart:math' show max, min;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../calendar/calendar.dart' show appDayOf;
import '../../data/db.dart';
import '../../data/naps.dart';
import '../../data/pulse.dart';
import '../../src/rust/api/pulse.dart' show UsualBeat;
import '../../src/rust/api/questionnaire.dart';
import '../../src/rust/api/stats.dart';
import '../../src/rust/api/therapy.dart';
import '../meds/med_editor_screen.dart' show planText;
import '../pulse/labels.dart' show pdfBeatAsleep;
import '../tasks/labels.dart' show clock, slotLabel;
import '../therapy/questionnaires.dart';
import '../today/today.dart' show daysBefore;
import 'history.dart' show statsInput;
import 'labels.dart';

enum PdfTemplate { psychiatry, therapy, history }

const pdfDiagnoses = 4;
const psychMargin = pw.EdgeInsets.symmetric(horizontal: 48, vertical: 30);
const _psychBoegen = ['phq9', 'gad7'];

typedef PsychCut = ({int moods, int effects, int fills, int doses, int notes, int chars});

// passt die Seite nicht, gilt die nächste Stufe; „Ansprechen“ wird zuletzt gekürzt, Medikamente nie
const psychCuts = <PsychCut>[
  (moods: 14, effects: 8, fills: 4, doses: 4, notes: 10, chars: 300),
  (moods: 8, effects: 8, fills: 4, doses: 4, notes: 10, chars: 300),
  (moods: 4, effects: 8, fills: 4, doses: 4, notes: 10, chars: 300),
  (moods: 4, effects: 5, fills: 4, doses: 4, notes: 10, chars: 300),
  (moods: 4, effects: 5, fills: 2, doses: 4, notes: 10, chars: 300),
  (moods: 4, effects: 5, fills: 2, doses: 2, notes: 10, chars: 300),
  (moods: 4, effects: 3, fills: 2, doses: 2, notes: 10, chars: 200),
  (moods: 4, effects: 3, fills: 2, doses: 2, notes: 8, chars: 200),
  (moods: 4, effects: 3, fills: 2, doses: 2, notes: 8, chars: 95),
  (moods: 4, effects: 3, fills: 2, doses: 2, notes: 6, chars: 95),
  (moods: 4, effects: 3, fills: 2, doses: 2, notes: 4, chars: 95),
];

class PdfData {
  const PdfData({
    required this.template,
    required this.from,
    required this.to,
    required this.report,
    required this.therapy,
    required this.meds,
    required this.effects,
    required this.effectsTo,
    required this.notes,
    required this.prefs,
    required this.medsOn,
    this.slots = const [],
    this.doseChanges = const [],
    this.doses = const [],
    this.boegen = const {},
    this.questionnaires = const {},
    this.sleepBefore = false,
    this.watched = false,
    this.napped = false,
    this.anxiety,
    this.beat,
    this.moods = const [],
    this.diagnoses = const [],
    this.situations = const [],
    this.sessions = const [],
    this.titles = const {},
    this.activityNames = const {},
    this.homeworkNotes = const {},
    this.diaryFields = const [],
  });

  final PdfTemplate template;
  final String from;
  final String to;
  final Report report;
  final Therapy therapy;
  // auch abgesetzte
  final Map<String, Med> meds;
  final List<SideEffect> effects;
  final String effectsTo;
  final List<AppointmentNote> notes;
  final Setting prefs;
  final bool medsOn;
  final List<MedSlot> slots;
  final List<DoseChange> doseChanges;
  // zum Ende des Zeitraums, mit gekürzten Texten
  final List<ChainDose> doses;
  final Map<String, Bogen> boegen;
  // alle im Zeitraum, die Seite zeigt nur die neuesten
  final Map<String, List<QRow>> questionnaires;
  // Schlaf im Zeitraum, aber vor den gezeigten Wochen
  final bool sleepBefore;
  // in den gezeigten Wochen sind Nächte von der Uhr dabei
  final bool watched;
  // im Schnitt dieser Wochen stecken Nickerchen
  final bool napped;
  // null ohne Einträge oder mit Bereich aus
  final AnxietySummary? anxiety;
  // Puls im Schlaf, null ohne Haken
  final UsualBeat? beat;
  final List<MoodDay> moods;
  // leer ohne Haken
  final List<Diagnose> diagnoses;
  // ab hier nur für die Psychotherapie, alles nach Datum aufsteigend
  final List<Situation> situations;
  final List<(Appointment, SessionReview)> sessions;
  final Map<String, String> titles;
  final Map<String, String> activityNames;
  // je Aufgabe und Tag der Erledigung
  final Map<(String, String), String> homeworkNotes;
  // auch entfernte
  final List<DiaryField> diaryFields;

  String day(String d) => dayIn(d, from: from, to: effectsTo);
}

// Nebenwirkungen sind Einträge wie Ansprechen, also bis heute, auch wenn die Tage gestern enden
String effectsUntil(String to, String today) => to == daysBefore(today, 1) ? today : to;

Future<PdfData> loadPdfData(
  AppDb db,
  PdfTemplate template,
  String from,
  String to, {
  required String today,
  required bool diagnoses,
  bool pulse = false,
  LoadBoegen boegen = loadQuestionnaires,
}) async {
  final until = effectsUntil(to, today);
  final psych = template == PdfTemplate.psychiatry;
  final talk = template == PdfTemplate.therapy;
  final picked = talk ? pickedBoegen(await db.prefs()) : const <String>[];
  final forms = {
    if (psych || talk)
      for (final b in await boegen())
        if (psych == _psychBoegen.contains(b.id) && (psych || picked.contains(b.id))) b.id: b,
  };
  final loaded = await db.transaction(
    () async => (
      await statsInput(db, today, from),
      await db.select(db.meds).get(),
      await db.sideEffectsBetween(from, until),
      await db.openNotes(),
      await db.prefs(),
      await db.medsOn(today),
      talk ? const <MedSlot>[] : await db.select(db.medSlots).get(),
      psych ? await db.doseChangesBetween(from, until) : const <DoseChange>[],
      psych || talk ? await db.liveAnswers() : const <QuestionnaireAnswer>[],
      (psych || talk) && diagnoses ? await db.liveDiagnoses() : const <Diagnose>[],
      (
        situations: talk ? await db.situationsBetween(from, until) : const <Situation>[],
        sessions: talk ? await db.pastSessions(DateTime.now()) : const <(Appointment, SessionReview?)>[],
        titles: {for (final t in talk ? await db.allTasks() : const <Task>[]) t.id: t.title},
        activityNames: talk ? await db.activityNames() : const <String, String>{},
        notes: talk ? await db.taskNotesBetween(from, until) : const <TaskNote>[],
        fields: talk ? await db.allDiaryFields() : const <DiaryField>[],
      ),
    ),
  );
  final (input, meds, effects, notes, prefs, medsOn, slots, changes, answers, ill, about) = loaded;
  // Hausaufgaben und Bewertungen von heute sind Einträge wie Situationen
  final (numbers, windows) = await (report(input: input!, to: to), therapy(input: input, to: talk ? until : to)).wait;
  // Angst zählt wie die Stimmung nur bis zum Ende des Zeitraums, stats() rechnet sonst bis heute
  input.anxiety.removeWhere((a) => a.day.compareTo(to) > 0);
  final anxiety = psych && prefs.anxietyOn && input.anxiety.isNotEmpty ? (await stats(input: input)).anxiety : null;
  final fills = <String, List<QRow>>{};
  if (prefs.questionnairesOn) {
    for (final b in forms.values) {
      final own = [
        for (final a in answers)
          if (a.bogenId == b.id && a.day.compareTo(from) >= 0 && a.day.compareTo(until) <= 0) answerOf(a),
      ];
      fills[b.id] = await questionnairePdfRows(json: b.json, answers: own, last: own.length);
    }
  }

  final clean = await _figtreeOnly();
  Value<String?> maybe(String? text) => Value(text == null ? null : clean(text));
  String dose(String text) => psych ? _cut(clean(text), 20) : clean(text);
  final weeks = windows.psych.sleepWeeks;
  final slept = weeks.isEmpty
      ? const <SleptDay>[]
      : await db.sleptBetween(weeks.first.start.compareTo(from) < 0 ? from : weeks.first.start, to);

  return PdfData(
    template: template,
    from: from,
    to: to,
    report: numbers,
    therapy: windows,
    meds: {for (final m in meds) m.id: m.copyWith(name: psych ? _cut(clean(m.name), 40) : clean(m.name))},
    effects: [for (final e in effects) e.copyWith(what: psych ? _cut(clean(e.what), 40) : clean(e.what))],
    effectsTo: until,
    notes: [for (final n in notes) n.copyWith(body: clean(n.body))],
    prefs: prefs,
    medsOn: medsOn,
    slots: [
      for (final s in slots)
        if (s.deletedAt == null) s,
    ],
    doseChanges: [for (final c in changes) c.copyWith(fromDose: dose(c.fromDose), toDose: dose(c.toDose))],
    doses: [
      for (final c in windows.chainDoses)
        ChainDose(
          rootId: c.rootId,
          latestId: c.latestId,
          dose: dose(c.dose),
          pieces: c.pieces,
          plan: c.plan,
          older: [
            for (final o in c.older) OldDose(dose: dose(o.dose), pieces: o.pieces, plan: o.plan, lastDay: o.lastDay),
          ],
        ),
    ],
    boegen: forms,
    questionnaires: fills,
    sleepBefore:
        weeks.isNotEmpty &&
        input.sleep.any((s) => s.day.compareTo(from) >= 0 && s.day.compareTo(weeks.first.start) < 0),
    watched: slept.any((s) => s.night?.source == SleepSource.watch),
    // der Schnitt endet gestern
    napped: nappedDays(slept).any((d) => d.compareTo(today) < 0),
    anxiety: anxiety,
    beat: psych && pulse ? await db.beatAsleep(from, to) : null,
    moods: input.moods,
    diagnoses: [
      for (final d in ill)
        talk
            ? d.copyWith(label: clean(d.label), icd: clean(d.icd))
            : d.copyWith(label: _cut(clean(d.label), 40), icd: _cut(clean(d.icd), 12)),
    ],
    situations: [
      for (final s in about.situations)
        s.copyWith(
          situation: clean(s.situation),
          feeling: maybe(s.feeling),
          thought: maybe(s.thought),
          behavior: maybe(s.behavior),
        ),
    ],
    sessions: [
      for (final (appt, review) in about.sessions.reversed)
        if (review != null)
          if (appDayOf(appt.at, prefs.dayStartMin) case final day
              when day.compareTo(from) >= 0 && day.compareTo(until) <= 0)
            (appt, review.copyWith(takeaway: clean(review.takeaway))),
    ],
    titles: about.titles.map((id, title) => MapEntry(id, clean(title))),
    activityNames: about.activityNames.map((id, name) => MapEntry(id, clean(name))),
    homeworkNotes: {for (final n in about.notes) (n.taskId, n.day): clean(n.note)},
    diaryFields: [for (final f in about.fields) f.copyWith(label: clean(f.label))],
  );
}

// was Figtree nicht kennt, würde im PDF ein Kästchen; das griechische μ wird zum Mikrozeichen
Future<String Function(String text)> _figtreeOnly() async {
  final glyphs = TtfParser(await rootBundle.load('assets/fonts/Figtree-Regular.ttf')).charToGlyphIndexMap;
  return (text) {
    final kept = StringBuffer();
    for (final rune in text.replaceAll('\u03bc', '\u00b5').runes) {
      final char = String.fromCharCode(rune);
      if (char == '\n' || glyphs.containsKey(rune)) {
        kept.write(char);
      } else if (char.trim().isEmpty) {
        kept.write(' ');
      }
    }
    if (kept.length == text.length) return '$kept';
    final left = '$kept'.replaceAll(RegExp(' {2,}'), ' ').trim();
    // nur Emojis: sonst sähe die Zelle aus, als fehlte der Eintrag
    return left.isEmpty ? '–' : left;
  };
}

String _cut(String text, int max) {
  final chars = text.characters;
  return chars.length <= max ? text : '${chars.take(max - 1).toString().trimRight()}…';
}

// Header statt Text, damit jeder Abschnitt ein Lesezeichen im PDF-Betrachter bekommt
pw.Widget _heading(
  String text,
  pw.Font bold, {
  double size = 13,
  pw.EdgeInsets margin = const pw.EdgeInsets.only(top: 18, bottom: 6),
}) => pw.Header(
  text: text,
  margin: margin,
  decoration: const pw.BoxDecoration(),
  textStyle: pw.TextStyle(font: bold, fontSize: size),
);

List<List<String>> _effectRows(PdfData shown, Iterable<SideEffect> effects) => [
  for (final e in effects) [shown.day(e.day), _effectMed(shown, e.medId), e.what, strengthNames[e.strength - 1]],
];

// mit Dosis, wenn es den Namen zweimal gibt, bei gleicher Dosis auch mit Uhrzeiten; Wiederaufnahmen sind dasselbe Mittel
String _effectMed(PdfData shown, String medId) {
  String rootOf(Med med) => switch (shown.meds[med.restartOf]) {
    final before? => rootOf(before),
    null => med.id,
  };
  final roots = {for (final m in shown.meds.values) m.id: rootOf(m)};
  final name = shown.meds[medId]!.name;
  final twins = {
    for (final m in shown.meds.values)
      if (m.name == name) roots[m.id]!,
  };
  if (twins.length < 2) return name;

  final chains = {for (final d in shown.doses) d.rootId: d};
  String dosed(String root) => switch (chains[root]) {
    final chain? => medWithDose(name, doseTexts(chain, from: shown.from, to: shown.effectsTo, everyChange: false).now),
    null => medWithDose(name, _cut(shown.meds[root]!.dose, 20)),
  };
  final root = roots[medId]!;
  if (twins.where((t) => dosed(t) == dosed(root)).length < 2) return dosed(root);

  final med = shown.meds[chains[root]?.latestId ?? root]!;
  final gone = med.deletedDay;
  return [
    dosed(root),
    if (gone != null && gone.compareTo(shown.effectsTo) <= 0)
      pdfStopped(shown.day(gone))
    else if (med.asNeeded)
      'bei Bedarf'
    else
      _slotsAt(shown, med.id).map(slotLabel).join(', '),
  ].join(', ');
}

List<int> _slotsAt(PdfData shown, String medId) {
  MedSlot? last;
  for (final s in shown.slots) {
    if (s.medId != medId || s.fromDay.compareTo(shown.effectsTo) > 0) continue;
    if (last == null || s.fromDay.compareTo(last.fromDay) > 0) last = s;
  }
  return last == null ? const [] : (jsonDecode(last.slots) as List).cast<int>();
}

const _effectHeads = ['Datum', 'Medikament', 'Beschwerde', 'Stärke'];

// Vorlage „Verlauf“

Iterable<MoodWeek> _moodWeeks(PdfData shown) =>
    shown.prefs.moodOn ? shown.report.moodWeeks.where((w) => w.days > 0) : const [];

List<String> _moodCells(PdfData shown, MoodWeek w) {
  String mean(double? x) => x == null ? '–' : decimal(x);
  return [shown.day(w.start), mean(w.mood), mean(w.drive)];
}

List<List<String>> historyMoodRows(PdfData shown) => [
  for (final w in _moodWeeks(shown)) [..._moodCells(shown, w), '${w.days}'],
];

List<String> historyMedLines(PdfData shown) => [
  if (shown.medsOn)
    for (final a in shown.report.adherence)
      pdfAdherence(
        chainText(
          a.medId,
          shown.meds,
          shown.doses,
          shown.therapy.pauses,
          from: shown.from,
          to: shown.effectsTo,
          everyChange: true,
        ),
        a.taken,
        a.due,
      ),
  if (shown.medsOn)
    for (final u in shown.report.asNeeded)
      neededText(
        chainText(
          u.medId,
          shown.meds,
          shown.doses,
          shown.therapy.pauses,
          from: shown.from,
          to: shown.effectsTo,
          everyChange: true,
        ),
        u.count,
      ),
];

// die Einnahmetreue endet gestern, bei Bedarf zählt heute mit
String? historyNeedNote(PdfData shown) =>
    shown.medsOn && shown.report.asNeeded.isNotEmpty && shown.effectsTo != shown.to
    ? 'Bei Bedarf ${pdfEffectsUntil(shown.day(shown.effectsTo))}'
    : null;

List<List<String>> historyEffectRows(PdfData shown) => shown.medsOn ? _effectRows(shown, shown.effects) : const [];

List<String> historyNoteLines(PdfData shown) => [
  if (shown.prefs.apptsOn)
    for (final n in shown.notes) n.body,
];

pw.Widget _table(pw.Font bold, List<String> heads, List<List<String>> rows) => pw.TableHelper.fromTextArray(
  headers: heads,
  data: rows,
  border: const pw.TableBorder(horizontalInside: pw.BorderSide(color: PdfColors.grey400, width: 0.5)),
  headerStyle: pw.TextStyle(font: bold, fontSize: 10),
  cellStyle: const pw.TextStyle(fontSize: 10),
  headerAlignment: pw.Alignment.centerLeft,
  cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
);

const _moodHeads = ['Woche ab', 'Stimmung', 'Antrieb', 'Tage mit Eintrag'];
const _moodScale = 'Stufen von 1 (sehr schwer, kaum) bis 5 (sehr gut, viel).';

List<pw.Widget> historyParts(PdfData shown, pw.Font bold, String made) {
  final moods = historyMoodRows(shown);
  final meds = historyMedLines(shown);
  final effects = historyEffectRows(shown);
  final notes = historyNoteLines(shown);

  return [
    pw.Text(pdfTitle, style: pw.TextStyle(font: bold, fontSize: 18)),
    pw.SizedBox(height: 4),
    pw.Text(pdfSpan(shown.from, shown.to), style: const pw.TextStyle(fontSize: 11)),
    pw.Text(pdfMade(made), style: const pw.TextStyle(fontSize: 11, color: PdfColors.grey700)),
    _heading('Tage', bold),
    pw.Text(pdfDays(shown.report.days), style: const pw.TextStyle(fontSize: 11)),
    if (moods.isNotEmpty) ...[
      _heading('Stimmung und Antrieb', bold),
      _table(bold, _moodHeads, moods),
      pw.SizedBox(height: 4),
      pw.Text(_moodScale, style: const pw.TextStyle(fontSize: 9)),
    ],
    if (meds.isNotEmpty) ...[
      _heading(medsHeading, bold),
      for (final line in meds) pw.Text(line, style: const pw.TextStyle(fontSize: 11)),
      if (historyNeedNote(shown) case final until?)
        pw.Text(until, style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
    ],
    if (effects.isNotEmpty) ...[
      _heading(pdfEffectsHeading, bold),
      if (shown.effectsTo != shown.to) ...[
        pw.Text(
          pdfEffectsUntil(shown.day(shown.effectsTo)),
          style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700),
        ),
        pw.SizedBox(height: 4),
      ],
      _table(bold, _effectHeads, effects),
    ],
    if (notes.isNotEmpty) ...[
      _heading(notesHeading, bold),
      for (final body in notes) pw.Bullet(text: body, style: const pw.TextStyle(fontSize: 11)),
    ],
  ];
}

// Vorlage „Für den Psychiater“, die Grenzen setzt Rust

typedef MedRow = ({List<String> cells, String note});

List<String> psychHeadLines(PdfData shown, String made) => [
  '${pdfSpan(shown.from, shown.to)} · ${pdfMade(made)}',
  if (shown.effectsTo != shown.to)
    ?pdfEntriesUntil(
      shown.day(shown.effectsTo),
      checked: shown.day(shown.to),
      meds: shown.medsOn,
      needed: shown.report.asNeeded.isNotEmpty,
      // eingeschaltet ist der Bereich auch, wenn gar kein Bogen beiliegt
      boegen: shown.prefs.questionnairesOn && shown.boegen.isNotEmpty,
    ),
  if (shown.diagnoses.isNotEmpty)
    pdfDiagnosesText([
      for (final d in shown.diagnoses.take(pdfDiagnoses)) pdfDiagnosis(d),
    ], shown.diagnoses.length - pdfDiagnoses),
];

List<MedRow> psychMedRows(PdfData shown) {
  final taken = {for (final a in shown.report.adherence) a.medId: a};
  final needed = {for (final u in shown.report.asNeeded) u.medId: u.count};
  return [
    if (shown.medsOn)
      for (final m in shown.therapy.psych.meds) _medRow(shown, m, taken[m.rootId], needed[m.rootId] ?? 0),
  ];
}

MedRow _medRow(PdfData shown, PsychMed chain, Adherence? a, int needed) {
  final end = shown.effectsTo;
  final med = shown.meds[chain.latestId]!;
  final doses = shown.doses.firstWhere((d) => d.rootId == chain.rootId);
  final split = doses.plan.isNotEmpty;
  final (:now, :older) = doseTexts(doses, from: shown.from, to: end, everyChange: false);
  final stopped = med.deletedDay != null && med.deletedDay!.compareTo(end) <= 0 ? med.deletedDay : null;

  MedSlot? slots;
  for (final s in shown.slots) {
    if (s.medId != med.id || s.fromDay.compareTo(end) > 0) continue;
    if (slots == null || s.fromDay.compareTo(slots.fromDay) > 0) slots = s;
  }
  final times = slots == null || stopped != null && a == null
      ? const <int>[]
      : (jsonDecode(slots.slots) as List).cast<int>();

  final gaps = chainPauses(
    chain.rootId,
    [
      // die Pause, in der der Zeitraum endet, steht schon als „abgesetzt am“ da
      for (final p in shown.therapy.pauses)
        if (p.to.compareTo(end) < 0) p,
    ],
    from: shown.from,
    to: end,
  );
  return (
    cells: [
      med.name,
      split ? doses.dose : now,
      med.asNeeded ? 'bei Bedarf' : times.map(slotLabel).join(', '),
      if (med.asNeeded) pdfNeeded(needed) else if (a == null) '' else pdfTaken(a.taken, a.due),
    ],
    note: [
      // in der Spalte wären sie winzig
      if (split) planText(doses.plan),
      [
        // umgestellt: der andere Teil des Zeitraums
        if (med.asNeeded && a != null) 'zu festen Zeiten ${pdfTaken(a.taken, a.due)}',
        if (!med.asNeeded && needed > 0) 'bei Bedarf ${pdfNeeded(needed)}',
        if (older.isNotEmpty) pdfOlderDoses(older),
        if (gaps.isNotEmpty) gaps.last,
        if (gaps.length > 1) pdfMorePauses(gaps.length - 1),
        if (stopped != null) pdfStopped(shown.day(stopped)),
      ].join(', '),
    ].where((line) => line.isNotEmpty).join('\n'),
  );
}

List<List<String>> psychDoseRows(PdfData shown) {
  final changes = {for (final c in shown.doseChanges) c.id: c};
  return [
    if (shown.medsOn)
      for (final id in shown.therapy.psych.dose)
        if (changes[id] case final c?) [shown.day(c.day), shown.meds[c.medId]!.name, doseChangeStep(c)],
  ];
}

// reicht der Platz nicht, bleiben erst die starken, dann die neuesten; die Obergrenze setzt Rust
(List<SideEffect> kept, List<SideEffect> gone) _keptEffects(PdfData shown, int? keep) {
  if (!shown.medsOn) return (const [], const []);
  final top = shown.therapy.psych.effects.length;
  final strongFirst = [
    for (final strong in [true, false]) ...shown.effects.reversed.where((e) => (e.strength == 3) == strong),
  ];
  final kept = strongFirst.take(min(top, keep ?? top)).toSet();
  return ([...shown.effects.where(kept.contains)], [...shown.effects.where((e) => !kept.contains(e))]);
}

List<List<String>> psychEffectRows(PdfData shown, {int? keep}) => _effectRows(shown, _keptEffects(shown, keep).$1);

String? psychEffectMore(PdfData shown, {int? keep}) {
  final gone = _keptEffects(shown, keep).$2;
  return pdfMoreEffects(gone.length, gone.where((e) => e.strength == 3).length);
}

List<List<String>> psychMoodRows(PdfData shown) => [
  for (final w in _moodWeeks(shown)) [..._moodCells(shown, w), _moodDays(shown, w)],
];

String _moodDays(PdfData shown, MoodWeek week) {
  final days = shown.moods.where(
    (m) =>
        m.day.compareTo(shown.from) >= 0 &&
        m.day.compareTo(shown.to) <= 0 &&
        m.day.compareTo(week.start) >= 0 &&
        m.day.compareTo(daysBefore(week.start, -7)) < 0,
  );
  return pdfMoodDays(week.days, days.where((m) => m.mood != null).length, days.where((m) => m.drive != null).length);
}

String psychMoodScale(PdfData shown) =>
    [_moodScale, if (shown.report.moodWeeks.any((w) => w.days == 0)) pdfWeeksMissing].join(' ');

List<List<String>> psychSleepRows(PdfData shown) => [
  if (shown.prefs.sleepOn)
    for (final w in shown.therapy.psych.sleepWeeks)
      if (w.minutes case final slept?) [shown.day(w.start), hoursText(slept), '${w.days}'],
];

String? psychAnxietyLine(PdfData shown) => switch (shown.anxiety) {
  final a? => pdfAnxiety(a.count, a.meanStrength),
  _ => null,
};

// die offenen Punkte in der Reihenfolge der App, dazu was fehlt oder gekürzt ist
({List<String> lines, String? more}) psychNotes(PdfData shown, PsychCut cut) {
  final all = [for (final body in historyNoteLines(shown)) body.replaceAll(RegExp(r'\s+'), ' ')];
  // das Neueste ist beim Termin am ehesten noch offen
  final kept = all.sublist(max(0, all.length - cut.notes));
  final lines = [
    for (final body in kept)
      // eine lange Adresse bräche nicht um und liefe über den Rand
      _cut(body.replaceAllMapped(RegExp(r'\S{61,}'), (m) => _cut(m[0]!, 60)), cut.chars),
  ];
  final shortened = lines.indexed.any((l) => l.$2 != kept[l.$1]);
  return (lines: lines, more: pdfMorePoints(all.length - lines.length, cut: shortened));
}

// null, wenn im Zeitraum nie gefragt
String? psychElevatedLine(PdfData shown) => switch (shown.therapy.elevatedDays) {
  final days? when shown.prefs.moodOn => pdfElevated(days),
  _ => null,
};

// die neuesten, und wie viele davor wegfallen
(List<QRow>, int) _fills(PdfData shown, String id, int? keep) {
  final rows = shown.questionnaires[id] ?? const <QRow>[];
  return (rows, max(0, rows.length - (keep ?? psychPdfFills())));
}

String _safetyName(PdfData shown, String id) => 'Frage ${shown.boegen[id]!.safety.join(', ')}';

String? psychBogenMore(PdfData shown, String id, {int? keep}) {
  final (rows, hidden) = _fills(shown, id, keep);
  if (hidden == 0) return null;
  final marked = rows.take(hidden).where((r) => r.safety.any((s) => s.$3 > 0)).length;
  return pdfMoreFills(hidden, marked, _safetyName(shown, id));
}

List<List<String>> psychBogenRows(PdfData shown, String id, {int? keep}) => [
  for (final r in _fills(shown, id, keep).$1.skip(_fills(shown, id, keep).$2))
    [
      shown.day(r.day),
      if (r.total case final total?) pointsText(shown.boegen[id]!, total) else '–',
      r.band ?? (r.complete ? '' : 'nicht beendet'),
      if (shown.boegen[id]!.safety.isNotEmpty) pdfSafety(r),
    ],
];

// pw.Page sagt nicht, dass etwas übersteht, erst MultiPage bricht um
int psychPages(List<pw.Widget> parts, pw.ThemeData theme) {
  final probe = pw.Document(theme: theme)
    ..addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: psychMargin,
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        build: (_) => parts,
      ),
    );
  return probe.document.pdfPageList.pages.length;
}

PsychCut psychCutFor(PdfData shown, pw.ThemeData theme, pw.Font bold, String made) => psychCuts.firstWhere(
  (cut) => psychPages(psychParts(shown, bold, made, cut: cut), theme) == 1,
  orElse: () => psychCuts.last,
);

List<pw.Widget> psychParts(PdfData shown, pw.Font bold, String made, {required PsychCut cut}) {
  final page = shown.therapy.psych;
  (List<List<String>>, int) newest(List<List<String>> rows, int keep) {
    final gone = max(0, rows.length - keep);
    return (rows.sublist(gone), gone);
  }

  final notes = psychNotes(shown, cut);
  final meds = psychMedRows(shown);
  final (doses, dosesGone) = newest(psychDoseRows(shown), cut.doses);
  final split = {
    for (final c in shown.doseChanges)
      if (c.fromPlan != null) doseChangeStep(c),
  };
  final effects = psychEffectRows(shown, keep: cut.effects);
  final (moods, moodsGone) = newest(psychMoodRows(shown), cut.moods);
  final sleep = psychSleepRows(shown);
  final phq = psychBogenRows(shown, 'phq9', keep: cut.fills);
  final gad = psychBogenRows(shown, 'gad7', keep: cut.fills);
  final sleepOlder = shown.prefs.sleepOn && sleep.isEmpty && shown.sleepBefore;
  final sleepOn = sleep.isNotEmpty || sleepOlder;
  final sleepWeeks = psychPdfSleepWeeks();
  final marks = [
    if (shown.beat case final beat?) pdfBeatAsleep(beat),
    ?psychElevatedLine(shown),
    ?psychAnxietyLine(shown),
  ];

  pw.Widget heading(String text) =>
      _heading(text, bold, size: 11.5, margin: const pw.EdgeInsets.only(top: 11, bottom: 2));

  // eine zu lange Zelle wird kleiner statt umzubrechen, sonst passt die Seite nicht mehr
  pw.Widget cell(String text, pw.TextStyle style) => text.isEmpty
      ? pw.SizedBox()
      // ohne Align zöge FittedBox die Zeile auf die Spaltenbreite hoch
      : pw.Align(
          alignment: pw.Alignment.centerLeft,
          heightFactor: 1,
          child: pw.FittedBox(
            fit: pw.BoxFit.scaleDown,
            child: pw.Text(text, style: style, maxLines: 1),
          ),
        );
  const plain = pw.TextStyle(fontSize: 9.5);
  const small = pw.TextStyle(fontSize: 8.5, color: PdfColors.grey700);

  pw.Widget row(List<String> cells, List<int> flex, pw.TextStyle style, {String note = ''}) => pw.Container(
    padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
    decoration: const pw.BoxDecoration(
      border: pw.Border(bottom: pw.BorderSide(color: PdfColors.grey400, width: 0.5)),
    ),
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Row(
          children: [
            for (final (i, text) in cells.indexed)
              pw.Expanded(
                flex: flex[i],
                child: pw.Padding(padding: const pw.EdgeInsets.only(right: 6), child: cell(text, style)),
              ),
          ],
        ),
        if (note.isNotEmpty)
          for (final line in note.split('\n')) cell(line, small),
      ],
    ),
  );

  List<pw.Widget> table(List<String> heads, List<int> flex, List<MedRow> rows, {String? more}) => [
    row(heads, flex, pw.TextStyle(font: bold, fontSize: 8.5)),
    for (final r in rows) row(r.cells, flex, plain, note: r.note),
    if (more != null)
      pw.Padding(
        padding: const pw.EdgeInsets.only(top: 2),
        child: pw.Text(more, style: small),
      ),
  ];
  List<MedRow> bare(List<List<String>> rows) => [for (final cells in rows) (cells: cells, note: '')];

  // nebeneinander, untereinander reicht die Seite nicht; fehlt eine Seite, bekommt die andere die ganze Breite
  pw.Widget beside(List<pw.Widget> left, List<pw.Widget> right, {(int, int) flex = (1, 1)}) => pw.Row(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      if (left.isNotEmpty)
        pw.Expanded(
          flex: flex.$1,
          child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: left),
        ),
      if (left.isNotEmpty && right.isNotEmpty) pw.SizedBox(width: 20),
      if (right.isNotEmpty)
        pw.Expanded(
          flex: flex.$2,
          child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: right),
        ),
    ],
  );

  final bogen = (
    phq: [
      if (phq.isNotEmpty) ...[
        heading(shown.boegen['phq9']!.title),
        ...table(
          ['Datum', 'Punkte', 'Stufe', _safetyName(shown, 'phq9')],
          const [25, 21, 33, 21],
          bare(phq),
          more: psychBogenMore(shown, 'phq9', keep: cut.fills),
        ),
      ],
    ],
    gad: [
      if (gad.isNotEmpty) ...[
        heading(shown.boegen['gad7']!.title),
        ...table(
          ['Datum', 'Punkte', 'Stufe'],
          const [35, 28, 37],
          bare(gad),
          more: psychBogenMore(shown, 'gad7', keep: cut.fills),
        ),
      ],
    ],
  );
  final weeks = (
    mood: [
      if (moods.isNotEmpty) ...[
        heading(pdfMoodHeading),
        ...table(_moodHeads, const [27, 19, 17, 37], bare(moods), more: pdfMoreWeeks(moodsGone)),
        pw.SizedBox(height: 2),
        pw.Text(psychMoodScale(shown), style: small),
      ],
    ],
    sleep: [
      if (sleepOn) ...[
        heading(
          pdfSleepHeading(
            shown.therapy.psych.sleepWeeks.length < sleepWeeks ? null : sleepWeeks,
            watched: shown.watched,
            napped: shown.napped,
          ),
        ),
        if (sleepOlder)
          pw.Text(pdfSleepBefore(sleepWeeks), style: plain)
        else
          ...table(['Woche ab', 'im Schnitt je Nacht', 'Nächte mit Eintrag'], const [30, 35, 35], bare(sleep)),
      ],
      if (marks.isNotEmpty) pw.SizedBox(height: sleepOn ? 4 : 11),
      for (final line in marks) pw.Text(line, style: plain),
    ],
  );

  return [
    pw.Text(pdfPsychTitle, style: pw.TextStyle(font: bold, fontSize: 16)),
    pw.SizedBox(height: 3),
    for (final line in psychHeadLines(shown, made)) pw.Text(line, style: plain),
    if (notes.lines.isEmpty &&
        meds.isEmpty &&
        doses.isEmpty &&
        effects.isEmpty &&
        [bogen.phq, bogen.gad, weeks.mood, weeks.sleep].every((part) => part.isEmpty)) ...[
      pw.SizedBox(height: 12),
      pw.Text(pdfNothing, style: plain),
    ],
    if (notes.lines.isNotEmpty) ...[
      heading(notesHeading),
      for (final body in notes.lines)
        pw.Bullet(
          text: body,
          style: plain,
          bulletSize: 3,
          margin: const pw.EdgeInsets.only(bottom: 2),
          bulletMargin: const pw.EdgeInsets.only(top: 4.5, right: 7),
        ),
      if (notes.more case final more?) pw.Text(more, style: small),
    ],
    if (meds.isNotEmpty) ...[
      heading(medsHeading),
      ...table(
        ['Name', 'Dosis', 'Uhrzeiten', 'Abgehakt'],
        const [38, 26, 19, 17],
        meds,
        more: pdfMore(page.medsMore, one: 'weiteres'),
      ),
    ],
    if (doses.isNotEmpty) ...[
      heading(pdfDosesHeading),
      ...table(['Ab', 'Medikament', 'Änderung'], const [16, 36, 48], [
        for (final [day, med, step] in doses)
          // breiter als die Spalte
          split.contains(step) ? (cells: [day, med, ''], note: step) : (cells: [day, med, step], note: ''),
      ], more: pdfMore(page.doseMore + dosesGone)),
    ],
    if (effects.isNotEmpty) ...[
      heading(pdfEffectsHeading),
      ...table(_effectHeads, const [16, 36, 38, 10], bare(effects), more: psychEffectMore(shown, keep: cut.effects)),
    ],
    if (bogen.phq.isNotEmpty || bogen.gad.isNotEmpty) beside(bogen.phq, bogen.gad, flex: (4, 3)),
    if (weeks.mood.isNotEmpty || weeks.sleep.isNotEmpty) beside(weeks.mood, weeks.sleep),
  ];
}

// Vorlage „Für die Psychotherapie“, ohne Seitenbegrenzung

List<String> therapyHeadLines(PdfData shown, String made) => [
  '${pdfSpan(shown.from, shown.to)} · ${pdfMade(made)}',
  if (shown.effectsTo != shown.to) pdfTherapyUntil(shown.day(shown.effectsTo), shown.day(shown.to)),
  if (shown.diagnoses.isNotEmpty) pdfDiagnosesText([for (final d in shown.diagnoses) pdfDiagnosis(d)], 0),
];

List<List<String>> therapyRatingRows(PdfData shown) {
  String mean(double? x) => x == null ? '–' : decimal(x);
  return [
    if (shown.prefs.ratingsOn)
      for (final r in shown.therapy.ratings)
        if (r.mastery != null || r.pleasure != null)
          [
            r.subject.taskId == null ? shown.activityNames[r.subject.activityId]! : shown.titles[r.subject.taskId]!,
            '${r.count}',
            mean(r.mastery),
            mean(r.pleasure),
          ],
  ];
}

// erste Zeile fett, der Rest darunter
List<List<String>> therapySituationLines(PdfData shown) => [
  if (shown.prefs.situationsOn)
    for (final s in shown.situations)
      [
        '${shown.day(s.at.toIso8601String().substring(0, 10))}, ${clock(s.at.hour * 60 + s.at.minute)}: ${s.situation}',
        if (feelingText(s.feeling, s.strength) case final felt when felt.isNotEmpty) 'Gefühl: $felt',
        if (s.thought != null) 'Gedanke: ${s.thought}',
        if (s.behavior != null) 'Verhalten: ${s.behavior}',
      ],
];

List<List<String>> therapyHomeworkLines(PdfData shown) => [
  if (shown.prefs.homeworkOn)
    for (final h in shown.therapy.homework)
      if (h.done > 0)
        [
          homeworkText(shown.titles[h.taskId]!, h.done),
          for (final day in h.noteDays) '${shown.day(day)}: ${shown.homeworkNotes[(h.taskId, day)]}',
        ],
];

// die Woche steht nur in ihrer ersten Zeile
List<List<String>> therapyDiaryRows(PdfData shown) {
  final weeks = {
    if (shown.prefs.dbtOn)
      for (final w in shown.therapy.diary) w.start,
  };
  return [
    for (final start in weeks)
      for (final (i, (field, w)) in [
        for (final f in shown.diaryFields)
          for (final w in shown.therapy.diary)
            if (w.start == start && w.fieldId == f.id) (f, w),
      ].indexed)
        [
          i == 0 ? shown.day(start) : '',
          field.label,
          if (w.mean case final mean?) decimal(mean) else '–',
          field.kind == DiaryKind.urge ? '${w.actedDays}' : '',
        ],
  ];
}

bool _sessionsOn(PdfData shown) => shown.prefs.apptsOn && shown.prefs.sessionOn;

String _sessionDay(PdfData shown, Appointment a) => shown.day(appDayOf(a.at, shown.prefs.dayStartMin));

List<String> therapyTakeawayLines(PdfData shown) => [
  if (_sessionsOn(shown))
    for (final (appt, r) in shown.sessions)
      if (r.takeaway.isNotEmpty) '${_sessionDay(shown, appt)}: ${r.takeaway}',
];

List<List<String>> therapySessionRows(PdfData shown) => [
  if (_sessionsOn(shown))
    for (final (appt, r) in shown.sessions)
      if ([r.understood, r.topics, r.approach, r.overall] case final steps when steps.any((n) => n != null))
        [_sessionDay(shown, appt), for (final n in steps) n == null ? '–' : '$n'],
];

List<List<String>> therapyBogenRows(PdfData shown, String id) => [
  for (final r in shown.questionnaires[id] ?? const <QRow>[])
    if (r.total case final total?) [shown.day(r.day), pointsText(shown.boegen[id]!, total)],
];

List<pw.Widget> therapyParts(PdfData shown, pw.Font bold, String made) {
  const plain = pw.TextStyle(fontSize: 11);
  const small = pw.TextStyle(fontSize: 9);
  // eigene Texte können länger als eine Seite sein
  pw.Widget text(String line, pw.TextStyle style) => pw.Text(line, style: style, overflow: pw.TextOverflow.span);
  List<pw.Widget> blocks(List<List<String>> rows) => [
    for (final [head, ...lines] in rows) ...[
      text(head, pw.TextStyle(font: bold, fontSize: 11)),
      for (final line in lines) text(line, plain),
      pw.SizedBox(height: 6),
    ],
  ];

  final moods = historyMoodRows(shown);
  final ratings = therapyRatingRows(shown);
  final situations = therapySituationLines(shown);
  final homework = therapyHomeworkLines(shown);
  final notes = historyNoteLines(shown);
  final takeaways = therapyTakeawayLines(shown);
  final sessions = therapySessionRows(shown);
  final diary = therapyDiaryRows(shown);
  final boegen = {
    for (final id in shown.boegen.keys)
      if (therapyBogenRows(shown, id) case final rows when rows.isNotEmpty) id: rows,
  };

  final parts = [
    if (moods.isNotEmpty) ...[
      _heading('Stimmung und Antrieb', bold),
      _table(bold, _moodHeads, moods),
      pw.SizedBox(height: 4),
      pw.Text(_moodScale, style: small),
    ],
    if (ratings.isNotEmpty) ...[
      _heading(ratingsHeading, bold),
      _table(bold, const ['', 'Bewertungen', masteryName, pleasureName], ratings),
      pw.SizedBox(height: 4),
      pw.Text(pdfRatingScale, style: small),
    ],
    if (situations.isNotEmpty) ...[_heading(situationsHeading, bold), ...blocks(situations)],
    if (homework.isNotEmpty) ...[_heading(homeworkHeading, bold), ...blocks(homework)],
    if (notes.isNotEmpty || takeaways.isNotEmpty) ...[
      _heading(pdfTopicsHeading, bold),
      ...blocks([
        if (notes.isNotEmpty) [notesHeading, for (final n in notes) '– $n'],
        if (takeaways.isNotEmpty) [takeawayQuestion, ...takeaways],
      ]),
    ],
    if (sessions.isNotEmpty) ...[
      _heading(pdfSessionsHeading, bold),
      _table(bold, pdfSessionHeads, sessions),
      pw.SizedBox(height: 4),
      pw.Text(pdfSessionScale, style: small),
    ],
    if (diary.isNotEmpty) ...[
      _heading(diaryHeading, bold),
      _table(bold, pdfDiaryHeads, diary),
      pw.SizedBox(height: 4),
      pw.Text(pdfDiaryScale, style: small),
    ],
    for (final MapEntry(key: id, value: rows) in boegen.entries) ...[
      _heading(shown.boegen[id]!.title, bold),
      _table(bold, const ['Datum', 'Punkte'], rows),
    ],
  ];

  return [
    pw.Text(pdfTherapyTitle, style: pw.TextStyle(font: bold, fontSize: 18)),
    pw.SizedBox(height: 4),
    for (final line in therapyHeadLines(shown, made)) text(line, plain),
    if (parts.isEmpty) ...[pw.SizedBox(height: 12), pw.Text(pdfNothing, style: plain)] else ...parts,
  ];
}
