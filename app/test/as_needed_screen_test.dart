import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/health/health.dart' show fullDate;
import 'package:schritt/features/help/help_screen.dart';
import 'package:schritt/features/history/history_screen.dart';
import 'package:schritt/features/history/prep_screen.dart';
import 'package:schritt/features/meds/as_needed.dart';
import 'package:schritt/features/meds/med_editor_screen.dart';
import 'package:schritt/features/meds/meds_screen.dart';
import 'package:schritt/features/meds/switch_sheet.dart';
import 'package:schritt/features/more/more_screen.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/notify/texts.dart';
import 'package:schritt/src/rust/api/therapy.dart' show ApptKind;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

const over = 'Damit liegst du über der Menge, die du eingetragen hast.';
const unclear = 'Bei einer Einnahme fehlt die Stückzahl. Ob du über deiner eingetragenen Menge liegst, ist unklar.';
const only = 'Zählt nur, was hier eingetragen ist. Andere Mittel mit demselben Wirkstoff zählen nicht mit.';

// die Karte zeigt die Uhrzeit des Handys, also läuft auch der App-Tag in dessen Zone
final zone = DateTime.now().timeZoneName == 'UTC' ? 'UTC' : 'Europe/Berlin';
DateTime at(String day, int hour, [int min = 0]) => DateTime.parse(day).copyWith(hour: hour, minute: min);

void main() {
  late AppDb db;
  late String day;
  late DateTime clockNow;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.savePrefs(SettingsCompanion(timeZone: Value(zone)));
    day = await db.today();
    await db.setMedsOn(true, day);
    clockNow = at(day, 14, 20);
  });
  tearDown(() => db.close());

  Future<String> med({
    String name = 'Mittel A',
    bool asNeeded = true,
    double? max,
    double pieces = 1,
    List<int> slots = const [],
  }) => db.saveMed(
    MedsCompanion(
      name: Value(name),
      dose: const Value('10 mg'),
      perIntake: Value(pieces),
      startDay: Value(day),
      asNeeded: Value(asNeeded),
      maxIn24h: Value(max),
    ),
    slots,
  );

  Future<List<IntakeRow>> taken() async =>
      (await (db.select(db.intakes)..where((t) => t.deletedAt.isNull())).get())
        ..sort((a, b) => a.takenAt.compareTo(b.takenAt));

  Future<List<String>> lines({int of = 0}) async => (await loadNeeded(db, await db.medFacts(), clockNow))[of].lines;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pumpAndSettle();
    }
  }

  Future<void> show(
    WidgetTester tester,
    Widget home, {
    Brightness look = Brightness.light,
    double scale = 1,
    Size size = const Size(412, 1400),
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        debugShowCheckedModeBanner: false,
        theme: buildTheme(look),
        locale: const Locale('de'),
        supportedLocales: const [Locale('de')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: home,
      ),
    );
    await settle(tester);
  }

  Widget page() => MedsScreen(db: db, live: ValueNotifier<Today?>(null), now: () => clockNow);

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settle(tester);
  }

  // öffnet über das letzte Symbol dieser Art, auf der Seite darunter kann dasselbe stehen
  Future<void> pickTime(WidgetTester tester, IconData opener, int hour, int min) async {
    await tap(tester, find.byIcon(opener).last);
    await tap(tester, find.byIcon(Icons.keyboard_outlined));
    final fields = find.descendant(of: find.byType(TimePickerDialog), matching: find.byType(TextField));
    await tester.enterText(fields.at(0), '$hour'.padLeft(2, '0'));
    await tester.enterText(fields.at(1), '$min'.padLeft(2, '0'));
    await tap(tester, find.text('OK'));
  }

  Future<T> run<T>(WidgetTester tester, Future<T> Function() then) async => (await tester.runAsync(then)) as T;

  Future<void> block(WidgetTester tester, String table, {String on = 'INSERT'}) => run(
    tester,
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );
  Future<void> unblock(WidgetTester tester) => run(tester, () => db.customStatement('DROP TRIGGER voll'));

  Future<int> count(WidgetTester tester) async => (await run(tester, taken)).length;

  group('Karte', () {
    test('ohne Einnahme, mit Einnahmen, an der Grenze', () async {
      final id = await med(max: 3);
      expect(await lines(), ['Hier ist noch nichts eingetragen.', 'Deine eingetragene Grenze: 3\u00a0Stück.', only]);
      await db.takeAsNeeded(id, at(day, 9), 2);
      expect(await lines(), [
        'Zuletzt eingetragen: heute, 09:00\u00a0Uhr',
        'Eingetragen in den letzten 24 Stunden: 2\u00a0Stück.',
        'Deine eingetragene Grenze: 3\u00a0Stück.',
        only,
      ]);
      await db.takeAsNeeded(id, at(day, 14), 1);
      expect(await lines(), [
        'Zuletzt eingetragen: heute, 14:00\u00a0Uhr',
        'Eingetragen in den letzten 24 Stunden: 3\u00a0Stück.',
        'Deine eingetragene Grenze ist erreicht.',
        only,
      ]);
    });

    test('ohne Grenze fehlt ihre Zeile', () async {
      await med();
      expect(await lines(), ['Hier ist noch nichts eingetragen.', only]);
    });

    test('nach genau 24 Stunden steht da nichts, die letzte Einnahme bleibt', () async {
      final id = await med();
      await db.takeAsNeeded(id, clockNow.subtract(const Duration(hours: 24)), 1);
      expect((await lines()).take(2), [
        'Zuletzt eingetragen: gestern, 14:20\u00a0Uhr',
        'Eingetragen in den letzten 24 Stunden: nichts.',
      ]);
    });

    test('fehlt eine Stückzahl, steht keine Summe da', () async {
      final id = await med(max: 3);
      await db.takeAsNeeded(id, at(day, 9), 0);
      expect(await lines(), [
        'Zuletzt eingetragen: heute, 09:00\u00a0Uhr',
        'In den letzten 24 Stunden fehlt bei einer Einnahme die Stückzahl, darum steht hier keine Summe.',
        'Deine eingetragene Grenze: 3\u00a0Stück.',
        only,
      ]);
    });

    test('neue Stärke: es können alte Stücke dabei sein', () async {
      final id = await med();
      await db.takeAsNeeded(id, at(day, 9), 1);
      const hint = 'Darin können Stücke mit der alten Stärke sein.';
      expect(await lines(), isNot(contains(hint)));
      await db.customStatement("UPDATE meds SET start_day = '${daysBefore(day, 5)}'");
      await db.saveMed(
        MedsCompanion(id: Value(id), dose: const Value('20 mg')),
        const [],
        doseFrom: day,
      );
      expect(await lines(), contains(hint));
    });

    test('gleicher Name ohne Verbindung: genannt, nicht mitgezählt', () async {
      final old = await med(name: 'mittel a ');
      await db.takeAsNeeded(old, at(day, 3, 30), 2);
      await db.stopMed(old);
      await med(name: 'Mittel A');
      expect(await lines(), [
        'Hier ist noch nichts eingetragen.',
        'Unter dem alten Eintrag steht noch eine Einnahme von heute, 03:30\u00a0Uhr.',
        only,
      ]);
      await db.resumeMed(old);
      await db.takeAsNeeded(old, at(day, 9), 1);
      expect(
        await lines(of: 1),
        contains(
          'Unter dem anderen Eintrag stehen noch Einnahmen von heute, 03:30\u00a0Uhr und heute, 09:00\u00a0Uhr.',
        ),
      );
    });

    test('eine spätere Uhrzeit steht da und fehlt in der Summe', () async {
      final id = await med();
      await db.takeAsNeeded(id, at(day, 16), 1);
      expect(await lines(), [
        'Eingetragen in den letzten 24 Stunden: nichts.',
        'Eine Einnahme steht mit späterer Uhrzeit da: heute, 16:00\u00a0Uhr. Sie fehlt in der Summe.',
        only,
      ]);
      await db.takeAsNeeded(id, at(day, 9), 1);
      await db.takeAsNeeded(id, at(day, 17), 1);
      expect(await lines(), [
        'Zuletzt eingetragen: heute, 09:00\u00a0Uhr',
        'Eingetragen in den letzten 24 Stunden: 1\u00a0Stück.',
        '2 Einnahmen stehen mit späterer Uhrzeit da: heute, 16:00\u00a0Uhr und heute, 17:00\u00a0Uhr. '
            'Sie fehlen in der Summe.',
        only,
      ]);
    });

    test('der Rest steht ohne Tage da, unbekannt bleibt unbekannt', () async {
      final id = await med();
      await db
          .into(db.medCounts)
          .insert(
            MedCountsCompanion.insert(
              id: newId(),
              medId: id,
              amount: 8,
              countedAt: at(day, 8),
              updatedAt: DateTime.now(),
            ),
          );
      await db.takeAsNeeded(id, at(day, 9), 1);
      expect((await lines()).last, 'Laut Zählung noch 7\u00a0Stück in der Packung.');
      await db.takeAsNeeded(id, at(day, 10), 0);
      expect((await lines()).last, 'Bei einer Einnahme fehlt die Stückzahl, darum steht hier kein Rest.');
    });

    test('heute und gestern sind Kalendertage, auch über die Zeitumstellung', () {
      final night = at('2026-12-22', 1);
      expect(takenWhen(at('2026-12-21', 22), night), 'gestern, 22:00\u00a0Uhr');
      expect(takenWhen(at('2026-12-22', 0, 10), night), 'heute, 00:10\u00a0Uhr');
      expect(takenWhen(at('2026-12-20', 22), night), 'am 20.\u00a0Dezember, 22:00\u00a0Uhr');
      expect(takenWhen(at('2025-12-20', 22), night), 'am 20.\u00a0Dezember 2025, 22:00\u00a0Uhr');
      // der 29. März hat nur 23 Stunden
      expect(takenWhen(at('2026-03-28', 23, 30), at('2026-03-29', 23)), 'gestern, 23:30\u00a0Uhr');
      expect(takenWhen(at('2026-03-29', 0, 10), at('2026-03-30', 0, 5)), 'gestern, 00:10\u00a0Uhr');
    });

    test('über die Sommerzeit zählen echte 24 Stunden', () async {
      final id = await med();
      clockNow = berlin('2026-03-29', 14, 20);
      await db.takeAsNeeded(id, berlin('2026-03-28', 13, 30), 1);
      expect((await lines())[1], 'Eingetragen in den letzten 24 Stunden: 1\u00a0Stück.');
      clockNow = berlin('2026-03-29', 14, 30);
      expect((await lines())[1], 'Eingetragen in den letzten 24 Stunden: nichts.');
    });

    testWidgets('eigener Abschnitt, feste und Bedarf getrennt gezählt', (tester) async {
      await run(tester, () => med(name: 'Mittel B', asNeeded: false, slots: [480]));
      await run(tester, med);
      await show(tester, page());
      expect(find.text('Du nimmst eins, dazu eins bei Bedarf'), findsOneWidget);
      expect(find.text(needHeading), findsOneWidget);
      expect(find.descendant(of: find.byType(NeededCard), matching: find.text('Mittel B')), findsNothing);
      expect(find.byType(NeededCard), findsOneWidget);
    });
  });

  group('Eintragen', () {
    testWidgets('ein Doppeltipp trägt eine ein, nach zwei Sekunden geht die nächste', (tester) async {
      await run(tester, () => med(pieces: 1.5));
      await show(tester, page());
      final finger = tester.getCenter(find.text('Genommen'));
      await tester.tapAt(finger);
      await tester.tapAt(finger);
      await settle(tester);
      await tap(tester, find.text('Genommen'));
      expect(await count(tester), 1);
      expect(find.text('Eingetragen: 1½\u00a0Stück, heute, 14:20\u00a0Uhr, Mittel A'), findsOneWidget);
      expect(find.text('Zuletzt eingetragen: heute, 14:20\u00a0Uhr'), findsOneWidget);
      // die Sperre misst echte Zeit
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2100)));
      await tap(tester, find.text('Genommen'));
      final both = await run(tester, taken);
      expect([for (final t in both) t.takenAt.isAtSameMomentAs(clockNow)], [true, true]);
      expect(find.text('Eingetragen in den letzten 24 Stunden: 3\u00a0Stück.'), findsOneWidget);
    });

    testWidgets('Rückgängig nimmt sie zurück und sagt, wenn sie schon umgezogen ist', (tester) async {
      final id = await run(tester, med);
      await show(tester, page());
      await tap(tester, find.text('Genommen'));
      await tap(tester, find.text('Rückgängig'));
      expect(await count(tester), 0);
      expect(find.text('Hier ist noch nichts eingetragen.'), findsOneWidget);

      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2100)));
      await tap(tester, find.text('Genommen'));
      await run(tester, () => db.switchMed(id, asNeeded: false, slots: [480], at: clockNow));
      await settle(tester);
      await tap(tester, find.text('Rückgängig'));
      expect(
        find.text('Rückgängig geht hier nicht mehr. Der Eintrag ist schon weg oder steht nach dem Umstellen woanders.'),
        findsOneWidget,
      );
      expect(await count(tester), 1);
    });

    testWidgets('scheitert das Zurücknehmen, steht es da und geht noch mal', (tester) async {
      await run(tester, med);
      await show(tester, page());
      await tap(tester, find.text('Genommen'));
      await block(tester, 'intakes', on: 'UPDATE');
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('Das Zurücknehmen hat nicht geklappt. Tipp noch mal auf „Rückgängig“.'), findsOneWidget);
      expect(await count(tester), 1);
      await unblock(tester);
      await tap(tester, find.text('Rückgängig'));
      expect(await count(tester), 0);
    });

    testWidgets('scheitert das Eintragen, steht es da und der Knopf geht sofort wieder', (tester) async {
      await run(tester, med);
      await show(tester, page());
      await block(tester, 'intakes');
      await tap(tester, find.text('Genommen'));
      expect(find.text('Das Eintragen hat nicht geklappt. Tipp noch mal auf den Knopf.'), findsOneWidget);
      expect(find.text('Hier ist noch nichts eingetragen.'), findsOneWidget);
      await unblock(tester);
      await tap(tester, find.text('Genommen'));
      expect(await count(tester), 1);
    });
  });

  group('Über der Grenze', () {
    Future<String> full(WidgetTester tester) async {
      final id = await run(tester, () => med(max: 2));
      await run(tester, () => db.takeAsNeeded(id, at(day, 9), 2));
      await show(tester, page());
      return id;
    }

    testWidgets('genau an der Grenze fragt nichts', (tester) async {
      final id = await run(tester, () => med(max: 1.5, pieces: 0.5));
      await run(tester, () => db.takeAsNeeded(id, at(day, 9), 1));
      await show(tester, page());
      await tap(tester, find.text('Genommen'));
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Deine eingetragene Grenze ist erreicht.'), findsOneWidget);
    });

    testWidgets('noch nicht genommen: nichts eingetragen, daneben tippen schließt nicht', (tester) async {
      await full(tester);
      await tap(tester, find.text('Genommen'));
      expect(find.text(over), findsOneWidget);
      expect(await count(tester), 1);
      await tester.tapAt(const Offset(5, 5));
      await settle(tester);
      expect(find.text(over), findsOneWidget);
      // keine Antwort sieht vorgewählt aus
      final dialog = find.byType(AlertDialog);
      expect(find.descendant(of: dialog, matching: find.byType(FilledButton)), findsNothing);
      expect(
        find.descendant(of: dialog, matching: find.byWidgetPredicate((w) => w is OutlinedButton)),
        findsNWidgets(3),
      );
      await tap(tester, find.text('Noch nicht genommen'));
      expect(find.byType(AlertDialog), findsNothing);
      expect(await count(tester), 1);
      // danach geht der Knopf sofort wieder
      await tap(tester, find.text('Genommen'));
      expect(find.text(over), findsOneWidget);
    });

    testWidgets('schon genommen: eine Einnahme, der Text bleibt bis zum Schließen', (tester) async {
      await full(tester);
      await tap(tester, find.text('Genommen'));
      final enter = tester.getCenter(find.text('Schon genommen, eintragen'));
      await tester.tapAt(enter);
      await tester.tapAt(enter);
      await settle(tester);
      expect(await count(tester), 2);
      expect(find.text(over), findsOneWidget);
      expect(find.textContaining('Giftnotruf'), findsOneWidget);
      expect(find.text('Eingetragen: 1\u00a0Stück, heute, 14:20\u00a0Uhr'), findsOneWidget);
      expect(find.text('Schon genommen, eintragen'), findsNothing);
      expect(find.text('Hilfe'), findsOneWidget);
      await tap(tester, find.text('Schließen'));
      expect(find.byType(AlertDialog), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      expect(await count(tester), 1);
    });

    testWidgets('Menge und Zeit stehen vor der Antwort da, bei „Genommen“ zählt die Zeit der Antwort', (tester) async {
      await full(tester);
      await tap(tester, find.text('Genommen'));
      expect(find.text('Zum Eintragen: 1\u00a0Stück, heute, 14:20\u00a0Uhr'), findsOneWidget);
      clockNow = at(day, 14, 50);
      await tester.pump(const Duration(seconds: 6));
      expect(find.text('Zum Eintragen: 1\u00a0Stück, heute, 14:50\u00a0Uhr'), findsOneWidget);
      clockNow = at(day, 14, 52);
      await tap(tester, find.text('Schon genommen, eintragen'));
      expect(find.text('Eingetragen: 1\u00a0Stück, heute, 14:52\u00a0Uhr'), findsOneWidget);
      expect((await run(tester, taken)).last.takenAt.isAtSameMomentAs(at(day, 14, 52)), isTrue);
    });

    testWidgets('bei „Andere Angabe“ bleibt die gewählte Zeit', (tester) async {
      await full(tester);
      await tap(tester, find.text('Andere Angabe'));
      await pickTime(tester, Icons.schedule_rounded, 13, 5);
      await tap(tester, find.text('Eintragen'));
      expect(find.text('Zum Eintragen: 1\u00a0Stück, heute, 13:05\u00a0Uhr'), findsOneWidget);
      clockNow = at(day, 14, 50);
      await tap(tester, find.text('Schon genommen, eintragen'));
      expect((await run(tester, taken)).last.takenAt.isAtSameMomentAs(at(day, 13, 5)), isTrue);
    });

    testWidgets('liegt die Antwort nicht mehr darüber, bleibt der Text trotzdem bis zum Schließen', (tester) async {
      final id = await run(tester, () => med(max: 2));
      await run(tester, () => db.takeAsNeeded(id, at(daysBefore(day, 1), 14, 30), 2));
      await show(tester, page());
      await tap(tester, find.text('Genommen'));
      expect(find.text(over), findsOneWidget);
      clockNow = at(day, 14, 31);
      await tap(tester, find.text('Schon genommen, eintragen'));
      expect(await count(tester), 2);
      expect(find.text(over), findsOneWidget);
      expect(find.textContaining('Giftnotruf'), findsOneWidget);
      expect(find.text('Eingetragen: 1\u00a0Stück, heute, 14:31\u00a0Uhr'), findsOneWidget);
      await tap(tester, find.text('Schließen'));
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Eingetragen: 1\u00a0Stück, heute, 14:31\u00a0Uhr, Mittel A'), findsOneWidget);
    });

    for (final fails in [false, true]) {
      testWidgets('während des Speicherns geht kein Knopf, danach ${fails ? 'alle drei' : 'Hilfe und Schließen'}', (
        tester,
      ) async {
        Map<String, bool> knobs() => {
          for (final e
              in find
                  .descendant(
                    of: find.byType(AlertDialog),
                    matching: find.byWidgetPredicate((w) => w is OutlinedButton),
                  )
                  .evaluate())
            tester.widget<Text>(find.descendant(of: find.byWidget(e.widget), matching: find.byType(Text)).last).data!:
                (e.widget as OutlinedButton).enabled,
        };
        const asking = ['Noch nicht genommen', 'Schon genommen, eintragen', 'Hilfe'];
        await full(tester);
        await tap(tester, find.text('Genommen'));
        expect(knobs(), {for (final k in asking) k: true});
        if (fails) await block(tester, 'intakes');
        // die offene Transaktion lässt das Speichern warten
        final free = Completer<void>();
        final held = db.transaction(() async {
          await db.customSelect('SELECT 1').get();
          await free.future;
        });
        await tester.pump();
        await tester.tap(find.text('Schon genommen, eintragen'));
        await tester.pump();
        expect(knobs(), {for (final k in asking) k: false});
        await tester.tap(find.text('Hilfe'));
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(HelpScreen), findsNothing);
        free.complete();
        await run(tester, () => held);
        await settle(tester);
        expect(knobs(), {
          for (final k in fails ? asking : const ['Hilfe', 'Schließen']) k: true,
        });
        expect(await count(tester), fails ? 1 : 2);
        await tap(tester, find.text(fails ? 'Noch nicht genommen' : 'Schließen'));
        expect(find.byType(AlertDialog), findsNothing);
      });
    }

    testWidgets('Hilfe öffnet die Hilfe-Seite, danach steht die Frage noch da', (tester) async {
      await full(tester);
      await tap(tester, find.text('Genommen'));
      await tap(tester, find.text('Hilfe'));
      expect(find.byType(HelpScreen), findsOneWidget);
      expect(await count(tester), 1);
      Navigator.pop(tester.element(find.byType(HelpScreen)));
      await settle(tester);
      expect(find.text(over), findsOneWidget);
      expect(find.text('Schon genommen, eintragen'), findsOneWidget);
    });

    testWidgets('scheitert das Eintragen, sagt es der Dialog und fragt weiter', (tester) async {
      await full(tester);
      await tap(tester, find.text('Genommen'));
      await block(tester, 'intakes');
      await tap(tester, find.text('Schon genommen, eintragen'));
      expect(find.text('Das Eintragen hat nicht geklappt. Tipp noch mal auf den Knopf.'), findsOneWidget);
      await unblock(tester);
      await tap(tester, find.text('Schon genommen, eintragen'));
      expect(await count(tester), 2);
      expect(find.text('Das Eintragen hat nicht geklappt. Tipp noch mal auf den Knopf.'), findsNothing);
    });

    testWidgets('fehlt eine Stückzahl, fragt er auch, ohne Grenze nie', (tester) async {
      final id = await run(tester, () => med(max: 9));
      await run(tester, () => db.takeAsNeeded(id, at(day, 9), 0));
      await show(tester, page());
      await tap(tester, find.text('Genommen'));
      expect(find.text(unclear), findsOneWidget);
      await tap(tester, find.text('Noch nicht genommen'));
      expect(await count(tester), 1);
      await run(tester, () => db.customStatement('UPDATE meds SET max_in24h = NULL'));
      await tap(tester, find.text('Genommen'));
      expect(find.byType(AlertDialog), findsNothing);
      expect(await count(tester), 2);
    });

    testWidgets('geprüft wird mit dem Stand von jetzt, nicht mit dem der Karte', (tester) async {
      final id = await run(tester, () => med(max: 2));
      await show(tester, page());
      // roh geschrieben, damit db.changes schweigt
      await run(tester, () async {
        await db.takeAsNeeded(id, at(day, 9), 1);
        await db.customStatement('UPDATE intakes SET amount = 2');
      });
      await tap(tester, find.text('Genommen'));
      expect(find.text(over), findsOneWidget);
    });
  });

  group('Andere Angabe', () {
    testWidgets('gestern Abend: App-Tag, Zeit und halbe Stücke stimmen', (tester) async {
      await run(tester, med);
      await show(tester, page());
      await tap(tester, find.text('Andere Angabe'));
      await pickTime(tester, Icons.schedule_rounded, 22, 5);
      // heute käme 22:05 erst noch
      expect(find.textContaining('22:05\u00a0Uhr kommt heute erst noch.'), findsOneWidget);
      final foot = find.descendant(
        of: find.byType(OtherIntakeSheet),
        matching: find.byWidgetPredicate((w) => w is FilledButton),
      );
      expect(tester.widget<FilledButton>(foot).onPressed, isNull);
      await tap(tester, find.text('Gestern'));
      await tap(tester, find.byTooltip('Ein halbes mehr'));
      final enter = tester.getCenter(find.text('Eintragen'));
      await tester.tapAt(enter);
      await tester.tapAt(enter);
      await settle(tester);
      expect(find.byType(MedsScreen), findsOneWidget);
      final t = (await run(tester, taken)).single;
      expect((t.localDay, t.amount), (daysBefore(day, 1), 1.5));
      expect(t.takenAt.isAtSameMomentAs(at(daysBefore(day, 1), 22, 5)), isTrue);
      expect(find.text('Zuletzt eingetragen: gestern, 22:05\u00a0Uhr'), findsOneWidget);
    });

    // die Sperre nach dem Hinweis misst echte Zeit
    Future<void> read(WidgetTester tester) =>
        tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1100)));

    const newDay = 'Ein neuer Tag hat begonnen. „Heute“ und „Gestern“ gelten ab jetzt. Prüf Tag und Uhrzeit.';

    testWidgets('über Mitternacht offen: 07:50 ist heute, nicht gestern', (tester) async {
      await run(tester, med);
      clockNow = at(daysBefore(day, 1), 22);
      await show(tester, page());
      await tap(tester, find.text('Andere Angabe'));
      clockNow = at(day, 8);
      await pickTime(tester, Icons.schedule_rounded, 7, 50);
      await tap(tester, find.text('Eintragen'));
      expect(await count(tester), 0);
      expect(find.text(newDay), findsOneWidget);
      await read(tester);
      await tap(tester, find.text('Eintragen'));
      expect((await run(tester, taken)).single.takenAt.isAtSameMomentAs(at(day, 7, 50)), isTrue);
    });

    testWidgets('ein Doppeltipp überspringt den Hinweis nicht, danach gilt die Uhrzeit heute', (tester) async {
      await run(tester, med);
      clockNow = at(daysBefore(day, 1), 6);
      await show(tester, page());
      await tap(tester, find.text('Andere Angabe'));
      clockNow = at(day, 8);
      final enter = tester.getCenter(find.text('Eintragen'));
      await tester.tapAt(enter);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('Eintragen'));
      await settle(tester);
      expect(await count(tester), 0);
      expect(find.text(newDay), findsOneWidget);
      await read(tester);
      await tap(tester, find.text('Eintragen'));
      expect((await run(tester, taken)).single.takenAt.isAtSameMomentAs(at(day, 6)), isTrue);
    });

    testWidgets('die doppelte Stunde im Oktober: unverändert zählt der Moment des Öffnens', (tester) async {
      await run(tester, med);
      // das zweite 02:30
      final second = DateTime.utc(2026, 10, 25, 1, 30);
      clockNow = second.toLocal();
      await show(tester, page());
      await tap(tester, find.text('Andere Angabe'));
      clockNow = second.add(const Duration(minutes: 1)).toLocal();
      await tap(tester, find.text('Eintragen'));
      expect((await run(tester, taken)).single.takenAt.toUtc(), second);
    });

    for (final (hour, later) in [(22, true), (6, false)]) {
      testWidgets('über Mitternacht offen, $hour Uhr unverändert: erst neu zeigen', (tester) async {
        await run(tester, med);
        clockNow = at(daysBefore(day, 1), hour);
        await show(tester, page());
        await tap(tester, find.text('Andere Angabe'));
        clockNow = at(day, 8);
        await tap(tester, find.text('Eintragen'));
        expect(await count(tester), 0);
        expect(find.text(newDay), findsOneWidget);
        expect(find.textContaining('kommt heute erst noch'), later ? findsOneWidget : findsNothing);
        await tap(tester, find.text('Gestern'));
        await read(tester);
        await tap(tester, find.text('Eintragen'));
        expect((await run(tester, taken)).single.takenAt.isAtSameMomentAs(at(daysBefore(day, 1), hour)), isTrue);
      });
    }

    testWidgets('ein Nachtrag zählt auch gegen das, was danach kam', (tester) async {
      final id = await run(tester, () => med(max: 2));
      await run(tester, () => db.takeAsNeeded(id, at(day, 13), 2));
      await show(tester, page());
      await tap(tester, find.text('Andere Angabe'));
      await pickTime(tester, Icons.schedule_rounded, 9, 0);
      await tap(tester, find.text('Eintragen'));
      expect(find.text(over), findsOneWidget);
      expect(await count(tester), 1);
    });
  });

  group('Eintrag löschen', () {
    final erase = find.text('Eintrag löschen');

    testWidgets('nur da, wenn etwas eingetragen ist, auch mit späterer Uhrzeit', (tester) async {
      final id = await run(tester, med);
      await show(tester, page());
      expect(erase, findsNothing);
      await run(tester, () => db.takeAsNeeded(id, at(day, 16), 1));
      await settle(tester);
      expect(erase, findsOneWidget);
    });

    testWidgets('aus Versehen „Gestern, 12:00“ eingetragen: geht wieder weg', (tester) async {
      await run(tester, med);
      await show(tester, page());
      await tap(tester, find.text('Andere Angabe'));
      await pickTime(tester, Icons.schedule_rounded, 12, 0);
      await tap(tester, find.text('Gestern'));
      await tap(tester, find.text('Eintragen'));
      expect(find.text('Eingetragen in den letzten 24 Stunden: nichts.'), findsOneWidget);
      await tap(tester, erase);
      await tap(tester, find.text('1\u00a0Stück, gestern, 12:00\u00a0Uhr'));
      await tap(tester, find.text('Löschen'));
      expect(await count(tester), 0);
      expect(find.text('Hier ist noch nichts eingetragen.'), findsOneWidget);
      expect(erase, findsNothing);
    });

    // Zeiten in der Liste, von oben nach unten
    List<String> listed(WidgetTester tester) => [
      for (final t in tester.widgetList<Text>(
        find.descendant(of: find.byType(BottomSheet), matching: find.textContaining('\u00a0Uhr')),
      ))
        t.data!,
    ];

    // im Vorjahr steht die Jahreszahl dabei
    String dated(int back) {
      final d = daysBefore(day, back);
      return d.startsWith(day.substring(0, 4)) ? dayAndMonth(d) : fullDate(d);
    }

    testWidgets('sieben Tage zurück, die neueste oben, ältere mit Tag', (tester) async {
      final id = await run(tester, med);
      await run(tester, () async {
        const week = Duration(days: 7);
        await db.takeAsNeeded(id, clockNow.subtract(week), 5);
        await db.takeAsNeeded(id, clockNow.subtract(week - const Duration(minutes: 1)), 4);
        await db.takeAsNeeded(id, at(daysBefore(day, 3), 9), 3);
        await db.takeAsNeeded(id, at(day, 9), 2);
        await db.takeAsNeeded(id, at(day, 16), 1);
      });
      await show(tester, page());
      await tap(tester, erase);
      expect(listed(tester), [
        '1\u00a0Stück, heute, 16:00\u00a0Uhr',
        '2\u00a0Stück, heute, 09:00\u00a0Uhr',
        '3\u00a0Stück, am ${dated(3)}, 09:00\u00a0Uhr',
        '4\u00a0Stück, am ${dated(7)}, 14:21\u00a0Uhr',
      ]);
    });

    testWidgets('die zuletzt eingetragene geht immer, auch nach Wochen und nach dem Umstellen', (tester) async {
      final id = await run(tester, med);
      await run(tester, () async {
        await db.takeAsNeeded(id, at(daysBefore(day, 31), 9), 1);
        await db.takeAsNeeded(id, at(daysBefore(day, 30), 9), 2);
        final fixed = await db.switchMed(id, asNeeded: false, slots: [1200], at: clockNow);
        await db.switchMed(fixed, asNeeded: true, at: clockNow);
      });
      await show(tester, page());
      await tap(tester, erase);
      expect(listed(tester), ['2\u00a0Stück, am ${dated(30)}, 09:00\u00a0Uhr']);
      await tap(tester, find.textContaining('2\u00a0Stück, am '));
      await tap(tester, find.text('Löschen'));
      expect(await count(tester), 1);
    });

    testWidgets('eine lange Liste scrollt bis zur letzten', (tester) async {
      final id = await run(tester, med);
      await run(tester, () async {
        for (var hour = 0; hour < 24; hour++) {
          await db.takeAsNeeded(id, at(daysBefore(day, 2), hour), 1);
        }
      });
      await show(tester, page(), scale: 2, size: const Size(412, 800));
      await tap(tester, erase);
      await tester.dragUntilVisible(
        find.textContaining(', 00:00\u00a0Uhr').hitTestable(),
        find.byType(BottomSheet),
        const Offset(0, -300),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining(', 00:00\u00a0Uhr'));
      await settle(tester);
      await tap(tester, find.text('Löschen'));
      expect((await run(tester, taken)).first.takenAt.isAtSameMomentAs(at(daysBefore(day, 2), 1)), isTrue);
    });

    testWidgets('löscht genau die gewählte, Rückgängig bringt sie samt Bestand zurück', (tester) async {
      final id = await run(tester, med);
      await run(tester, () async {
        await db
            .into(db.medCounts)
            .insert(
              MedCountsCompanion.insert(
                id: newId(),
                medId: id,
                amount: 10,
                countedAt: at(day, 7),
                updatedAt: DateTime.now(),
              ),
            );
        await db.takeAsNeeded(id, at(day, 9), 1);
        await db.takeAsNeeded(id, at(day, 11), 1.5);
        await db.takeAsNeeded(id, at(day, 16), 2);
      });
      final (rows, before) = await run(tester, () async => (await taken(), await lines()));
      await show(tester, page());
      await tap(tester, erase);
      for (final row in ['1\u00a0Stück, heute, 09:00', '1½\u00a0Stück, heute, 11:00', '2\u00a0Stück, heute, 16:00']) {
        expect(find.text('$row\u00a0Uhr'), findsOneWidget);
      }
      await tap(tester, find.text('1½\u00a0Stück, heute, 11:00\u00a0Uhr'));
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(await count(tester), 3);
      await tap(tester, find.text('Nicht löschen'));
      expect(await count(tester), 3);

      await tap(tester, erase);
      await tap(tester, find.text('1½\u00a0Stück, heute, 11:00\u00a0Uhr'));
      expect(find.textContaining('Auf „Heute“'), findsNothing);
      await tap(tester, find.text('Löschen'));
      expect([for (final t in await run(tester, taken)) t.amount], [1, 2]);
      expect(find.text('Eingetragen in den letzten 24 Stunden: 1\u00a0Stück.'), findsOneWidget);
      expect(find.text('Gelöscht: 1½\u00a0Stück, heute, 11:00\u00a0Uhr'), findsOneWidget);

      await tap(tester, find.text('Rückgängig'));
      final (back, after) = await run(tester, () async => (await taken(), await lines()));
      String plain(IntakeRow t) => '${t.id} ${t.medId} ${t.localDay} ${t.slotMin} ${t.amount} ${t.takenAt}';
      expect(back.map(plain), rows.map(plain));
      expect(after, before);
    });

    testWidgets('ist die Minute inzwischen belegt, kommt sie trotzdem zurück', (tester) async {
      final id = await run(tester, med);
      await run(tester, () => db.takeAsNeeded(id, at(day, 11), 1.5));
      await show(tester, page());
      await tap(tester, erase);
      await tap(tester, find.text('1½\u00a0Stück, heute, 11:00\u00a0Uhr'));
      await tap(tester, find.text('Löschen'));
      await run(tester, () => db.takeAsNeeded(id, at(day, 11), 1));
      await tap(tester, find.text('Rückgängig'));
      expect([for (final t in await run(tester, taken)) t.amount]..sort(), [1, 1.5]);
    });

    testWidgets('von vorher mit fester Zeit: sagt, was wirklich passiert', (tester) async {
      final id = await run(tester, () => med(asNeeded: false, slots: [480]));
      await run(tester, () async {
        await db.setGoal(1, day);
        await db.take(id, day, 480, 1);
        await db.update(db.intakes).write(IntakesCompanion(takenAt: Value(at(day, 8, 5))));
        await db.switchMed(id, asNeeded: true, at: clockNow);
      });
      Future<Today> now() => run(tester, () => loadToday(db, day, boegen: () async => const []));
      expect((await now()).standing!.doneToday, 1);
      await show(tester, page());
      await tap(tester, erase);
      await tap(tester, find.text('1\u00a0Stück, heute, 08:05\u00a0Uhr'));
      expect(
        find.text(
          'Sie gehört zur festen Zeit 08:00\u00a0Uhr von vor dem Umstellen. Auf „Heute“ steht sie danach nicht '
          'wieder offen. An dem Tag zählt sie nicht mehr als genommen, auch nicht für dein Tagesziel.',
        ),
        findsOneWidget,
      );
      await tap(tester, find.text('Löschen'));
      final after = await now();
      expect((after.standing!.doneToday, after.meds.length), (0, 0));
      await tap(tester, find.text('Rückgängig'));
      expect((await now()).standing!.doneToday, 1);
    });

    testWidgets('scheitert es oder ist sie schon weg, steht es da', (tester) async {
      final id = await run(tester, med);
      final intake = await run(tester, () => db.takeAsNeeded(id, at(day, 9), 1));
      await show(tester, page());
      final row = find.text('1\u00a0Stück, heute, 09:00\u00a0Uhr');
      await block(tester, 'intakes', on: 'UPDATE');
      await tap(tester, erase);
      await tap(tester, row);
      await tap(tester, find.text('Löschen'));
      expect(find.text('Das Löschen hat nicht geklappt. Tipp noch mal auf „Eintrag löschen“.'), findsOneWidget);
      expect(await count(tester), 1);
      await unblock(tester);
      await tap(tester, erase);
      await tap(tester, row);
      await run(tester, () => db.undoIntake(intake));
      await tap(tester, find.text('Löschen'));
      expect(find.text('Der Eintrag ist schon weg oder steht nach dem Umstellen woanders.'), findsOneWidget);
      expect(find.text('Rückgängig'), findsNothing);
    });
  });

  group('Editor', () {
    final limit = find.widgetWithText(TextField, 'Stück');
    Future<Med> saved(WidgetTester tester) async => (await run(tester, db.liveMeds)).single;

    testWidgets('neu bei Bedarf: keine Zeiten, eigene Grenze, kein Vorschlag', (tester) async {
      await show(tester, MedEditorScreen(db: db), size: const Size(412, 2000));
      await tap(tester, find.text('Anderes Medikament'));
      await tester.enterText(find.widgetWithText(TextField, 'z. B. Ibuprofen'), 'Mittel A');
      await tap(tester, find.text(needHeading));
      expect(find.text('Uhrzeit'), findsNothing);
      expect(find.text('Nach dem Aufwachen'), findsNothing);
      expect(find.textContaining('Kriegich schlägt nichts vor.'), findsOneWidget);
      expect(tester.widget<TextField>(limit).controller!.text, isEmpty);
      // ein Hinweis im Knoten des Felds ginge auf Android verloren
      expect(
        tester.getSemantics(find.textContaining('Kriegich schlägt nichts vor.')).flagsCollection.isTextField,
        isFalse,
      );
      expect(tester.getSemantics(limit).label, 'Höchstens in 24 Stunden\nStück');
      for (final wrong in ['0', '1,3', 'drei']) {
        await tester.enterText(limit, wrong);
        await tap(tester, find.text('Speichern'));
        expect(find.text('Die Grenze bitte in ganzen oder halben Stück.'), findsOneWidget, reason: wrong);
      }
      await tester.enterText(limit, '2,5');
      await tap(tester, find.text('Speichern'));
      final m = await saved(tester);
      expect((m.name, m.asNeeded, m.maxIn24h), ('Mittel A', true, 2.5));
      expect((await run(tester, () => db.medSlotsOn(day)))[m.id] ?? const [], isEmpty);
    });

    testWidgets('ohne Grenze geht es auch, und sie lässt sich wieder leeren', (tester) async {
      await run(tester, () => med(max: 3));
      await show(
        tester,
        MedEditorScreen(db: db, med: await saved(tester)),
        size: const Size(412, 2000),
      );
      expect(tester.widget<TextField>(limit).controller!.text, '3');
      await tester.enterText(limit, '');
      await tap(tester, find.text('Speichern'));
      expect((await saved(tester)).maxIn24h, isNull);
    });

    testWidgets('neue Stärke oder Stückzahl leert die Grenze und sagt es', (tester) async {
      await run(tester, () => med(max: 3));
      const ask = 'Trag die Menge vom Medikationsplan noch einmal ein.';
      final m = await saved(tester);
      await show(
        tester,
        MedEditorScreen(db: db, med: m),
        size: const Size(412, 2000),
      );
      expect(find.textContaining(ask), findsNothing);
      await tester.enterText(find.widgetWithText(TextField, '10 mg'), '20 mg');
      await tester.pump();
      expect(tester.widget<TextField>(limit).controller!.text, isEmpty);
      expect(find.text('Die Stärke ist neu. $ask'), findsOneWidget);

      await show(
        tester,
        MedEditorScreen(db: db, med: m),
        size: const Size(412, 2000),
      );
      await tap(tester, find.byTooltip('Ein halbes mehr'));
      expect(find.text('Die Stückzahl ist neu. $ask'), findsOneWidget);
      await tap(tester, find.text('Speichern'));
      await settle(tester);
      if (find.byType(AlertDialog).evaluate().isNotEmpty) await tap(tester, find.text('Heute'));
      final now = await saved(tester);
      expect((now.perIntake, now.maxIn24h), (1.5, null));
    });

    testWidgets('mit offenen Änderungen wird nicht umgestellt', (tester) async {
      await run(tester, med);
      await show(
        tester,
        MedEditorScreen(db: db, med: await saved(tester)),
        size: const Size(412, 2000),
      );
      await tester.enterText(limit, '4');
      await tap(tester, find.text('Auf feste Zeiten umstellen'));
      expect(find.text('Speicher erst, was du geändert hast.'), findsOneWidget);
      expect(find.byType(SwitchSheet), findsNothing);
    });
  });

  group('Umstellen', () {
    Finder ready() => find.byWidgetPredicate((w) => w is FilledButton && w.onPressed != null);

    Future<void> sheet(WidgetTester tester, String id) async {
      final m = await run(tester, () => db.med(id));
      await show(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showSwitchSheet(context, db, m, now: () => clockNow),
              child: const Text('auf'),
            ),
          ),
        ),
      );
      await tap(tester, find.text('auf'));
    }

    Future<void> slot(WidgetTester tester, int hour) => pickTime(tester, Icons.add_rounded, hour, 0);

    testWidgets('auf feste Zeiten: vorher steht da, was gilt, danach stimmt es', (tester) async {
      final id = await run(tester, () => med(max: 3));
      await run(tester, () async {
        await db.addCount(id, 10);
        await db.takeAsNeeded(id, at(day, 10), 1);
      });
      await sheet(tester, id);
      expect(find.text('In den letzten 24 Stunden eingetragen: 1\u00a0Stück, heute, 10:00\u00a0Uhr.'), findsOneWidget);
      expect(find.textContaining('gehen nicht mit'), findsOneWidget);
      expect(find.text('Bei festen Zeiten prüft Kriegich deine eingetragene Grenze nicht.'), findsOneWidget);
      expect(ready(), findsNothing);
      await slot(tester, 20);
      expect(find.text('Auf „Heute“ steht danach noch: 20:00\u00a0Uhr.'), findsOneWidget);
      expect(find.textContaining('gilt damit als genommen'), findsNothing);
      await slot(tester, 8);
      expect(find.text('Für heute gilt damit als genommen: 08:00\u00a0Uhr.'), findsOneWidget);
      expect(find.text('Auf „Heute“ steht danach noch: 20:00\u00a0Uhr.'), findsOneWidget);
      final finger = tester.getCenter(find.text('Umstellen'));
      await tester.tapAt(finger);
      await tester.tapAt(finger);
      await settle(tester);
      expect(find.text('auf'), findsOneWidget);
      final fresh = (await run(tester, db.liveMeds)).single;
      expect((fresh.asNeeded, fresh.restartOf), (false, id));
      expect([for (final t in await run(tester, taken)) (t.medId, t.slotMin)], [(fresh.id, 8 * 60)]);
    });

    testWidgets('auf Bedarf: Einnahmen zählen weiter, die Grenze steht da', (tester) async {
      final id = await run(tester, () => med(asNeeded: false, max: 3, slots: [480]));
      await run(tester, () => db.take(id, day, 480, 1));
      await run(tester, () => db.update(db.intakes).write(IntakesCompanion(takenAt: Value(at(day, 8)))));
      await sheet(tester, id);
      expect(find.text('In den letzten 24 Stunden eingetragen: 1\u00a0Stück, heute, 08:00\u00a0Uhr.'), findsOneWidget);
      expect(find.text('Das zählt danach bei den letzten 24 Stunden mit.'), findsOneWidget);
      expect(find.text('Deine eingetragene Grenze: 3\u00a0Stück.'), findsOneWidget);
      // nichts gezählt, also auch kein Satz über Stücke
      expect(find.textContaining('gehen nicht mit'), findsNothing);
      await tap(tester, find.text('Umstellen'));
      expect((await run(tester, db.liveMeds)).single.asNeeded, isTrue);
      expect(await run(tester, lines), contains('Eingetragen in den letzten 24 Stunden: 1\u00a0Stück.'));
    });

    testWidgets('ohne Stückzahl steht keine Null da', (tester) async {
      final id = await run(tester, med);
      await run(tester, () => db.takeAsNeeded(id, at(day, 9), 0));
      await sheet(tester, id);
      expect(
        find.text('In den letzten 24 Stunden eingetragen: eine Einnahme ohne Stückzahl, heute, 09:00\u00a0Uhr.'),
        findsOneWidget,
      );
    });

    testWidgets('kam inzwischen etwas dazu, wird erst neu gezeigt', (tester) async {
      final id = await run(tester, med);
      await sheet(tester, id);
      await slot(tester, 8);
      expect(find.text('In den letzten 24 Stunden ist nichts eingetragen.'), findsOneWidget);
      await run(tester, () => db.takeAsNeeded(id, at(day, 10), 1));
      await tap(tester, find.text('Umstellen'));
      expect(find.text('Inzwischen gilt etwas anderes. Lies es noch einmal.'), findsOneWidget);
      expect(find.text('Für heute gilt damit als genommen: 08:00\u00a0Uhr.'), findsOneWidget);
      expect((await run(tester, db.liveMeds)).single.id, id);
      await tap(tester, find.text('Umstellen'));
      expect((await run(tester, db.liveMeds)).single.restartOf, id);
    });

    testWidgets('eine Einnahme um 03:30 zählt für gestern, steht aber da', (tester) async {
      clockNow = at(day, 9);
      final id = await run(tester, med);
      await run(tester, () => db.takeAsNeeded(id, at(day, 3, 30), 1));
      await sheet(tester, id);
      await slot(tester, 8);
      expect(find.text('In den letzten 24 Stunden eingetragen: 1\u00a0Stück, heute, 03:30\u00a0Uhr.'), findsOneWidget);
      expect(find.text('Für den heutigen Tag gilt davon nichts. Er beginnt um 04:00\u00a0Uhr.'), findsOneWidget);
      await run(tester, () => db.takeAsNeeded(id, at(day, 8, 30), 2));
      await tap(tester, find.text('Umstellen'));
      expect(
        find.text(
          'In den letzten 24 Stunden eingetragen: 1\u00a0Stück, heute, 03:30\u00a0Uhr und '
          '2\u00a0Stück, heute, 08:30\u00a0Uhr.',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'Für den heutigen Tag gilt davon nur: 2\u00a0Stück, heute, 08:30\u00a0Uhr. Er beginnt um 04:00\u00a0Uhr.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('auch eine spätere Uhrzeit steht im Umstell-Blatt', (tester) async {
      final id = await run(tester, med);
      await run(tester, () => db.takeAsNeeded(id, at(day, 16), 1));
      await sheet(tester, id);
      expect(find.text('Eine Einnahme steht mit späterer Uhrzeit da: heute, 16:00\u00a0Uhr.'), findsOneWidget);
    });

    testWidgets('scheitert das Laden, steht es da und lädt auf Tipp noch mal', (tester) async {
      final id = await run(tester, med);
      await run(tester, () => db.customStatement('ALTER TABLE med_counts RENAME TO weg'));
      await sheet(tester, id);
      expect(find.text('Was sich ändert, ließ sich nicht laden.'), findsOneWidget);
      expect(find.text('Umstellen'), findsNothing);
      await run(tester, () => db.customStatement('ALTER TABLE weg RENAME TO med_counts'));
      await tap(tester, find.text('Noch mal laden'));
      expect(find.text('Was sich ändert, ließ sich nicht laden.'), findsNothing);
      expect(find.text('In den letzten 24 Stunden ist nichts eingetragen.'), findsOneWidget);
      await slot(tester, 20);
      await tap(tester, find.text('Umstellen'));
      expect((await run(tester, db.liveMeds)).single.restartOf, id);
    });

    testWidgets('während es umstellt, schließt Zurück das Blatt nicht', (tester) async {
      final id = await run(tester, med);
      await sheet(tester, id);
      await slot(tester, 20);
      // die offene Transaktion lässt das Umstellen warten
      final free = Completer<void>();
      final held = db.transaction(() async {
        await db.customSelect('SELECT 1').get();
        await free.future;
      });
      await tester.pump();
      await tester.tap(find.text('Umstellen'));
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(SwitchSheet), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      free.complete();
      await run(tester, () => held);
      await settle(tester);
      expect(find.byType(SwitchSheet), findsNothing);
    });

    testWidgets('scheitert es, bleibt alles beim Alten', (tester) async {
      final id = await run(tester, med);
      await sheet(tester, id);
      await slot(tester, 20);
      await block(tester, 'meds');
      await tap(tester, find.text('Umstellen'));
      expect(find.text('Das Umstellen hat nicht geklappt. Tipp noch mal auf „Umstellen“.'), findsOneWidget);
      expect((await run(tester, db.liveMeds)).single.id, id);
      await unblock(tester);
      await tap(tester, find.text('Umstellen'));
      expect((await run(tester, db.liveMeds)).single.restartOf, id);
    });
  });

  testWidgets('Verlauf und Vorbereitung nennen die Zahl der Einträge', (tester) async {
    final appt = await run(tester, () async {
      await db.setGoal(1, daysBefore(day, 9));
      await db.setMedsOn(true, daysBefore(day, 9));
      final id = await med();
      await db.customStatement("UPDATE meds SET start_day = '${daysBefore(day, 9)}'");
      for (final ago in [1, 1, 2]) {
        await db.takeAsNeeded(id, at(daysBefore(day, ago), 12), 1);
      }
      return db.saveAppointment(
        kind: ApptKind.psychiatry,
        title: 'Praxis',
        at: DateTime.now().add(const Duration(days: 2)),
      );
    });
    final line = find.textContaining('Mittel A 10 mg, bei Bedarf, 3-mal eingetragen', skipOffstage: false);
    for (final home in [HistoryScreen(db: db), PrepScreen(db: db, id: appt)]) {
      await show(tester, home, size: const Size(412, 5000));
      for (var i = 0; i < 50 && line.evaluate().isEmpty; i++) {
        await settle(tester);
      }
      expect(line, findsOneWidget, reason: '${home.runtimeType}');
    }
  });

  testWidgets('unter „Mehr“ steht nicht „Heute keine Einnahme“', (tester) async {
    await run(tester, () async {
      await db.setGoal(1, day);
      await med();
    });
    final live = ValueNotifier<Today?>(await run(tester, () => loadToday(db, day, boegen: () async => const [])));
    addTearDown(live.dispose);
    await show(
      tester,
      MoreScreen(
        db: db,
        live: live,
        notifier: FakeNotifier(),
        calendars: FakeCalendars(),
        unlocker: FakeUnlocker(),
        waker: FakeWaker(),
        onWake: () {},
        onBack: () {},
        selected: true,
        boegen: () async => const [],
      ),
      size: const Size(412, 3000),
    );
    expect(find.text('Heute keine Einnahme'), findsNothing);
    expect(find.text(needHeading), findsOneWidget);
  });

  test('im Erinnerungsplan stehen weder Name noch Menge, und nichts erinnert daran', () async {
    final notifier = FakeNotifier();
    final replanner = Replanner(db, notifier, FakeCalendars(), now: () => clockNow);
    addTearDown(replanner.dispose);
    // ohne ein festes Mittel wäre der Plan leer
    await db.setGoal(1, day);
    final fixed = await med(name: 'Mittel B', asNeeded: false, slots: [20 * 60]);
    await replanner.replan();
    final before = [for (final p in notifier.scheduled) '$p'];
    expect(before, isNotEmpty);
    final id = await med(max: 7.5, pieces: 2.5);
    await db.takeAsNeeded(id, at(day, 9), 2.5);
    await replanner.replan();
    expect([for (final p in notifier.scheduled) '$p'], before);
    final texts = await PingTexts.load();
    final plan = [for (final p in notifier.scheduled) '$p ${texts.of(p)}'].join();
    for (final word in ['Mittel', fixed, id, '10 mg', '2,5', '2½', '7,5', '7½', 'Bedarf']) {
      expect(plan, isNot(contains(word)));
    }
  });

  test('kein Text gibt einen Rat oder eine Erlaubnis', () {
    final sources = Directory('lib/features/meds').listSync().whereType<File>();
    expect(sources, isNotEmpty);
    for (final f in sources) {
      final text = f.readAsLinesSync().where((l) => !l.trim().startsWith('//')).join('\n').toLowerCase();
      for (final word in ['noch frei', 'möglich', 'in ordnung', 'erlaubt', 'darfst', 'unbedenklich', 'wieder nehmen']) {
        expect(text, isNot(contains(word)), reason: f.path);
      }
    }
  });

  for (final (kind, look, scale, size) in [
    ('hell', Brightness.light, 1.0, const Size(412, 892)),
    ('dunkel', Brightness.dark, 1.0, const Size(412, 892)),
    ('200', Brightness.light, 2.0, const Size(360, 1500)),
  ]) {
    testWidgets('kein Überlauf, 48er Tippflächen und Kontrast, $kind', (tester) async {
      final semantics = tester.ensureSemantics();
      Future<void> check(String name) async {
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await takePicture(tester, 'bedarf_${name}_$kind');
      }

      const long = 'Beispielname mit sehr langem Zusatz retard';
      await run(tester, () => med(name: 'Mittel B', asNeeded: false, slots: [480]));
      final id = await run(tester, () => med(name: long, max: 2, pieces: 1.5));
      await run(tester, () => db.takeAsNeeded(id, at(day, 9), 1.5));
      await show(tester, page(), look: look, scale: scale, size: size);
      await tester.ensureVisible(find.text('Andere Angabe'));
      await settle(tester);
      await check('karte');
      await tap(tester, find.text('Andere Angabe'));
      await check('angabe');
      Navigator.pop(tester.element(find.byType(OtherIntakeSheet)));
      await settle(tester);
      await tap(tester, find.text('Genommen'));
      expect(find.text(over), findsOneWidget);
      await check('frage');
      await tap(tester, find.text('Schon genommen, eintragen'));
      await check('eingetragen');
      await tap(tester, find.text('Schließen'));
      await check('snackbar');
      await run(tester, () => db.takeAsNeeded(id, at(day, 16), 1));
      ScaffoldMessenger.of(tester.element(find.byType(MedsScreen))).removeCurrentSnackBar();
      await settle(tester);
      await tester.ensureVisible(find.text('Eintrag löschen'));
      await settle(tester);
      await check('spaeter');
      await tap(tester, find.text('Eintrag löschen'));
      await check('loeschen');
      await tap(tester, find.textContaining('09:00').last);
      await check('loeschen_frage');
      await tap(tester, find.text('Nicht löschen'));

      final m = await run(tester, () => db.med(id));
      await show(
        tester,
        MedEditorScreen(db: db, med: m),
        look: look,
        scale: scale,
        size: size,
      );
      await check('editor');
      await tap(tester, find.text('Auf feste Zeiten umstellen'));
      await tap(tester, find.descendant(of: find.byType(SwitchSheet), matching: find.text('Nach dem Aufwachen')));
      await check('umstellen');
      await show(
        tester,
        MedEditorScreen(db: db),
        look: look,
        scale: scale,
        size: size,
      );
      await tap(tester, find.text('Anderes Medikament'));
      await tap(tester, find.text(needHeading));
      await check('neu');
      semantics.dispose();
    });
  }
}
