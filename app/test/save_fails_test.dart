import 'dart:async';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/semantics.dart' show SemanticsAction;
import 'package:flutter/services.dart' show TextInputAction, rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/money.dart';
import 'package:schritt/features/food/in_shop_screen.dart' show askShop;
import 'package:schritt/features/food/link_sheet.dart' show showLinkSheet;
import 'package:schritt/features/history/anxiety_sheet.dart';
import 'package:schritt/features/history/appointments_screen.dart';
import 'package:schritt/features/history/day_fields.dart' show askWeight;
import 'package:schritt/features/history/evening_check.dart' show showEveningCheck;
import 'package:schritt/features/history/labels.dart' show takeawayQuestion;
import 'package:schritt/features/history/sleep_diary.dart' show nightQuestion, showSleepDiary;
import 'package:schritt/features/household/setup_screen.dart';
import 'package:schritt/features/journey/journey_sheet.dart' show showJourneySheet;
import 'package:schritt/features/meds/med_editor_screen.dart';
import 'package:schritt/features/meds/side_effect_sheet.dart';
import 'package:schritt/features/money/item_editor.dart';
import 'package:schritt/features/money/sheets.dart' show showExpenseSheet;
import 'package:schritt/features/plants/plant_editor.dart';
import 'package:schritt/features/plants/plants.dart' show loadPlantKinds;
import 'package:schritt/features/settings/backup_sheet.dart' show showBackupSheet;
import 'package:schritt/features/shell/camera_screen.dart' show PhotoKit;
import 'package:schritt/features/sleep/rules.dart' show showRules;
import 'package:schritt/features/tasks/editor_screen.dart';
import 'package:schritt/features/therapy/name_list.dart' show AddName;
import 'package:schritt/features/therapy/session_sheet.dart';
import 'package:schritt/features/therapy/situation_sheet.dart';
import 'package:schritt/features/therapy/tension_sheet.dart';
import 'package:schritt/features/therapy/therapy_settings.dart';
import 'package:schritt/features/today/onboarding.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/today/token_sheet.dart';
import 'package:schritt/features/week_plan/week_row_sheet.dart';
import 'package:schritt/src/rust/api/money.dart' show MoneyFlow;
import 'package:schritt/src/rust/api/tasks.dart' show RepeatKind;
import 'package:schritt/src/rust/api/therapy.dart' show ApptKind, SleepTimes;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart' show FakeLens, FakeRecipes, FakeWaker, bareDb, settled;
import 'pictures.dart';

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
    await db.setGoal(1, daysBefore(today, 30));
    await db.savePrefs(const SettingsCompanion(onboarded: Value(true)));
    rootBundle.clear();
  });
  tearDown(() => db.close());

  Future<T> run<T>(WidgetTester tester, Future<T> Function() then) async => (await tester.runAsync(then)) as T;

  Future<void> block(WidgetTester tester, String on, String table) => run(
    tester,
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );
  Future<void> unblock(WidgetTester tester) => run(tester, () => db.customStatement('DROP TRIGGER voll'));

  Future<int> rows(WidgetTester tester, String table) =>
      run(tester, () async => (await db.customSelect('SELECT count(*) AS n FROM $table').getSingle()).read<int>('n'));

  Future<void> until(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 50 && finder.evaluate().isEmpty; i++) {
      await settled(tester, db);
    }
    expect(finder, findsWidgets);
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await settled(tester, db);
  }

  Future<void> open(
    WidgetTester tester,
    Future<Object?> Function(BuildContext) then,
    Finder ready, {
    Size size = const Size(400, 3000),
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
          theme: buildTheme(look),
          supportedLocales: const [Locale('de')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(onPressed: () => then(context), child: const Text('auf')),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('auf'));
    await until(tester, ready);
  }

  Future<Object?> push(BuildContext context, Widget page) =>
      Navigator.push<Object?>(context, MaterialPageRoute<Object?>(builder: (_) => page));

  Future<Completer<void>> hold(WidgetTester tester) => run(tester, () async {
    final begun = Completer<void>(), go = Completer<void>();
    unawaited(
      db.transaction(() async {
        await db.customSelect('SELECT 1').get();
        begun.complete();
        await go.future;
      }),
    );
    await begun.future;
    return go;
  });

  Finder field(String label) => find.descendant(
    of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label),
    matching: find.byType(TextField),
  );
  Finder spoken(String label) => find.ancestor(
    of: find.byWidgetPredicate((w) => w is Text && w.semanticsLabel == label),
    matching: find.byType(ChoiceChip),
  );
  final save = find.widgetWithText(FilledButton, 'Speichern');

  Future<String> med() => db.saveMed(
    MedsCompanion(name: const Value('Hausmittel'), perIntake: const Value(1), startDay: Value(daysBefore(today, 9))),
    [8 * 60],
  );
  Future<Appointment> appt(int back, {String title = 'Therapie'}) async {
    final d = DateTime.parse(daysBefore(today, back));
    final id = await db.saveAppointment(title: title, at: DateTime(d.year, d.month, d.day, 14), kind: ApptKind.therapy);
    return db.appointment(id);
  }

  Future<void> night() {
    final up = DateTime.parse('${today}T07:00:00').millisecondsSinceEpoch;
    return db.saveSleepDiary(today, SleepTimes(bedAtMs: up - 480 * 60000, upAtMs: up, minutes: 480));
  }

  // Satz da, Eingabe da, Knopf frei, danach klappt derselbe Knopf
  Future<void> failsOnce(
    WidgetTester tester, {
    required String on,
    required String table,
    required Finder kept,
    Finder? press,
  }) async {
    final button = press ?? save;
    await block(tester, on, table);
    await tap(tester, button);
    expect(tester.takeException(), isNull);
    expect(find.text(notSaved), findsOneWidget);
    expect(kept, findsOneWidget);
    expect(tester.widget<ButtonStyleButton>(button).onPressed, isNotNull);
    await unblock(tester);
    await tap(tester, button);
    expect(kept, findsNothing);
  }

  group('Speichern scheitert einmal', () {
    testWidgets('Angst', (tester) async {
      await open(tester, (context) => showAnxietySheet(context, db), save);
      await tap(tester, spoken('Stärke 6'));
      await tester.enterText(field('Auslöser'), 'Aufzug');
      await failsOnce(tester, on: 'INSERT', table: 'anxiety_log', kept: find.text('Aufzug'));
      expect((await run(tester, () => db.anxietyBetween(daysBefore(today, 1), today))).single.strength, 6);
    });

    testWidgets('Spannung, auch beim Zurücknehmen', (tester) async {
      await open(tester, (context) => showTensionSheet(context, db), save);
      await tap(tester, find.text('40'));
      await failsOnce(tester, on: 'INSERT', table: 'tension_log', kept: find.text('Spannung von 0 bis 100'));
      expect(find.text('Eingetragen.'), findsOneWidget);
      await block(tester, 'UPDATE', 'tension_log');
      await tap(tester, find.text('Rückgängig'));
      expect(tester.takeException(), isNull);
      expect(find.text('Eingetragen.'), findsOneWidget);
      expect(find.text(notSaved), findsOneWidget);
      await unblock(tester);
      await tap(tester, find.text('Rückgängig'));
      expect(save, findsOneWidget);
      expect(await run(tester, () => db.tensionBetween(daysBefore(today, 1), today)), isEmpty);
    });

    testWidgets('Situation', (tester) async {
      await open(tester, (context) => showSituationSheet(context, db), save);
      await tester.enterText(field('Situation'), 'Streit am Telefon');
      await tester.pump();
      await failsOnce(tester, on: 'INSERT', table: 'situations', kept: find.text('Streit am Telefon'));
      expect(await rows(tester, 'situations'), 1);
    });

    testWidgets('Nebenwirkung', (tester) async {
      await run(tester, med);
      await open(tester, (context) => showSideEffectSheet(context, db), save);
      await tester.enterText(field('Was merkst du?'), 'Ohrensausen');
      await tester.pump();
      await tap(tester, find.text('leicht'));
      await failsOnce(tester, on: 'INSERT', table: 'side_effects', kept: find.widgetWithText(TextField, 'Ohrensausen'));
      expect(await rows(tester, 'side_effects'), 1);
    });

    testWidgets('Zwei Nebenwirkungen: klappt die zweite nicht, steht auch die erste nicht da', (tester) async {
      await run(tester, med);
      await open(tester, (context) => showSideEffectSheet(context, db), save);
      for (final what in ['Ohrensausen', 'Schwindel']) {
        await tester.enterText(field('Was merkst du?'), what);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pump();
        await tap(tester, spoken('$what: mittel'));
      }
      await run(
        tester,
        () => db.customStatement(
          "CREATE TRIGGER voll BEFORE INSERT ON side_effects WHEN NEW.what = 'Schwindel' "
          "BEGIN SELECT RAISE(ABORT, 'voll'); END",
        ),
      );
      await tap(tester, save);
      expect(find.text(notSaved), findsOneWidget);
      expect(await rows(tester, 'side_effects'), 0);
      await unblock(tester);
      await tap(tester, save);
      expect(await rows(tester, 'side_effects'), 2);
    });

    testWidgets('Angst und Situation ergänzen', (tester) async {
      final (fear, scene) = await run(tester, () async {
        await db.addAnxiety(at: DateTime.now(), strength: 6);
        await db.addSituation(at: DateTime.now(), situation: 'Streit am Telefon');
        return (
          (await db.anxietyBetween(daysBefore(today, 1), today)).single,
          (await db.situationsBetween(daysBefore(today, 1), today)).single,
        );
      });
      await open(tester, (context) => showAnxietySheet(context, db, row: fear), save);
      await tester.enterText(field('Was hat geholfen?'), 'Fenster auf');
      await tester.pump();
      await failsOnce(tester, on: 'UPDATE', table: 'anxiety_log', kept: find.text('Fenster auf'));
      await open(tester, (context) => showSituationSheet(context, db, row: scene), save);
      await tester.enterText(field('Gedanke'), 'Ich schaff das');
      await tester.pump();
      await failsOnce(tester, on: 'UPDATE', table: 'situations', kept: find.text('Ich schaff das'));
      expect(
        (await run(tester, () => db.situationsBetween(daysBefore(today, 1), today))).single.thought,
        'Ich schaff das',
      );
    });

    testWidgets('Termin anlegen und löschen', (tester) async {
      await open(tester, (context) => showAppointmentSheet(context, db), save);
      await tester.enterText(field('Titel'), 'Dr. Berg');
      await tester.pump();
      await failsOnce(tester, on: 'INSERT', table: 'appointments', kept: find.text('Dr. Berg'));
      final saved = (await run(tester, db.liveAppointments)).single;
      final delete = find.text('Termin löschen');
      await open(tester, (context) => showAppointmentSheet(context, db, appt: saved), delete);
      await failsOnce(
        tester,
        on: 'UPDATE',
        table: 'appointments',
        kept: find.text('Dr. Berg'),
        press: find.ancestor(of: delete, matching: find.bySubtype<TextButton>()),
      );
      expect(await run(tester, db.liveAppointments), isEmpty);
    });

    testWidgets('Diagnose ändern und löschen', (tester) async {
      await run(
        tester,
        () => db.addDiagnoses([const DiagnosesCompanion(label: Value('Beispiel'), suspected: Value(false))]),
      );
      Future<void> edit() async {
        await open(
          tester,
          (context) => push(context, TherapySettingsScreen(db: db, boegen: () async => const [])),
          find.text('Beispiel'),
        );
        await tap(tester, find.text('Beispiel'));
        await until(tester, find.text('Diagnose löschen'));
      }

      await edit();
      await tester.enterText(field('Bezeichnung'), 'Beispiel zwei');
      await tester.pump();
      await failsOnce(tester, on: 'UPDATE', table: 'diagnoses', kept: field('Bezeichnung'));
      expect((await run(tester, db.liveDiagnoses)).single.label, 'Beispiel zwei');
      await open(
        tester,
        (context) => push(context, TherapySettingsScreen(db: db, boegen: () async => const [])),
        find.text('Beispiel zwei'),
      );
      await tap(tester, find.text('Beispiel zwei'));
      final delete = find.text('Diagnose löschen');
      await until(tester, delete);
      await failsOnce(
        tester,
        on: 'UPDATE',
        table: 'diagnoses',
        kept: field('Bezeichnung'),
        press: find.ancestor(of: delete, matching: find.bySubtype<TextButton>()),
      );
      expect(await run(tester, db.liveDiagnoses), isEmpty);
    });

    testWidgets('Medikament speichern und absetzen', (tester) async {
      final id = await run(tester, med);
      final row = await run(tester, () => db.med(id));
      await open(tester, (context) => push(context, MedEditorScreen(db: db, med: row)), save);
      await tester.enterText(field('Name'), 'Hausmittel neu');
      await tester.pump();
      await failsOnce(tester, on: 'UPDATE', table: 'meds', kept: find.text('Hausmittel neu'));
      final stop = find.text('Absetzen');
      await open(tester, (context) => push(context, MedEditorScreen(db: db, med: row)), stop);
      await failsOnce(
        tester,
        on: 'UPDATE',
        table: 'meds',
        kept: field('Name'),
        press: find.ancestor(of: stop, matching: find.bySubtype<TextButton>()),
      );
      expect(await run(tester, db.liveMeds), isEmpty);
    });

    testWidgets('Rückblick auf die Stunde', (tester) async {
      final past = await run(tester, () => appt(1));
      await open(tester, (context) => showSessionSheet(context, db, past), save);
      await tester.enterText(field(takeawayQuestion), 'Kleine Schritte');
      await tester.pump();
      await failsOnce(tester, on: 'INSERT', table: 'session_reviews', kept: find.text('Kleine Schritte'));
      expect((await run(tester, () => db.sessionReview(past.id)))!.takeaway, 'Kleine Schritte');
    });

    testWidgets('Abend-Check mit eigenem Wort und eigenen Zeichen', (tester) async {
      final done = find.widgetWithText(FilledButton, 'Fertig');
      await open(tester, (context) => showEveningCheck(context, db, today), done);
      await tap(tester, find.text('schwer'));
      await tap(tester, find.text('Ein Wort dazu'));
      await tester.enterText(find.byType(TextField), 'zäh');
      await tester.pump();
      await failsOnce(tester, on: 'INSERT', table: 'moods', kept: find.text('zäh'), press: done);
      expect(find.text('Eingetragen.'), findsOneWidget);
      expect((await run(tester, () => db.dayLog(today))).$1!.word, 'zäh');
      await tap(tester, find.text('Rückgängig'));
      expect((await run(tester, () => db.dayLog(today))).$1, isNull);
    });

    testWidgets('Schlaftagebuch ändern und löschen', (tester) async {
      await run(tester, night);
      Future<void> diary() => open(tester, (context) => showSleepDiary(context, db, today, onUndo: () {}), save);
      await diary();
      await tap(tester, find.byTooltip('Einmal mehr wach'));
      await failsOnce(tester, on: 'UPDATE', table: 'sleep', kept: find.text('1-mal'));
      expect((await run(tester, () => db.dayLog(today))).$2!.wakings, 1);
      await diary();
      final delete = find.text('Eintrag löschen');
      await failsOnce(
        tester,
        on: 'UPDATE',
        table: 'sleep',
        kept: find.text(nightQuestion),
        press: find.ancestor(of: delete, matching: find.bySubtype<TextButton>()),
      );
      expect((await run(tester, () => db.dayLog(today))).$2, isNull);
      await tap(tester, find.text('Rückgängig'));
      expect((await run(tester, () => db.dayLog(today))).$2!.wakings, 1);
    });

    testWidgets('Räume auswählen', (tester) async {
      await open(tester, (context) => push(context, SetupScreen(db: db)), find.text('Bad'));
      await tap(tester, find.text('Bad'));
      await failsOnce(
        tester,
        on: 'INSERT',
        table: 'rooms',
        kept: find.byType(SetupScreen),
        press: find.widgetWithText(FilledButton, 'Fertig'),
      );
      expect(await rows(tester, 'rooms'), 1);
    });

    testWidgets('Erster Start', (tester) async {
      await run(tester, () => db.savePrefs(const SettingsCompanion(onboarded: Value(false))));
      final go = find.byType(FilledButton);
      await open(tester, (context) => push(context, Onboarding(db: db)), go);
      await block(tester, 'UPDATE', 'settings');
      await tap(tester, go.last);
      expect(tester.takeException(), isNull);
      expect(find.text(notSaved), findsOneWidget);
      expect(tester.widget<FilledButton>(go.last).onPressed, isNotNull);
      await unblock(tester);
      await tap(tester, go.last);
      expect((await run(tester, db.prefs)).onboarded, isTrue);
    });

    testWidgets('Ruhetag nehmen', (tester) async {
      final live = ValueNotifier<Today?>(await run(tester, () => loadToday(db, today)));
      addTearDown(live.dispose);
      TokenActions act(String day) => tokenActions(db, day);
      await open(
        tester,
        (context) => showTokenSheet(context, live, act, askToday: true),
        find.text('Heute geht nichts'),
      );
      final yes = find.byType(FilledButton);
      await block(tester, 'INSERT', 'token_events');
      await tap(tester, yes);
      expect(tester.takeException(), isNull);
      expect(find.text(notSaved), findsOneWidget);
      expect(tester.widget<FilledButton>(yes).onPressed, isNotNull);
      await unblock(tester);
      await tap(tester, yes);
      expect(find.text('Heute geht nichts'), findsNothing);
    });
  });

  group('Zurück, während gespeichert wird', () {
    // hinter dieser Transaktion wartet jedes Schreiben
    // nicht über settled: das wartet auf die Datenbank, und die gibt der Editor erst nach einem pump frei
    Future<void> release(WidgetTester tester, Completer<void> go, Finder there) async {
      go.complete();
      for (var i = 0; i < 50 && there.evaluate().isNotEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await settled(tester, db);
    }

    // weder zu noch gefragt, danach steht der Eintrag genau einmal da
    Future<void> waits(WidgetTester tester, Finder button, {Finder? gone}) async {
      final go = await hold(tester);
      await tester.tap(button);
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Änderungen verwerfen?'), findsNothing);
      expect(button, findsOneWidget);
      // neben das Blatt getippt, auf einer Seite liegt dort nichts
      await tester.tapAt(const Offset(200, 4));
      await tester.pumpAndSettle();
      expect(find.text('Änderungen verwerfen?'), findsNothing);
      expect(button, findsOneWidget);
      await release(tester, go, gone ?? button);
      expect(tester.takeException(), isNull);
      expect(find.text(notSaved), findsNothing);
      expect(gone ?? button, findsNothing);
      // die Seite darunter ist noch da
      expect(find.text('auf'), findsOneWidget);
    }

    testWidgets('Angst', (tester) async {
      await open(tester, (context) => showAnxietySheet(context, db), save);
      await tap(tester, spoken('Stärke 6'));
      await waits(tester, save);
      expect(await rows(tester, 'anxiety_log'), 1);
    });

    testWidgets('Spannung', (tester) async {
      await open(tester, (context) => showTensionSheet(context, db), save);
      await tap(tester, find.text('40'));
      await waits(tester, save);
      expect(find.text('Eingetragen.'), findsOneWidget);
      expect(await rows(tester, 'tension_log'), 1);
    });

    testWidgets('Situation', (tester) async {
      await open(tester, (context) => showSituationSheet(context, db), save);
      await tester.enterText(field('Situation'), 'Streit am Telefon');
      await tester.pump();
      await waits(tester, save);
      expect(await rows(tester, 'situations'), 1);
    });

    testWidgets('Nebenwirkung', (tester) async {
      await run(tester, med);
      await open(tester, (context) => showSideEffectSheet(context, db), save);
      await tester.enterText(field('Was merkst du?'), 'Ohrensausen');
      await tester.pump();
      await tap(tester, find.text('leicht'));
      await waits(tester, save);
      expect(await rows(tester, 'side_effects'), 1);
    });

    testWidgets('Termin', (tester) async {
      await open(tester, (context) => showAppointmentSheet(context, db), save);
      await tester.enterText(field('Titel'), 'Dr. Berg');
      await tester.pump();
      await waits(tester, save);
      expect(await rows(tester, 'appointments'), 1);
    });

    testWidgets('Rückblick auf die Stunde', (tester) async {
      final past = await run(tester, () => appt(1));
      await open(tester, (context) => showSessionSheet(context, db, past), save);
      await tester.enterText(field(takeawayQuestion), 'Kleine Schritte');
      await tester.pump();
      await waits(tester, save);
      expect(await rows(tester, 'session_reviews'), 1);
    });

    testWidgets('Schlafregeln', (tester) async {
      await open(
        tester,
        (context) => showRules(context, const [], onSave: (rules) => db.addActivity(rules.single)),
        save,
      );
      expect(tester.getSemantics(find.byType(TextField)).label, 'Eigene Regel');
      await tester.enterText(find.byType(TextField), 'Fenster auf');
      await tester.pump();
      await waits(tester, save);
    });

    testWidgets('Medikament', (tester) async {
      final id = await run(tester, med);
      final row = await run(tester, () => db.med(id));
      await open(tester, (context) => push(context, MedEditorScreen(db: db, med: row)), save);
      await tester.enterText(field('Name'), 'Hausmittel neu');
      await tester.pump();
      await waits(tester, save);
      expect((await run(tester, db.liveMeds)).single.name, 'Hausmittel neu');
      expect(await rows(tester, 'meds'), 1);
    });

    testWidgets('Aufgabe', (tester) async {
      final prefs = await run(tester, db.prefs);
      await open(tester, (context) => push(context, EditorScreen(db: db, prefs: prefs)), save);
      await tester.enterText(find.byType(TextField).first, 'Müll rausbringen');
      await tester.pump();
      await waits(tester, save);
      expect(await rows(tester, 'tasks'), 1);
    });

    testWidgets('Aufgabe ohne Änderung', (tester) async {
      final prefs = await run(tester, db.prefs);
      final task = await run(tester, () async {
        await db.saveTask(
          TasksCompanion(
            title: const Value('Müll'),
            area: const Value(Area.haushalt),
            repeatKind: const Value(RepeatKind.daily),
            startDay: Value(today),
          ),
          const [],
        );
        return db.select(db.tasks).getSingle();
      });
      await open(tester, (context) => push(context, EditorScreen(db: db, prefs: prefs, task: task)), save);
      await waits(tester, save);
    });

    testWidgets('Pflanze', (tester) async {
      final kinds = await run(tester, loadPlantKinds);
      await open(
        tester,
        (context) => push(
          context,
          PlantEditor(
            db: db,
            kit: PhotoKit(waker: FakeWaker(), lens: FakeLens.new),
            kinds: kinds,
            day: today,
          ),
        ),
        save,
      );
      await tester.enterText(find.byType(TextField).first, 'Monstera');
      await tester.pump();
      await waits(tester, save);
      expect(await rows(tester, 'plants'), 1);
    });

    testWidgets('Posten im Geld', (tester) async {
      final item = await run(tester, () async {
        await db.putMoneyItem(
          const MoneyItemsCompanion(
            title: Value('Strom'),
            flow: Value(MoneyFlow.cost),
            cents: Value(4200),
            everyMonths: Value(1),
            anchorDay: Value('2026-12-15'),
          ),
        );
        return db.select(db.moneyItems).getSingle();
      });
      await open(
        tester,
        (context) => push(context, MoneyEditor(db: db, item: item, now: DateTime(2026, 12, 9, 12))),
        save,
      );
      await tester.enterText(find.byType(TextField).first, 'Strom neu');
      await tester.pump();
      await waits(tester, save);
      expect((await run(tester, () => db.select(db.moneyItems).getSingle())).title, 'Strom neu');
    });

    testWidgets('Räume', (tester) async {
      final ready = find.widgetWithText(FilledButton, 'Fertig');
      await open(tester, (context) => push(context, SetupScreen(db: db)), find.text('Bad'));
      await tap(tester, find.text('Bad'));
      await waits(tester, ready);
      expect(await rows(tester, 'rooms'), 1);
    });

    testWidgets('eigener Name in einer Liste', (tester) async {
      await open(
        tester,
        (context) => push(
          context,
          Scaffold(
            body: AddName(
              what: 'Eigene',
              spoken: 'Eigene Aktivität',
              hint: 'Name',
              ideas: const [],
              have: const [],
              onAdd: (name) => db.addActivity(name),
            ),
          ),
        ),
        find.text('Eigene'),
      );
      await tap(tester, find.text('Eigene'));
      await tester.enterText(find.byType(TextField), 'Puzzeln');
      await tester.pump();
      final go = await hold(tester);
      await tester.tap(find.text('Anlegen'));
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Änderungen verwerfen?'), findsNothing);
      expect(find.text('Puzzeln'), findsOneWidget);
      await release(tester, go, find.text('Puzzeln'));
      expect(find.text('Puzzeln'), findsNothing);
      expect(find.byType(AddName), findsOneWidget);
    });

    testWidgets('Abend-Check', (tester) async {
      final done = find.widgetWithText(FilledButton, 'Fertig');
      await open(tester, (context) => showEveningCheck(context, db, today), done);
      await tap(tester, find.text('schwer'));
      await waits(tester, done);
      expect(find.text('Eingetragen.'), findsOneWidget);
      expect(await rows(tester, 'moods'), 1);
    });

    testWidgets('Schlaftagebuch', (tester) async {
      await run(tester, night);
      await open(tester, (context) => showSleepDiary(context, db, today, onUndo: () {}), save);
      await tap(tester, find.byTooltip('Einmal mehr wach'));
      await waits(tester, save);
      expect(find.text('Eingetragen.'), findsOneWidget);
      expect((await run(tester, () => db.dayLog(today))).$2!.wakings, 1);
    });

    // eine Uhr darüber ginge nach dem Speichern statt des Blatts zu
    testWidgets('Schlaftagebuch, auf eine Uhrzeit getippt', (tester) async {
      final speech = tester.ensureSemantics();
      await run(tester, night);
      await open(tester, (context) => showSleepDiary(context, db, today, onUndo: () {}), save);
      await tap(tester, find.byTooltip('Einmal mehr wach'));
      final go = await hold(tester);
      await tester.tap(save);
      await tester.pump();
      await tester.tap(find.text('07:00'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.byType(TimePickerDialog), findsNothing);
      // TalkBack tippt nicht, es löst die Aktion aus
      final chip = tester.getSemantics(find.bySemanticsLabel(RegExp(r'07:00, ändern$')));
      expect(chip.getSemanticsData().hasAction(SemanticsAction.tap), isFalse);
      await release(tester, go, save);
      expect(find.text(notSaved), findsNothing);
      expect(save, findsNothing);
      expect(find.text('auf'), findsOneWidget);
      expect((await run(tester, () => db.dayLog(today))).$2!.wakings, 1);
      speech.dispose();
    });

    testWidgets('Angst, weitergetippt', (tester) async {
      await open(tester, (context) => showAnxietySheet(context, db), save);
      await tap(tester, spoken('Stärke 6'));
      await tester.enterText(field('Auslöser'), 'Aufzug');
      await tester.pump();
      expect(tester.testTextInput.hasAnyClients, isTrue);
      await block(tester, 'INSERT', 'anxiety_log');
      final go = await hold(tester);
      await tester.tap(save);
      await tester.pump();
      await tester.pump();
      expect(tester.testTextInput.hasAnyClients, isFalse);
      go.complete();
      await until(tester, find.text(notSaved));
      // nach dem Fehler geht es mit dem Getippten weiter
      await tester.enterText(field('Auslöser'), 'Aufzug im Amt');
      await tester.pump();
      await unblock(tester);
      await tap(tester, save);
      expect((await run(tester, () => db.anxietyBetween(daysBefore(today, 1), today))).single.trigger, 'Aufzug im Amt');
    });
  });

  group('liegt beim Speichern etwas darüber, geht nur das Blatt zu', () {
    Future<void> covered(WidgetTester tester, Finder press) async {
      final go = await hold(tester);
      await tester.tap(press);
      await tester.pump();
      final top = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(top.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Wecker')))));
      await tester.pump(const Duration(seconds: 1));
      go.complete();
      for (var i = 0; i < 10; i++) {
        await settled(tester, db);
      }
      expect(find.text('Wecker'), findsOneWidget);
      top.pop();
      await settled(tester, db);
      expect(press, findsNothing);
      expect(find.text('auf'), findsOneWidget);
    }

    testWidgets('Termin', (tester) async {
      await open(tester, (context) => showAppointmentSheet(context, db, title: 'Friseur'), save);
      await covered(tester, save);
    });

    testWidgets('Ausgabe', (tester) async {
      final enter = find.widgetWithText(FilledButton, 'Eintragen');
      await open(
        tester,
        (context) => showExpenseSheet(context, db, stand: null, now: DateTime(2027, 1, 12, 15)),
        enter,
      );
      await tester.enterText(find.byType(TextField).first, '12,50');
      await settled(tester, db);
      await covered(tester, enter);
    });
  });

  group('Wegwischen', () {
    Future<void> asksFirst(WidgetTester tester, Finder kept) async {
      await tester.binding.handlePopRoute();
      await settled(tester, db);
      expect(find.text('Änderungen verwerfen?'), findsOneWidget);
      await tap(tester, find.text('Weiter bearbeiten'));
      expect(kept, findsOneWidget);
      // neben das Blatt getippt
      await tester.tapAt(const Offset(200, 4));
      await settled(tester, db);
      await tap(tester, find.text('Verwerfen'));
      expect(kept, findsNothing);
    }

    Future<void> goes(WidgetTester tester) async {
      expect(save, findsOneWidget);
      await tester.binding.handlePopRoute();
      await settled(tester, db);
      expect(find.text('Änderungen verwerfen?'), findsNothing);
      expect(save, findsNothing);
    }

    testWidgets('Angst', (tester) async {
      await open(tester, (context) => showAnxietySheet(context, db), save);
      await goes(tester);
      await open(tester, (context) => showAnxietySheet(context, db), save);
      await tester.enterText(field('Was hat geholfen?'), 'Fenster auf');
      await tester.pump();
      await asksFirst(tester, find.text('Fenster auf'));
    });

    testWidgets('Gewicht', (tester) async {
      await open(tester, (context) => askWeight(context, null), save);
      await goes(tester);
      await open(tester, (context) => askWeight(context, null), save);
      await tester.enterText(find.byType(TextField), '70,5');
      await tester.pump();
      await asksFirst(tester, find.text('70,5'));
    });

    testWidgets('Laden: ein Tipp auf einen Vorschlag fragt nicht, ein getippter Name schon', (tester) async {
      final ready = find.text('Liste öffnen');
      await open(tester, (context) => askShop(context, db), ready);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Rewe'));
      await tester.binding.handlePopRoute();
      await settled(tester, db);
      expect(ready, findsNothing);
      await open(tester, (context) => askShop(context, db), ready);
      await tester.enterText(find.byType(TextField), 'Markt am Eck');
      await tester.pump();
      await asksFirst(tester, find.text('Markt am Eck'));
    });

    testWidgets('Adresse eines Rezepts', (tester) async {
      final ready = find.text('Kochrezept laden');
      await open(tester, (context) => showLinkSheet(context, FakeRecipes()), ready);
      await tester.enterText(find.byType(TextField), 'https://beispiel.de/suppe');
      await tester.pump();
      await asksFirst(tester, find.text('https://beispiel.de/suppe'));
    });

    testWidgets('eigenes Passwort der Sicherung', (tester) async {
      final ready = find.text('Eigenes Passwort nehmen');
      await open(tester, (context) => showBackupSheet(context, db), ready);
      await tap(tester, ready);
      await tester.enterText(find.byType(TextField), 'nur ein Beispiel');
      await tester.pump();
      await asksFirst(tester, find.text('nur ein Beispiel'));
    });

    testWidgets('eigenes Gericht im Wochenplan', (tester) async {
      final ready = find.text('Weglassen');
      await open(
        tester,
        (context) => showModalBottomSheet<RowChoice>(
          context: context,
          isScrollControlled: true,
          builder: (_) => const WeekRowSheet(title: 'Chili', line: 'Montag', days: [], others: [], dish: true),
        ),
        ready,
      );
      await tap(tester, find.text('Etwas anderes'));
      await tester.enterText(find.byType(TextField), 'Auflauf');
      await tester.pump();
      await asksFirst(tester, find.text('Auflauf'));
    });

    testWidgets('Schlaftagebuch, jede Angabe', (tester) async {
      await run(tester, night);
      Future<void> diary() => open(tester, (context) => showSleepDiary(context, db, today, onUndo: () {}), save);
      await diary();
      await goes(tester);
      for (final (press, kept) in [
        (find.byTooltip('Fünf Minuten mehr bis zum Einschlafen'), find.text('15 min')),
        (find.byTooltip('Einmal mehr wach'), find.text('1-mal')),
        (find.byTooltip('Fünf Minuten mehr wach gelegen'), find.text('10 min')),
        (find.text('etwas'), find.text(nightQuestion)),
      ]) {
        await diary();
        await tap(tester, press);
        await asksFirst(tester, kept);
      }
      // eine Uhrzeit bestätigt heißt: sie ist jetzt seine
      await diary();
      await tap(tester, find.text('07:00'));
      await tap(tester, find.text('OK'));
      await asksFirst(tester, find.text(nightQuestion));
      expect((await run(tester, () => db.dayLog(today))).$2!.latencyMin, isNull);
    });

    testWidgets('Spannung, Wert oder Uhrzeit', (tester) async {
      Future<void> sheet() => open(tester, (context) => showTensionSheet(context, db), save);
      await sheet();
      await goes(tester);
      for (final pick in ['40', 'Gestern']) {
        await sheet();
        await tap(tester, find.text(pick));
        await asksFirst(tester, find.text(pick));
      }
      // eingetragen ist eingetragen
      await sheet();
      await tap(tester, find.text('40'));
      await tap(tester, save);
      await tester.binding.handlePopRoute();
      await settled(tester, db);
      expect(find.text('Änderungen verwerfen?'), findsNothing);
      expect(find.text('Eingetragen.'), findsNothing);
    });

    testWidgets('Nebenwirkung', (tester) async {
      await run(tester, med);
      await open(tester, (context) => showSideEffectSheet(context, db), save);
      await goes(tester);
      await open(tester, (context) => showSideEffectSheet(context, db), save);
      await tester.enterText(field('Was merkst du?'), 'Ohrensausen');
      await tester.pump();
      await asksFirst(tester, find.widgetWithText(TextField, 'Ohrensausen'));
    });

    testWidgets('Termin', (tester) async {
      await open(tester, (context) => showAppointmentSheet(context, db, title: 'Friseur'), save);
      await goes(tester);
      await open(tester, (context) => showAppointmentSheet(context, db, title: 'Friseur'), save);
      await tester.enterText(field('Titel'), 'Dr. Berg');
      await tester.pump();
      await asksFirst(tester, find.text('Dr. Berg'));
    });
  });

  group('nach der Uhrzeit bleibt die Tastatur zu', () {
    Future<void> typeThenPick(WidgetTester tester, Finder text, Finder time) async {
      await tester.tap(text);
      await tester.enterText(text, 'Streit am Telefon');
      expect(tester.testTextInput.isVisible, isTrue);
      await tap(tester, time);
      Navigator.pop(tester.element(find.byType(TimePickerDialog)), const TimeOfDay(hour: 10, minute: 10));
      await settled(tester, db);
      expect(find.text('10:10'), findsOneWidget);
      expect(tester.testTextInput.isVisible, isFalse);
    }

    testWidgets('Aufgabe', (tester) async {
      final prefs = await run(tester, db.prefs);
      await open(tester, (context) => push(context, EditorScreen(db: db, prefs: prefs)), save);
      await typeThenPick(tester, find.byType(TextField).first, find.text('Uhrzeit wählen'));
    });

    testWidgets('Termin', (tester) async {
      await open(tester, (context) => showAppointmentSheet(context, db), save);
      await typeThenPick(tester, field('Titel'), find.textContaining(RegExp(r'^\d\d:00$')));
    });

    testWidgets('Situation', (tester) async {
      await open(tester, (context) => showSituationSheet(context, db, now: () => DateTime(2027, 1, 12, 15, 30)), save);
      await typeThenPick(tester, field('Situation'), find.text('15:30'));
    });
  });

  group('nach dem Datum bleibt die Tastatur zu', () {
    Future<void> typeThenPick(WidgetTester tester, Finder text, Finder day) async {
      await tester.tap(text);
      await tester.enterText(text, 'Kribbeln im Fuß');
      expect(tester.testTextInput.isVisible, isTrue);
      await tap(tester, day);
      Navigator.pop(tester.element(find.byType(DatePickerDialog)), DateTime.parse(daysBefore(today, 3)));
      await settled(tester, db);
      expect(find.byType(DatePickerDialog), findsNothing);
      expect(find.widgetWithText(TextField, 'Kribbeln im Fuß'), findsOneWidget);
      expect(tester.testTextInput.isVisible, isFalse);
    }

    testWidgets('Termin', (tester) async {
      final hourOn = DateTime.now().add(const Duration(hours: 1)).toIso8601String().substring(0, 10);
      await open(tester, (context) => showAppointmentSheet(context, db), save);
      await typeThenPick(tester, field('Titel'), find.text(dateLabel(hourOn)));
    });

    testWidgets('Nebenwirkung', (tester) async {
      await run(tester, med);
      await open(tester, (context) => showSideEffectSheet(context, db), save);
      await typeThenPick(tester, field('Was merkst du?'), find.text(dateLabel(today)));
    });

    testWidgets('Reise', (tester) async {
      await open(tester, (context) => showJourneySheet(context, db, today: today), save);
      await typeThenPick(tester, find.byType(TextField).first, find.text('Von'));
    });
  });

  testWidgets('Nebenwirkung: wann du die Praxis und wann du die 112 anrufst', (tester) async {
    await run(tester, med);
    await open(tester, (context) => showSideEffectSheet(context, db), save);
    expect(
      find.text(
        'Ist etwas stark oder macht es dir Sorgen, ruf in deiner Praxis an. Bei Fieber oder Hautausschlag '
        'ruf sofort dort an, auch wenn es leicht ist. Bei Atemnot, Brustschmerzen, Ohnmacht oder einem '
        'Krampfanfall ruf die 112. Setz das Medikament nicht allein ab.',
      ),
      findsOneWidget,
    );
  });

  for (final (kind, look, scale, size) in [
    ('hell', Brightness.light, 1.0, const Size(412, 892)),
    ('dunkel', Brightness.dark, 1.0, const Size(412, 892)),
    ('200', Brightness.light, 2.0, const Size(320, 640)),
  ]) {
    testWidgets('die drei Blätter mit Fehlersatz, $kind', (tester) async {
      final semantics = tester.ensureSemantics();
      await run(tester, med);
      for (final (name, table, sheet, fill) in [
        ('angst', 'anxiety_log', (BuildContext c) => showAnxietySheet(c, db), () => tap(tester, spoken('Stärke 6'))),
        (
          'nebenwirkung',
          'side_effects',
          (BuildContext c) => showSideEffectSheet(c, db),
          () async {
            await tester.enterText(field('Was merkst du?'), 'Ohrensausen');
            await tester.pump();
            await tap(tester, find.text('leicht'));
          },
        ),
        (
          'termin',
          'appointments',
          (BuildContext c) => showAppointmentSheet(c, db),
          () => tester.enterText(field('Titel'), 'Dr. Berg'),
        ),
      ]) {
        await open(tester, sheet, save, size: size, scale: scale, look: look);
        await fill();
        await tester.pump();
        await block(tester, 'INSERT', table);
        await tester.tap(save);
        await settled(tester, db);
        await unblock(tester);
        expect(tester.takeException(), isNull);
        expect(find.text(notSaved).hitTestable(), findsOneWidget);
        // halb aus dem Blatt gerollt zählt ein Chip als zu klein
        if (find.text('leicht').evaluate().isNotEmpty) {
          await Scrollable.ensureVisible(tester.element(find.widgetWithText(ChoiceChip, 'leicht')));
          await tester.pumpAndSettle();
        }
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await takePicture(tester, 'blatt_${name}_$kind');
      }
      semantics.dispose();
    });
  }
}
