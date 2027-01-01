import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/calendar/calendar.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/account/server_scope.dart';
import 'package:schritt/features/account/server_screen.dart';
import 'package:schritt/features/meds/med_editor_screen.dart';
import 'package:schritt/features/meds/meds_screen.dart';
import 'package:schritt/features/settings/area_row.dart';
import 'package:schritt/features/settings/areas_screen.dart';
import 'package:schritt/features/settings/backup_screen.dart';
import 'package:schritt/features/settings/calendar_screen.dart';
import 'package:schritt/features/settings/lock_settings_screen.dart';
import 'package:schritt/features/settings/look_screen.dart';
import 'package:schritt/features/settings/reminders_screen.dart';
import 'package:schritt/features/settings/settings_group.dart';
import 'package:schritt/features/settings/settings_screen.dart';
import 'package:schritt/features/therapy/questionnaires.dart';
import 'package:schritt/features/therapy/therapy_settings.dart';
import 'package:schritt/features/today/today.dart' show dayAndMonth, daysBefore;
import 'package:schritt/features/wake/wake_screen.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart';
import 'package:schritt/sync/link.dart';
import 'package:schritt/sync/store.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/update/update_run.dart';

import 'fake_link.dart';
import 'fakes.dart';
import 'keystore.dart';
import 'pictures.dart';

void main() {
  late AppDb db;
  late List<Bogen> boegen;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
    boegen = await testBoegen();
  });

  setUp(() async => db = await bareDb());
  tearDown(() => db.close());

  testWidgets('Darstellung wird gespeichert', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: LookScreen(db: db),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Darstellung'), findsOneWidget);

    await tester.tap(find.text('Hell'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect((await tester.runAsync(db.prefs))!.themeMode, Look.light);
    final picked = tester.widget<SegmentedButton<Look>>(find.byType(SegmentedButton<Look>));
    expect(picked.selected, {Look.light});
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pumpAndSettle();
    }
  }

  // einmal vorab gelesen, Dateizugriffe laufen in der Testuhr nicht weiter
  Future<List<Bogen>> forms() async => boegen;

  Future<void> show(WidgetTester tester, Widget page, {Brightness brightness = Brightness.light, Link? link}) async {
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          key: UniqueKey(),
          theme: buildTheme(brightness),
          locale: const Locale('de'),
          supportedLocales: const [Locale('de')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          builder: (_, child) =>
              link == null ? child! : ServerScope(link: link, unlocker: FakeUnlocker(), child: child!),
          home: page,
        ),
      ),
    );
    await settle(tester);
  }

  SettingsScreen all({UpdateRun? updates, FakeCalendars? calendars, FakeNotifier? notifier, Account? account}) =>
      SettingsScreen(
        db: db,
        notifier: notifier ?? FakeNotifier(),
        calendars: calendars ?? FakeCalendars(),
        unlocker: FakeUnlocker(),
        updates: updates,
        account: account,
        boegen: forms,
      );

  testWidgets('Sicherung und Export versprechen nicht mehr, als in den Dateien steht', (tester) async {
    await show(tester, all());
    await tester.scrollUntilVisible(find.text('Daten exportieren'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('Verschlüsselte Datei, mit Gesundheitsakte'), findsOneWidget);
    expect(find.textContaining('mit allem'), findsNothing);
  });

  testWidgets('Schalter schreibt remindersOn und blendet die Standardstufe aus', (tester) async {
    await show(tester, RemindersScreen(db: db, notifier: FakeNotifier()));
    expect(find.text('Für neue Aufgaben'), findsOneWidget);

    await tester.tap(find.text('Erinnerungen schicken'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect((await tester.runAsync(db.prefs))!.remindersOn, isFalse);
    expect(find.text('Für neue Aufgaben'), findsNothing);
  });

  testWidgets('Schalter „Stimmung“ und „Schlaf“ schreiben moodOn und sleepOn', (tester) async {
    await show(tester, AreasScreen(db: db, boegen: forms));
    for (final label in ['Stimmung', 'Schlaf']) {
      await tester.scrollUntilVisible(find.text(label), 200, scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(find.text(label));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
    }
    final prefs = (await tester.runAsync(db.prefs))!;
    expect((prefs.moodOn, prefs.sleepOn), (false, false));
  });

  testWidgets('Tagesfelder sind aus und schalten einzeln, das Schlaftagebuch hängt am Schlaf', (tester) async {
    tester.view.physicalSize = const Size(1080, 12000);
    addTearDown(tester.view.reset);
    await show(tester, AreasScreen(db: db, boegen: forms));
    Future<void> flip(String label) async {
      await tester.tap(find.text(label));
      await settle(tester);
    }

    Future<List<bool>> on() async {
      final p = (await tester.runAsync(db.prefs))!;
      return [p.sleepDiaryOn, p.consumptionOn, p.symptomsOn, p.bodyOn];
    }

    expect(await on(), [false, false, false, false]);
    await flip('Schlaftagebuch am Morgen');
    expect(await on(), [true, false, false, false]);
    await flip('Konsum');
    await flip('Beschwerden');
    await flip('Appetit und Gewicht');
    expect(await on(), [true, true, true, true]);
    await flip('Konsum');
    expect(await on(), [true, false, true, true]);

    await tester.tap(find.text('Schlaf'));
    await tester.pumpAndSettle();
    expect(find.text('Schlaftagebuch am Morgen'), findsNothing);
  });

  testWidgets('„Wochenrückblick“ schreibt weekReviewOn, die Belohnung wird beim Verlassen gespeichert', (tester) async {
    await tester.runAsync(() => db.saveReward(100, 'Zirkus'));
    await show(tester, AreasScreen(db: db, boegen: forms));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Wochenrückblick'), 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(find.text('Wochenrückblick'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Wochenrückblick'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect((await tester.runAsync(db.prefs))!.weekReviewOn, isFalse);

    final field = find.descendant(
      of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'Belohnung bei 30 Tagen'),
      matching: find.byType(TextField),
    );
    await tester.scrollUntilVisible(field, 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('Zirkus'), findsOneWidget);
    await tester.enterText(field, '  Kino ');
    FocusManager.instance.primaryFocus!.unfocus();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    final rows = (await tester.runAsync(db.milestoneRows))!;
    expect((rows[30]!.reward, rows[100]!.reward, rows[30]!.seenAt), ('Kino', 'Zirkus', null));
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('„Abgesetzt“ ist eingeklappt, „Wieder aufnehmen“ öffnet den neuen Eintrag, Schrift $scale', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.75;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final semantics = tester.ensureSemantics();
      Future<void> wait() async {
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
          await tester.pump();
        }
        await tester.pumpAndSettle();
      }

      final (old, stopped) = (await tester.runAsync(() async {
        final today = await db.today();
        await db.setMedsOn(true, today);
        final id = await db.saveMed(
          MedsCompanion(
            name: const Value('Captopril'),
            dose: const Value('25 mg'),
            perIntake: const Value(1),
            startDay: Value(daysBefore(today, 60)),
          ),
          [21 * 60],
        );
        await db
            .update(db.meds)
            .write(MedsCompanion(deletedDay: Value(daysBefore(today, 20)), deletedAt: Value(DateTime.now())));
        await db
            .into(db.meds)
            .insert(
              MedsCompanion.insert(
                id: newId(),
                name: 'Ibuprofen',
                dose: const Value('15 mg'),
                perIntake: 1,
                startDay: daysBefore(today, 60),
                deletedDay: Value(daysBefore(today, 40)),
                deletedAt: Value(DateTime(2026)),
                updatedAt: DateTime(2026),
              ),
            );
        return (id, daysBefore(today, 20));
      }))!;
      await show(tester, MedsScreen(db: db, live: ValueNotifier(null)));
      await wait();
      final list = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(find.text('Abgesetzt'), 200, scrollable: list);
      await tester.ensureVisible(find.text('Abgesetzt'));
      await tester.pumpAndSettle();
      expect(find.text('Captopril'), findsNothing);

      await tester.tap(find.text('Abgesetzt'));
      await tester.pumpAndSettle();
      expect(find.text('25 mg · abgesetzt am ${dayAndMonth(stopped)}'), findsOneWidget);
      // Kopfzeile, Einträge und Knöpfe sind für TalkBack einzelne Ziele
      expect(find.bySemanticsLabel('Abgesetzt'), findsOneWidget);
      expect(find.bySemanticsLabel('Captopril\n25 mg · abgesetzt am ${dayAndMonth(stopped)}'), findsOneWidget);
      final again = find.bySemanticsLabel('Captopril wieder aufnehmen');
      await tester.ensureVisible(find.text('Wieder aufnehmen').first);
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.widgetWithText(TextButton, 'Wieder aufnehmen').first).height,
        greaterThanOrEqualTo(48),
      );
      await tester.tap(again);
      await wait();

      final med = (await tester.runAsync(db.liveMeds))!.single;
      expect((med.restartOf, med.dose), (old, '25 mg'));
      expect(tester.widget<MedEditorScreen>(find.byType(MedEditorScreen)).med!.id, med.id);
      // der alte Bestand geht nicht mit, das Feld steht leer da
      final editor = find.descendant(of: find.byType(MedEditorScreen), matching: find.byType(Scrollable)).first;
      await tester.scrollUntilVisible(find.text('Stück, z. B. 28'), 200, scrollable: editor);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byType(BackButton));
      await wait();
      expect((await tester.runAsync(db.stoppedMeds))!.map((m) => m.name), ['Ibuprofen']);
      await tester.scrollUntilVisible(find.text('Captopril'), -100, scrollable: list);
      semantics.dispose();
    });
  }

  group('Auswahl und Diagnosen', () {
    final list = find.byType(Scrollable).first;
    final add = find.text('Diagnosen auswählen');

    Future<void> open(WidgetTester tester) async {
      rootBundle.clear();
      await show(tester, TherapySettingsScreen(db: db, boegen: forms));
      for (var i = 0; i < 20 && find.text('Diagnosen').evaluate().isEmpty; i++) {
        await settle(tester);
      }
    }

    Future<void> tap(WidgetTester tester, Finder finder) async {
      await tester.scrollUntilVisible(finder, 200, scrollable: list);
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await settle(tester);
    }

    testWidgets('Fragebögen an wählt den Kern, eine eigene Auswahl bleibt', (tester) async {
      await open(tester);
      expect(find.textContaining('WHO-5'), findsNothing);
      await tap(tester, find.text('Fragebögen'));
      var prefs = (await tester.runAsync(db.prefs))!;
      expect(prefs.questionnairesOn, isTrue);
      expect(pickedBoegen(prefs), coreBoegen);

      await tap(tester, find.text('Depression (PHQ-9)'));
      await tap(tester, find.text('Fragebögen'));
      await tap(tester, find.text('Fragebögen'));
      prefs = (await tester.runAsync(db.prefs))!;
      expect(pickedBoegen(prefs), ['who5', 'gad7']);
    });

    testWidgets('nach dem Schließen steht die gespeicherte Auswahl da, nicht die von vorher', (tester) async {
      await tester.runAsync(
        () => db.savePrefs(
          const SettingsCompanion(questionnairesOn: Value(true), questionnaires: Value('["who5","phq9","gad7"]')),
        ),
      );
      await open(tester);
      await tap(tester, find.text('Depression (PHQ-9)'));
      await tester.pumpWidget(const SizedBox());
      expect(find.byType(TherapySettings), findsNothing);

      await open(tester);
      await tap(tester, find.text('Angst (GAD-7)'));
      expect(pickedBoegen((await tester.runAsync(db.prefs))!), ['who5']);
    });

    testWidgets('ein gewählter Bogen ohne Datei lässt sich abwählen', (tester) async {
      await tester.runAsync(
        () => db.savePrefs(
          const SettingsCompanion(questionnairesOn: Value(true), questionnaires: Value('["who5","pcl5"]')),
        ),
      );
      await open(tester);
      await tap(tester, find.text('PCL5'));
      expect(pickedBoegen((await tester.runAsync(db.prefs))!), ['who5']);
      // bleibt bis zum nächsten Öffnen stehen, damit ein Fehltipp zurückzunehmen ist
      await tap(tester, find.text('PCL5'));
      expect(pickedBoegen((await tester.runAsync(db.prefs))!), ['who5', 'pcl5']);
    });

    testWidgets('ADHS ohne Bogen, Generalisierte Angst schlägt GAD-7 vor, Löschen mit Rückgängig', (tester) async {
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(questionnairesOn: Value(true))));
      await open(tester);
      await tap(tester, add);
      for (final label in ['ADHS', 'Generalisierte Angst', 'Depression', 'Depression']) {
        await tester.tap(find.widgetWithText(FilterChip, label));
        await tester.pump();
      }
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect(find.text('2 Diagnosen eingetragen.'), findsOneWidget);
      expect(find.text('Für ADHS gibt es in Kriegich noch keinen Fragebogen.'), findsOneWidget);
      expect(find.text('Vorgeschlagen: Angst'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Angst (GAD-7)'), 200, scrollable: list);
      expect(find.textContaining('vorgeschlagen bei Generalisierte Angst'), findsOneWidget);
      // der vorgeschlagene steht vor dem Kern
      expect(
        tester.getTopLeft(find.text('Angst (GAD-7)')).dy,
        lessThan(tester.getTopLeft(find.text('Wohlbefinden (WHO-5)')).dy),
      );

      await tester.scrollUntilVisible(find.text('ADHS'), -200, scrollable: list);
      await tap(tester, find.text('ADHS'));
      await tester.ensureVisible(find.text('Diagnose löschen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Diagnose löschen'));
      await settle(tester);
      expect(find.text('ADHS'), findsNothing);
      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect(find.text('ADHS'), findsOneWidget);
    });

    for (final on in [false, true]) {
      testWidgets('TalkBack: Überschrift und Diagnose sind eigene Knoten, Fragebögen ${on ? 'an' : 'aus'}', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        await tester.runAsync(() async {
          await db.savePrefs(SettingsCompanion(questionnairesOn: Value(on)));
          await db.saveDiagnose(
            const DiagnosesCompanion(key: Value('adhd'), label: Value('ADHS'), suspected: Value(false)),
          );
        });
        await open(tester);
        await tester.ensureVisible(find.text('ADHS'));
        await tester.pumpAndSettle();
        final heading = find.semantics.byLabel('Diagnosen').evaluate().single;
        expect(heading, isSemantics(isHeader: true, isButton: false, hasTapAction: false));
        final row = find.semantics
            .byLabel(on ? 'ADHS\nFür ADHS gibt es in Kriegich noch keinen Fragebogen.' : 'ADHS')
            .evaluate()
            .single;
        expect(row, isSemantics(isButton: true, hasTapAction: true));
        semantics.dispose();
      });
    }

    testWidgets('mehrere Diagnosen auf einmal, Rückgängig nimmt alle zurück', (tester) async {
      await open(tester);
      await tap(tester, add);
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
      for (final label in ['Depression', 'Soziale Angst']) {
        await tester.tap(find.widgetWithText(FilterChip, label));
        await tester.pump();
      }
      await tester.enterText(find.byType(TextField), 'Heuschnupfen');
      await tester.pump();
      // ein Tipp daneben wirft die Auswahl nicht weg
      await tester.tapAt(const Offset(20, 20));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Weiter bearbeiten'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      final rows = (await tester.runAsync(db.liveDiagnoses))!;
      expect(
        {for (final r in rows) (r.key, r.label)},
        {('depression', 'Depression'), ('social', 'Soziale Angst'), (null, 'Heuschnupfen')},
      );

      // was schon eingetragen ist, steht nicht noch einmal zur Wahl
      await tap(tester, add);
      expect(find.widgetWithText(FilterChip, 'Depression'), findsNothing);
      expect(find.widgetWithText(FilterChip, 'Panikstörung'), findsOneWidget);
      Navigator.of(tester.element(find.byType(FilterChip).first)).pop();
      await settle(tester);

      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect(await tester.runAsync(db.liveDiagnoses), isEmpty);
    });

    testWidgets('eigene Diagnose mit Verdacht und Code, ohne Vorschlag', (tester) async {
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(questionnairesOn: Value(true))));
      await open(tester);
      await tap(tester, add);
      await tester.enterText(find.byType(TextField), 'Heuschnupfen');
      await tester.pump();
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      await tap(tester, find.text('Heuschnupfen'));
      Finder field(String label) => find.descendant(
        of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label),
        matching: find.byType(TextField),
      );
      expect(tester.widget<TextField>(field('Bezeichnung')).controller!.text, 'Heuschnupfen');
      await tester.enterText(field('ICD-Code'), 'J30.1');
      await tester.ensureVisible(find.text('Verdacht'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Verdacht'));
      await tester.ensureVisible(find.text('Speichern'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect(find.text('Verdacht · J30.1'), findsOneWidget);
      final row = (await tester.runAsync(db.liveDiagnoses))!.single;
      expect((row.key, row.label, row.icd, row.suspected), (null, 'Heuschnupfen', 'J30.1', true));
    });
  });

  testWidgets('im Debug-Build stehen unten die Testdaten-Knöpfe', (tester) async {
    await show(tester, all());
    await tester.scrollUntilVisible(
      find.text('Testdaten für 365 Tage'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Testdaten für 90 Tage'), findsOneWidget);
  });

  testWidgets('gleiche Zeit für Anfang und Ende der Ruhezeit wird abgelehnt', (tester) async {
    await show(tester, RemindersScreen(db: db, notifier: FakeNotifier()));
    await tester.tap(find.text('bis 08:00'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.keyboard_outlined));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '22');
    await tester.tap(find.text('OK'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    expect(find.textContaining('Anfang und Ende brauchen verschiedene Uhrzeiten.'), findsOneWidget);
    expect(find.text('bis 08:00'), findsOneWidget);
    expect((await tester.runAsync(db.prefs))!.quietToMin, 8 * 60);
  });

  testWidgets('Wecker: klemmt locked(), steht der nächste Termin trotzdem da', (tester) async {
    await tester.runAsync(() async {
      final t = await db.saveTarget(
        name: 'Kaffeemaschine',
        refs: [
          for (var i = 0; i < 3; i++)
            RefDraft(
              id: newId(),
              thumbPath: 'wake/thumbs/k$i.jpg',
              embedding: Float32List.fromList([i.toDouble(), 1, 2]),
              model: 'mnv2-1',
            ),
        ],
        threshold: 0.7,
      );
      await db.saveAlarm(
        AlarmsCompanion(timeMin: const Value(6 * 60 + 30), weekdays: const Value(127), targetId: Value(t)),
      );
    });
    await show(
      tester,
      WakeScreen(
        db: db,
        notifier: FakeNotifier(),
        waker: FakeWaker()..lockedFails = true,
        vision: FakeVision(),
        arm: () async => true,
      ),
    );
    expect(find.textContaining(',\nin '), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('„Daten“ und „Updates“ stehen unten, ohne Adresse fehlen die Updates', (tester) async {
    await show(tester, all());
    await tester.scrollUntilVisible(find.text('Sicherung'), 300, scrollable: find.byType(Scrollable).first);
    expect(find.text('Daten'), findsOneWidget);
    expect(find.text('Updates'), findsNothing);
    await tester.tap(find.text('Sicherung'));
    await settle(tester);
    expect(find.byType(BackupScreen), findsOneWidget);
    expect(find.text('Sicherung speichern'), findsOneWidget);

    final run = UpdateRun(FakeUpdater());
    addTearDown(run.dispose);
    await show(tester, all(updates: run));
    await tester.scrollUntilVisible(find.text('Updates'), 300, scrollable: find.byType(Scrollable).first);
    expect(find.text('Version 1.0.12'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Updates')).dy, greaterThan(tester.getTopLeft(find.text('Sicherung')).dy));
    await tester.ensureVisible(find.text('Updates'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Updates'));
    await settle(tester);
    // die Suche beginnt erst auf Tipp
    expect(run.stage, isA<Idle>());
    await tester.tap(find.text('Nach Update suchen'));
    await tester.pumpAndSettle();
    expect(find.text('Version 1.0.13 ist da.'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await settle(tester);
    expect(find.text('Version 1.0.13 ist da'), findsOneWidget);
  });

  String? status(WidgetTester tester, String name) =>
      tester.widget<SettingsRow>(find.widgetWithText(SettingsRow, name)).status;

  testWidgets('„Abend-Check“ sagt einmal, was „aus“ heißt, TalkBack hört es an jedem Schalter', (tester) async {
    tester.view.physicalSize = const Size(1080, 12000);
    addTearDown(tester.view.reset);
    final semantics = tester.ensureSemantics();
    await show(tester, AreasScreen(db: db, boegen: forms));
    expect(find.text('Aus heißt: Der Abend-Check fragt nicht danach.'), findsOneWidget);
    expect(find.text('Koffein, Alkohol, Nikotin'), findsOneWidget);
    for (final name in [
      'Stimmung',
      'Schlaf',
      'Schlaftagebuch am Morgen',
      'Konsum',
      'Beschwerden',
      'Appetit und Gewicht',
    ]) {
      final row = tester.getSemantics(find.widgetWithText(SwitchListTile, name));
      expect(row.label, matches('^$name\\W+Aus heißt: '), reason: name);
    }
    expect(find.descendant(of: find.widgetWithText(AreaRow, 'Schlaf'), matching: find.byType(Text)), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('„x von y an“ zählt genau die Schalter unter „Bereiche“', (tester) async {
    tester.view.physicalSize = const Size(720, 12000);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    for (final change in const [
      SettingsCompanion(),
      SettingsCompanion(apptsOn: Value(true), sessionOn: Value(true), homeworkOn: Value(true)),
      SettingsCompanion(sleepOn: Value(false), sleepDiaryOn: Value(true), consumptionOn: Value(true)),
      SettingsCompanion(apptsOn: Value(false), ratingsOn: Value(true), bodyOn: Value(true)),
      SettingsCompanion(questionnairesOn: Value(true)),
    ]) {
      await tester.runAsync(() => db.savePrefs(change));
      for (final load in [forms, () async => const <Bogen>[]]) {
        await show(tester, AreasScreen(db: db, boegen: load));
        final shown = [for (final row in tester.widgetList<AreaRow>(find.byType(AreaRow))) row.on];
        final counted = await tester.runAsync(() async => areasOn(db, await db.prefs(), load));
        expect(counted, (shown.where((on) => on).length, shown.length));
      }
    }
  });

  testWidgets('jede Zeile öffnet ihre Unterseite und zeigt danach den neuen Stand', (tester) async {
    tester.view.physicalSize = const Size(1080, 12000);
    addTearDown(tester.view.reset);
    await show(tester, all());
    expect(status(tester, 'Erinnerungen'), 'An · Ruhe von 22:00 bis 08:00');
    expect(status(tester, 'Kalender'), 'Aus');
    expect(status(tester, 'Aussehen'), 'System');
    expect(status(tester, 'Sperre'), 'Aus');
    final areas = status(tester, 'Bereiche');
    for (final (name, page, tap) in [
      ('Erinnerungen', RemindersScreen, 'Erinnerungen schicken'),
      ('Bereiche', AreasScreen, 'Schlaf'),
      ('Kalender', CalendarScreen, 'Kalender in Kriegich'),
      ('Aussehen', LookScreen, 'Dunkel'),
      ('Sperre', LockSettingsScreen, 'Kriegich sperren'),
    ]) {
      await tester.tap(find.text(name));
      await settle(tester);
      expect(find.byType(page), findsOneWidget, reason: name);
      await tester.tap(find.text(tap));
      await settle(tester);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
    }
    expect(status(tester, 'Erinnerungen'), 'Aus · Ruhe von 22:00 bis 08:00');
    expect(areas, '3 von 49 an');
    // ohne Schlaf stehen auch Schlaftagebuch und Uhr nicht da
    expect(status(tester, 'Bereiche'), '2 von 47 an');
    expect(status(tester, 'Kalender'), 'Noch keiner gewählt');
    expect(status(tester, 'Aussehen'), 'Dunkel');
    expect(status(tester, 'Sperre'), 'Mit Fingerabdruck oder PIN');
  });

  testWidgets('„Server“ gibt es nur mit einer Adresse im Bau, der Stand kommt ohne Aufruf', (tester) async {
    tester.view.physicalSize = const Size(1080, 3400);
    addTearDown(tester.view.reset);
    final store = Keystore()..plugIn();
    addTearDown(store.unplug);
    await show(tester, all());
    expect(find.text('Server'), findsNothing);

    var calls = 0;
    final account = Account(
      ApiClient(
        Uri.parse('https://sicherung.example/'),
        client: () => MockClient((_) async {
          calls++;
          return http.Response('{"error":"session_revoked"}', 401);
        }),
      ),
      pauses: const [],
    );
    final link = linkFor(db, account);
    for (final (entries, text) in [
      (<String, String>{}, 'Nicht angemeldet'),
      ({'sync_email': 'test@example.org'}, 'Nicht mehr angemeldet'),
      ({'sync_email': 'test@example.org', 'sync_refresh': 'r0'}, 'Angemeldet'),
    ]) {
      store.entries
        ..clear()
        ..addAll(entries);
      await show(tester, all(account: account), link: link);
      expect(status(tester, 'Server'), text);
    }
    expect(calls, 0);
    await takePicture(tester, 'einstellungen');

    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(foodOn: Value(false))));
    await show(tester, all(account: account), link: link);
    // die Seite fragt nach, und der neue Stand gilt danach auch in der Liste
    await tester.tap(find.text('Server'));
    await settle(tester);
    expect(tester.widget<ServerScreen>(find.byType(ServerScreen)).foodOn, isFalse);
    await tester.tap(find.byType(BackButton));
    await settle(tester);
    expect(status(tester, 'Server'), 'Nicht mehr angemeldet');

    final last = DateTime.now().copyWith(hour: 0, minute: 5, second: 0);
    for (final (phase, text) in [
      (SyncPhase.active, 'Zuletzt gesichert: heute, 00:05'),
      (SyncPhase.signedOut, 'Nicht mehr angemeldet · Zuletzt gesichert: heute, 00:05'),
      (SyncPhase.moved, 'Läuft auf einem anderen Handy · Zuletzt gesichert: heute, 00:05'),
    ]) {
      await tester.runAsync(() async {
        await db.customStatement('UPDATE sync_state SET check_due = 4102444800, phase = ?', [phase.text]);
        await link.syncer.store.succeeded(last);
      });
      await show(tester, all(account: account), link: link);
      expect(status(tester, 'Server'), text);
    }
    await tester.runAsync(
      () => db.customStatement("INSERT INTO outbox (tbl, row_key) VALUES ('tasks', 'a'), ('tasks', 'b')"),
    );
    await show(tester, all(account: account), link: link);
    expect(status(tester, 'Server'), endsWith(' · 2 Änderungen sind noch nicht gesichert'));
  });

  for (final brightness in Brightness.values) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('Tippflächen und Kontrast: ${brightness.name}, ${(scale * 100).round()} %', (tester) async {
        tester.view.physicalSize = const Size(1080, 2340);
        addTearDown(tester.view.reset);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final semantics = tester.ensureSemantics();
        await show(tester, all(), brightness: brightness);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        expect(tester.takeException(), isNull);
        semantics.dispose();
      });
    }
  }

  testWidgets('zwei Kalender nacheinander gewählt: beide bleiben gespeichert', (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    addTearDown(tester.view.reset);
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(calendarOn: Value(true))));
    final calendars = FakeCalendars()
      ..cals.addAll(const [
        Cal(id: 'a', name: 'Arbeit', account: 'g', writable: false, local: false),
        Cal(id: 'b', name: 'Familie', account: 'g', writable: false, local: false),
      ]);
    await show(tester, all(calendars: calendars));
    for (final name in ['Arbeit', 'Familie']) {
      await tester.tap(find.text('Kalender'));
      await settle(tester);
      await tester.tap(find.text(name));
      await settle(tester);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
    }
    expect(readIds((await tester.runAsync(db.prefs))!), ['a', 'b']);
    expect(status(tester, 'Kalender'), '2 Kalender verbunden');
  });

  testWidgets('fehlt ein Recht, sagt es die Zeile, der ganze Satz steht dahinter', (tester) async {
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(calendarOn: Value(true))));
    await show(tester, all(notifier: FakeNotifier()..battery = false, calendars: FakeCalendars()..allowed = false));
    expect(status(tester, 'Kalender'), 'Kalender ist nicht erlaubt');
    expect(status(tester, 'Erinnerungen'), 'Android darf Kriegich anhalten');
    await tester.tap(find.text('Erinnerungen'));
    await settle(tester);
    expect(find.textContaining('Android darf Kriegich zum Akkusparen anhalten.'), findsOneWidget);
  });

  testWidgets('„Bereiche“ in Gruppen; Medikamente aus lässt sich zurücknehmen, auch wenn die Seite zu ist', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(720, 12000);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async => db.setMedsOn(true, await db.today()));
    await show(tester, all());
    await tester.tap(find.text('Bereiche'));
    await settle(tester);
    expect(tester.widgetList<Heading>(find.byType(Heading)).map((h) => h.text), [
      'Nachsehen',
      'Zuhause',
      'Unterwegs und Leute',
      'Für dich',
      'Abend-Check',
      'Gesundheit',
      'Therapie',
      'Belohnungen',
    ]);
    await tester.tap(find.text('Medikamente in Kriegich'));
    await settle(tester);
    expect(find.text('Medikamente sind aus.'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await settle(tester);
    await tester.tap(find.text('Rückgängig'));
    await settle(tester);
    expect(await tester.runAsync(() async => db.medsOn(await db.today())), isTrue);
    expect(tester.takeException(), isNull);
  });

  for (final (brightness, scale) in [(Brightness.light, 1.0), (Brightness.dark, 1.0), (Brightness.light, 2.0)]) {
    for (final whole in [true, false]) {
      final look = '${whole ? 'alles an' : 'Therapie und Wege aus'}, ${brightness.name}, ${(scale * 100).round()} %';
      testWidgets('„Bereiche“ steht in der Reihenfolge von „Mehr“: $look', (tester) async {
        tester.view.physicalSize = const Size(1080, 48000);
        addTearDown(tester.view.reset);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final semantics = tester.ensureSemantics();
        await tester.runAsync(() async {
          await db.close();
          db = AppDb(NativeDatabase.memory());
          await db.savePrefs(
            SettingsCompanion(
              sessionOn: Value(whole),
              homeworkOn: Value(whole),
              situationsOn: Value(whole),
              ratingsOn: Value(whole),
              dbtOn: Value(whole),
              mapOn: Value(whole),
            ),
          );
        });
        await show(
          tester,
          AreasScreen(db: db, boegen: forms),
          brightness: brightness,
        );
        const groups = {
          'Nachsehen': ['Frag Kriegich'],
          'Zuhause': [
            'Woche planen',
            'Haushalt',
            'Essen',
            'Im Laden',
            'Geht bald leer',
            'Kassenbons fotografieren',
            'Vorkochen',
            'Kühlschrank auf',
            'Vorrat',
            'Preise',
            'Geld',
            'Strom und Heizung',
            'Sparen',
            'Pflanzen',
            'Kleiderschrank',
            'Zimmer',
          ],
          'Unterwegs und Leute': [
            'Losgehen',
            'Ausflug',
            'Wegfahren',
            'Deine Wege',
            'Bergtour',
            'Hütte',
            'Besuch',
            'Zu zweit',
            'Geschenke',
            'Auto',
          ],
          'Für dich': [
            'Ideen für heute',
            'Aktivitäten',
            'Heute Abend',
            'Etwas Neues',
            'Dein Monat',
            'Himmel',
            'Wochenrückblick',
          ],
          'Abend-Check': [
            'Stimmung',
            'Schlaf',
            'Schlaftagebuch am Morgen',
            'Schlaf von der Uhr',
            'Konsum',
            'Beschwerden',
            'Appetit und Gewicht',
          ],
          'Gesundheit': [
            'Medikamente in Kriegich',
            'Fragebögen',
            'Termine',
            'Schlafprogramm',
            'Bad',
            'Puls und Bewegung',
            'Puls und Sauerstoff als Zahl',
            'Mein Plan',
            'Gesundheitsakte',
            'Hausapotheke',
            'Angst-Protokoll',
          ],
          'Therapie': ['Nach der Stunde', 'Hausaufgaben', 'Situationen', 'Bewältigung und Freude', 'DBT-Werkzeuge'],
          'Belohnungen': <String>[],
        };
        final shown = find.byWidgetPredicate((w) => w is Heading || w is AreaRow);
        expect(
          [for (final w in tester.widgetList(shown)) w is Heading ? w.text : (w as AreaRow).name],
          [
            for (final MapEntry(key: group, value: names) in groups.entries) ...[group, ...names],
          ],
        );
        for (final group in groups.keys) {
          expect(tester.getSemantics(find.text(group)), isSemantics(label: group, isHeader: true));
        }
        final rows = tester.widgetList<AreaRow>(find.byType(AreaRow));
        expect([
          for (final r in rows)
            if (!r.on) r.name,
        ], whole ? isNot(contains('Deine Wege')) : contains('Deine Wege'));
        final counted = await tester.runAsync(() async => areasOn(db, await db.prefs(), forms));
        expect(counted, (rows.where((r) => r.on).length, rows.length));
        await takePicture(tester, 'bereiche-${whole ? 'alles' : 'ohne'}-${brightness.name}-$scale');
        expect(tester.takeException(), isNull);
        semantics.dispose();
      });
    }
  }

  testWidgets('„Bereiche“ wählt beim ersten Einschalten der Fragebögen denselben Kern vor', (tester) async {
    final there = (await tester.runAsync(forms))!;
    await show(tester, AreasScreen(db: db, boegen: () async => there));
    await tester.scrollUntilVisible(find.text('Fragebögen'), 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Fragebögen'));
    await settle(tester);
    expect(pickedBoegen((await tester.runAsync(db.prefs))!), coreBoegen);
  });
}
