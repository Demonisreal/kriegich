import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/help/hotlines.dart';
import 'package:schritt/features/history/activities_screen.dart';
import 'package:schritt/features/history/appointments_screen.dart';
import 'package:schritt/features/history/labels.dart';
import 'package:schritt/features/history/prep_screen.dart';
import 'package:schritt/features/meds/med_editor_screen.dart';
import 'package:schritt/features/shell/suggestions.dart';
import 'package:schritt/features/tasks/all_tasks_screen.dart';
import 'package:schritt/features/tasks/editor_screen.dart';
import 'package:schritt/features/tasks/labels.dart' show shortDay;
import 'package:schritt/features/therapy/tension_sheet.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/today/today_screen.dart';
import 'package:schritt/features/today/token_sheet.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/api/therapy.dart' show ApptKind;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

class _Muted extends FakeNotifier {
  var opened = 0;

  @override
  Future<void> openSettings() async => opened++;
}

void main() {
  late AppDb db;
  late String today;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });

  setUp(() async {
    db = await bareDb();
    today = await db.today();
    await db.setGoal(1, daysBefore(today, 60));
    await db.savePrefs(const SettingsCompanion(onboarded: Value(true)));
    rootBundle.clear();
  });
  tearDown(() => db.close());

  Future<T> run<T>(WidgetTester tester, Future<T> Function() then) async => (await tester.runAsync(then)) as T;

  Future<void> until(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 50 && finder.evaluate().isEmpty; i++) {
      await settled(tester, db);
    }
    expect(finder, findsWidgets);
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    // so lange ist eine neue Zeile auf „Heute“ gegen Doppeltipps gesperrt
    await tester.pump(const Duration(milliseconds: 420));
    await tester.tap(finder);
    await settled(tester, db);
  }

  Future<void> show(
    WidgetTester tester,
    Widget home,
    Finder ready, {
    Size size = const Size(400, 4000),
    double scale = 1,
    Brightness look = Brightness.light,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          key: UniqueKey(),
          debugShowCheckedModeBanner: false,
          theme: buildTheme(look),
          supportedLocales: const [Locale('de')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: home,
        ),
      ),
    );
    await until(tester, ready);
  }

  Widget opener(Future<Object?> Function(BuildContext) open) => Scaffold(
    body: Builder(
      builder: (context) => TextButton(onPressed: () => open(context), child: const Text('auf')),
    ),
  );

  Finder field(String label) => find.descendant(
    of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label),
    matching: find.byType(TextField),
  );
  String typed(WidgetTester tester, Finder f) => tester.widget<TextField>(f).controller!.text;

  group('Vorlage im Aufgaben-Editor', () {
    List<String> steps(WidgetTester tester) => [
      for (final row in find.byTooltip('Teilschritt entfernen').evaluate())
        typed(
          tester,
          find.descendant(
            of: find.byWidget(row.findAncestorWidgetOfExactType<Row>()!),
            matching: find.byType(TextField),
          ),
        ),
    ];

    testWidgets('eigene Schritte bleiben, unberührte aus der Vorlage davor gehen', (tester) async {
      final prefs = await run(tester, db.prefs);
      await show(tester, EditorScreen(db: db, prefs: prefs), find.text('Vorlagen'));
      await tester.enterText(field('Neuer Teilschritt'), 'Handschuhe holen');
      await tester.pump();
      await tap(tester, find.byTooltip('Teilschritt hinzufügen'));
      await tap(tester, find.widgetWithText(ActionChip, 'Müll rausbringen'));
      expect(steps(tester), ['Handschuhe holen', 'Beutel zubinden', 'Schuhe an', 'Runterbringen']);

      await tester.enterText(find.widgetWithText(TextField, 'Schuhe an'), 'Jacke an');
      await tester.pump();
      await tap(tester, find.widgetWithText(ActionChip, 'Lüften'));
      expect(steps(tester), ['Handschuhe holen', 'Jacke an', 'Fenster weit auf', 'Fünf Minuten warten', 'Fenster zu']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('was schon dasteht, kommt nicht doppelt, Halbgetipptes bleibt', (tester) async {
      final prefs = await run(tester, db.prefs);
      await show(tester, EditorScreen(db: db, prefs: prefs), find.text('Vorlagen'));
      await tester.enterText(field('Neuer Teilschritt'), 'schuhe an');
      await tester.pump();
      await tap(tester, find.byTooltip('Teilschritt hinzufügen'));
      await tester.enterText(field('Neuer Teilschritt'), 'Schlüs');
      await tap(tester, find.widgetWithText(ActionChip, 'Müll rausbringen'));
      expect(steps(tester), ['schuhe an', 'Beutel zubinden', 'Runterbringen']);
      expect(typed(tester, field('Neuer Teilschritt')), 'Schlüs');
    });
  });

  group('Erledigte einmalige Aufgaben', () {
    Future<String> task(String title, RepeatKind kind, {int? doneBack}) async {
      final id = await db.saveTask(
        TasksCompanion(title: Value(title), repeatKind: Value(kind), startDay: Value(daysBefore(today, 20))),
        const [],
      );
      if (doneBack != null) await db.complete(id, daysBefore(today, doneBack), 'Europe/Berlin');
      return id;
    }

    testWidgets('stehen eingeklappt unten, mit Tag, und sind nicht gelöscht', (tester) async {
      await run(tester, () async {
        await task('Paket abholen', RepeatKind.once, doneBack: 5);
        await task('Keller lüften', RepeatKind.once, doneBack: 0);
        await task('Fahrrad flicken', RepeatKind.once);
        await task('Zähne putzen', RepeatKind.daily, doneBack: 1);
      });
      await show(
        tester,
        AllTasksScreen(db: db, live: ValueNotifier(null), selected: true),
        find.text('Fahrrad flicken'),
      );
      expect(find.text('2 Aufgaben'), findsOneWidget);
      expect(find.text('Zähne putzen'), findsOneWidget);
      expect(find.text('Paket abholen'), findsNothing);
      await tap(tester, find.text('Erledigte zeigen'));
      expect(find.textContaining('erledigt am ${shortDay(daysBefore(today, 5))}'), findsOneWidget);
      expect(find.textContaining('heute erledigt'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Keller lüften')).dy,
        lessThan(tester.getTopLeft(find.text('Paket abholen')).dy),
      );
      await tap(tester, find.text('Paket abholen'));
      expect(find.byType(EditorScreen), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await settled(tester, db);
      await tap(tester, find.text('Erledigte einklappen'));
      expect(find.text('Paket abholen'), findsNothing);
      expect(await run(tester, db.liveTasks), hasLength(4));
    });

    testWidgets('ist alles erledigt, heißt es nicht „Noch keine Aufgaben“', (tester) async {
      await run(tester, () => task('Paket abholen', RepeatKind.once, doneBack: 5));
      await show(
        tester,
        AllTasksScreen(db: db, live: ValueNotifier(null), selected: true),
        find.text('Keine offenen Aufgaben'),
      );
      expect(find.text('Erledigte zeigen'), findsOneWidget);
    });
  });

  group('Nächster Termin', () {
    final next = find.text('Nächster Termin');
    DateTime at(int back, int hour, [int min = 0]) {
      final d = DateTime.parse(daysBefore(today, back));
      return DateTime(d.year, d.month, d.day, hour, min);
    }

    Future<String> appt(String title, int back, ApptKind kind) =>
        db.saveAppointment(title: title, at: at(back, 14, 30), kind: kind);

    testWidgets('übernimmt Titel, Art und Uhrzeit, eine Woche später', (tester) async {
      await run(tester, () async {
        await db.savePrefs(const SettingsCompanion(apptsOn: Value(true)));
        await appt('Frau Kranz', 3, ApptKind.therapy);
      });
      await show(tester, AppointmentsScreen(db: db), next);
      await tap(tester, next);
      expect(find.text('Neuer Termin'), findsOneWidget);
      expect(typed(tester, field('Titel')), 'Frau Kranz');
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Psychotherapie')).selected, isTrue);
      expect(find.text(dateLabel(daysBefore(today, -4))), findsOneWidget);
      expect(find.text('14:30'), findsOneWidget);
      await tap(tester, find.text('Speichern'));
      expect(find.byType(PrepScreen), findsOneWidget);
      final saved = await run(tester, db.liveAppointments);
      expect(
        [for (final a in saved) (a.title, a.kind, a.at)],
        [('Frau Kranz', ApptKind.therapy, at(3, 14, 30)), ('Frau Kranz', ApptKind.therapy, at(-4, 14, 30))],
      );
      await tester.binding.handlePopRoute();
      await settled(tester, db);
      // der nächste steht schon da
      expect(next, findsNothing);
    });

    testWidgets('nur am jüngsten, und nie ein Tag, der schon vorbei ist', (tester) async {
      await run(tester, () async {
        await db.savePrefs(const SettingsCompanion(apptsOn: Value(true)));
        await appt('Frau Kranz', 30, ApptKind.therapy);
        await appt('Frau Kranz', 23, ApptKind.therapy);
        await appt('Dr. Berg', -5, ApptKind.other);
      });
      await show(tester, AppointmentsScreen(db: db), next);
      expect(next, findsOneWidget);
      await tap(tester, next);
      expect(find.text(dateLabel(daysBefore(today, -5))), findsOneWidget);
    });
  });

  group('Hohe Spannung', () {
    Future<void> enter(WidgetTester tester, String tension) async {
      await show(tester, opener((context) => showTensionSheet(context, db)), find.text('auf'));
      await tester.tap(find.text('auf'));
      await until(tester, find.text('Speichern'));
      await tap(tester, find.text(tension));
      await tap(tester, find.text('Speichern'));
      await until(tester, find.text('Eingetragen.'));
    }

    const line = 'Vorschläge, bis du eigene Skills einträgst.';

    testWidgets('ohne eigene Skills stehen Vorschläge da, „Hilfe“ bleibt', (tester) async {
      await enter(tester, '90');
      expect(find.text(line), findsOneWidget);
      for (final name in skillsHigh.take(5)) {
        expect(find.text(name), findsOneWidget);
      }
      expect(tester.getTopLeft(find.text('Hilfe')).dy, lessThan(tester.getTopLeft(find.text(line)).dy));
      await tap(tester, find.text('Hilfe'));
      expect(find.byType(HotlinesPage), findsOneWidget);
    });

    testWidgets('mit eigenen Skills nur die, bei niedriger Spannung keine Vorschläge', (tester) async {
      await enter(tester, '10');
      expect(find.text(line), findsNothing);
      expect(find.text('Hier stehen deine Skills, sobald du welche eingetragen hast.'), findsOneWidget);
      await run(tester, () => db.addSkill('Eis', high: true));
      await enter(tester, '90');
      expect(find.text('Eis'), findsOneWidget);
      expect(find.text(line), findsNothing);
      expect(find.text(skillsHigh.first), findsNothing);
    });
  });

  group('Neue Packung', () {
    final amount = find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField));

    // Zählungen vor so vielen Tagen, danach jeden Tag eine Tablette
    Future<Med> med(Map<int, double> counts, {String name = 'Beispiel', String dose = '50 mg'}) async {
      final first = counts.keys.fold(0, (a, b) => a > b ? a : b);
      final id = await db.saveMed(
        MedsCompanion(
          name: Value(name),
          dose: Value(dose),
          perIntake: const Value(1),
          warnDays: const Value(7),
          startDay: Value(daysBefore(today, first)),
        ),
        [8 * 60],
      );
      for (final MapEntry(key: back, value: n) in counts.entries) {
        final then = berlin(daysBefore(today, back), 7);
        await db
            .into(db.medCounts)
            .insert(MedCountsCompanion.insert(id: newId(), medId: id, amount: n, countedAt: then, updatedAt: then));
      }
      for (var back = first; back > 0; back--) {
        final day = daysBefore(today, back);
        await db
            .into(db.intakes)
            .insert(
              IntakesCompanion.insert(
                id: newId(),
                medId: id,
                localDay: day,
                slotMin: 8 * 60,
                amount: 1,
                takenAt: berlin(day, 8),
                updatedAt: berlin(day, 8),
              ),
            );
      }
      return db.med(id);
    }

    Future<void> ask(WidgetTester tester, Med med) async {
      await show(tester, MedEditorScreen(db: db, med: med), find.text('Neue Packung'));
      await tap(tester, find.text('Neue Packung'));
    }

    testWidgets('zweimal dieselbe Größe: Rest und Packung sind vorausgerechnet', (tester) async {
      // 28, nach 22 Tagen 6 übrig und 28 dazu, nach 30 Tagen 4 übrig
      final row = await run(tester, () => med({52: 28, 30: 34}));
      await ask(tester, row);
      expect(find.text('Rest laut Zählung: 4\u00a0Stück. Mit einer Packung zu 28 sind es 32.'), findsOneWidget);
      expect(typed(tester, amount), '32');
      await tester.enterText(amount, '31');
      await tester.pump();
      await tap(tester, find.text('Speichern').last);
      expect(find.text('Noch 31 Stück, das reicht 31 Tage.'), findsOneWidget);
    });

    testWidgets('unbekannte Größe: nur der Rest steht da', (tester) async {
      final row = await run(tester, () => med({10: 28}));
      await ask(tester, row);
      expect(find.text('Rest laut Zählung: 18\u00a0Stück.'), findsOneWidget);
      expect(typed(tester, amount), isEmpty);
    });

    testWidgets('Nachzählen gilt nicht als Packung', (tester) async {
      final row = await run(tester, () => med({9: 28, 8: 28, 7: 28}));
      await ask(tester, row);
      expect(find.text('Rest laut Zählung: 21\u00a0Stück.'), findsOneWidget);
      expect(typed(tester, amount), isEmpty);
    });

    for (final (name, counts, left) in [
      ('98, 98, 28', {220: 98.0, 126: 102.0, 28: 32.0}, 4),
      ('28, 28, 98', {150: 28.0, 126: 32.0, 98: 102.0}, 4),
      ('28, 28, dann 20 bei 25 übrig', {34: 28.0, 10: 32.0, 3: 45.0}, 42),
      ('28, 28, dann nach unten nachgezählt', {34: 28.0, 10: 32.0, 3: 20.0}, 17),
    ]) {
      testWidgets('$name: keine Größe, nur der Rest', (tester) async {
        await ask(tester, await run(tester, () => med(counts)));
        expect(find.text('Rest laut Zählung: $left\u00a0Stück.'), findsOneWidget);
        expect(typed(tester, amount), isEmpty);
      });
    }

    testWidgets('nach einem Wechsel zählt die neue Größe ab dem zweiten Mal', (tester) async {
      await ask(tester, await run(tester, () => med({150: 98, 56: 32, 28: 32})));
      expect(find.text('Rest laut Zählung: 4\u00a0Stück. Mit einer Packung zu 28 sind es 32.'), findsOneWidget);
      expect(typed(tester, amount), '32');
    });

    testWidgets('zweimal getippt: nur ein Dialog', (tester) async {
      final row = await run(tester, () => med({10: 28}));
      await show(tester, MedEditorScreen(db: db, med: row), find.text('Neue Packung'));
      final button = find.text('Neue Packung');
      await tester.tap(button);
      await tester.tap(button);
      await settled(tester, db);
      expect(find.byType(PackDialog), findsOneWidget);
      await tap(tester, find.text('Abbrechen'));
      expect(find.byType(PackDialog), findsNothing);
      await tap(tester, button);
      expect(find.byType(PackDialog), findsOneWidget);
    });

    testWidgets('Rest nicht lesbar: der Dialog kommt ohne Vorschlag', (tester) async {
      final row = await run(tester, () => med({52: 28, 30: 34}));
      await show(tester, MedEditorScreen(db: db, med: row), find.text('Neue Packung'));
      await run(tester, () => db.customStatement('ALTER TABLE intakes RENAME TO weg'));
      await tap(tester, find.text('Neue Packung'));
      expect(tester.takeException(), isNull);
      expect(find.byType(PackDialog), findsOneWidget);
      expect(find.textContaining('Rest laut Zählung'), findsNothing);
      expect(typed(tester, amount), isEmpty);
      await run(tester, () => db.customStatement('ALTER TABLE weg RENAME TO intakes'));
      await tester.enterText(amount, '30');
      await tester.pump();
      await tap(tester, find.text('Speichern').last);
      expect(find.text('Noch 30 Stück, das reicht 30 Tage.'), findsOneWidget);
    });

    testWidgets('neue Stärke, auch ungespeichert, oder mehr genommen als gezählt: nichts vorbelegt', (tester) async {
      Future<void> silent(Med row) async {
        await ask(tester, row);
        expect(find.textContaining('Rest laut Zählung'), findsNothing);
        expect(typed(tester, amount), isEmpty);
      }

      await silent(await run(tester, () => med({10: 5})));

      final row = await run(tester, () => med({52: 28, 30: 34}));
      await show(tester, MedEditorScreen(db: db, med: row), find.text('Neue Packung'));
      await tester.enterText(field('Dosis'), '100 mg');
      await tester.pump();
      await tap(tester, find.text('Neue Packung'));
      expect(find.textContaining('Rest laut Zählung'), findsNothing);
      expect(typed(tester, amount), isEmpty);

      await run(
        tester,
        () => db.saveMed(MedsCompanion(id: Value(row.id), dose: const Value('100 mg')), [8 * 60], doseFrom: today),
      );
      await silent(await run(tester, () => db.med(row.id)));
    });

    for (final (kind, there) in [(ApptKind.psychiatry, true), (ApptKind.other, true), (ApptKind.therapy, false)]) {
      testWidgets('knapp: „Neues Rezept“ in der Vorbereitung, ${kind.name}', (tester) async {
        final id = await run(tester, () async {
          await db.setMedsOn(true, daysBefore(today, 60));
          await med({20: 25}, name: 'Knappes');
          await med({20: 90}, name: 'Volles');
          return db.saveAppointment(title: 'Termin', at: berlin(daysBefore(today, -2), 10), kind: kind);
        });
        await show(tester, PrepScreen(db: db, id: id), find.text('PDF teilen'));
        final chip = find.widgetWithText(ActionChip, 'Neues Rezept: Knappes');
        expect(chip, there ? findsOneWidget : findsNothing);
        expect(find.textContaining('Volles'), findsWidgets);
        expect(find.widgetWithText(ActionChip, 'Neues Rezept: Volles'), findsNothing);
        if (!there) return;
        await tap(tester, chip);
        expect((await run(tester, () => db.prepNotes(today, 240))).single.body, 'Neues Rezept: Knappes');
      });
    }
  });

  group('Heute', () {
    late _Muted notifier;
    const line = 'Erinnerungen kommen gerade nicht an.';

    setUp(() => notifier = _Muted());

    Future<void> heute(
      WidgetTester tester, {
      FakeWaker? waker,
      Size size = const Size(400, 4000),
      double scale = 1,
      Brightness look = Brightness.light,
    }) => show(
      tester,
      TodayScreen(
        key: UniqueKey(),
        db: db,
        notifier: notifier,
        calendars: FakeCalendars(),
        replanner: Replanner(db, notifier, FakeCalendars(), waker: waker),
        live: ValueNotifier(null),
        selected: true,
        now: () => berlin(today, 13),
        boegen: () async => const [],
      ),
      find.text('Hilfe'),
      size: size,
      scale: scale,
      look: look,
    );

    Future<void> task({Reminder level = Reminder.gentle}) => db.saveTask(
      TasksCompanion(
        title: const Value('Lüften'),
        repeatKind: const Value(RepeatKind.daily),
        reminderLevel: Value(level),
        startDay: Value(today),
      ),
      const [],
    );

    testWidgets('Benachrichtigungen aus: Zeile führt zu Android, „Nein danke“ gilt heute', (tester) async {
      await run(tester, () async {
        await task();
        await db.savePrefs(const SettingsCompanion(notifyAsked: Value(true)));
      });
      await heute(tester);
      expect(find.text(line), findsNothing);
      notifier.allowed = false;
      await heute(tester);
      expect(find.text(line), findsOneWidget);
      await tap(tester, find.text('Einschalten'));
      expect(notifier.opened, 1);
      await tap(tester, find.text('Nein danke'));
      expect(find.text(line), findsNothing);
      await heute(tester);
      expect(find.text(line), findsNothing);
    });

    testWidgets('kommt gerade nichts, fehlt sie: keine Erinnerung gestellt, Schalter aus, ruhiger Tag', (tester) async {
      notifier.allowed = false;
      await run(tester, () async {
        await db.savePrefs(const SettingsCompanion(notifyAsked: Value(true)));
        await task(level: Reminder.off);
      });
      await heute(tester);
      expect(find.text(line), findsNothing);
      await run(tester, task);
      await heute(tester);
      expect(find.text(line), findsOneWidget);
      await run(tester, () => db.addTokenEvent(TokenKind.quiet, forDay: today, onDay: today));
      await heute(tester);
      expect(find.text(line), findsNothing);
      // Medikamente erinnern auch dann
      await run(tester, () async {
        await db.savePrefs(const SettingsCompanion(remindersOn: Value(false)));
        await db.setMedsOn(true, today);
        await db.saveMed(
          MedsCompanion(name: const Value('Beispiel'), perIntake: const Value(1), startDay: Value(today)),
          [8 * 60],
        );
      });
      await heute(tester);
      expect(find.text(line), findsOneWidget);
    });

    testWidgets('wer im Blatt gerade „Nicht jetzt“ sagt, liest es nicht gleich noch einmal', (tester) async {
      notifier.allowed = false;
      await run(tester, task);
      await heute(tester);
      await until(tester, find.text('Nicht jetzt'));
      await tap(tester, find.text('Nicht jetzt'));
      expect(find.text('Nicht jetzt'), findsNothing);
      expect(find.text(line), findsNothing);
    });

    testWidgets('der Aktivitätsvorschlag öffnet die Seite mit dieser Aktivität', (tester) async {
      await run(tester, () async {
        await db.savePrefs(const SettingsCompanion(activitiesOn: Value(true)));
        await db.saveTask(
          TasksCompanion(
            title: const Value('Irgendwann'),
            repeatKind: const Value(RepeatKind.daily),
            startDay: Value(daysBefore(today, -9)),
          ),
          const [],
        );
        for (final name in ['Malen', 'Kochen', 'Rad fahren', 'Lesen']) {
          await db.addActivity(name);
        }
      });
      final idea = (await run(tester, () => loadToday(db, today))).idea!;
      await heute(tester);
      await until(tester, find.text('Vielleicht „$idea“?'));
      await tap(tester, find.text('Ansehen'));
      expect(find.byType(ActivitiesScreen), findsOneWidget);
      expect(find.text(nowQuestion), findsOneWidget);
      for (final other in ['Malen', 'Kochen', 'Rad fahren', 'Lesen'].where((n) => n != idea)) {
        expect(tester.getTopLeft(find.text(idea)).dy, lessThan(tester.getTopLeft(find.text(other)).dy));
      }
    });

    testWidgets('ist sie noch nicht angelegt, steht ihr Name im Feld und nach „Anlegen“ geht es weiter', (
      tester,
    ) async {
      await run(tester, () async {
        await db.savePrefs(const SettingsCompanion(activitiesOn: Value(true)));
        await db.saveTask(
          TasksCompanion(
            title: const Value('Irgendwann'),
            repeatKind: const Value(RepeatKind.daily),
            startDay: Value(daysBefore(today, -9)),
          ),
          const [],
        );
      });
      final idea = (await run(tester, () => loadToday(db, today))).idea!;
      await heute(tester);
      await until(tester, find.text('Vielleicht „$idea“?'));
      await tap(tester, find.text('Ansehen'));
      expect(typed(tester, field('Neue Aktivität')), idea);
      expect(await run(tester, db.liveActivities), isEmpty);
      await tap(tester, find.text('Anlegen'));
      expect((await run(tester, db.liveActivities)).single.name, idea);
      expect(find.text(nowQuestion), findsOneWidget);
    });

    for (final (kind, look, scale, size) in [
      ('hell', Brightness.light, 1.0, const Size(412, 892)),
      ('dunkel', Brightness.dark, 1.0, const Size(412, 892)),
      ('200', Brightness.light, 2.0, const Size(320, 640)),
    ]) {
      testWidgets('Bilder, $kind', (tester) async {
        final semantics = tester.ensureSemantics();
        await run(tester, () async {
          await db.savePrefs(const SettingsCompanion(notifyAsked: Value(true), apptsOn: Value(true)));
          await task();
          final done = await db.saveTask(
            TasksCompanion(
              title: const Value('Paket abholen'),
              repeatKind: const Value(RepeatKind.once),
              startDay: Value(daysBefore(today, 9)),
            ),
            const [],
          );
          await db.complete(done, daysBefore(today, 5), 'Europe/Berlin');
          await db.saveAppointment(
            title: 'Psychotherapie Beispielpraxis',
            at: berlin(daysBefore(today, 3), 14),
            kind: ApptKind.therapy,
          );
        });
        Future<void> check(String name) async {
          expect(tester.takeException(), isNull);
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await takePicture(tester, '${name}_$kind');
        }

        notifier.allowed = false;
        await heute(tester, size: size, scale: scale, look: look);
        await check('heute');
        final all = AllTasksScreen(db: db, live: ValueNotifier(null), selected: true);
        await show(tester, all, find.text('1 Aufgabe'), size: size, scale: scale, look: look);
        await tester.scrollUntilVisible(find.text('Erledigte zeigen'), 100, scrollable: find.byType(Scrollable).first);
        await tap(tester, find.text('Erledigte zeigen'));
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -600));
        await tester.pumpAndSettle();
        await check('aufgaben');
        final next = find.text('Nächster Termin');
        await show(
          tester,
          AppointmentsScreen(db: db),
          find.text('Termin'),
          size: size,
          scale: scale,
          look: look,
        );
        await tester.scrollUntilVisible(next, 100, scrollable: find.byType(Scrollable).first);
        await check('termine');
        final tension = opener((context) => showTensionSheet(context, db));
        await show(tester, tension, find.text('auf'), size: size, scale: scale, look: look);
        await tester.tap(find.text('auf'));
        await until(tester, find.text('Speichern'));
        await tap(tester, find.text('90'));
        await tap(tester, find.text('Speichern'));
        await check('spannung');
        expect(find.text('Hilfe').hitTestable(), findsOneWidget);
        semantics.dispose();
      });
    }
  });

  testWidgets('die Art aus der Vorlage steht nicht ausgewählt da und bleibt gespeichert', (tester) async {
    final (prefs, task) = await run(tester, () async {
      final id = await db.saveTask(
        TasksCompanion(
          title: const Value('Lüften'),
          repeatKind: const Value(RepeatKind.daily),
          startDay: Value(today),
          proofMode: const Value(Proof.photo),
        ),
        const [],
      );
      return (await db.prefs(), await db.task(id));
    });
    await show(
      tester,
      opener(
        (context) => Navigator.push<Object?>(
          context,
          MaterialPageRoute<Object?>(
            builder: (_) => EditorScreen(db: db, prefs: prefs, task: task),
          ),
        ),
      ),
      find.text('auf'),
    );
    await tester.tap(find.text('auf'));
    await until(tester, find.text('Aufgabe löschen'));
    await tester.enterText(field('Titel'), 'Stoßlüften');
    await tester.pump();
    await tap(tester, find.text('Speichern'));
    final saved = await run(tester, () => db.task(task.id));
    expect((saved.title, saved.proofMode), ('Stoßlüften', Proof.photo));

    final live = ValueNotifier<Today?>(await run(tester, () => loadToday(db, today)));
    addTearDown(live.dispose);
    await show(
      tester,
      opener((context) => showTokenSheet(context, live, (day) => tokenActions(db, day))),
      find.text('auf'),
    );
    await tester.tap(find.text('auf'));
    await until(tester, find.text('Tokens'));
    expect(
      find.text('Jede erledigte Aufgabe bringt 1 Punkt, mit Nachweis 2. Höchstens ein Token pro Tag.'),
      findsOneWidget,
    );
  });
}
