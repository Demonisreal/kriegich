import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/late.dart';
import 'package:schritt/data/med_plan.dart';
import 'package:schritt/debug/sample_data.dart';
import 'package:schritt/features/history/charts.dart';
import 'package:schritt/features/history/history.dart';
import 'package:schritt/features/history/history_screen.dart';
import 'package:schritt/features/history/labels.dart';
import 'package:schritt/features/meds/as_needed.dart' show noClock;
import 'package:schritt/features/shell/section_card.dart';
import 'package:schritt/features/tasks/editor_screen.dart';
import 'package:schritt/features/today/today.dart' show dayAndMonth, daysBefore;
import 'package:schritt/src/rust/api/motivation.dart' show DayStatus;
import 'package:schritt/src/rust/api/stats.dart';
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/api/therapy.dart';
import 'package:schritt/src/rust/api/watch.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

// widgetWithText fände die Karte „Stimmung“ über die Legende ein zweites Mal
Finder card(String heading) => find.byWidgetPredicate((w) => w is SectionCard && w.heading == heading);

// oben im Bild läge das Ziel unter der durchsichtigen Leiste
Future<void> toMiddle(WidgetTester tester, Finder finder) =>
    Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);

void main() {
  late AppDb db;
  late String today;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async {
    db = await bareDb();
    today = await db.today();
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  // Rust rechnet im Thread-Pool, eine feste Wartezeit reicht in der Vollsuite nicht immer
  Future<void> until(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 50 && finder.evaluate().isEmpty; i++) {
      await settle(tester);
    }
    expect(finder, findsWidgets);
  }

  Future<void> show(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: HistoryScreen(db: db),
      ),
    );
    await until(tester, find.byWidgetPredicate((w) => w is ChoiceChip || (w is Text && w.data == emptyHistory)));
  }

  Future<void> fill(WidgetTester tester) => tester.runAsync(() => fillSample(db, today: today));

  test('Zeitraum: heute − 7, − 30, − 90, alles ab dem ersten Tag', () {
    expect(fromFor(HistoryRange.week, '2026-12-09', '2026-01-01'), '2026-12-02');
    expect(fromFor(HistoryRange.month, '2026-12-09', '2026-01-01'), '2026-11-09');
    expect(fromFor(HistoryRange.quarter, '2026-12-09', '2026-01-01'), '2026-09-10');
    expect(fromFor(HistoryRange.all, '2026-12-09', '2026-01-01'), '2026-01-01');
  });

  test('ohne ersten Tag kein Verlauf', () async {
    expect(await loadHistory(db, today, HistoryRange.month), isNull);
  });

  testWidgets('leere DB: nur Abend-Check und der leere Zustand', (tester) async {
    await show(tester);
    expect(find.text(emptyHistory), findsOneWidget);
    expect(find.text('30 Tage'), findsNothing);
    expect(find.text(moodHeading), findsNothing);
    expect(find.text('Gestern nachtragen'), findsNothing);
  });

  testWidgets('„Gestern nachtragen“ erst, wenn gestern schon ein Tag mit der App war', (tester) async {
    await tester.runAsync(() => db.setGoal(1, today));
    await show(tester);
    expect(find.text('Heute eintragen'), findsOneWidget);
    expect(find.text('Gestern nachtragen'), findsNothing);

    await tester.runAsync(() => db.setGoal(1, daysBefore(today, 1)));
    await tester.pumpWidget(const SizedBox());
    await show(tester);
    expect(find.text('Gestern nachtragen'), findsOneWidget);

    // der Abend-Check allein nimmt den Knopf nicht weg, solange eine Aufgabe offen ist
    await tester.runAsync(() async {
      await db.saveTask(
        TasksCompanion(
          title: const Value('Spülen'),
          area: const Value(Area.koerper),
          repeatKind: const Value(RepeatKind.daily),
          startDay: Value(daysBefore(today, 1)),
        ),
        const [],
      );
      await db.savePrefs(const SettingsCompanion(moodOn: Value(false), sleepOn: Value(false)));
    });
    await tester.pumpWidget(const SizedBox());
    await show(tester);
    expect(find.text('Gestern nachtragen'), findsOneWidget);
    await tester.runAsync(() async => db.completeYesterday((await db.allTasks()).single.id, daysBefore(today, 1)));
    await tester.pumpWidget(const SizedBox());
    await show(tester);
    expect(find.text('Gestern nachtragen'), findsNothing);
  });

  testWidgets('Termine aus: „PDF teilen“ steht unten, nur „seit dem letzten Termin“ fehlt', (tester) async {
    await fill(tester);
    await show(tester);
    expect(find.text('PDF teilen'), findsOneWidget);
    await tester.tap(find.text('PDF teilen'));
    await settle(tester);
    expect(find.text('seit dem letzten Termin'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Verlauf')).selected, isTrue);
    Navigator.pop(tester.element(find.text('Zeitraum')));
    await settle(tester);

    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(apptsOn: Value(false))));
    await tester.pumpWidget(const SizedBox());
    await show(tester);
    expect(card(apptsHeading), findsNothing);
    await tester.scrollUntilVisible(find.text('PDF teilen'), 300);
    await toMiddle(tester, find.text('PDF teilen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('PDF teilen'));
    await settle(tester);
    expect(find.text('letzte 3 Monate'), findsOneWidget);
    expect(find.text('seit dem letzten Termin'), findsNothing);
    expect(find.text('Vorlage'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'Für den Psychiater'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'letzter Monat')).selected, isTrue);

    // im Test fehlt path_provider, das Teilen scheitert also wie auf einem Gerät ohne Speicher
    await tester.tap(find.text('Teilen'));
    await until(tester, find.text(pdfFailed));
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Teilen')).onPressed, isNotNull);
  });

  testWidgets('mit Testdaten stehen alle Abschnitte da', (tester) async {
    await fill(tester);
    await show(tester);
    expect(find.text(emptyHistory), findsNothing);
    // die Liste baut nur, was im Bild ist, darum jeden Satz gleich bei seiner Überschrift prüfen
    Future<void> at(String heading, [Finder? line]) async {
      await tester.scrollUntilVisible(card(heading), 100);
      if (line != null) {
        await tester.scrollUntilVisible(line, 100);
        expect(line, findsOneWidget);
      }
    }

    await at(weekHeading, find.text(lastWeekName));
    await at(moodHeading);
    await at(doneHeading);
    await at(hintsHeading, find.textContaining('10 Minuten rausgehen war deine Stimmung'));
    await at(hintsHeading, find.text(timeOfDayText(DayPart.afternoon)));
    await at(waitsHeading, find.textContaining('Pflanzen gießen · '));
    await at(medsHeading, find.textContaining('Metoprolol 100 mg: '));
    await at(sleepHeading);
    await at(lookBackHeading, find.textContaining(RegExp(r'^30 Tage geschafft am ')));
  });

  testWidgets('Bereiche aus: Stimmung, Zusammenhang, Schlaf und Medikamente fehlen', (tester) async {
    await fill(tester);
    await tester.runAsync(() async {
      await db.savePrefs(
        const SettingsCompanion(
          moodOn: Value(false),
          sleepOn: Value(false),
          consumptionOn: Value(false),
          symptomsOn: Value(false),
          bodyOn: Value(false),
        ),
      );
      await db.setMedsOn(false, today);
    });
    await show(tester);
    await tester.scrollUntilVisible(card(doneHeading), 200);
    expect(card(moodHeading), findsNothing);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -4000));
    await tester.pumpAndSettle();
    expect(card(waitsHeading), findsOneWidget);
    expect(card(medsHeading), findsNothing);
    expect(card(sleepHeading), findsNothing);
    await tester.scrollUntilVisible(find.text(timeOfDayText(DayPart.afternoon)), -200);
    expect(find.textContaining('war deine Stimmung'), findsNothing);
  });

  testWidgets('Wochenrückblick aus: „Diese Woche“ und „Letzte Woche“ fehlen, das Raster bleibt', (tester) async {
    await fill(tester);
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(weekReviewOn: Value(false))));
    await show(tester);
    // der Abschnitt stünde oben im Bild, direkt unter dem Abend-Check
    expect(card(weekHeading), findsNothing);
    expect(find.text(lastWeekName), findsNothing);
    expect(find.text('Ansehen'), findsNothing);
    await tester.scrollUntilVisible(card(lookBackHeading), 200);
    expect(find.text(lastWeekName), findsNothing);
  });

  testWidgets('ab 31 Tagen zeigt die Kurve Wochenmittel, darunter Tage; Schlaf als Wochenbalken', (tester) async {
    await fill(tester);
    await show(tester);
    await tester.scrollUntilVisible(find.byType(MoodChart), 200);
    var chart = tester.widget<MoodChart>(find.byType(MoodChart));
    expect(chart.mood, hasLength(31));

    await tester.scrollUntilVisible(find.text('90 Tage'), -200);
    await tester.tap(find.text('90 Tage'));
    await settle(tester);
    await tester.scrollUntilVisible(find.byType(MoodChart), 200);
    await until(tester, find.byWidgetPredicate((w) => w is MoodChart && w.mood.length < 31));
    chart = tester.widget<MoodChart>(find.byType(MoodChart));
    // fillSample füllt 90 Tage, das sind 13 oder 14 ISO-Wochen, je nach Wochentag
    expect(chart.mood.length, inInclusiveRange(13, 14));
    expect(chart.mood.whereType<double>(), isNotEmpty);
    expect(chart.mood.every((m) => m == null || (m >= 1 && m <= 5)), isTrue);

    final week = find.textContaining(RegExp(r'^Im Schnitt (diese|letzte) Woche: \d+\u00a0h'));
    await tester.scrollUntilVisible(week, 100);
    final sleep = tester.widget<Bars>(
      find.descendant(
        of: find.ancestor(of: week, matching: find.byType(Column)).first,
        matching: find.byType(Bars),
      ),
    );
    // Schlaf endet gestern: 90 Tage, montags genau 13 Wochen
    expect(sleep.values.length, inInclusiveRange(13, 14));
    // der Generator trägt nur jeden zweiten Tag Schlaf ein, jede Woche hat also einen Wert
    expect(sleep.values.whereType<int>(), isNotEmpty);
    expect(find.textContaining(RegExp(r'^Im Schnitt (diese|letzte) Woche: \d+\u00a0h')), findsOneWidget);
  });

  testWidgets('7 Tage: ein Balken je Tag, Satz über 7 Tage', (tester) async {
    await fill(tester);
    await show(tester);
    await toMiddle(tester, find.text('7 Tage'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('7 Tage'));
    await settle(tester);
    await tester.scrollUntilVisible(card(doneHeading), 200);
    await until(tester, find.textContaining(RegExp(r'^In 7 Tagen \d+ Aufgaben erledigt\.$')));
    expect(find.textContaining('In 30 Tagen'), findsNothing);
  });

  testWidgets('ohne Wochensatz liest TalkBack am Diagramm, wann der letzte Eintrag war', (tester) async {
    final semantics = tester.ensureSemantics();
    final old = daysBefore(today, 20);
    await tester.runAsync(() async {
      await db.setGoal(1, daysBefore(today, 29));
      await db.saveDayLog(old, const DayLogDraft(mood: 3, drive: 2, sleepMin: 420));
    });
    await show(tester);
    expect(find.textContaining('Im Schnitt'), findsNothing);
    final monday = daysBefore(old, DateTime.parse(old).weekday - 1);
    await tester.scrollUntilVisible(card(moodHeading), 200);
    expect(
      find.descendant(of: card(moodHeading), matching: find.bySemanticsLabel(lastEntryLabel(monday))),
      findsOneWidget,
    );
    await tester.scrollUntilVisible(card(sleepHeading), 200);
    expect(
      find.descendant(of: card(sleepHeading), matching: find.bySemanticsLabel(lastEntryLabel(monday))),
      findsOneWidget,
    );
    semantics.dispose();
  });

  // Stimmung 3 und 6 h 40 Schlaf vor der Änderung vor 3 Tagen, danach nur zwei Abende
  Future<(String, String)> doseBefore3Days({String? otherDay}) async {
    final start = daysBefore(today, 60);
    await db.setGoal(1, start);
    await db.setMedsOn(true, start);
    Future<String> med(String name, String dose, String next, String day) async {
      final id = await db.saveMed(
        MedsCompanion(name: Value(name), dose: Value(dose), perIntake: const Value(1), startDay: Value(start)),
        [8 * 60],
      );
      await db.saveMed(MedsCompanion(id: Value(id), dose: Value(next)), [8 * 60], doseFrom: day);
      return id;
    }

    final changed = daysBefore(today, 3);
    for (var back = 17; back > 1; back--) {
      await db.saveDayLog(daysBefore(today, back), const DayLogDraft(mood: 3, sleepMin: 400));
    }
    final id = await med('Metoprolol', '50 mg', '100 mg', changed);
    await db.addSideEffect(medId: id, day: daysBefore(today, 5), what: 'Übelkeit', strength: 1);
    if (otherDay != null) await med('Ibuprofen', '15 mg', '30 mg', otherDay);
    return (id, changed);
  }

  Finder doseRow(String day) => find.text('Metoprolol: 50\u00a0mg auf 100\u00a0mg am ${dayAndMonth(day)}');

  Future<void> bring(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(finder, 200, scrollable: find.byType(Scrollable).first);
    await toMiddle(tester, finder);
    await tester.pumpAndSettle();
  }

  testWidgets('Dosis-Änderung: Sätze vorher und nachher, Linie in der Kurve', (tester) async {
    final other = daysBefore(today, 40);
    final (_, changed) = (await tester.runAsync(() => doseBefore3Days(otherDay: other)))!;
    await show(tester);
    await bring(tester, find.byType(MoodChart));
    expect(tester.widget<MoodChart>(find.byType(MoodChart)).marks, [27]);
    expect(find.text(doseMarkName), findsOneWidget);

    await bring(tester, doseRow(changed));
    expect(
      find.text(
        'Vor der Änderung: Stimmung im Schnitt ‚geht so‘, Schlaf 6\u00a0h\u00a040, 1 Nebenwirkung.\n'
        'Danach: zu wenige Einträge.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Ibuprofen: '), findsNothing);

    // über 90 Tage kommt die ältere dazu, die Linien stehen dann in ihren Wochen
    await tester.scrollUntilVisible(find.text('90 Tage'), -200, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('90 Tage'));
    await settle(tester);
    final weekly = find.byWidgetPredicate((w) => w is MoodChart && w.marks.length == 2);
    await until(tester, weekly);
    final chart = tester.widget<MoodChart>(weekly);
    int week(String day) => DateTime.parse('${day}T00:00:00Z').difference(DateTime.utc(2024)).inDays ~/ 7;
    final last = chart.mood.length - 1;
    expect(chart.marks, [last - week(today) + week(other), last - week(today) + week(changed)]);
  });

  testWidgets('überlappende Änderungen nennen sich gegenseitig', (tester) async {
    final other = daysBefore(today, 8);
    final (_, changed) = (await tester.runAsync(() => doseBefore3Days(otherDay: other)))!;
    await show(tester);
    await bring(tester, doseRow(changed));
    expect(
      find.textContaining('In diesem Zeitraum auch: Ibuprofen 15\u00a0mg auf 30\u00a0mg am ${dayAndMonth(other)}.'),
      findsOneWidget,
    );
    expect(
      find.textContaining('In diesem Zeitraum auch: Metoprolol 50\u00a0mg auf 100\u00a0mg am ${dayAndMonth(changed)}.'),
      findsOneWidget,
    );
  });

  for (final both in [true, false]) {
    testWidgets(
      'TalkBack: Überschrift, Zeilen und ${both ? 'zwei Dosis-Änderungen' : 'eine Dosis-Änderung'} für sich',
      (tester) async {
        final semantics = tester.ensureSemantics();
        // so hoch, dass der ganze Abschnitt im Bild steht
        tester.view.physicalSize = const Size(1080, 6000);
        tester.view.devicePixelRatio = 2.75;
        addTearDown(tester.view.reset);
        final other = daysBefore(today, 8);
        final (_, changed) = (await tester.runAsync(() => doseBefore3Days(otherDay: both ? other : null)))!;
        await show(tester);
        await until(tester, doseRow(changed));

        final nodes = <SemanticsNode>[];
        bool collect(SemanticsNode node) {
          nodes.add(node);
          node.visitChildren(collect);
          return true;
        }

        collect(tester.getSemantics(find.byType(Scaffold).first));
        final buttons = [
          for (final n in nodes)
            if (n.label.contains('Vor der Änderung')) n,
        ];
        expect([for (final b in buttons) b.label.split(':').first], [if (both) 'Ibuprofen', 'Metoprolol']);
        for (final b in buttons) {
          expect(b.getSemanticsData().flagsCollection.isButton, isTrue);
          expect(b.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
          expect(b.label, isNot(contains('abgehakt')));
        }
        final heading = nodes.singleWhere((n) => n.label == medsHeading);
        expect(heading.getSemanticsData().flagsCollection.isHeader, isTrue);
        expect(heading.rect.height, lessThan(buttons.first.rect.height));
        expect(
          nodes.where((n) => RegExp(r'^\S+ \d+ mg: \d+ von \d+ Einnahmen abgehakt$').hasMatch(n.label)),
          hasLength(both ? 2 : 1),
        );
        semantics.dispose();
      },
    );
  }

  testWidgets('Tipp auf die Dosis-Änderung: Tag ändern, Löschen und Rückgängig', (tester) async {
    final (med, changed) = (await tester.runAsync(doseBefore3Days))!;
    await show(tester);
    await bring(tester, doseRow(changed));
    await tester.tap(doseRow(changed));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tag ändern'));
    await settle(tester);
    final picker = tester.widget<DatePickerDialog>(find.byType(DatePickerDialog));
    expect(picker.initialDate, DateTime.parse(changed));
    expect(picker.firstDate, DateTime.parse(daysBefore(today, 59)));
    final moved = daysBefore(today, 6);
    Navigator.pop(tester.element(find.byType(DatePickerDialog)), DateTime.parse(moved));
    await until(tester, doseRow(moved));
    expect(doseRow(changed), findsNothing);

    await bring(tester, doseRow(moved));
    await tester.tap(doseRow(moved));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Löschen'));
    await until(tester, find.text('Rückgängig'));
    expect(doseRow(moved), findsNothing);
    expect(await tester.runAsync(() => db.doseChangesOf(med)), isEmpty);

    await tester.tap(find.text('Rückgängig'));
    await until(tester, doseRow(moved));
  });

  testWidgets('veraltete Zeile: eine gelöschte Dosis-Änderung lebt nicht wieder auf', (tester) async {
    final (med, changed) = (await tester.runAsync(doseBefore3Days))!;
    await show(tester);
    await bring(tester, doseRow(changed));
    await tester.runAsync(() async => db.deleteDoseChange((await db.doseChangesOf(med)).single.id));
    for (final act in ['Tag ändern', 'Löschen']) {
      await tester.tap(doseRow(changed));
      await tester.pumpAndSettle();
      await tester.tap(find.text(act));
      await settle(tester);
      expect(find.byType(DatePickerDialog), findsNothing, reason: act);
      expect(find.text('Rückgängig'), findsNothing, reason: act);
    }
    expect(await tester.runAsync(() => db.doseChangesOf(med)), isEmpty);
  });

  testWidgets('Tag ändern bleibt zwischen den Nachbarn', (tester) async {
    final (med, changed) = (await tester.runAsync(doseBefore3Days))!;
    final before = daysBefore(today, 20);
    final after = daysBefore(today, 1);
    await tester.runAsync(() async {
      for (final (day, dose) in [(before, '125 mg'), (after, '150 mg')]) {
        await db.saveMed(MedsCompanion(id: Value(med), dose: Value(dose)), [8 * 60], doseFrom: day);
      }
    });
    await show(tester);
    await bring(tester, doseRow(changed));
    await tester.tap(doseRow(changed));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tag ändern'));
    await settle(tester);
    final picker = tester.widget<DatePickerDialog>(find.byType(DatePickerDialog));
    expect(picker.firstDate, DateTime.parse(daysBefore(today, 19)));
    expect(picker.lastDate, DateTime.parse(daysBefore(today, 2)));
  });

  testWidgets('abgesetzt: Tag ändern geht höchstens bis zum Absetztag', (tester) async {
    final (med, changed) = (await tester.runAsync(doseBefore3Days))!;
    final stopped = daysBefore(today, 2);
    await tester.runAsync(() async {
      await db.stopMed(med);
      await (db.update(db.meds)..where((m) => m.id.equals(med))).write(MedsCompanion(deletedDay: Value(stopped)));
    });
    await show(tester);
    await bring(tester, doseRow(changed));
    await tester.tap(doseRow(changed));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tag ändern'));
    await settle(tester);
    expect(tester.widget<DatePickerDialog>(find.byType(DatePickerDialog)).lastDate, DateTime.parse(stopped));
  });

  group('„Wartet oft länger“', () {
    // täglich seit drei Wochen, nie abgehakt
    Future<String> waiting(String title) => db.saveTask(
      TasksCompanion(
        title: Value(title),
        repeatKind: const Value(RepeatKind.daily),
        startDay: Value(daysBefore(today, 21)),
      ),
      [StepDraft('Gießkanne holen')],
    );

    Finder row(String title) => find.textContaining('$title · ');

    Future<String> showWaiting(WidgetTester tester) async {
      final id = (await tester.runAsync(() async {
        await db.setGoal(1, daysBefore(today, 21));
        await waiting('Bad putzen');
        return waiting('Pflanzen gießen');
      }))!;
      await show(tester);
      await bring(tester, row('Pflanzen gießen'));
      return id;
    }

    testWidgets('Tipp öffnet die Aufgabe mit Schritten, der neue Name steht danach im Satz', (tester) async {
      await showWaiting(tester);
      expect(find.text(waitsHint), findsOneWidget);
      await tester.tap(row('Pflanzen gießen'));
      await until(tester, find.byType(EditorScreen));
      expect(tester.widget<EditorScreen>(find.byType(EditorScreen)).steps.single.title, 'Gießkanne holen');

      await tester.enterText(find.widgetWithText(TextField, 'Pflanzen gießen'), 'Kaktus gießen');
      await tester.pump();
      await tester.tap(find.text('Speichern'));
      await until(tester, row('Kaktus gießen'));
      expect(row('Pflanzen gießen'), findsNothing);
      expect(row('Bad putzen'), findsOneWidget);
    });

    testWidgets('Löschen im Editor: die Zeile ist weg, Rückgängig holt sie zurück', (tester) async {
      await showWaiting(tester);
      await tester.tap(row('Pflanzen gießen'));
      await until(tester, find.byType(EditorScreen));
      await tester.scrollUntilVisible(find.text('Aufgabe löschen'), 300, scrollable: find.byType(Scrollable).first);
      await toMiddle(tester, find.text('Aufgabe löschen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Aufgabe löschen'));
      await until(tester, find.text('Gelöscht: Pflanzen gießen'));
      expect(row('Pflanzen gießen'), findsNothing);

      await tester.tap(find.text('Rückgängig'));
      await until(tester, row('Pflanzen gießen'));
    });

    testWidgets('inzwischen gelöscht: nur der Verlauf lädt neu, ohne Meldung', (tester) async {
      final id = await showWaiting(tester);
      await tester.runAsync(() => db.deleteTask(id));
      await tester.tap(row('Pflanzen gießen'));
      for (var i = 0; i < 50 && row('Pflanzen gießen').evaluate().isNotEmpty; i++) {
        await settle(tester);
      }
      expect(row('Pflanzen gießen'), findsNothing);
      expect(row('Bad putzen'), findsOneWidget);
      expect(find.byType(EditorScreen), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('ein Doppeltipp öffnet einen Editor', (tester) async {
      await showWaiting(tester);
      await tester.tap(row('Pflanzen gießen'));
      await tester.tap(row('Pflanzen gießen'));
      await until(tester, find.byType(EditorScreen));
      Navigator.pop(tester.element(find.byType(EditorScreen)));
      await settle(tester);
      expect(find.byType(EditorScreen), findsNothing);
    });

    testWidgets('eine einzelne Zeile bleibt für TalkBack ein eigener Knopf', (tester) async {
      final semantics = tester.ensureSemantics();
      tester.view.physicalSize = const Size(1080, 6000);
      tester.view.devicePixelRatio = 2.75;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        await db.setGoal(1, daysBefore(today, 21));
        await waiting('Bad putzen');
      });
      await show(tester);
      await bring(tester, row('Bad putzen'));
      final node = tester.getSemantics(find.bySemanticsLabel(RegExp(r'^Bad putzen · .*Mal, Aufgabe öffnen$')));
      expect(node, isSemantics(isButton: true, hasTapAction: true));
      semantics.dispose();
    });

    testWidgets('TalkBack hört je Zeile einen Knopf, 48 dp hoch auch bei großer Schrift', (tester) async {
      final semantics = tester.ensureSemantics();
      // Zeilen außerhalb des Bildes fehlen im Baum
      tester.view.physicalSize = const Size(1080, 6000);
      tester.view.devicePixelRatio = 2.75;
      addTearDown(tester.view.reset);
      await showWaiting(tester);
      for (final title in ['Bad putzen', 'Pflanzen gießen']) {
        final node = tester.getSemantics(find.bySemanticsLabel(RegExp('^$title · .*Mal, Aufgabe öffnen\$')));
        expect(node, isSemantics(isButton: true, hasTapAction: true), reason: title);
        expect(node.rect.height, greaterThanOrEqualTo(48));
      }
      final heading = tester.getSemantics(find.bySemanticsLabel(waitsHeading));
      expect(heading.getSemanticsData().flagsCollection.isHeader, isTrue);

      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });
  });

  testWidgets('Medikamente aus: keine Dosis-Änderung und keine Linie', (tester) async {
    final (_, changed) = (await tester.runAsync(doseBefore3Days))!;
    await tester.runAsync(() => db.setMedsOn(false, today));
    await show(tester);
    await bring(tester, find.byType(MoodChart));
    expect(tester.widget<MoodChart>(find.byType(MoodChart)).marks, isEmpty);
    expect(find.text(doseMarkName), findsNothing);
    await bring(tester, card(lookBackHeading));
    expect(card(medsHeading), findsNothing);
    expect(doseRow(changed), findsNothing);
  });

  testWidgets('eine Zeile je Kette, mit Pause; bei 200 % Schrift ohne Überlauf', (tester) async {
    // breit wie ein Handy, aber höher, damit der Zeitraum gleich im Bild steht
    tester.view.physicalSize = const Size(1080, 4000);
    tester.view.devicePixelRatio = 2.75;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await fill(tester);
    await show(tester);
    await toMiddle(tester, find.text('90 Tage'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('90 Tage'));
    await settle(tester);
    final row = find.textContaining('Captopril 25 mg, Pause ');
    await bring(tester, row);
    expect(row, findsOneWidget);
    await bring(tester, doseRow(daysBefore(today, 45)));
    await tester.tap(doseRow(daysBefore(today, 45)));
    await tester.pumpAndSettle();
    expect(find.text('Tag ändern'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('Dosis-Schritt, Fenster und Kette als Text', () {
    expect(doseStep(from: '50 mg', to: '100 mg', fromPieces: 1, toPieces: 1), '50\u00a0mg auf 100\u00a0mg');
    expect(doseStep(from: '50 mg', to: '50 mg', fromPieces: 1, toPieces: 1.5), '1\u00a0Stück auf 1½\u00a0Stück');
    expect(
      doseStep(from: '25 mg', to: '50 mg', fromPieces: 2, toPieces: 2),
      '25\u00a0mg, 2\u00a0Stück auf 50\u00a0mg, 2\u00a0Stück',
    );
    expect(
      doseStep(from: '', to: '100 mg', fromPieces: 1, toPieces: 0.5),
      'ohne Angabe, 1\u00a0Stück auf 100\u00a0mg, ½\u00a0Stück',
    );
    String plans(List<double> from, List<double> to, {String dose = '50 mg'}) => doseStep(
      from: '50 mg',
      to: dose,
      fromPieces: 1,
      toPieces: 1,
      fromPlan: planOf(const [480, 1200], from),
      toPlan: planOf(const [480, 1200], to),
    ).replaceAll('\u00a0', ' ');
    expect(plans([1, 1], [1, 2]), '08:00 1 Stück, 20:00 1 Stück auf 08:00 1 Stück, 20:00 2 Stück');
    expect(plans([1, 1], [2, 2]), '1 Stück auf 2 Stück');
    expect(plans([.5, 1], [1, 1], dose: '75 mg'), startsWith('50 mg, 08:00 ½ Stück, 20:00 1 Stück auf 75 mg, 08:00 1'));

    const full = Window(mood: 3.5, moodDays: 9, sleepMin: 420, sleepDays: 8, sideEffects: 2);
    const half = Window(mood: null, moodDays: 2, sleepMin: 400, sleepDays: 5, sideEffects: 0);
    const window = DoseWindow(changeId: 'c', medId: 'm', day: '2026-12-06', before: full, after: half, overlaps: []);
    expect(
      doseWindowText(window, today: '2026-12-20', mood: true, sleep: true),
      'Vor der Änderung: Stimmung im Schnitt ‚gut‘, Schlaf 7\u00a0h, 2 Nebenwirkungen.\n'
      'Danach: zu wenige Einträge zur Stimmung, Schlaf 6\u00a0h\u00a040, keine Nebenwirkung eingetragen.',
    );
    expect(
      doseWindowText(window, today: '2026-12-20', mood: false, sleep: false),
      'Vor der Änderung: 2 Nebenwirkungen.\nDanach: keine Nebenwirkung eingetragen.',
    );
    for (final on in [true, false]) {
      expect(
        doseWindowText(window, today: '2026-12-06', mood: on, sleep: on),
        endsWith('2 Nebenwirkungen.\nDanach: noch keine Tage.'),
      );
    }

    final meds = {
      for (final id in ['a', 'b'])
        id: Med(
          id: id,
          name: 'Captopril',
          dose: 'steht in ChainDose',
          perIntake: 1,
          warnDays: 7,
          startDay: '2026-10-01',
          asNeeded: false,
          updatedAt: DateTime(2026),
        ),
    };
    String chain(
      String dose,
      List<OldDose> older, {
      double pieces = 1,
      String latest = 'b',
      List<MedPause> pauses = const [],
      String from = '2026-12-01',
      bool everyChange = false,
    }) => chainText(
      'a',
      meds,
      [ChainDose(rootId: 'a', latestId: latest, dose: dose, pieces: pieces, older: older)],
      pauses,
      from: from,
      to: '2026-12-20',
      everyChange: everyChange,
    );
    OldDose old(String dose, String last, {double pieces = 1}) => OldDose(dose: dose, pieces: pieces, lastDay: last);
    const pause = MedPause(rootId: 'a', from: '2026-11-20', to: '2026-12-09');
    final first = old('25 mg', '2026-11-19');
    expect(
      chain('50 mg', [first], pauses: const [pause]),
      'Captopril 50 mg (25 mg bis 19.\u00a0November), Pause 20.\u00a0November bis 9.\u00a0Dezember',
    );
    expect(
      chain(
        '50 mg',
        const [],
        pauses: const [MedPause(rootId: 'a', from: '2026-12-09', to: '2026-12-09')],
      ),
      'Captopril 50 mg, Pause am 9.\u00a0Dezember',
    );
    expect(
      chain('75 mg', [first, old('50 mg', '2026-12-14')]),
      'Captopril 75 mg (25 mg bis 19.\u00a0November, 50 mg bis 14.\u00a0Dezember)',
    );
    expect(chain('50 mg', [first], from: '2025-12-01'), 'Captopril 50 mg (25 mg bis 19.\u00a0November 2026)');
    expect(chain('50 mg', [old('', '2026-11-19')]), 'Captopril 50 mg (ohne Angabe bis 19.\u00a0November)');

    // ohne Wiederaufnahme nur dort, wo der Wechsel sonst nirgends steht
    expect(chain('50 mg', [first], latest: 'a'), 'Captopril 50 mg');
    expect(chain('50 mg', [first], latest: 'a', everyChange: true), 'Captopril 50 mg (25 mg bis 19.\u00a0November)');

    // eine Stückzahl ungleich 1 steht überall, auch wenn sie gleich blieb
    expect(
      chain('50 mg', [old('25 mg', '2026-11-19', pieces: 2)], pieces: 2),
      'Captopril 50 mg, 2\u00a0Stück (25 mg, 2\u00a0Stück bis 19.\u00a0November)',
    );
    expect(
      chain('50 mg', [old('25 mg', '2026-11-19', pieces: 2)]),
      'Captopril 50 mg, 1\u00a0Stück (25 mg, 2\u00a0Stück bis 19.\u00a0November)',
    );
    expect(
      chain('25 mg', [first], pieces: 2),
      'Captopril 25 mg, 2\u00a0Stück (25 mg, 1\u00a0Stück bis 19.\u00a0November)',
    );
    expect(chain('50 mg', const [], pieces: 2), 'Captopril 50 mg, 2\u00a0Stück');

    expect(pdfOlderDoses(['eins', 'zwei']), 'eins, zwei');
    expect(pdfOlderDoses(['eins', 'zwei', 'drei']), 'zwei, drei und eine frühere Dosis');
    expect(pdfOlderDoses(['eins', 'zwei', 'drei', 'vier']), 'drei, vier und 2 frühere Dosen');
  });

  test('Datum mit Jahr, sobald der Zeitraum ein Jahr voll macht', () {
    String day(String from) => dayIn('2026-11-03', from: from, to: '2026-12-09');
    expect(day('2025-12-10'), '3.\u00a0November');
    expect(day('2025-12-09'), '3.\u00a0November 2026');
    expect(dayIn('2025-11-03', from: '2026-12-01', to: '2026-12-09'), '3.\u00a0November 2025');
  });

  test('Texte ohne Wertung, Prozent, Ausrufezeichen oder Vergleich', () {
    final texts = [
      emptyHistory,
      ...rangeNames.values,
      moodHeading,
      driveName,
      doneHeading,
      hintsHeading,
      waitsHeading,
      waitsHint,
      medsHeading,
      sleepHeading,
      checkOff,
      noAppt,
      historyFailed,
      pdfFailed,
      pdfTomorrow,
      noAppts,
      apptGone,
      effectsAdded(1),
      effectsAdded(2),
      lastEntryLabel('2026-11-02'),
      pdfEffectsUntil('2026-12-09'),
      for (var m = 1.0; m <= 5; m += 0.5) moodWeekText(m, thisWeek: m < 3),
      linkText('Wäsche waschen', 1.2),
      for (final p in DayPart.values) timeOfDayText(p),
      waitLine('Bad putzen', 3, 6),
      adherenceText('Metoprolol', 52, 60),
      doneText(30, 64),
      doneText(1, 1),
      sleepWeekText(410, thisWeek: true),
      sleepWeekText(420, thisWeek: false),
      watchNightsText(1),
      watchNightsText(3),
      apptsHeading,
      notesHeading,
      sinceHeading,
      monthHeading,
      ...strengthNames,
      openNotesText(0),
      openNotesText(3),
      effectLine('2026-12-01', 'Metoprolol', 'Kopfschmerzen', 2),
      doseMarkName,
      doseDayHint,
      yesterdayLate,
      doneYesterday,
      takenYesterday,
      dayDone,
      dayTaken,
      alsoDone,
      alsoTaken,
      dayEmpty,
      unfoldLate,
      lateTakenHint,
      lateLeaflet,
      tokenBack,
      lateNewDay,
      countQuestion,
      beforeCount,
      afterCount,
      noClock,
      lateEntered('Spülen'),
      restGone(['2026-12-20'], pause: true),
      restGone([], pause: true),
      restGone([], pause: false, back: true),
      restGone(['2026-12-20', '2026-12-21'], pause: false),
      todayTaken(['08:00', '20:00']),
      for (final mood in [true, false])
        for (final sleep in [true, false]) checkEntry(mood: mood, sleep: sleep),
      for (final status in DayStatus.values) dayLabel('2026-12-16', status),
      for (final n in [0, 1, 3])
        doseWindowText(
          DoseWindow(
            changeId: 'c',
            medId: 'm',
            day: '2026-12-06',
            before: Window(mood: 2, moodDays: 5, sleepMin: null, sleepDays: 0, sideEffects: n),
            after: Window(mood: null, moodDays: 0, sleepMin: null, sleepDays: 0, sideEffects: n),
            overlaps: const [],
          ),
          today: n == 3 ? '2026-12-06' : '2026-12-20',
          mood: true,
          sleep: true,
        ),
    ];
    final banned = RegExp(
      r'verpasst|nicht geschafft|schlecht|%|!|als letzte|als vorige|mehr als|weniger als|besser als',
    );
    for (final t in texts) {
      expect(banned.hasMatch(t), isFalse, reason: t);
    }
    expect(moodWeekText(3.5, thisWeek: true), 'Im Schnitt diese Woche: gut.');
    expect(moodWeekText(2.4, thisWeek: false), 'Im Schnitt letzte Woche: schwer.');
    expect(linkText('Wäsche waschen', 1.2), contains('1,2 höher'));
    expect(doneText(1, 1), 'In 1 Tag 1 Aufgabe erledigt.');
    expect(sleepWeekText(410, thisWeek: true), 'Im Schnitt diese Woche: 6\u00a0h\u00a050\u00a0min.');
  });

  testWidgets('Tagesfelder im Verlauf: Konsum, Beschwerden, Appetit und Gewicht, Tagebuch unter „Schlaf“', (
    tester,
  ) async {
    await fill(tester);
    await show(tester);
    Future<void> at(Finder finder) async {
      for (var i = 0; i < 200 && finder.evaluate().isEmpty; i++) {
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -100));
        await tester.pump();
      }
      expect(finder, findsWidgets);
    }

    await at(card(sleepHeading));
    await at(find.textContaining(RegExp(r'^Einschlafen im Schnitt \d+\u00a0min, Erholung im Schnitt ')));
    await at(card(consumptionHeading));
    await at(find.textContaining(RegExp(r'^Koffein: \d+\u00a0Tassen, Alkohol: ')));
    await at(card(symptomsHeading));
    await at(find.textContaining(RegExp(r'^(Kopf|Magen|Herzrasen|Zittern): an 1\u00a0Tag ')));
    await at(card(bodyHeading));
    await at(find.textContaining('Appetit im Schnitt '));
    await at(find.textContaining(RegExp(r'^Zuletzt \d+,\d\u00a0kg am ')));
  });

  testWidgets('Nächte von der Uhr stehen unter „Schlaf“ und in der Überschrift im PDF', (tester) async {
    await fill(tester);
    final nights = [
      for (final back in [1, 2])
        WatchNight(
          day: daysBefore(today, back),
          bedAtMs: berlin(daysBefore(today, back + 1), 23).millisecondsSinceEpoch,
          upAtMs: berlin(daysBefore(today, back), 7).millisecondsSinceEpoch,
          minutes: 450,
          awakeMin: 30,
        ),
    ];
    await tester.runAsync(() async {
      for (final n in nights) {
        await (db.delete(db.sleep)..where((s) => s.day.equals(n.day))).go();
      }
      await db.saveWatchNights(nights);
    });
    await show(tester);
    // je nach Wochentag liegen beide oder nur die letzte in der gezeigten Woche
    final line = find.textContaining(RegExp(r'^(Eine Nacht|2 Nächte) davon .* von der Uhr\.$'));
    for (var i = 0; i < 200 && line.evaluate().isEmpty; i++) {
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -100));
      await tester.pump();
    }
    expect(line, findsOneWidget);
    expect(pdfSleepHeading(4, watched: true), 'Schlaf, letzte 4 Wochen, teils Uhr');
  });

  testWidgets('Tagesfelder aus: keine Abschnitte; nur Konsum an: der Abend-Check bleibt erreichbar', (tester) async {
    await fill(tester);
    await tester.runAsync(
      () => db.savePrefs(
        const SettingsCompanion(
          moodOn: Value(false),
          sleepOn: Value(false),
          symptomsOn: Value(false),
          bodyOn: Value(false),
        ),
      ),
    );
    await show(tester);
    expect(find.text('Heute eintragen'), findsOneWidget);
    await tester.scrollUntilVisible(card(consumptionHeading), 200);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -6000));
    await tester.pumpAndSettle();
    expect(card(symptomsHeading), findsNothing);
    expect(card(bodyHeading), findsNothing);
  });

  testWidgets('„+ Gewicht“ geht auch ohne Einträge, Rückgängig nimmt es zurück', (tester) async {
    await tester.runAsync(() async {
      await db.setGoal(1, daysBefore(today, 5));
      await db.savePrefs(const SettingsCompanion(bodyOn: Value(true)));
    });
    await show(tester);
    await tester.scrollUntilVisible(find.widgetWithText(OutlinedButton, 'Gewicht'), 200);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Gewicht'));
    await settle(tester);
    await tester.enterText(find.byType(TextField), '814');
    await tester.pump();
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Speichern')).onPressed, isNull);
    await tester.enterText(find.byType(TextField), '70,5');
    await tester.pump();
    await tester.tap(find.text('Speichern'));
    await until(tester, find.text('Eingetragen.'));
    expect((await tester.runAsync(() => db.weightsBetween(today, today)))!.single.weightG, 70500);
    await until(tester, find.text(lastWeight(today, 70500)));
    await tester.tap(find.text('Rückgängig'));
    await settle(tester);
    expect((await tester.runAsync(() => db.weightsBetween(today, today)))!, isEmpty);
  });

  testWidgets('ein vertipptes Gewicht lässt sich später ändern und löschen, je mit Rückgängig', (tester) async {
    final old = daysBefore(today, 2);
    await tester.runAsync(() async {
      await db.setGoal(1, daysBefore(today, 5));
      await db.savePrefs(const SettingsCompanion(bodyOn: Value(true)));
      await db.saveWeight(old, 184100);
    });
    Future<List<int>> grams() async => [
      for (final w in (await tester.runAsync(() => db.weightsBetween(old, today)))!) w.weightG,
    ];
    await show(tester);
    await tester.scrollUntilVisible(find.text(lastWeight(old, 184100)), 200);
    await toMiddle(tester, find.text(lastWeight(old, 184100)));
    await tester.pumpAndSettle();
    await tester.tap(find.text(lastWeight(old, 184100)));
    await settle(tester);
    expect(find.text('184,1'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '84,1');
    await tester.pump();
    await tester.tap(find.text('Speichern'));
    await until(tester, find.text(lastWeight(old, 84100)));
    expect(await grams(), [84100]);

    await tester.tap(find.text(lastWeight(old, 84100)));
    await settle(tester);
    await tester.tap(find.text('Eintrag löschen'));
    await until(tester, find.text('Gelöscht.'));
    expect(await grams(), isEmpty);
    await tester.tap(find.text('Rückgängig'));
    await until(tester, find.text(lastWeight(old, 84100)));
    expect(await grams(), [84100]);
  });

  test('Tage nur mit „aufgedreht“ zählen nicht als Tage mit Stimmung', () async {
    await db.setGoal(1, daysBefore(today, 10));
    await db.saveDayLog(daysBefore(today, 2), const DayLogDraft(elevated: true));
    await db.saveDayLog(daysBefore(today, 3), const DayLogDraft(mood: 3, elevated: false));
    final h = (await loadHistory(db, today, HistoryRange.month))!;
    expect(h.therapy.elevatedDays, 1);
    expect(h.stats.moodWeeks.fold(0, (n, w) => n + w.days), 1);
  });
}
