import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show ComparableExpr, Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:schritt/data/db.dart';
import 'package:schritt/debug/sample_data.dart';
import 'package:schritt/features/history/labels.dart';
import 'package:schritt/features/history/pdf_export.dart';
import 'package:schritt/features/history/pdf_parts.dart';
import 'package:schritt/features/therapy/questionnaires.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/api/questionnaire.dart';
import 'package:schritt/src/rust/api/stats.dart';
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

void main() {
  late AppDb db;
  late String today;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async {
    db = AppDb(NativeDatabase.memory());
    today = await db.today();
    await fillSample(db, today: today, boegen: testBoegen);
  });
  tearDown(() => db.close());

  final made = DateTime(2026, 12, 9);

  // eine Stufe je Bogen, so lang wie die längste in einem echten
  Future<List<Bogen>> withBands() async => [
    for (final b in await testBoegen())
      Bogen.parse(
        jsonEncode({
          ...jsonDecode(b.json) as Map<String, dynamic>,
          'bands': [
            {'min': 5, 'max': b.range.$2, 'label': b.id == 'phq9' ? 'Platzhalterstufe A1' : 'Platzhalter B1'},
          ],
          'bands_source': 'Platzhalter',
        }),
      ),
  ];

  Future<PdfData> load(
    PdfTemplate template, {
    int days = 30,
    String? to,
    bool diagnoses = false,
    LoadBoegen boegen = testBoegen,
  }) => loadPdfData(
    db,
    template,
    daysBefore(today, days),
    to ?? daysBefore(today, 1),
    today: today,
    diagnoses: diagnoses,
    boegen: boegen,
  );

  Future<String> pdf(PdfTemplate template) async => latin1.decode(await buildPdf(await load(template), made: made));

  // das Paket pdf schreibt Uhrzeit und Zufalls-ID in jede Datei
  String stable(List<int> bytes) =>
      latin1.decode(bytes).replaceAll(RegExp(r'/CreationDate\([^)]*\)|/ID\[[^\]]*\]'), '');

  test('beginnt mit %PDF und hat ein Lesezeichen je Abschnitt', () async {
    final text = await pdf(PdfTemplate.history);
    expect(text, startsWith('%PDF'));
    for (final h in ['Tage', 'Stimmung und Antrieb', 'Medikamente', 'Nebenwirkungen', notesHeading]) {
      expect(text.contains('($h)'), isTrue, reason: h);
    }
  });

  test('Bereiche aus: nur noch die Tage', () async {
    await db.savePrefs(const SettingsCompanion(moodOn: Value(false), apptsOn: Value(false)));
    await db.setMedsOn(false, today);
    final text = await pdf(PdfTemplate.history);
    expect(text, contains('(Tage)'));
    for (final h in ['Stimmung und Antrieb', 'Medikamente', 'Nebenwirkungen', notesHeading]) {
      expect(text.contains('($h)'), isFalse, reason: h);
    }
  });

  test('Verlauf-PDF ist bytegleich mit der Vorlage', () async {
    const day = '2026-12-09';
    final old = AppDb(NativeDatabase.memory());
    addTearDown(old.close);
    await fillSample(old, today: day, days: 90, seed: 1, boegen: testBoegen);
    final shown = await loadPdfData(
      old,
      PdfTemplate.history,
      daysBefore(day, 30),
      daysBefore(day, 1),
      today: day,
      diagnoses: false,
    );
    final before = await File('test/assets/pdf/verlauf.pdf').readAsBytes();
    expect(stable(await buildPdf(shown, made: made)) == stable(before), isTrue);
  });

  test('„Verlauf“ nimmt keine Diagnosen auf, auch wenn der Schalter an war', () async {
    final on = await load(PdfTemplate.history, diagnoses: true);
    expect(on.diagnoses, isEmpty);
    final off = await load(PdfTemplate.history);
    expect(stable(await buildPdf(on, made: made)) == stable(await buildPdf(off, made: made)), isTrue);
  });

  test('„Verlauf“ über einen früheren Zeitraum zeigt die Dosis von damals', () async {
    // seit 45 Tagen 100 mg
    final changed = '50 mg bis ${dayAndMonth(daysBefore(today, 46))}';
    expect(historyMedLines(await load(PdfTemplate.history)).first, startsWith('Metoprolol 100 mg: '));
    expect(
      historyMedLines(await load(PdfTemplate.history, days: 60)).first,
      startsWith('Metoprolol 100 mg ($changed): '),
    );
    final then = await load(PdfTemplate.history, days: 80, to: daysBefore(today, 50));
    expect(historyMedLines(then).first, startsWith('Metoprolol 50 mg: '));
  });

  group('Bei Bedarf', () {
    Future<String> mittel({String? start}) => db.saveMed(
      MedsCompanion(
        name: const Value('Mittel A'),
        dose: const Value('10 mg'),
        perIntake: const Value(1),
        startDay: Value(start ?? daysBefore(today, 20)),
        asNeeded: const Value(true),
      ),
      const [],
    );
    Future<void> taken(String id, int ago) => db.takeAsNeeded(id, DateTime.parse('${daysBefore(today, ago)} 12:00'), 1);

    test('beide Vorlagen nennen die Zahl der Einträge statt Zeiten und Einnahmetreue', () async {
      final id = await mittel();
      List<String> cells(PdfData shown) => psychMedRows(shown).singleWhere((r) => r.cells.first == 'Mittel A').cells;
      expect(cells(await load(PdfTemplate.psychiatry)).sublist(2), ['bei Bedarf', 'nichts eingetragen']);
      for (final ago in [3, 3, 4, 5, 6, 7]) {
        await taken(id, ago);
      }
      expect(
        historyMedLines(await load(PdfTemplate.history)),
        contains('Mittel A 10 mg, bei Bedarf, 6-mal eingetragen'),
      );
      expect(cells(await load(PdfTemplate.psychiatry)).sublist(2), ['bei Bedarf', '6-mal eingetragen']);
      for (final t in PdfTemplate.values) {
        expect(await pdf(t), startsWith('%PDF'));
      }
    });

    test('eine Einnahme von heute steht in beiden Vorlagen, mit dem Tag, bis zu dem sie zählt', () async {
      await db.takeAsNeeded(await mittel(), DateTime.now(), 1);
      final shown = await load(PdfTemplate.history);
      expect(historyMedLines(shown), contains('Mittel A 10 mg, bei Bedarf, einmal eingetragen'));
      expect(historyNeedNote(shown), 'Bei Bedarf bis einschließlich ${dayAndMonth(today)}');
      expect(historyNeedNote(await load(PdfTemplate.history, to: daysBefore(today, 5))), isNull);
      final psych = await load(PdfTemplate.psychiatry);
      expect(psychMedRows(psych).singleWhere((r) => r.cells.first == 'Mittel A').cells.last, 'einmal eingetragen');
      expect(psychHeadLines(psych, today).join(), contains('„Abgehakt“ bei festen Zeiten nur bis '));
    });

    test('fehlt die Dosis der Kette, steht der Name da statt eines Absturzes', () async {
      final id = await mittel();
      final meds = {id: await db.med(id)};
      expect(chainText(id, meds, const [], const [], from: today, to: today, everyChange: true), 'Mittel A');
    });

    test('ein Nachtrag vor dem ersten Tag steht mit dem Namen da', () async {
      await taken(await mittel(start: daysBefore(today, 2)), 9);
      final then = await load(PdfTemplate.history, to: daysBefore(today, 5));
      expect(historyMedLines(then), contains('Mittel A, bei Bedarf, einmal eingetragen'));
    });

    test('nach dem Umstellen stehen beide Teile da', () async {
      final metoprolol = (await db.liveMeds()).firstWhere((m) => m.name == 'Metoprolol');
      await db.switchMed(metoprolol.id, asNeeded: true, at: DateTime.now());
      await db.customStatement(
        "UPDATE meds SET start_day = '${daysBefore(today, 5)}' WHERE restart_of = '${metoprolol.id}'",
      );
      await db.customStatement("UPDATE meds SET deleted_day = '${daysBefore(today, 5)}' WHERE id = '${metoprolol.id}'");
      final next = (await db.liveMeds()).firstWhere((m) => m.restartOf == metoprolol.id);
      await taken(next.id, 2);
      final shown = await load(PdfTemplate.psychiatry);
      final row = psychMedRows(shown).firstWhere((r) => r.cells.first == 'Metoprolol');
      expect(row.cells.sublist(2), ['bei Bedarf', 'einmal eingetragen']);
      expect(row.note, startsWith('zu festen Zeiten '));
      expect(historyMedLines(shown).where((l) => l.startsWith('Metoprolol')), hasLength(2));
    });
  });

  group('Für den Psychiater', () {
    test('Medikation, Dosis-Änderung, Nebenwirkungen, Schlaf und Bögen seit 60 Tagen', () async {
      final shown = await load(PdfTemplate.psychiatry, days: 60);
      final from = dayAndMonth(daysBefore(today, 30));
      final to = dayAndMonth(daysBefore(today, 11));
      final [metoprolol, captopril] = psychMedRows(shown);
      expect(metoprolol.cells.take(3), ['Metoprolol', '100 mg', '08:00, 20:00']);
      expect(metoprolol.cells.last, matches(r'^\d+ von 120 \(\d+ %\)$'));
      expect(metoprolol.note, '');
      expect(captopril.cells.take(3), ['Captopril', '25 mg', '21:00']);
      expect(captopril.note, 'Pause $from bis $to');
      expect(psychDoseRows(shown), [
        [dayAndMonth(daysBefore(today, 45)), 'Metoprolol', '50\u00a0mg auf 100\u00a0mg'],
      ]);
      expect(psychEffectRows(shown).map((r) => r[2]), ['Übelkeit', 'Kopfschmerzen', 'Müdigkeit']);
      expect(psychSleepRows(shown), hasLength(4));
      expect(psychBogenRows(shown, 'phq9'), hasLength(4));
      expect(psychBogenRows(shown, 'gad7').last[1], matches(r'^\d+\u00a0von\u00a021$'));

      final text = latin1.decode(await buildPdf(shown, made: made));
      for (final h in ['Medikamente', 'Nebenwirkungen', pdfSleepHeading(psychPdfSleepWeeks()), 'PHQ-9', 'GAD-7']) {
        expect(text.contains('($h)'), isTrue, reason: h);
      }
    });

    test('mit Nickerchen und Uhr bleibt es eine Seite, die Überschrift sagt beides', () async {
      await db.customStatement("UPDATE sleep SET source = 'watch'");
      final eve = daysBefore(today, 2);
      final at = DateTime.parse('$eve 13:00');
      await db
          .into(db.naps)
          .insert(
            NapsCompanion.insert(
              id: 'n',
              day: (await db.sleepBetween('', eve)).last.day,
              startAt: at,
              endAt: at.add(const Duration(minutes: 40)),
              minutes: 40,
              updatedAt: at,
            ),
          );
      final text = latin1.decode(
        await buildPdf(await load(PdfTemplate.psychiatry, days: 60, diagnoses: true), made: made),
      );
      expect(text.contains('(Schlaf, letzte 4 Wochen, teils Uhr, mit Nickerchen)'), isTrue);
      expect(RegExp(r'/Type ?/Page\b').allMatches(text), hasLength(1));
    });

    test('nur ältere Nächte: ein Satz statt eines fehlenden Abschnitts', () async {
      await (db.delete(db.sleep)..where((s) => s.day.isBetweenValues(daysBefore(today, 40), today))).go();
      final shown = await load(PdfTemplate.psychiatry, days: 60);
      expect(psychSleepRows(shown), isEmpty);
      expect(shown.sleepBefore, isTrue);
      expect(latin1.decode(await buildPdf(shown, made: made)).contains('(Schlaf, letzte 4 Wochen)'), isTrue);

      final short = await load(PdfTemplate.psychiatry, days: 14);
      expect(short.sleepBefore, isFalse);
      expect(latin1.decode(await buildPdf(short, made: made)).contains('(Schlaf'), isFalse);
    });

    test('Bereiche aus: nur der Kopf und ein Satz', () async {
      expect(pdfNothing, 'Für diesen Zeitraum ist hier nichts aufgeführt.');
      await db.savePrefs(
        const SettingsCompanion(
          sleepOn: Value(false),
          questionnairesOn: Value(false),
          moodOn: Value(false),
          apptsOn: Value(false),
          anxietyOn: Value(false),
        ),
      );
      await db.setMedsOn(false, today);
      // mit 60 Tagen läge in jedem Abschnitt etwas
      final shown = await load(PdfTemplate.psychiatry, days: 60);
      expect(psychMedRows(shown), isEmpty);
      expect(psychDoseRows(shown), isEmpty);
      expect(psychEffectRows(shown), isEmpty);
      expect(psychSleepRows(shown), isEmpty);
      for (final id in ['phq9', 'gad7']) {
        expect(psychBogenRows(shown, id), isEmpty);
        expect(psychBogenMore(shown, id), isNull);
      }
      final text = latin1.decode(await buildPdf(shown, made: made));
      expect(historyMoodRows(shown), isEmpty);
      expect(psychNotes(shown, psychCuts.first).lines, isEmpty);
      expect(psychAnxietyLine(shown), isNull);
      for (final h in [
        'Medikamente)',
        'Nebenwirkungen)',
        'Schlaf',
        'PHQ-9)',
        'GAD-7)',
        '$notesHeading)',
        '$pdfMoodHeading)',
      ]) {
        expect(text.contains('($h'), isFalse, reason: h);
      }
      final texts = psychParts(shown, pw.Font.helveticaBold(), '2026-12-09', cut: psychCuts.first).whereType<pw.Text>();
      expect((texts.last.text as pw.TextSpan).text, pdfNothing);
    });

    test('„Ungewöhnlich aufgedreht“ nur, wenn im Zeitraum gefragt wurde', () async {
      expect(psychElevatedLine(await load(PdfTemplate.psychiatry)), isNull);
      Future<void> answer(int back, bool yes) => (db.update(
        db.moods,
      )..where((m) => m.day.equals(daysBefore(today, back)))).write(MoodsCompanion(elevated: Value(yes)));
      final asked = [for (final m in await db.moodsBetween(daysBefore(today, 30), daysBefore(today, 1))) m.day];
      int back(String day) => DateTime.parse(today).difference(DateTime.parse(day)).inHours ~/ 24;

      await answer(back(asked[0]), false);
      expect(psychElevatedLine(await load(PdfTemplate.psychiatry)), 'Ungewöhnlich aufgedreht: an keinem Tag');
      await answer(back(asked[1]), true);
      expect(psychElevatedLine(await load(PdfTemplate.psychiatry)), 'Ungewöhnlich aufgedreht: an 1\u00a0Tag');
      await answer(back(asked[2]), true);
      final shown = await load(PdfTemplate.psychiatry);
      expect(psychElevatedLine(shown), 'Ungewöhnlich aufgedreht: an 2\u00a0Tagen');
      final pages = RegExp(r'/Type ?/Page\b').allMatches(latin1.decode(await buildPdf(shown, made: made)));
      expect(pages, hasLength(1));
    });

    test('Ansprechen, Stimmung je Woche und eine Zeile zur Angst', () async {
      final shown = await load(PdfTemplate.psychiatry);
      final notes = psychNotes(shown, psychCuts.first);
      expect(notes.lines, ['Fragen zur neuen Dosis', 'Neues Rezept für Metoprolol', 'Müde am Nachmittag']);
      expect(notes.more, isNull);
      final fear = await db.anxietyBetween(daysBefore(today, 30), daysBefore(today, 1));
      final mean = fear.map((a) => a.strength).reduce((a, b) => a + b) / fear.length;
      expect(psychAnxietyLine(shown), 'Angst: ${fear.length} Einträge, Stärke im Schnitt ${decimal(mean)} von 10');
      expect(historyMoodRows(shown), isNotEmpty);
      final text = latin1.decode(await buildPdf(shown, made: made));
      expect(text.contains('($notesHeading)') && text.contains('($pdfMoodHeading)'), isTrue);

      // von heute zählt nicht mit, der Zeitraum endet gestern
      await db.addAnxiety(at: DateTime.now(), strength: 10);
      expect(psychAnxietyLine(await load(PdfTemplate.psychiatry)), psychAnxietyLine(shown));
      await db.savePrefs(const SettingsCompanion(anxietyOn: Value(false)));
      expect(psychAnxietyLine(await load(PdfTemplate.psychiatry)), isNull);
      expect(pdfAnxiety(1, 6), 'Angst: 1 Eintrag, Stärke im Schnitt 6,0 von 10');
    });

    test('was bei „Ansprechen“ fehlt oder gekürzt ist, steht dabei', () async {
      for (final n in await db.openNotes()) {
        await db.deleteNote(n.id);
      }
      for (var i = 1; i <= 12; i++) {
        await db.addNote('Punkt $i');
      }
      final PsychCut wide = psychCuts.first;
      final shown = await load(PdfTemplate.psychiatry);
      // die neuesten bleiben, in der Reihenfolge der App
      expect(psychNotes(shown, wide).lines, [for (var i = 3; i <= 12; i++) 'Punkt $i']);
      expect(psychNotes(shown, wide).more, 'und 2 ältere Punkte');
      expect(psychNotes(shown, psychCuts.last).lines, [for (var i = 9; i <= 12; i++) 'Punkt $i']);
      expect(psychNotes(shown, psychCuts.last).more, 'und 8 ältere Punkte');
      await db.deleteNote((await db.openNotes()).first.id);
      expect(psychNotes(await load(PdfTemplate.psychiatry), wide).more, 'und 1 älterer Punkt');

      for (final n in (await db.openNotes()).skip(1)) {
        await db.deleteNote(n.id);
      }
      await db.addNote('Schlaf …\nund Dosis');
      final whole = psychNotes(await load(PdfTemplate.psychiatry), wide);
      expect((whole.lines.last, whole.lines.length, whole.more), ('Schlaf … und Dosis', 2, null));
      await db.addNote('Mir fällt das Reden schwer. ' * 30);
      await db.addNote('Siehe https://beispiel.example/${'x' * 200} dazu');
      final cut = psychNotes(await load(PdfTemplate.psychiatry), wide);
      expect(cut.more, 'bei „…“ ist der Text gekürzt');
      expect(cut.lines[2].length, lessThanOrEqualTo(300));
      expect(cut.lines[3], matches(r'^Siehe \S{60} dazu$'));
    });

    test('gleichnamige Mittel stehen bei den Nebenwirkungen mit Dosis, sonst mit Uhrzeit', () async {
      Future<void> felt(String what, String dose, List<int> slots) async {
        final id = await db.saveMed(
          MedsCompanion(
            name: const Value('Mittel A'),
            dose: Value(dose),
            perIntake: const Value(1),
            startDay: Value(daysBefore(today, 20)),
          ),
          slots,
        );
        await db.addSideEffect(medId: id, day: daysBefore(today, 1), what: what, strength: 1);
      }

      await felt('a', '50 mg', [8 * 60]);
      await felt('b', '100 mg', [8 * 60]);
      await felt('c', '100 mg', [14 * 60, 20 * 60]);
      final captopril = (await db.liveMeds()).singleWhere((m) => m.name == 'Captopril');
      await db.addSideEffect(medId: captopril.id, day: daysBefore(today, 1), what: 'd', strength: 1);
      for (final rows in [
        psychEffectRows(await load(PdfTemplate.psychiatry)),
        historyEffectRows(await load(PdfTemplate.history)),
      ]) {
        final names = {for (final r in rows) r[2]: r[1]};
        expect((names['a'], names['b']), ('Mittel A 50 mg', 'Mittel A 100 mg, 08:00'));
        expect(names['c'], 'Mittel A 100 mg, 14:00, 20:00');
        // wieder aufgenommen ist dasselbe Mittel
        expect(names['d'], 'Captopril');
      }
      await db.stopMed((await db.liveMeds()).firstWhere((m) => m.name == 'Mittel A' && m.dose == '100 mg').id);
      final names = {for (final r in psychEffectRows(await load(PdfTemplate.psychiatry))) r[2]: r[1]};
      expect(names.values, contains('Mittel A 100 mg, abgesetzt am ${dayAndMonth(today)}'));
    });

    test('starke Nebenwirkungen bleiben, wenn gekürzt wird, und sonst steht da, wie viele fehlen', () async {
      final med = (await db.liveMeds()).firstWhere((m) => m.name == 'Metoprolol').id;
      for (final e in await db.sideEffectsOf(med)) {
        await db.deleteSideEffect(e.id);
      }
      Future<void> felt(int back, int strength) =>
          db.addSideEffect(medId: med, day: daysBefore(today, back), what: 'vor $back', strength: strength);
      await felt(20, 3);
      for (var back = 1; back <= 9; back++) {
        await felt(back, back.isEven ? 2 : 1);
      }
      var shown = await load(PdfTemplate.psychiatry);
      List<String> whats(int? keep) => [for (final r in psychEffectRows(shown, keep: keep)) r[2]];
      expect(whats(null), ['vor 20', for (var back = 7; back >= 1; back--) 'vor $back']);
      expect(whats(3), ['vor 20', 'vor 2', 'vor 1']);
      expect(psychEffectMore(shown, keep: 3), 'und 7 weitere');

      for (final back in [21, 22, 23, 24]) {
        await felt(back, 3);
      }
      shown = await load(PdfTemplate.psychiatry);
      expect(whats(3), ['vor 22', 'vor 21', 'vor 20']);
      expect(psychEffectMore(shown, keep: 3), 'und 11 weitere, davon 2 stark');
      expect(psychEffectMore(shown, keep: 14), 'und 6 weitere');
    });

    test('Stimmung: worauf der Schnitt steht, und ob Wochen fehlen', () async {
      await db.delete(db.moods).go();
      final monday = daysBefore(today, DateTime.parse(today).weekday - 1 + 28);
      Future<void> mood(int day, int? mood, int? drive) => db
          .into(db.moods)
          .insert(
            MoodsCompanion.insert(
              id: newId(),
              day: daysBefore(monday, -day),
              mood: Value(mood),
              drive: Value(drive),
              updatedAt: DateTime.now(),
            ),
          );
      await mood(0, 3, 3);
      await mood(1, 3, 4);
      await mood(7, 2, 2);
      await mood(8, 2, null);
      await mood(9, null, 4);
      await mood(10, 2, null);
      await mood(21, 4, null);
      final until = daysBefore(monday, -27);
      Future<PdfData> weeks(int first) =>
          loadPdfData(db, PdfTemplate.psychiatry, daysBefore(monday, -first), until, today: today, diagnoses: false);
      final shown = await weeks(0);
      expect(psychMoodRows(shown).map((r) => r.last), ['2', 'Stimmung 3, Antrieb 2', '1']);
      expect(psychMoodScale(shown), endsWith(' Wochen ohne Eintrag fehlen.'));
      await mood(14, 3, 3);
      expect(psychMoodScale(await weeks(0)), isNot(contains('fehlen')));
      // nur die Tage im Zeitraum
      expect(psychMoodRows(await weeks(8)).first.last, 'Stimmung 2, Antrieb 1');
    });

    test('drei Monate Stimmung stehen ganz da, sonst die Zahl der früheren Wochen', () async {
      final shown = await load(PdfTemplate.psychiatry, days: 90);
      final weeks = historyMoodRows(shown).length;
      expect(weeks, inInclusiveRange(12, psychCuts.first.moods));
      expect(pdfMoreWeeks(1), 'und 1 frühere Woche');
      expect(pdfMoreWeeks(weeks - 4), 'und ${weeks - 4} frühere Wochen');
      expect(pdfMoreWeeks(0), isNull);
    });

    test('Diagnosen nur mit Haken, höchstens vier', () async {
      expect(psychHeadLines(await load(PdfTemplate.psychiatry), '2026-12-09').join(), isNot(contains('Diagnose')));
      await db.saveDiagnose(
        const DiagnosesCompanion(label: Value('Asthma'), suspected: Value(true), icd: Value('J45.0')),
      );
      expect(
        psychHeadLines(await load(PdfTemplate.psychiatry, diagnoses: true), '2026-12-09').last,
        'Diagnosen: Depression; Asthma (Verdacht, J45.0)',
      );
      for (final label in ['Eins', 'Zwei', 'Drei']) {
        await db.saveDiagnose(DiagnosesCompanion(label: Value(label), suspected: const Value(false)));
      }
      expect(
        psychHeadLines(await load(PdfTemplate.psychiatry, diagnoses: true), '2026-12-09').last,
        'Diagnosen: Depression; Asthma (Verdacht, J45.0); Eins; Zwei und 1 weitere',
      );
    });

    test('Kopfzeile zählt nur eingeschaltete Bereiche auf, abgehakt reicht bis gestern', () async {
      Future<List<String>> head() async => psychHeadLines(await load(PdfTemplate.psychiatry), '2026-12-09');
      final (now, eve) = (dayAndMonth(today), dayAndMonth(daysBefore(today, 1)));
      expect(
        (await head())[1],
        'Medikamente, Dosis-Änderungen, Nebenwirkungen und Fragebögen bis einschließlich $now, '
        '„Abgehakt“ nur bis $eve',
      );
      await db.savePrefs(const SettingsCompanion(questionnairesOn: Value(false)));
      expect(
        (await head())[1],
        'Medikamente, Dosis-Änderungen und Nebenwirkungen bis einschließlich $now, „Abgehakt“ nur bis $eve',
      );
      await db.setMedsOn(false, today);
      expect(await head(), hasLength(1));
      await db.savePrefs(const SettingsCompanion(questionnairesOn: Value(true)));
      expect((await head())[1], 'Fragebögen bis einschließlich $now');
    });

    test(
      'ausgefüllt, aber der Bogen liegt nicht mehr bei: beide Vorlagen kommen ohne ihn und nennen ihn nicht',
      () async {
        Future<List<Bogen>> none() async => const [];
        expect((await load(PdfTemplate.psychiatry)).questionnaires['phq9'], isNotEmpty);
        final shown = await load(PdfTemplate.psychiatry, boegen: none);
        for (final id in ['phq9', 'gad7']) {
          expect(psychBogenRows(shown, id), isEmpty);
          expect(psychBogenMore(shown, id), isNull);
        }
        expect(psychHeadLines(shown, '2026-12-09').join(' '), isNot(contains('Fragebögen')));
        expect(
          psychHeadLines(shown, '2026-12-09')[1],
          startsWith('Medikamente, Dosis-Änderungen und Nebenwirkungen bis'),
        );

        final talk = await load(PdfTemplate.therapy, days: 42, boegen: none);
        expect(therapyBogenRows(talk, 'who5'), isEmpty);
        for (final pages in [shown, talk]) {
          final text = latin1.decode(await buildPdf(pages, made: made));
          expect(text, startsWith('%PDF'));
          for (final h in ['WHO-5', 'PHQ-9', 'GAD-7']) {
            expect(text.contains('($h)'), isFalse, reason: h);
          }
        }
      },
    );

    test('Fehltipp auf „Wieder aufnehmen“ ändert weder Dosis noch Absetztag', () async {
      final old = await db.saveMed(
        MedsCompanion(
          name: const Value('Lamotrigin'),
          dose: const Value('25 mg'),
          perIntake: const Value(1),
          startDay: Value(daysBefore(today, 60)),
          deletedDay: Value(daysBefore(today, 20)),
          deletedAt: Value(DateTime.now()),
        ),
        [8 * 60],
      );
      final wrong = await db.restartMed(old);
      await db.saveMed(MedsCompanion(id: Value(wrong), dose: const Value('500 mg')), [8 * 60]);
      await (db.update(db.meds)..where((m) => m.id.equals(wrong))).write(
        MedsCompanion(deletedDay: Value(today), deletedAt: Value(DateTime.now())),
      );

      final shown = await load(PdfTemplate.psychiatry);
      final row = psychMedRows(shown).singleWhere((r) => r.cells.first == 'Lamotrigin');
      expect(row.cells[1], '25 mg');
      expect(row.note, 'abgesetzt am ${dayAndMonth(daysBefore(today, 20))}');
      final lines = historyMedLines(await load(PdfTemplate.history));
      expect(lines.where((l) => l.startsWith('Lamotrigin 25 mg: ')), hasLength(1));

      final later = psychMedRows(await load(PdfTemplate.psychiatry, days: 10));
      expect(later.map((r) => r.cells.first), isNot(contains('Lamotrigin')));
    });

    test('nicht beendeter PHQ-9 steht mit Frage 9 da, ohne Punkte', () async {
      final phq9 = (await testBoegen()).singleWhere((b) => b.id == 'phq9');
      Future<void> fill(int back, Map<String, int?> answers, {required bool complete, int? top}) {
        final at = DateTime.now().subtract(Duration(days: back));
        return db
            .into(db.questionnaireAnswers)
            .insert(
              QuestionnaireAnswersCompanion.insert(
                id: newId(),
                bogenId: 'phq9',
                version: phq9.version,
                day: daysBefore(today, back),
                at: at,
                answers: jsonEncode(answers),
                complete: complete,
                safetyMax: Value(top),
                updatedAt: at,
              ),
            );
      }

      await fill(3, {'1': 1, '9': 2}, complete: false, top: 2);
      await fill(2, {'9': 0}, complete: false, top: 2);
      await fill(1, {for (var i = 1; i < 9; i++) '$i': 1, '9': 0}, complete: true, top: 1);
      // der Bogen von heute gehört dazu, auch wenn die Tage gestern enden
      await fill(0, {for (var i = 1; i < 10; i++) '$i': 0}, complete: true);
      expect(psychBogenRows(await load(PdfTemplate.psychiatry, boegen: withBands), 'phq9'), [
        [dayAndMonth(daysBefore(today, 3)), '–', 'nicht beendet', '2'],
        [dayAndMonth(daysBefore(today, 2)), '–', 'nicht beendet', '0, zuerst 2'],
        [dayAndMonth(daysBefore(today, 1)), '8\u00a0von\u00a027', 'Platzhalterstufe A1', '0, zuerst 1'],
        [dayAndMonth(today), '0\u00a0von\u00a027', '', '0'],
      ]);

      // die ältesten beiden fallen weg, beim ersten davon war Frage 9 „zuerst“ über 0
      await fill(5, {'9': 0}, complete: false, top: 1);
      await fill(4, {'9': 0}, complete: false);
      final shown = await load(PdfTemplate.psychiatry, days: 5);
      expect(psychBogenRows(shown, 'phq9'), hasLength(4));
      expect(psychBogenMore(shown, 'phq9'), 'und 2 weitere, davon 1 mit Frage 9 über 0');
      expect(psychBogenMore(await load(PdfTemplate.psychiatry, days: 4), 'phq9'), 'und 1 weiterer');
      expect(psychBogenMore(await load(PdfTemplate.psychiatry, days: 3), 'phq9'), isNull);
      expect(pdfMoreFills(1, 1, 'Frage 9'), 'und 1 weiterer mit Frage 9 über 0');
    });

    test('Dosis-Änderung von heute steht da, ein früherer Zeitraum zeigt die Dosis von damals', () async {
      final med = (await db.liveMeds()).singleWhere((m) => m.name == 'Metoprolol');
      await db.saveMed(MedsCompanion(id: Value(med.id), dose: const Value('150 mg'), perIntake: const Value(2)), [
        8 * 60,
      ], doseFrom: today);
      final now = await load(PdfTemplate.psychiatry);
      expect(psychDoseRows(now).single, [
        dayAndMonth(today),
        'Metoprolol',
        '100\u00a0mg, 1\u00a0Stück auf 150\u00a0mg, 2\u00a0Stück',
      ]);
      expect(psychMedRows(now).first.cells.sublist(1, 3), ['150 mg, 2\u00a0Stück', '08:00']);

      final then = await load(PdfTemplate.psychiatry, days: 80, to: daysBefore(today, 50));
      expect(psychDoseRows(then), isEmpty);
      expect(psychMedRows(then).first.cells.sublist(1, 3), ['50 mg', '08:00, 20:00']);
    });

    test('frühere Dosis nur, wenn der Wechsel im Zeitraum liegt, mit Stückzahl', () async {
      final now = DateTime.now();
      Future<String> add(String dose, double pieces, int start, {int? stopped, String? after}) => db.saveMed(
        MedsCompanion(
          name: const Value('Lamotrigin'),
          dose: Value(dose),
          perIntake: Value(pieces),
          startDay: Value(daysBefore(today, start)),
          restartOf: Value(after),
          deletedDay: Value(stopped == null ? null : daysBefore(today, stopped)),
          deletedAt: Value(stopped == null ? null : now),
        ),
        [8 * 60],
      );
      final old = await add('25 mg', 2, 50, stopped: 20);
      final next = await add('50 mg', 1, 20, after: old);
      Future<MedRow> row(int days) async =>
          psychMedRows(await load(PdfTemplate.psychiatry, days: days))
              .singleWhere((r) => r.cells.first == 'Lamotrigin');

      final last = dayAndMonth(daysBefore(today, 21));
      expect((await row(30)).cells[1], '50 mg, 1\u00a0Stück');
      expect((await row(30)).note, '25 mg, 2\u00a0Stück bis $last');
      expect((await row(20)).note, isNotEmpty);
      expect((await row(19)).note, '');
      expect((await row(19)).cells[1], '50 mg');

      await db.saveMed(MedsCompanion(id: Value(next), dose: const Value('75 mg')), [
        8 * 60,
      ], doseFrom: daysBefore(today, 10));
      expect((await row(30)).cells[1], '75 mg, 1\u00a0Stück');
      expect(
        (await row(30)).note,
        '25 mg, 2\u00a0Stück bis $last, 50 mg, 1\u00a0Stück bis ${dayAndMonth(daysBefore(today, 11))}',
      );
    });

    test('drei Zeiten mit verschiedenen Stückzahlen: die Zahlen stehen unter der Zeile, nicht in der Spalte', () async {
      const slots = [8 * 60, 14 * 60, 20 * 60];
      final med = MedsCompanion(
        name: const Value('Lamotrigin'),
        dose: const Value('25 mg'),
        perIntake: const Value(1),
        startDay: Value(daysBefore(today, 50)),
      );
      final id = await db.saveMed(med, slots);
      await db.saveMed(
        med.copyWith(id: Value(id)),
        slots,
        pieces: [1, 0.5, 2],
        doseFrom: daysBefore(today, 10),
      );

      const now = '08:00\u00a01\u00a0Stück, 14:00\u00a0½\u00a0Stück, 20:00\u00a02\u00a0Stück';
      const then = '08:00\u00a01\u00a0Stück, 14:00\u00a01\u00a0Stück, 20:00\u00a01\u00a0Stück';
      final shown = await load(PdfTemplate.psychiatry);
      final row = psychMedRows(shown).singleWhere((r) => r.cells.first == 'Lamotrigin');
      expect(row.cells.sublist(1, 3), ['25 mg', '08:00, 14:00, 20:00']);
      expect(row.note, now);
      expect(psychDoseRows(shown).single.last, '$then auf $now');
      final last = dayAndMonth(daysBefore(today, 11));
      expect(
        historyMedLines(await load(PdfTemplate.history)),
        contains(startsWith('Lamotrigin 25 mg, $now (25 mg, 1\u00a0Stück bis $last)')),
      );
      expect(await pdf(PdfTemplate.psychiatry), startsWith('%PDF'));

      // ein Zeitraum davor kennt die neuen Zahlen nicht
      final before = await load(PdfTemplate.psychiatry, to: daysBefore(today, 12));
      expect(psychMedRows(before).singleWhere((r) => r.cells.first == 'Lamotrigin').note, isEmpty);
    });

    test('gleiche Stückzahl steht vorher und nachher', () async {
      final old = await db.saveMed(
        MedsCompanion(
          name: const Value('Lamotrigin'),
          dose: const Value('25 mg'),
          perIntake: const Value(2),
          startDay: Value(daysBefore(today, 50)),
          deletedDay: Value(daysBefore(today, 20)),
          deletedAt: Value(DateTime.now()),
        ),
        [8 * 60],
      );
      final next = await db.saveMed(
        MedsCompanion(
          name: const Value('Lamotrigin'),
          dose: const Value('50 mg'),
          perIntake: const Value(2),
          startDay: Value(daysBefore(today, 10)),
          restartOf: Value(old),
        ),
        [8 * 60],
      );
      await db.saveMed(MedsCompanion(id: Value(next), dose: const Value('75 mg')), [
        8 * 60,
      ], doseFrom: daysBefore(today, 5));

      final last = dayAndMonth(daysBefore(today, 21));
      final raised = dayAndMonth(daysBefore(today, 6));
      final older = '25 mg, 2\u00a0Stück bis $last, 50 mg, 2\u00a0Stück bis $raised';
      final shown = await load(PdfTemplate.psychiatry);
      final row = psychMedRows(shown).singleWhere((r) => r.cells.first == 'Lamotrigin');
      expect(row.cells[1], '75 mg, 2\u00a0Stück');
      expect(row.note, startsWith('$older, Pause '));
      expect(psychDoseRows(shown).single.last, '50\u00a0mg, 2\u00a0Stück auf 75\u00a0mg, 2\u00a0Stück');
      expect(
        historyMedLines(await load(PdfTemplate.history)),
        contains(startsWith('Lamotrigin 75 mg, 2\u00a0Stück ($older), Pause ')),
      );
    });

    test('griechisches μ wird das Mikrozeichen, das Figtree kennt', () async {
      final med = (await db.liveMeds()).singleWhere((m) => m.name == 'Metoprolol');
      await db.saveMed(MedsCompanion(id: Value(med.id), dose: const Value('100 \u03bcg')), [8 * 60], doseFrom: today);
      final psych = await load(PdfTemplate.psychiatry);
      expect(psychMedRows(psych).first.cells[1], '100 \u00b5g');
      expect(psychDoseRows(psych).single.last, '100\u00a0mg auf 100\u00a0\u00b5g');
      expect(historyMedLines(await load(PdfTemplate.history)).first, startsWith('Metoprolol 100 \u00b5g (100 mg bis '));
    });

    test('über ein Jahr stehen alle Tage mit Jahr da', () async {
      await db.setGoal(1, daysBefore(today, 400));
      final shown = await load(PdfTemplate.psychiatry, days: 400);
      final year = matches(r' \d{4}$');
      expect(psychHeadLines(shown, '2026-12-09')[1], year);
      for (final rows in [
        psychDoseRows(shown),
        psychEffectRows(shown),
        psychSleepRows(shown),
        psychBogenRows(shown, 'phq9'),
      ]) {
        expect(rows.map((r) => r.first), everyElement(year));
      }
      expect(psychMedRows(shown)[1].note, matches(r'^Pause .* \d{4} bis .* \d{4}$'));
      expect(historyMoodRows(await load(PdfTemplate.history, days: 400)).first.first, year);
    });

    test('abgesetzt: Tag statt Pause, ohne Einnahmen nur Name und Dosis', () async {
      Future<void> add(String name, int start, int stopped) async {
        final id = await db.saveMed(
          MedsCompanion(
            name: Value(name),
            dose: const Value('10 mg'),
            perIntake: const Value(1),
            startDay: Value(daysBefore(today, start)),
          ),
          [8 * 60],
        );
        await (db.update(db.meds)..where((m) => m.id.equals(id))).write(
          MedsCompanion(deletedDay: Value(daysBefore(today, stopped)), deletedAt: Value(DateTime.now())),
        );
      }

      await add('Ibuprofen', 60, 5);
      // am ersten Tag des Zeitraums schon abgesetzt, also nie fällig
      await add('Ramipril', 60, 30);
      final rows = {for (final r in psychMedRows(await load(PdfTemplate.psychiatry))) r.cells.first: r};
      expect(rows['Ibuprofen']!.cells, ['Ibuprofen', '10 mg', '08:00', '0 von 25 (0 %)']);
      expect(rows['Ibuprofen']!.note, 'abgesetzt am ${dayAndMonth(daysBefore(today, 5))}');
      expect(rows['Ramipril']!.cells, ['Ramipril', '10 mg', '', '']);
      expect(rows['Ramipril']!.note, 'abgesetzt am ${dayAndMonth(daysBefore(today, 30))}');

      // der Zeitraum endet in der Pause
      final paused = await load(PdfTemplate.psychiatry, days: 60, to: daysBefore(today, 20));
      final captopril = psychMedRows(paused).singleWhere((r) => r.cells.first == 'Captopril');
      expect(captopril.note, 'abgesetzt am ${dayAndMonth(daysBefore(today, 30))}');
    });

    test('mit allen Höchstmengen genau eine Seite', () async {
      final full = AppDb(NativeDatabase.memory());
      addTearDown(full.close);
      await fillSample(full, today: today, days: 365, boegen: testBoegen);
      String long(String text, [int length = 40]) => text.padRight(length, ' wmo').substring(0, length);
      final first = daysBefore(today, 300);
      // montags hat die laufende Woche nur diese eine Nacht, und die fehlt in den Testdaten manchmal
      final night = daysBefore(today, 1);
      await (full.delete(full.sleep)..where((n) => n.day.equals(night))).go();
      await full
          .into(full.sleep)
          .insert(SleepCompanion.insert(id: newId(), day: night, minutes: 420, updatedAt: DateTime.now()));

      await full.update(full.moods).write(const MoodsCompanion(elevated: Value(true)));
      final metoprolol = (await full.liveMeds()).singleWhere((m) => m.name == 'Metoprolol');
      final ids = <String>[];
      for (var i = 1; i <= 6; i++) {
        MedsCompanion med(String start, String dose) => MedsCompanion(
          name: Value(long('Medikament $i retard')),
          dose: Value(long(dose, 20)),
          perIntake: const Value(1.5),
          startDay: Value(start),
        );
        const times = [8 * 60, 14 * 60, 20 * 60];
        // zweimal abgesetzt und wieder aufgenommen, das gibt die längste Zeile
        String? last;
        for (final (start, end, dose) in [
          (first, daysBefore(today, 200), '25 mg'),
          (daysBefore(today, 150), daysBefore(today, 100), '50 mg'),
          (daysBefore(today, 50), null, '75 mg'),
        ]) {
          last = await full.saveMed(med(start, dose).copyWith(restartOf: Value(last)), times);
          if (end != null) {
            await (full.update(full.meds)..where((m) => m.id.equals(last!))).write(
              MedsCompanion(deletedDay: Value(end), deletedAt: Value(DateTime.now())),
            );
          }
        }
        ids.add(last!);
        await full
            .into(full.intakes)
            .insert(
              IntakesCompanion.insert(
                id: newId(),
                medId: last,
                localDay: daysBefore(today, 2),
                slotMin: 8 * 60,
                amount: 1.5,
                takenAt: DateTime.now(),
                updatedAt: DateTime.now(),
              ),
            );
      }
      await (full.update(full.meds)..where((m) => m.id.equals(metoprolol.id))).write(
        MedsCompanion(deletedDay: Value(daysBefore(today, 1)), deletedAt: Value(DateTime.now())),
      );
      for (final (i, id) in ids.take(5).indexed) {
        await full.saveMed(
          MedsCompanion(id: Value(id), dose: Value(long('100 mg', 20)), perIntake: const Value(2.5)),
          [8 * 60, 14 * 60, 20 * 60],
          pieces: i == 0 ? [1, 2.5, 2] : null,
          doseFrom: daysBefore(today, 20 - i),
        );
        for (var n = 0; n < 4; n++) {
          await full.addSideEffect(
            medId: id,
            day: daysBefore(today, 10 - n),
            what: long('Nebenwirkung', 60),
            strength: 2,
          );
        }
      }
      for (final n in await full.openNotes()) {
        await full.deleteNote(n.id);
      }
      for (var i = 0; i < 20; i++) {
        await full.addNote('Punkt $i: ${'wie lange noch und was, wenn es nicht hilft? ' * 10}');
      }
      final depression = (await full.liveDiagnoses()).single;
      for (var i = 0; i < 4; i++) {
        await full.saveDiagnose(
          DiagnosesCompanion(
            id: i == 0 ? Value(depression.id) : const Value.absent(),
            label: Value(long('Diagnose $i')),
            suspected: const Value(true),
            icd: const Value('J30.1 und J45.0'),
          ),
        );
      }
      // die breitesten Zeilen im PHQ-9
      await full
          .update(full.questionnaireAnswers)
          .write(const QuestionnaireAnswersCompanion(safetyMax: Value(3), complete: Value(true)));

      final shown = await loadPdfData(
        full,
        PdfTemplate.psychiatry,
        daysBefore(today, 364),
        daysBefore(today, 1),
        today: today,
        diagnoses: true,
        boegen: withBands,
      );
      final page = shown.therapy.psych;
      expect((page.meds.length, page.medsMore), (6, 2));
      expect(psychMedRows(shown).where((r) => r.note.isNotEmpty), hasLength(6));
      expect(psychMedRows(shown).last.note, contains(' und eine frühere Dosis, Pause '));
      expect((page.dose.length, page.doseMore), (4, 2));
      expect((page.effects.length, page.effectsMore), (8, 15));
      expect(psychEffectRows(shown).first[2], hasLength(40));
      expect(psychSleepRows(shown), hasLength(4));
      expect(
        [
          for (final id in ['phq9', 'gad7']) psychBogenRows(shown, id).length,
        ],
        [4, 4],
      );
      expect(shown.diagnoses, hasLength(4));
      expect(psychBogenMore(shown, 'phq9'), matches(r'^und (\d+) weitere, davon \1 mit Frage 9 über 0$'));
      expect(psychBogenMore(shown, 'gad7'), matches(r'^und \d+ weitere$'));

      final bold = pw.Font.ttf(await rootBundle.load('assets/fonts/Figtree-Bold.ttf'));
      final theme = pw.ThemeData.withFont(
        base: pw.Font.ttf(await rootBundle.load('assets/fonts/Figtree-Regular.ttf')),
        bold: bold,
      );
      List<pw.Widget> parts(PsychCut cut) => psychParts(shown, bold, '2026-09-28', cut: cut);
      expect(psychPages(parts(psychCuts.first), theme), greaterThan(1));
      final cut = psychCutFor(shown, theme, bold, '2026-09-28');
      expect(psychPages(parts(cut), theme), 1);
      expect(psychNotes(shown, cut).lines, hasLength(greaterThanOrEqualTo(4)));
      expect(
        psychNotes(shown, cut).more,
        'und ${20 - psychNotes(shown, cut).lines.length} ältere Punkte · bei „…“ ist der Text gekürzt',
      );
      expect(psychBogenMore(shown, 'phq9', keep: 2), matches(r'^und (\d+) weitere, davon \1 mit Frage 9 über 0$'));

      final bytes = await buildPdf(shown, made: made);
      if (Platform.environment['PDFS'] case final folder?) {
        File('$folder/voll.pdf').writeAsBytesSync(bytes);
        File('$folder/normal.pdf')
            .writeAsBytesSync(await buildPdf(await load(PdfTemplate.psychiatry, days: 89), made: made));
      }
      final text = latin1.decode(bytes);
      expect(RegExp(r'/Type ?/Page\b').allMatches(text), hasLength(1));
      for (final h in [notesHeading, 'Nebenwirkungen', 'PHQ-9', 'GAD-7', pdfMoodHeading, 'Schlaf, letzte 4 Wochen']) {
        expect(text.contains('($h)'), isTrue, reason: h);
      }
    });

    test('die Stufen kürzen nur, und „Ansprechen“ erst, wenn sonst nichts mehr geht', () {
      for (final (i, cut) in psychCuts.indexed.skip(1)) {
        final before = psychCuts[i - 1];
        for (final (now, then) in [
          (cut.moods, before.moods),
          (cut.effects, before.effects),
          (cut.fills, before.fills),
          (cut.doses, before.doses),
          (cut.notes, before.notes),
          (cut.chars, before.chars),
        ]) {
          expect(now, lessThanOrEqualTo(then));
        }
        if (cut.notes < psychCuts.first.notes) expect((cut.fills, cut.doses, cut.moods), (2, 2, 4));
        expect(cut.notes, greaterThan(0));
      }
    });
  });

  group('Für die Psychotherapie', () {
    const headings = [
      'Stimmung und Antrieb',
      ratingsHeading,
      situationsHeading,
      homeworkHeading,
      pdfTopicsHeading,
      pdfSessionsHeading,
      diaryHeading,
    ];

    // Lesezeichen mit Umlaut stehen als UTF-16 in der Datei
    bool marked(String text, String heading) =>
        text.contains('($heading)') ||
        text.contains(
          latin1.decode([
            254,
            255,
            for (final unit in heading.codeUnits) ...[unit >> 8, unit & 255],
          ]),
        );

    test('sechs Wochen mit Diagnose, alles aus dem Zeitraum und nichts davor', () async {
      final shown = await load(PdfTemplate.therapy, days: 42, diagnoses: true);
      final from = daysBefore(today, 42);
      expect(therapyHeadLines(shown, '2026-12-09').last, 'Diagnosen: Depression');
      expect(therapyHeadLines(await load(PdfTemplate.therapy), '2026-12-09').join(), isNot(contains('Diagnosen')));

      expect(historyMoodRows(shown), isNotEmpty);
      final [homework] = therapyHomeworkLines(shown);
      expect(homework.first, matches(r'^Gedankenprotokoll: \d+-mal erledigt\.$'));
      expect(shown.homeworkNotes.keys.every((k) => k.$2.compareTo(from) >= 0), isTrue);
      // vor 74 und 55 Tagen fehlen
      expect(therapySituationLines(shown), hasLength(4));
      expect(therapySituationLines(shown).first.first, endsWith(': Regen beim Ausflug'));
      // Lesen hat zu wenige für einen Schnitt
      expect(therapyRatingRows(shown).map((r) => r.first).toSet(), {'Spazieren', 'Musik hören'});
      final past = therapySessionRows(shown).length;
      expect(past, inInclusiveRange(5, 7));
      expect(therapyTakeawayLines(shown), hasLength(past));
      for (final id in ['phq9', 'gad7']) {
        expect(shown.boegen.containsKey(id), isFalse);
      }

      final text = latin1.decode(await buildPdf(shown, made: made));
      for (final h in headings) {
        expect(marked(text, h), isTrue, reason: h);
      }
    });

    test('Bögen außer PHQ-9 und GAD-7 mit Datum und Punkten, nur gewählte', () async {
      final shown = await load(PdfTemplate.therapy, days: 42);
      expect(shown.boegen.keys, ['who5']);
      expect(therapyBogenRows(shown, 'who5'), hasLength(3));
      expect(therapyBogenRows(shown, 'who5').first.last, matches(r'^\d+\u00a0von\u00a0100$'));
      await db.savePrefs(const SettingsCompanion(questionnaires: Value('["phq9"]')));
      expect((await load(PdfTemplate.therapy, days: 42)).boegen, isEmpty);
    });

    test('Bereiche aus oder ohne Daten: Abschnitte fehlen, am Ende steht nur ein Satz', () async {
      await db.savePrefs(const SettingsCompanion(situationsOn: Value(false), sessionOn: Value(false)));
      var text = latin1.decode(await buildPdf(await load(PdfTemplate.therapy), made: made));
      for (final h in [situationsHeading, pdfSessionsHeading]) {
        expect(marked(text, h), isFalse, reason: h);
      }
      // die offenen Notizen zum Ansprechen bleiben
      expect(marked(text, pdfTopicsHeading), isTrue);

      await db.savePrefs(
        const SettingsCompanion(
          moodOn: Value(false),
          apptsOn: Value(false),
          homeworkOn: Value(false),
          ratingsOn: Value(false),
          dbtOn: Value(false),
          questionnairesOn: Value(false),
        ),
      );
      final shown = await load(PdfTemplate.therapy);
      text = latin1.decode(await buildPdf(shown, made: made));
      for (final h in headings) {
        expect(marked(text, h), isFalse, reason: h);
      }
      final texts = therapyParts(shown, pw.Font.helveticaBold(), '2026-12-09').whereType<pw.Text>();
      expect((texts.last.text as pw.TextSpan).text, pdfNothing);
    });

    test('was heute eingetragen ist, steht drin, die Stimmung endet gestern', () async {
      await db.addSituation(at: DateTime.now(), situation: 'Eben erst');
      final shown = await load(PdfTemplate.therapy);
      expect(therapySituationLines(shown).last.single, endsWith(': Eben erst'));
      expect(
        therapyHeadLines(shown, '2026-12-09')[1],
        'Einträge bis einschließlich ${dayAndMonth(today)}, '
        'Stimmung und Antrieb nur bis ${dayAndMonth(daysBefore(today, 1))}',
      );
      final then = await load(PdfTemplate.therapy, days: 60, to: daysBefore(today, 30));
      expect(therapySituationLines(then), hasLength(2));
    });

    test('Texte länger als eine Seite und ein ganzes Jahr brechen nichts', () async {
      final long = 'Ein langer Gedanke über den Tag. ' * 400;
      await db.addSituation(at: DateTime.now(), situation: long, thought: long);
      await db.addNote(long);
      for (var back = 1; back < 60; back++) {
        await db.addSituation(
          at: DateTime.now().subtract(Duration(days: back)),
          situation: 'Nummer $back',
        );
      }
      final bytes = await buildPdf(await load(PdfTemplate.therapy, days: 89), made: made);
      final pages = RegExp(r'/Type ?/Page\b').allMatches(latin1.decode(bytes));
      expect(pages.length, greaterThan(5));
    });
  });

  test('Emojis kommen in keine Vorlage, sonst stünden dort Kästchen', () async {
    final med = (await db.liveMeds()).first;
    await db.addSideEffect(medId: med.id, day: today, what: 'Schwindel 😵‍💫 morgens', strength: 2);
    await db.addNote('Schlaf 😴\nund Dosis');
    await db.addSituation(at: DateTime.now(), situation: '😡 Streit', feeling: '😡', thought: 'Wut\u202f🔥 bleibt');
    final talk = await load(PdfTemplate.therapy);
    expect(historyNoteLines(talk), contains('Schlaf \nund Dosis'));
    final [head, ...lines] = therapySituationLines(talk).last;
    expect(head, endsWith(': Streit'));
    expect(lines, ['Gefühl: –', 'Gedanke: Wut bleibt']);
    for (final rows in [
      psychEffectRows(await load(PdfTemplate.psychiatry)),
      historyEffectRows(await load(PdfTemplate.history)),
    ]) {
      expect(rows.map((r) => r[2]), contains('Schwindel morgens'));
    }

    // Überschriften und erste Zeilen sind fett
    Future<Iterable<int>> glyphs(String cut) async =>
        TtfParser(await rootBundle.load('assets/fonts/Figtree-$cut.ttf')).charToGlyphIndexMap.keys;
    expect(await glyphs('Bold'), unorderedEquals(await glyphs('Regular')));
  });

  test('Nebenwirkungen reichen bis heute, wenn die Tage gestern enden', () async {
    final yesterday = daysBefore(today, 1);
    expect(effectsUntil(yesterday, today), today);
    expect(effectsUntil(daysBefore(today, 5), today), daysBefore(today, 5));
    final med = (await db.select(db.meds).get()).first;
    await db.addSideEffect(medId: med.id, day: today, what: 'Schwindel', strength: 1);
    final from = daysBefore(today, 30);
    final shown = await db.sideEffectsBetween(from, effectsUntil(yesterday, today));
    expect(shown.map((e) => e.what), contains('Schwindel'));
    expect(pdfEffectsUntil(dayAndMonth('2026-12-09')), 'bis einschließlich 9.\u00a0Dezember');
  });

  test('Texte: Teile mit 0 fehlen, Prozent nur im PDF', () {
    expect(
      pdfDays(const StatusCounts(reached: 18, rescued: 2, rest: 2, pause: 1, free: 1, missed: 4)),
      'In 28 Tagen: Ziel erreicht an 18 Tagen, gerettet an 2 Tagen, Ruhetag oder Pause an 3 Tagen, '
      'nichts fällig an 1 Tag, Ziel nicht erreicht an 4 Tagen.',
    );
    expect(
      pdfDays(const StatusCounts(reached: 1, rescued: 0, rest: 0, pause: 0, free: 0, missed: 0)),
      'In 1 Tag: Ziel erreicht an 1 Tag.',
    );
    expect(pdfAdherence('Metoprolol 50 mg', 26, 28), 'Metoprolol 50 mg: 26 von 28 Einnahmen (93 %)');
  });
}
