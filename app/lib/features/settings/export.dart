import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../calendar/calendar.dart' show appDayOf;
import '../../data/db.dart';
import '../../data/late.dart' show enteredLater;
import '../../data/naps.dart';
import '../../data/health_tables.dart' show healthTables;
import '../../src/rust/api/food.dart' show KcalRange, MacroRanges, dayMacros, daySum;
import '../../src/rust/api/questionnaire.dart';
import '../../src/rust/api/therapy.dart' show Complaint, Substance;
import '../food/food.dart' show likedLabels;
import '../history/labels.dart' show apptKindNames, doseChangeStep, ratingText, wordsOf;
import '../history/pdf_export.dart' show sweep;
import '../tasks/labels.dart' show areaLabels, clock, slotLabel, wakeSlot;
import '../therapy/questionnaires.dart';

enum ExportFormat { json, csv }

// gilt nur auf diesem Gerät; Fotos vom Wecker, ungeprüfte Bons, Mikas Wege, Orte, Puls und Hausapotheke auch nicht
const notExported = {
  'cal_links',
  'hints_dismissed',
  'wake_refs',
  'receipt_drafts',
  'walks',
  'month_photos',
  'month_skips',
  'places',
  'focus_runs',
  'cook_runs',
  'fridge_rounds',
  'flyers',
  'flyer_offers',
  'pairs',
  'pair_items',
  'pulse_hours',
  'oxygen_nights',
  'workouts',
  'cabinet_items',
  'sync_state',
  'outbox',
  ...healthTables,
};
// Kennungen der Kalender, auf einem anderen Handy sagen sie nichts
const _phoneOnly = {'readCalendarIds', 'targetCalendarId'};

// Gelöschtes bleibt drin, erkennbar an deletedAt
Future<String> exportJsonText(AppDb db, {DateTime? at}) => db.transaction(() async {
  return const JsonEncoder.withIndent('  ').convert({
    'app': 'Kriegich',
    'exportedAt': _iso(at ?? DateTime.now()),
    'tables': {
      for (final table in db.allTables)
        if (!notExported.contains(table.actualTableName))
          table.actualTableName: [
            for (final row in await db.select(table).get())
              (row as DataClass).toJson(serializer: const _IsoTimes())
                ..removeWhere((key, _) => _phoneOnly.contains(key)),
          ],
    },
  });
});

// mit Abstand zu UTC, sonst passt die Uhrzeit nach einer Reise nicht mehr
String _iso(DateTime at) {
  final local = at.toLocal();
  final off = local.timeZoneOffset;
  return '${local.toIso8601String()}${off.isNegative ? '-' : '+'}${clock(off.inMinutes.abs())}';
}

class _IsoTimes extends ValueSerializer {
  const _IsoTimes();

  @override
  dynamic toJson<T>(T value) => value is DateTime ? _iso(value) : value;

  @override
  T fromJson<T>(dynamic json) => const ValueSerializer.defaults().fromJson(json);
}

typedef _Rows = List<List<Object?>>;

const _heads = {
  'aufgaben': 'tag;uhrzeit;aufgabe;bereich;bewaeltigung;freude;notiz',
  'medikamente': 'art;tag;uhrzeit;geplant;medikament;dosis;wert',
  'stimmung-schlaf':
      'tag;stimmung;antrieb;wort;aufgedreht;schlaf_min;schlaf_quelle;ins_bett;aufgestanden;einschlafen_min;wach'
      ';wach_min;erholung;nickerchen_min',
  'tagesfelder': 'tag;koffein;alkohol;nikotin;kopf;magen;herzrasen;zittern;appetit;gewicht_kg',
  'frageboegen-diagnosen': 'art;tag;name;version;beendet;punkte;antworten;verdacht;icd',
  'protokolle': 'art;tag;uhrzeit;titel;staerke;danach;text',
  'dbt': 'art;tag;uhrzeit;feld;wert;gehandelt',
  'termine': 'art;tag;uhrzeit;titel;text;werte',
  'essen':
      'tag;uhrzeit;gericht;portionen;bewertung;gekocht_am;anteil;gramm;kcal'
      ';eiweiss;fett;kohlenhydrate',
};

// Dateiname auf Inhalt, ohne Gelöschtes; Bereiche ohne Einträge fehlen
Future<Map<String, String>> exportCsvTexts(AppDb db, String day, {LoadBoegen boegen = loadQuestionnaires}) async {
  final forms = {for (final b in await boegen()) b.id: b};
  final areas = await db.transaction(
    () async => {
      'aufgaben': await _tasks(db),
      'medikamente': await _meds(db),
      'stimmung-schlaf': await _nights(db),
      'tagesfelder': await _dayFields(db),
      'frageboegen-diagnosen': await _forms(db, forms),
      'protokolle': await _protocols(db),
      'dbt': await _dbt(db),
      'termine': await _appointments(db),
      'essen': await _food(db),
    },
  );
  return {
    for (final MapEntry(key: slug, value: rows) in areas.entries)
      if (rows.isNotEmpty)
        // ohne BOM zeigt Excel die Umlaute falsch
        'kriegich-$slug-$day.csv':
            '\uFEFF${[_heads[slug]!, for (final row in rows) row.map(_cell).join(';')].join('\r\n')}\r\n',
  };
}

// so beginnt in Excel eine Formel; echte Zahlen kommen als num an und bleiben, wie sie sind
final _formula = RegExp(r'^\s*[=+\-@]');

String _cell(Object? cell) => switch (cell) {
  null || '' => '',
  final num n => '${n == n.truncate() ? n.truncate() : n}'.replaceFirst('.', ','),
  final bool yes => yes ? '"ja"' : '"nein"',
  _ => '"${'$cell'.replaceFirstMapped(_formula, (m) => "'${m[0]}").replaceAll('"', '""')}"',
};

String? _time(DateTime? at) {
  final local = at?.toLocal();
  return local == null ? null : clock(local.hour * 60 + local.minute);
}

// Tage sind Text, vor '' liegt keiner und nach '9999' auch
const _from = '';
const _to = '9999';

Future<_Rows> _tasks(AppDb db) async {
  final tasks = {for (final t in await db.allTasks()) t.id: t};
  final ratings = {for (final r in await db.taskRatingsBetween(_from, _to)) (r.taskId, r.day): r};
  final notes = {for (final n in await db.taskNotesBetween(_from, _to)) (n.taskId, n.day): n.note};
  final start = (await db.prefs()).dayStartMin;
  final done = await db.liveCompletions()
    ..sort((a, b) => a.localDay == b.localDay ? a.doneAt.compareTo(b.doneAt) : a.localDay.compareTo(b.localDay));
  return [
    for (final c in done)
      [
        c.localDay,
        enteredLater(c, start) ? null : _time(c.doneAt),
        tasks[c.taskId]!.title,
        areaLabels[tasks[c.taskId]!.area],
        ratings[(c.taskId, c.localDay)]?.mastery,
        ratings[(c.taskId, c.localDay)]?.pleasure,
        notes[(c.taskId, c.localDay)],
      ],
  ];
}

Future<_Rows> _meds(AppDb db) async {
  // auch abgesetzte, deren Einnahmen bleiben ja
  final meds = {for (final m in await db.select(db.meds).get()) m.id: m};
  final changes = await db.doseChangesBetween(_from, _to);
  final taken =
      await (db.select(db.intakes)
            ..where((t) => t.deletedAt.isNull())
            ..orderBy([
              (t) => OrderingTerm.asc(t.localDay),
              (t) => OrderingTerm.desc(t.slotMin.equals(wakeSlot)),
              (t) => OrderingTerm.asc(t.slotMin),
            ]))
          .get();

  // die Dosis von damals steht in der nächsten Änderung danach
  String doseOn(String med, String day) =>
      changes.where((c) => c.medId == med && c.day.compareTo(day) > 0).firstOrNull?.fromDose ?? meds[med]!.dose;

  return [
    for (final t in taken)
      [
        'einnahme',
        t.localDay,
        t.timeKnown ? _time(t.takenAt) : null,
        meds[t.medId]!.asNeeded ? 'bei Bedarf' : slotLabel(t.slotMin),
        meds[t.medId]!.name,
        doseOn(t.medId, t.localDay),
        t.amount,
      ],
    for (final c in changes)
      [
        'dosis-aenderung',
        c.day,
        null,
        null,
        meds[c.medId]!.name,
        c.toDose,
        doseChangeStep(c).replaceAll('\u00a0', ' '),
      ],
    for (final e in await db.sideEffectsBetween(_from, _to))
      ['nebenwirkung', e.day, null, null, meds[e.medId]!.name, null, '${e.what}, Stärke ${e.strength}'],
  ];
}

Future<_Rows> _nights(AppDb db) async {
  final moods = {for (final m in await db.moodsBetween(_from, _to)) m.day: m};
  final slept = {for (final s in await db.sleptBetween(_from, _to)) s.day: s};
  return [
    for (final day in {...moods.keys, ...slept.keys}.toList()..sort())
      if ((moods[day], slept[day]?.night) case (final m, final s))
        [
          day,
          m?.mood,
          m?.drive,
          m?.word,
          m?.elevated,
          s?.minutes,
          switch (s?.source) {
            SleepSource.diary => 'Schlaftagebuch',
            SleepSource.manual => 'von Hand',
            SleepSource.watch => 'von der Uhr',
            null => null,
          },
          _time(s?.bedAt),
          _time(s?.upAt),
          s?.latencyMin,
          s?.wakings,
          s?.awakeMin,
          s?.rested,
          if (slept[day] case SleptDay(naps: [_, ...], :final napped)) napped else null,
        ],
  ];
}

Future<_Rows> _dayFields(AppDb db) async {
  final drunk = {for (final c in await db.consumptionBetween(_from, _to)) (c.day, c.kind): c.amount};
  final felt = {for (final s in await db.symptomsBetween(_from, _to)) (s.day, s.kind): s.strength};
  final appetite = {for (final a in await db.appetiteBetween(_from, _to)) a.day: a.level};
  final grams = {for (final w in await db.weightsBetween(_from, _to)) w.day: w.weightG};
  final days = {for (final (day, _) in drunk.keys) day, for (final (day, _) in felt.keys) day};
  return [
    for (final day in {...days, ...appetite.keys, ...grams.keys}.toList()..sort())
      [
        day,
        for (final kind in const [Substance.caffeine, Substance.alcohol, Substance.nicotine]) drunk[(day, kind)],
        for (final kind in const [Complaint.head, Complaint.stomach, Complaint.heart, Complaint.tremor])
          felt[(day, kind)],
        appetite[day],
        if (grams[day] case final g?) g / 1000 else null,
      ],
  ];
}

Future<_Rows> _forms(AppDb db, Map<String, Bogen> forms) async {
  final rows = <List<Object?>>[];
  for (final a in await db.liveAnswers()) {
    final form = forms[a.bogenId];
    final fill = answerOf(a);
    // eine andere Version rechnet anders, ein abgebrochener Bogen hat keine Punkte
    final counts = form != null && a.complete && a.version == form.version;
    final points = counts ? (await questionnaireScore(json: form.json, values: fill.values)).total : null;
    final answers = [for (final v in fill.values) '${v.item}=${v.value ?? ''}'].join(', ');
    rows.add(['bogen', a.day, form?.title ?? a.bogenId, a.version, a.complete, points, answers, null, null]);
  }
  return [
    ...rows,
    // wann eine Diagnose kam, weiß die App nicht
    for (final d in await db.liveDiagnoses())
      ['diagnose', null, d.label, null, null, null, null, d.suspected, if (d.icd.isEmpty) null else d.icd],
  ];
}

Future<_Rows> _protocols(AppDb db) async {
  final names = await db.activityNames();
  return [
    for (final a in await db.anxietyBetween(_from, _to))
      [
        'angst',
        a.day,
        _time(a.at),
        if (a.trigger case final trigger?) wordsOf(trigger).join(', ') else null,
        a.strength,
        a.after,
        [
          if (a.minutes case final min?) 'Dauer $min Minuten',
          if (a.helped case final helped?) 'Geholfen: ${wordsOf(helped).join(', ')}',
        ].join(', '),
      ],
    // vorher und nachher sind hier Stimmungen, darum nicht in den Spalten für die Stärke
    for (final a in await db.activityLogBetween(_from, _to))
      [
        'aktivitaet',
        a.day,
        _time(a.startedAt),
        names[a.activityId],
        null,
        null,
        [
          if (a.before case final before?) 'Stimmung vorher $before',
          if (a.after case final after?) 'Stimmung nachher $after',
          if (ratingText(a.mastery, a.pleasure) case final rated when rated.isNotEmpty) rated,
        ].join(', '),
      ],
    for (final s in await db.situationsBetween(_from, _to))
      [
        'situation',
        s.day,
        _time(s.at),
        s.situation,
        s.strength,
        null,
        [
          if (s.feeling case final feeling?) 'Gefühl: $feeling',
          if (s.thought case final thought?) 'Gedanke: $thought',
          if (s.behavior case final behavior?) 'Verhalten: $behavior',
        ].join(', '),
      ],
  ];
}

Future<_Rows> _dbt(AppDb db) async {
  final fields = await db.allDiaryFields();
  final skills = {for (final s in await db.select(db.skills).get()) s.id: s.name};
  return [
    for (final t in await db.tensionBetween(_from, _to)) ['spannung', t.day, _time(t.at), 'Spannung', t.value, null],
    for (final card in await db.diaryCardsBetween(_from, _to))
      if (diaryOf(card) case final diary) ...[
        for (final f in fields)
          if (diary.values.containsKey(f.id) || diary.acted.contains(f.id))
            [
              'tagebuchkarte',
              card.day,
              null,
              f.label,
              diary.values[f.id],
              if (f.kind == DiaryKind.urge) diary.acted.contains(f.id) else null,
            ],
        if (diary.skills.isNotEmpty)
          [
            'tagebuchkarte',
            card.day,
            null,
            'Skills',
            [for (final id in diary.skills) skills[id]].join(', '),
            null,
          ],
      ],
  ];
}

Future<_Rows> _appointments(AppDb db) async {
  final start = (await db.prefs()).dayStartMin;
  final appts = await db.liveAppointments();
  final reviews = {
    for (final r in await (db.select(db.sessionReviews)..where((r) => r.deletedAt.isNull())).get()) r.appointmentId: r,
  };
  final notes =
      await (db.select(db.appointmentNotes)
            ..where((n) => n.deletedAt.isNull())
            ..orderBy([(n) => OrderingTerm.asc(n.createdAt)]))
          .get();
  return [
    for (final a in appts) ['termin', appDayOf(a.at, start), _time(a.at), a.title, apptKindNames[a.kind], null],
    for (final n in notes)
      [
        'notiz',
        appDayOf(n.createdAt, start),
        _time(n.createdAt),
        null,
        n.body,
        if (n.doneAt case final done?) 'abgehakt am ${appDayOf(done, start)}' else null,
      ],
    for (final a in appts)
      if (reviews[a.id] case final r?)
        [
          'stundenrueckblick',
          appDayOf(a.at, start),
          _time(a.at),
          a.title,
          r.takeaway,
          [
            if (r.understood case final n?) 'verstanden $n',
            if (r.topics case final n?) 'Themen $n',
            if (r.approach case final n?) 'Vorgehen $n',
            if (r.overall case final n?) 'insgesamt $n',
          ].join(', '),
        ],
  ];
}

Future<_Rows> _food(AppDb db) async {
  // auch ein leerer Topf wurde einmal gekocht
  final cooked = {for (final p in await db.select(db.pots).get()) p.id: p.day};
  return [
    for (final m in await db.liveMeals())
      [
        m.day,
        _time(m.at),
        m.name,
        if (m.shareKind == ShareKind.portion) m.share else null,
        likedLabels[m.liked],
        cooked[m.potId],
        if (m.shareKind == ShareKind.fraction) m.share else null,
        if (m.shareKind == ShareKind.grams) m.share else null,
        _asShown(m.kcalMin, m.kcalMax, (r) => daySum(meals: [r]).min),
        for (final (min, max) in [(m.proteinMin, m.proteinMax), (m.fatMin, m.fatMax), (m.carbsMin, m.carbsMax)])
          _asShown(min, max, (r) => dayMacros(meals: [MacroRanges(protein: r)]).protein.min),
      ],
  ];
}

// dieselbe eine Zahl wie in der App, die Spanne steht nur im JSON
int? _asShown(num? min, num? max, int Function(KcalRange) one) =>
    min == null || max == null ? null : one(KcalRange(min: min.toDouble(), max: max.toDouble(), atLeast: false));

// leer heißt: es gibt noch keine Einträge
Future<List<File>> writeExport(
  AppDb db,
  ExportFormat format, {
  Future<Directory> Function() dir = getTemporaryDirectory,
}) async {
  final base = Directory('${(await dir()).path}/export');
  await _drop(base);
  final day = DateTime.now().toIso8601String().substring(0, 10);
  final texts = switch (format) {
    ExportFormat.json => {'kriegich-export-$day.json': await exportJsonText(db)},
    ExportFormat.csv => await exportCsvTexts(db, day),
  };
  if (texts.isEmpty) return const [];
  await base.create(recursive: true);
  final own = await base.createTemp();
  try {
    return [
      for (final MapEntry(key: name, value: text) in texts.entries)
        await File('${own.path}/$name').writeAsString(text, flush: true),
    ];
  } catch (_) {
    await _drop(own);
    rethrow;
  }
}

Future<void> _drop(Directory dir) async {
  try {
    await dir.delete(recursive: true);
  } on FileSystemException {
    // gibt es nicht oder geht gerade nicht, dann räumt der nächste Start auf
  }
}

Future<void> dropExport(List<File> files) async {
  if (files.isNotEmpty) await _drop(files.first.parent);
}

final _exports = RegExp(r'^kriegich-.*\.(json|csv)$');
Timer? _copiesGone;

Future<void> shareExport(List<File> files) async {
  // sonst träfe der Timer vom letzten Teilen die neue Kopie
  _copiesGone?.cancel();
  Future<void> clearCopies() async => sweep(Directory('${files.first.parent.parent.parent.path}/share_plus'), _exports);
  try {
    await SharePlus.instance.share(
      ShareParams(
        files: [
          for (final f in files) XFile(f.path, mimeType: f.path.endsWith('.json') ? 'application/json' : 'text/csv'),
        ],
      ),
    );
    // manche Ziele melden keine Auswahl und lesen noch, darum bei jedem Ergebnis erst später
    _copiesGone?.cancel();
    _copiesGone = Timer(const Duration(minutes: 10), clearCopies);
  } catch (_) {
    await clearCopies();
    rethrow;
  } finally {
    // das Ziel liest nur die Kopie, die share_plus vor dem Menü anlegt
    await dropExport(files);
  }
}
