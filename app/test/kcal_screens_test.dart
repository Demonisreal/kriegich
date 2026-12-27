import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/kcal_days.dart';
import 'package:schritt/features/food/kcal.dart' show numberIn, thousands;
import 'package:schritt/features/food/macros.dart' show macrosUnknown;
import 'package:schritt/features/food/meal_sheet.dart';
import 'package:schritt/features/settings/settings_screen.dart';
import 'package:schritt/features/shell/section_bar.dart';
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/today/track.dart';
import 'package:schritt/food/open_food.dart' show OffHitch;
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

const mince = '4006381333931';
const mince2 = '4000417025005';
const counter = '2912345678906';
const lean = Macros(protein: 20, fat: 17, carbs: 0);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late String day;
  late FakeOpenFood web;
  late FakeScanners scanners;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    web = FakeOpenFood();
    scanners = FakeScanners();
    db = await bareDb();
    await db.savePrefs(
      const SettingsCompanion(
        foodOn: Value(true),
        kcalOn: Value(true),
        onboarded: Value(true),
        notifyAsked: Value(true),
      ),
    );
    day = await db.today();
    await db.setGoal(1, day);
  });
  tearDown(() => db.close());

  Future<Dish> dish(String name, String lines, {Effort effort = Effort.cook, int servings = 2}) async {
    final id = await db.saveDish(
      DishesCompanion(name: Value(name), effort: Value(effort), servings: Value(servings)),
      lines,
    );
    return db.dish(id);
  }

  Future<void> worth(Dish d, Map<int, double> kcal) async {
    final lines = await db.dishLines(d.id);
    for (final MapEntry(key: at, value: kcal100) in kcal.entries) {
      await db.pickKcal(
        LineSpot(lines[at].id),
        kcal100: Value(kcal100),
        source: const Value(KcalSource.own),
        sourceKey: const Value(null),
      );
    }
  }

  // 400 g zu 230 kcal, also 920 im Topf und 460 je Portion
  Future<Pot> chili() async {
    final d = await dish('Chili', '400 g Hackfleisch');
    await worth(d, {0: 230});
    return db.cook(d, day);
  }

  Future<String> eat(String name, {int? min, int? max, Pot? pot, double? share, ShareKind? kind, String? on}) =>
      db.saveMeal(
        MealsCompanion(
          day: Value(on ?? day),
          name: Value(name),
          dishId: Value(pot?.dishId),
          potId: Value(pot?.id),
          share: Value(share),
          shareKind: Value(kind),
          kcalMin: Value(min),
          kcalMax: Value(max),
        ),
      );

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<void> until(WidgetTester tester, bool Function() there, [String? why]) async {
    for (var i = 0; i < 60 && !there(); i++) {
      await settle(tester);
    }
    expect(there(), isTrue, reason: why);
  }

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    // so lange ist eine neue Frage auf „Heute“ gegen Doppeltipps gesperrt
    await tester.pump(const Duration(milliseconds: 420));
    await tester.tap(f);
    await settle(tester);
  }

  Future<T> read<T>(WidgetTester tester, Future<T> Function() from) async => (await tester.runAsync(from)) as T;

  // scheitert jedes Schreiben, bis der Test ihn wieder löscht
  Future<void> full(WidgetTester tester, String table, {String on = 'UPDATE'}) => tester.runAsync(
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );

  Future<void> space(WidgetTester tester) => tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));

  void tall(WidgetTester tester, {double scale = 1}) {
    tester.view.physicalSize = const Size(1080, 7500);
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
  }

  Finder point(String word) => find.descendant(of: find.byType(SectionBar), matching: find.text(word));

  Future<void> openApp(WidgetTester tester, {double scale = 1, Brightness look = Brightness.light}) async {
    tall(tester, scale: scale);
    final notifier = FakeNotifier();
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: Shell(
          db: db,
          notifier: notifier,
          calendars: FakeCalendars(),
          unlocker: FakeUnlocker(),
          openFood: web,
          scanner: scanners.call,
          replanner: Replanner(
            db,
            notifier,
            FakeCalendars(),
            waker: FakeWaker(),
            vision: FakeVision(),
            dir: Directory.systemTemp,
          ),
          now: () => berlin(day, 12),
          boegen: () async => const [],
        ),
      ),
    );
    await until(tester, () => seen(find.byType(SectionBar)));
    await settle(tester);
  }

  Future<void> openFood(WidgetTester tester, {double scale = 1, Brightness look = Brightness.light}) async {
    await openApp(tester, scale: scale, look: look);
    await tester.tap(point('Essen'));
    await until(tester, () => seen(find.widgetWithText(FilledButton, 'Eintragen')));
  }

  Future<void> openSettings(WidgetTester tester, {double scale = 1, Brightness look = Brightness.light}) async {
    tall(tester, scale: scale);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: SettingsScreen(
          db: db,
          notifier: FakeNotifier(),
          calendars: FakeCalendars(),
          unlocker: FakeUnlocker(),
          boegen: () async => const [],
        ),
      ),
    );
    await settle(tester);
  }

  final sum = find.byKey(const ValueKey('kalorien'));

  // alles aus der Kalorienzeile ohne den Satz zu Eiweiß und Co., geschützte Leerzeichen als normale
  String line(WidgetTester tester) => [
    for (final t in tester.widgetList<RichText>(find.descendant(of: sum, matching: find.byType(RichText))))
      if (t.text.toPlainText() case final text when text != macrosUnknown) text,
  ].join('\n').replaceAll('\u00a0', ' ');

  Map<String, Color?> inks(WidgetTester tester) {
    final found = <String, Color?>{};
    for (final t in tester.widgetList<RichText>(find.descendant(of: sum, matching: find.byType(RichText)))) {
      void walk(InlineSpan span, Color? above) {
        final ink = span.style?.color ?? above;
        if (span is! TextSpan) return;
        if (span.text case final text?) found[text.replaceAll('\u00a0', ' ').trim()] = ink;
        for (final part in span.children ?? const <InlineSpan>[]) {
          walk(part, ink);
        }
      }

      walk(t.text, null);
    }
    return found;
  }

  Finder field(String label) => find.descendant(
    of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label),
    matching: find.byType(TextField),
  );

  Future<void> write(WidgetTester tester, String label, String text) async {
    await tester.ensureVisible(field(label));
    await tester.enterText(field(label), text);
    await tester.pumpAndSettle();
  }

  String plain(Widget w) => (w is RichText ? w.text.toPlainText() : '').replaceAll('\u00a0', ' ');

  Finder saying(String text) => find.byWidgetPredicate((w) => plain(w).contains(text), description: text);

  // Mengen haben geschützte Leerzeichen, find.text träfe sie nicht
  Finder said(String text) => find.byWidgetPredicate((w) => plain(w) == text, description: text);

  final save = find.widgetWithText(FilledButton, 'Speichern');

  Future<void> openDish(WidgetTester tester, String name) async {
    await tap(tester, find.text('Alle Gerichte'));
    await until(tester, () => seen(find.widgetWithText(TrackRow, name)));
    await tap(tester, find.widgetWithText(TrackRow, name).last);
    await until(tester, () => seen(find.text('Bearbeiten')));
    await settle(tester);
  }

  // zwei Tipps, bevor der erste fertig ist
  Future<void> twice(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.tap(f, warnIfMissed: false);
    await settle(tester);
  }

  double contrast(Color a, Color b) {
    final (light, dark) = (a.computeLuminance(), b.computeLuminance());
    return light > dark ? (light + .05) / (dark + .05) : (dark + .05) / (light + .05);
  }

  test('das Rot hält 4,5:1 auf Grund und Karte und ist nicht der Ton der nächsten Aufgabe', () {
    for (final p in [Palette.light, Palette.dark]) {
      for (final under in [p.ground, p.chip]) {
        expect(contrast(p.over, under), greaterThan(4.5));
      }
      expect(p.over, isNot(p.now));
    }
    expect(contrast(Palette.light.over, Palette.light.ground), closeTo(6.33, .01));
    expect(contrast(Palette.dark.over, Palette.dark.ground), closeTo(7.51, .01));
  });

  test('das Rot steht nur in der Kalorienzeile', () {
    final users = [
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.dart') && f.readAsStringSync().contains(RegExp(r'\bp\.over\b|\)\.over\b'))) f.path,
    ];
    expect(users, ['lib/features/food/kcal_line.dart']);
  });

  test('der Punkt vor drei Ziffern trennt Tausender, sonst ist er ein Komma', () {
    for (final (text, n) in const [
      ('1.200', 1200.0),
      ('1.200,5', 1200.5),
      (' 12.345.678 ', 12345678.0),
      ('1200', 1200.0),
      ('1.5', 1.5),
      ('1,5', 1.5),
      ('0.250', .25),
      ('1.2000', 1.2),
      ('1.200.5', null),
      ('', null),
      ('-3', null),
      ('viel', null),
    ]) {
      expect(numberIn(text), n, reason: text);
    }
  });

  group('Ausgeschaltet', () {
    testWidgets('zurück in „Essen“ blitzt die Summe nicht noch einmal auf', (tester) async {
      await tester.runAsync(() => eat('Döner', min: 500));
      await openFood(tester);
      expect(sum, findsOneWidget);
      await tap(tester, find.text('Alle Gerichte'));
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(kcalOn: Value(false))));
      await settle(tester);
      await tester.tap(find.byType(BackButton).last);
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        expect(sum, findsNothing, reason: 'Bild $i');
      }
      await settle(tester);
      expect(sum, findsNothing);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(kcalOn: Value(true))));
      await until(tester, () => seen(sum));
    });

    for (final (name, change) in [
      ('nach dem Ausschalten', const SettingsCompanion(kcalOn: Value(false))),
      ('nach der Tagesgrenze', const SettingsCompanion(dayStartMin: Value(0))),
    ]) {
      testWidgets('$name bleibt die alte Summe auch dann nicht stehen, wenn das Laden scheitert', (tester) async {
        final zone = noonZone();
        await tester.runAsync(() async {
          await db.savePrefs(SettingsCompanion(timeZone: Value(zone), dayStartMin: const Value(15 * 60)));
          day = await db.today();
          await eat('Döner', min: 500);
        });
        await openFood(tester);
        expect(sum, findsOneWidget);
        await tester.runAsync(() async {
          await db.customStatement('ALTER TABLE shopping RENAME TO weg');
          await db.savePrefs(change);
        });
        await until(tester, () => !seen(sum));
        expect(find.text('Alle Gerichte'), findsOneWidget);
      });
    }

    testWidgets('mit ausgeblendeter Karte steht nirgends eine Zahl und kein neuer Knopf', (tester) async {
      await tester.runAsync(() async {
        final pot = await chili();
        await eat('Chili', pot: pot, share: 1, kind: ShareKind.portion);
        await eat('Döner', min: 900);
        await db.setKcalGoal(1500);
        await db.savePrefs(const SettingsCompanion(kcalOn: Value(false)));
        await db.closeKcalOffer();
      });
      void none(String where) {
        for (final word in ['kcal', 'Kalorie', 'Nährwert', 'Anteil', 'Gramm', 'über dem Ziel', 'Wie viel?']) {
          expect(saying(word), findsNothing, reason: '$word in $where');
        }
      }

      await openFood(tester);
      expect(sum, findsNothing);
      none('Essen');
      await tap(tester, find.widgetWithText(TrackRow, 'Döner').last);
      await until(tester, () => seen(find.text('Mahlzeit ändern')));
      expect(find.text('Portionen'), findsOneWidget);
      none('Mahlzeit ändern');
      await tester.tapAt(const Offset(180, 10));
      await settle(tester);
      await openDish(tester, 'Chili');
      expect(find.text('400 g Hackfleisch'), findsOneWidget);
      none('Gericht');
    });

    testWidgets('mit „Essen“ aus steht auch in den Einstellungen nichts davon', (tester) async {
      await openSettings(tester);
      expect(find.text('Essen'), findsOneWidget);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(foodOn: Value(false))));
      await openSettings(tester);
      expect(find.text('Essen'), findsNothing);
      expect(saying('Kalorien'), findsNothing);
    });
  });

  group('Kalorienzeile', () {
    testWidgets('2.204 bei Ziel 2.200 ist nicht drüber, 2.205 schon', (tester) async {
      final semantics = tester.ensureSemantics();
      final id = await read(tester, () async {
        await db.setKcalGoal(2200);
        return eat('Döner', min: 2204);
      });
      await openFood(tester);
      expect(line(tester), 'Eingetragen: etwa 2.200 kcal · Ziel 2.200');
      expect(inks(tester).values, everyElement(isNot(Palette.light.over)));

      await tester.runAsync(() => db.saveMeal(MealsCompanion(id: Value(id), kcalMin: const Value(2205))));
      await until(tester, () => line(tester).contains('über'));
      expect(line(tester), 'Eingetragen: etwa 2.210 kcal, 10 über dem Ziel · Ziel 2.200');
      expect(inks(tester)['etwa 2.210 kcal'], Palette.light.over);
      expect(inks(tester)['10 über dem Ziel'], Palette.light.over);
      expect(inks(tester)['Ziel 2.200'], isNot(Palette.light.over));
      expect(
        find.bySemanticsLabel(RegExp(r'^Eingetragen: etwa 2\.210.kcal, 10 über dem Ziel\. Ziel 2\.200\.$')),
        findsOneWidget,
      );
      semantics.dispose();
    });

    testWidgets('mit dem Schalter aus bleibt es schwarz, ohne Zusatz und ohne Rest', (tester) async {
      await tester.runAsync(() async {
        await db.setKcalGoal(2200);
        await db.savePrefs(const SettingsCompanion(kcalAlertOn: Value(false)));
        await eat('Döner', min: 2600);
      });
      await openFood(tester);
      expect(line(tester), 'Eingetragen: etwa 2.600 kcal · Ziel 2.200');
      expect(inks(tester).values, everyElement(isNot(Palette.light.over)));
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(kcalAlertOn: Value(true))));
      await until(tester, () => line(tester).contains('400 über dem Ziel'));
    });

    testWidgets('unter dem Ziel steht kein Rest, ohne Ziel nur die Summe', (tester) async {
      await tester.runAsync(() => eat('Döner', min: 500, max: 900));
      await openFood(tester);
      expect(line(tester), 'Eingetragen: etwa 800 kcal');
      await tester.runAsync(() => db.setKcalGoal(2200));
      await until(tester, () => line(tester).contains('Ziel'));
      expect(line(tester), 'Eingetragen: etwa 800 kcal · Ziel 2.200');
      for (final word in ['übrig', 'noch', 'Rest']) {
        expect(line(tester), isNot(contains(word)));
      }
    });

    testWidgets('halb bekannt heißt „mindestens“, darunter steht, was fehlt', (tester) async {
      await tester.runAsync(() async {
        final d = await dish('Chili', '400 g Hackfleisch\n200 g Bohnen\nSalz');
        await worth(d, {0: 230});
        await eat('Chili', pot: await db.cook(d, day), share: 1, kind: ShareKind.portion);
        await eat('Döner');
      });
      await openFood(tester);
      expect(line(tester), 'Eingetragen: mindestens 460 kcal\nEs fehlt: Chili (Bohnen, Salz), Döner');
    });

    testWidgets('ist gar nichts bekannt, steht dort keine 0', (tester) async {
      await tester.runAsync(() async {
        await db.setKcalGoal(2200);
        await eat('Döner');
      });
      await openFood(tester);
      expect(line(tester), 'Kalorien für heute sind noch unbekannt.\nEs fehlt: Döner');
      await tester.runAsync(() => eat('Wasser', min: 0));
      await settle(tester);
      expect(line(tester), isNot(contains('0 kcal')));
    });

    testWidgets('Gramm ohne Gewicht vom Topf sagen, was fehlt', (tester) async {
      await tester.runAsync(() async => eat('Chili', pot: await chili(), share: 300, kind: ShareKind.grams));
      await openFood(tester);
      expect(line(tester), contains('Es fehlt: Chili (Gewicht vom Topf)'));
    });

    testWidgets('fehlt nur die Menge, steht das da', (tester) async {
      await tester.runAsync(() async => eat('Chili', pot: await chili()));
      await openFood(tester);
      expect(line(tester), 'Kalorien für heute sind noch unbekannt.\nEs fehlt: Chili (Menge)');
    });

    testWidgets('ohne Mahlzeit fehlt sie, ebenso nach „Heute geht nichts“', (tester) async {
      await openFood(tester);
      expect(sum, findsNothing);
      await tester.runAsync(() => eat('Döner', min: 500));
      await until(tester, () => seen(sum));
      await tester.runAsync(() => tokenActions(db, day).quietToday());
      await until(tester, () => !seen(sum));
    });

    testWidgets('nach der Tagesgrenze ist die Summe von gestern weg', (tester) async {
      final zone = noonZone();
      await tester.runAsync(() async {
        await db.savePrefs(SettingsCompanion(timeZone: Value(zone), dayStartMin: const Value(15 * 60)));
        day = await db.today();
        await eat('Döner', min: 500);
      });
      await openFood(tester);
      expect(sum, findsOneWidget);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(dayStartMin: Value(0))));
      await until(tester, () => !seen(sum));
      await tap(tester, find.text('Früher'));
      await until(tester, () => seen(find.widgetWithText(TrackRow, 'Döner')));
      expect(saying('kcal'), findsNothing);
    });

    testWidgets('bei 200 % stehen Zahl, Zusatz und Ziel untereinander, nichts ist gekürzt', (tester) async {
      await tester.runAsync(() async {
        await db.setKcalGoal(2200);
        await eat('Döner', min: 2520);
      });
      await openFood(tester, scale: 2);
      expect(line(tester), 'Eingetragen:\netwa 2.520 kcal\n320 über dem Ziel\nZiel 2.200');
      expect(tester.takeException(), isNull);
    });
  });

  group('Einstellungen', () {
    Future<void> open(WidgetTester tester) async {
      await openSettings(tester);
      await tap(tester, find.text('Essen'));
      await until(tester, () => seen(find.widgetWithText(SwitchListTile, 'Kalorien')));
    }

    const careful = 'Wenn dir Zahlen beim Essen nicht guttun, lass das aus. Alles andere geht auch so.';

    testWidgets('Einschalten zeigt einmal den Satz und dann den Rest', (tester) async {
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(kcalOn: Value(false))));
      await open(tester);
      expect(find.text(careful), findsNothing);
      for (final hidden in ['Zeigen, wenn ich über dem Ziel bin', 'Ziel am Tag', 'Bedarf schätzen']) {
        expect(find.text(hidden), findsNothing);
      }
      await tap(tester, find.widgetWithText(SwitchListTile, 'Kalorien'));
      expect((await read(tester, db.prefs)).kcalOn, isTrue);
      expect(find.text(careful), findsOneWidget);
      expect(find.text('Ziel am Tag'), findsOneWidget);
      await open(tester);
      expect(find.text(careful), findsNothing);
      await tap(tester, find.widgetWithText(SwitchListTile, 'Zeigen, wenn ich über dem Ziel bin'));
      expect((await read(tester, db.prefs)).kcalAlertOn, isFalse);
      await tap(tester, find.widgetWithText(SwitchListTile, 'Kalorien'));
      expect((await read(tester, db.prefs)).kcalOn, isFalse);
      expect(find.text('Ziel am Tag'), findsNothing);
    });

    testWidgets('das Ziel endet an der Untergrenze und sagt es', (tester) async {
      await tester.runAsync(() => db.setKcalGoal(1550));
      await open(tester);
      expect(find.text('Weniger rechnet Kriegich nicht.'), findsNothing);
      await tap(tester, find.byTooltip('Weniger Kalorien'));
      expect((await read(tester, db.prefs)).kcalGoal, 1500);
      expect(find.text('Weniger rechnet Kriegich nicht.'), findsOneWidget);
      await tap(tester, find.byTooltip('Weniger Kalorien'));
      expect((await read(tester, db.prefs)).kcalGoal, 1500);
      await tap(tester, find.byTooltip('Mehr Kalorien'));
      expect((await read(tester, db.prefs)).kcalGoal, 1550);
    });

    testWidgets('Ziel leeren lässt sich zurücknehmen', (tester) async {
      await tester.runAsync(() => db.setKcalGoal(2300));
      await open(tester);
      await tap(tester, find.text('Leeren'));
      expect((await read(tester, db.prefs)).kcalGoal, isNull);
      await tap(tester, find.text('Rückgängig'));
      expect((await read(tester, db.prefs)).kcalGoal, 2300);
      await until(tester, () => seen(said('2.300 kcal')));
    });

    testWidgets('Speichern scheitert: der Satz steht da und das alte Ziel bleibt', (tester) async {
      await tester.runAsync(() => db.setKcalGoal(2300));
      await open(tester);
      await full(tester, 'settings');
      await tap(tester, find.byTooltip('Mehr Kalorien'));
      expect(find.text(notSaved), findsOneWidget);
      await space(tester);
      expect((await read(tester, db.prefs)).kcalGoal, 2300);
    });

    testWidgets('Bedarf schätzen: ohne Gewicht erst das Gewicht, dann der Bedarf, nie weniger', (tester) async {
      final year = int.parse(day.substring(0, 4));
      await open(tester);
      await tap(tester, find.text('Bedarf schätzen'));
      await until(tester, () => seen(field('Gewicht in Kilogramm')));
      await write(tester, 'Gewicht in Kilogramm', '80');
      await tap(tester, save);
      await until(tester, () => seen(field('Größe in Zentimetern')));
      final take = find.widgetWithText(FilledButton, 'Als Ziel nehmen');
      expect(tester.widget<FilledButton>(take).onPressed, isNull);
      await write(tester, 'Größe in Zentimetern', '180');
      await write(tester, 'Geburtsjahr', '${year - 30}');
      await tap(tester, find.widgetWithText(ChoiceChip, 'Männlich'));
      await tap(tester, find.text('Fast nur sitzen'));
      expect(saying('etwa 2.500 kcal am Tag'), findsOneWidget);
      expect(saying('BMI'), findsNothing);
      await twice(tester, take);
      final p = await read(tester, db.prefs);
      expect((p.kcalGoal, p.heightCm, p.birthYear, p.formula, p.activity), (2500, 180, year - 30, Formula.m, 1.4));
      expect((await read(tester, () => db.weightsBetween(day, day))).single.weightG, 80000);
      await tap(tester, find.text('Rückgängig'));
      final back = await read(tester, db.prefs);
      expect((back.kcalGoal, back.heightCm, back.formula), (null, null, null));
    });

    // 80 kg, 180 cm, 30 Jahre: 1.780 kcal in Ruhe
    Future<void> openNeed(
      WidgetTester tester, {
      int grams = 80000,
      double activity = 1.4,
      int? goal,
      double scale = 1,
    }) async {
      final year = int.parse(day.substring(0, 4));
      await tester.runAsync(() async {
        await db.saveWeight(day, grams);
        await db.savePrefs(
          SettingsCompanion(
            heightCm: const Value(180),
            birthYear: Value(year - 30),
            formula: const Value(Formula.m),
            activity: Value(activity),
            kcalGoal: Value(goal),
          ),
        );
      });
      await openSettings(tester, scale: scale);
      await tap(tester, find.text('Essen'));
      await until(tester, () => seen(find.text('Bedarf schätzen')));
      await tap(tester, find.text('Bedarf schätzen'));
      await until(tester, () => seen(find.text('Was möchtest du?')));
    }

    Finder aim(String word) => find.widgetWithText(ChoiceChip, word);
    bool chosen(WidgetTester tester, String word) => tester.widget<ChoiceChip>(aim(word)).selected;
    final take = find.widgetWithText(FilledButton, 'Als Ziel nehmen');

    for (final (word, purpose, goal) in [
      ('Gewicht halten', 'Halten', 2500),
      ('Abnehmen', 'Abnehmen', 2200),
      ('Zunehmen', 'Zunehmen', 2800),
    ]) {
      testWidgets('Vorhaben „$word“: Bedarf und Ziel stehen da, gespeichert wird das Ziel', (tester) async {
        await openNeed(tester);
        expect(chosen(tester, 'Gewicht halten'), isTrue);
        await tap(tester, aim(word));
        expect(chosen(tester, word), isTrue);
        expect(said('Dein Körper braucht geschätzt etwa 2.500 kcal am Tag.'), findsOneWidget);
        expect(said('Ziel zum $purpose: etwa ${thousands(goal)} kcal'), findsOneWidget);
        expect(saying('Tiefer geht das Ziel nicht'), findsNothing);
        expect(saying('echter Bedarf kann abweichen'), findsOneWidget);
        await tap(tester, take);
        expect((await read(tester, db.prefs)).kcalGoal, goal);
        await tap(tester, find.text('Rückgängig'));
        expect((await read(tester, db.prefs)).kcalGoal, isNull);
      });
    }

    testWidgets('die Untergrenze gilt auch beim Abnehmen und sagt es', (tester) async {
      await openNeed(tester, activity: 1.1);
      expect(saying('Tiefer geht das Ziel nicht'), findsNothing);
      await tap(tester, aim('Abnehmen'));
      expect(said('Ziel zum Abnehmen: etwa 1.780 kcal'), findsOneWidget);
      expect(find.text('Tiefer geht das Ziel nicht. Weniger rechnet Kriegich nicht.'), findsOneWidget);
      await tap(tester, take);
      expect((await read(tester, db.prefs)).kcalGoal, 1780);
    });

    testWidgets('knapp unter 18,5 steht statt „Abnehmen“ ein Satz, knapp darüber der Chip', (tester) async {
      await openNeed(tester, grams: 59900);
      expect(aim('Abnehmen'), findsNothing);
      expect(find.text('Abnehmen gibt es hier bei deinem Gewicht und deiner Größe nicht.'), findsOneWidget);
      expect(aim('Zunehmen'), findsOneWidget);
      expect(saying('BMI'), findsNothing);
      await openNeed(tester, grams: 60000);
      expect(aim('Abnehmen'), findsOneWidget);
      expect(saying('Abnehmen gibt es hier'), findsNothing);
      await tap(tester, aim('Abnehmen'));
      // mit dem neuen Gewicht geht es nicht mehr, dann gilt wieder Halten
      await tap(tester, find.text('Neues Gewicht'));
      await write(tester, 'Gewicht in Kilogramm', '59');
      await tap(tester, save);
      await until(tester, () => seen(saying('59,0 kg')) && !seen(save));
      expect(aim('Abnehmen'), findsNothing);
      expect(chosen(tester, 'Gewicht halten'), isTrue);
      expect(saying('Ziel zum Halten'), findsOneWidget);
    });

    testWidgets('fehlt eine Angabe, steht kein Ziel da, das Vorhaben bleibt gewählt', (tester) async {
      await openNeed(tester);
      await tap(tester, aim('Abnehmen'));
      await write(tester, 'Größe in Zentimetern', '');
      expect(find.text('Dafür fehlt noch: Größe.'), findsOneWidget);
      expect(saying('Ziel zum'), findsNothing);
      expect(tester.widget<FilledButton>(take).onPressed, isNull);
      await write(tester, 'Größe in Zentimetern', '180');
      expect(said('Ziel zum Abnehmen: etwa 2.200 kcal'), findsOneWidget);
    });

    testWidgets('beim nächsten Öffnen ist gewählt, was am nächsten an diesem Ziel liegt', (tester) async {
      for (final (goal, word) in [
        (2200, 'Abnehmen'),
        (2800, 'Zunehmen'),
        (2500, 'Gewicht halten'),
        (2210, 'Abnehmen'),
        (2040, 'Gewicht halten'),
        (null, 'Gewicht halten'),
      ]) {
        await openNeed(tester, goal: goal);
        expect(chosen(tester, word), isTrue, reason: '$goal');
        expect((await read(tester, db.prefs)).kcalGoal, goal);
        await tester.tapAt(const Offset(180, 10));
        await settle(tester);
        expect(find.text('Verwerfen'), findsNothing, reason: 'nichts geändert');
      }
    });

    testWidgets('200 g weniger lassen Abnehmen gewählt, das Ziel sinkt mit', (tester) async {
      await openNeed(tester, grams: 79800, goal: 2200);
      expect(chosen(tester, 'Abnehmen'), isTrue);
      expect(said('Ziel zum Abnehmen: etwa 2.190 kcal'), findsOneWidget);
      await tap(tester, take);
      await until(tester, () => !seen(find.text('Was möchtest du?')));
      expect((await read(tester, db.prefs)).kcalGoal, 2190);
    });

    testWidgets('fünf Stufen, eine gespeicherte 1,6 bleibt gewählt und wird nicht umgeschrieben', (tester) async {
      await openNeed(tester, activity: 1.6);
      for (final word in [
        'Fast nur sitzen',
        'Viel sitzen, ab und zu gehen',
        'Sitzen und gehen im Wechsel',
        'Viel gehen und stehen',
        'Körperlich schwere Arbeit',
      ]) {
        expect(chosen(tester, word), word == 'Sitzen und gehen im Wechsel', reason: word);
      }
      expect(said('Dein Körper braucht geschätzt etwa 2.850 kcal am Tag.'), findsOneWidget);
      await tap(tester, take);
      expect((await read(tester, db.prefs)).activity, 1.6);
      await openNeed(tester);
      await tap(tester, aim('Viel sitzen, ab und zu gehen'));
      expect(said('Dein Körper braucht geschätzt etwa 2.670 kcal am Tag.'), findsOneWidget);
      await tap(tester, take);
      expect((await read(tester, db.prefs)).activity, 1.5);
    });

    Future<void> weigh(WidgetTester tester, String kilos) async {
      await tap(tester, find.text('Neues Gewicht'));
      await write(tester, 'Gewicht in Kilogramm', kilos);
      await tap(tester, save);
      await until(tester, () => seen(saying('$kilos,0 kg')) && !seen(save));
    }

    Future<int?> weight(WidgetTester tester) async =>
        (await read(tester, () => db.weightsBetween(day, day))).firstOrNull?.weightG;

    testWidgets('„Neues Gewicht“ ohne Ziel: Rückgängig holt das von vorher', (tester) async {
      await tester.runAsync(() => db.saveWeight(day, 80000));
      await open(tester);
      await tap(tester, find.text('Bedarf schätzen'));
      await weigh(tester, '82');
      await weigh(tester, '83');
      expect(await weight(tester), 83000);
      await tester.tapAt(const Offset(180, 10));
      await until(tester, () => seen(find.text('Gewicht gespeichert')));
      await tap(tester, find.text('Rückgängig'));
      expect(await weight(tester), 80000);
    });

    testWidgets('vor und nach der Tagesgrenze gewogen: Rückgängig nimmt beide Tage zurück', (tester) async {
      final zone = noonZone();
      final before = await read(tester, () async {
        await db.savePrefs(SettingsCompanion(timeZone: Value(zone), dayStartMin: const Value(15 * 60)));
        final before = await db.today();
        await db.saveWeight(before, 80000);
        return before;
      });
      await open(tester);
      await tap(tester, find.text('Bedarf schätzen'));
      await weigh(tester, '82');
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(dayStartMin: Value(0))));
      await weigh(tester, '83');
      Future<List<int>> kept() async => [
        for (final w in await read(tester, () => db.weightsBetween(before, nextDay(before)))) w.weightG,
      ];
      expect(await kept(), [82000, 83000]);
      await tester.tapAt(const Offset(180, 10));
      await until(tester, () => seen(find.text('Gewicht gespeichert')));
      await tap(tester, find.text('Rückgängig'));
      expect(await kept(), [80000]);
    });

    Future<void> takeNeed(WidgetTester tester) async {
      await tester.runAsync(() async {
        await db.saveWeight(day, 80000);
        await db.savePrefs(
          const SettingsCompanion(birthYear: Value(1990), formula: Value(Formula.m), activity: Value(1.4)),
        );
      });
      await open(tester);
      await tap(tester, find.text('Bedarf schätzen'));
      await write(tester, 'Größe in Zentimetern', '180');
      await weigh(tester, '82');
      await tap(tester, find.widgetWithText(FilledButton, 'Als Ziel nehmen'));
      await until(tester, () => seen(find.text('Rückgängig')));
    }

    testWidgets('Ziel und neues Gewicht gehen zusammen zurück', (tester) async {
      await takeNeed(tester);
      expect(await weight(tester), 82000);
      await tap(tester, find.text('Rückgängig'));
      final p = await read(tester, db.prefs);
      expect((p.kcalGoal, p.heightCm, p.birthYear, await weight(tester)), (null, null, 1990, 80000));
    });

    testWidgets('Ziel seitdem geändert: Rückgängig nimmt auch Größe und Gewicht nicht zurück', (tester) async {
      await takeNeed(tester);
      await tester.runAsync(() => db.setKcalGoal(2000));
      await tap(tester, find.text('Rückgängig'));
      final p = await read(tester, db.prefs);
      expect((p.kcalGoal, p.heightCm, await weight(tester)), (2000, 180, 82000));
    });

    testWidgets('Quellen: Wortlaut für den Lebensmittelschlüssel, Open Food Facts mit ODbL', (tester) async {
      await open(tester);
      expect(
        find.text(
          'Max Rubner-Institut (2025): Bundeslebensmittelschlüssel (BLS), Version 4.0 — Deutsche Nährstoffdatenbank. '
          'Karlsruhe. DOI: 10.25826/Data20251217-134202-0. Lizenz CC BY 4.0 '
          '(https://creativecommons.org/licenses/by/4.0/). Gekürzt auf Schlüssel, Name, Kilokalorien, '
          'Eiweiß, Fett und Kohlenhydrate.',
        ),
        findsOneWidget,
      );
      expect(saying('Open Food Facts'), findsWidgets);
      expect(saying('ODbL'), findsOneWidget);
    });
  });

  group('Gericht und Topf', () {
    testWidgets('ohne Nährwert: ein Satz für das ganze Gericht, Treffer wählen, Rückgängig', (tester) async {
      await tester.runAsync(() => dish('Pfannkuchen', '300 g Milch\n200 g Mehl'));
      await openFood(tester);
      await openDish(tester, 'Pfannkuchen');
      expect(saying('Noch ohne Nährwerte.'), findsOneWidget);
      expect(
        tester.getSemantics(find.text('200 g Mehl')),
        isSemantics(isButton: true, hasTapAction: true, onTapHint: 'Nährwert eintragen'),
      );
      await tap(tester, find.text('200 g Mehl'));
      final hits = find.byWidgetPredicate((w) => w.key is ValueKey<String> && '${w.key}'.contains('treffer-'));
      expect(hits.evaluate().length, inInclusiveRange(1, 5));
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      final first = foodSearch(text: 'Mehl').first;
      await tap(tester, hits.first);
      await twice(tester, save);
      await until(tester, () => !seen(save));
      final kept = (await read(tester, db.liveGroceries)).single;
      expect(
        (kept.name, kept.kcal100, kept.source, kept.sourceKey),
        ('Mehl', first.kcal100, KcalSource.bls, first.key),
      );
      expect(saying('Eine Zutat ist noch ohne Nährwert.'), findsOneWidget);
      expect(saying('Zusammen mindestens'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(saying('Noch ohne Nährwerte.')));
      expect(await read(tester, db.liveGroceries), isEmpty);
    });

    testWidgets('selbst eintragen, mit Gramm je Stück; zu viel wird erklärt', (tester) async {
      await tester.runAsync(() => dish('Rührei', '3 Eier', effort: Effort.quick, servings: 1));
      await openFood(tester);
      await openDish(tester, 'Rührei');
      await tap(tester, find.text('3 Eier'));
      await tap(tester, find.text('Selbst eintragen'));
      await write(tester, 'Kilokalorien je 100 Gramm', '1370');
      expect(saying('Mehr als 900'), findsOneWidget);
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await write(tester, 'Kilokalorien je 100 Gramm', '137');
      await write(tester, 'Gramm je Stück', '60');
      await tap(tester, save);
      await until(tester, () => seen(said('Zusammen etwa 250 kcal.')));
      final egg = (await read(tester, db.liveGroceries)).single;
      expect((egg.kcal100, egg.pieceG, egg.source), (137, 60, KcalSource.own));
    });

    testWidgets('Eiweiß, Fett und Kohlenhydrate selbst eintragen, dann steht es je Portion da', (tester) async {
      await tester.runAsync(() => dish('Brot', '200 g Mehl'));
      await openFood(tester);
      await openDish(tester, 'Brot');
      expect(saying('Je Portion'), findsNothing);
      await tap(tester, find.text('200 g Mehl'));
      await tap(tester, find.text('Selbst eintragen'));
      await write(tester, 'Kilokalorien je 100 Gramm', '340');
      await write(tester, 'Eiweiß in Gramm je 100 Gramm', '30');
      await write(tester, 'Kohlenhydrate in Gramm je 100 Gramm', '72');
      expect(saying('mehr als 100 g'), findsOneWidget);
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await write(tester, 'Eiweiß in Gramm je 100 Gramm', '10,5');
      expect(saying('mehr als 100 g'), findsNothing);
      await tap(tester, save);
      await until(tester, () => seen(saying('Je Portion')));
      expect(said('Je Portion: Eiweiß etwa 11 g · Fett unbekannt · Kohlenhydrate etwa 72 g'), findsOneWidget);
      final flour = (await read(tester, db.liveGroceries)).single;
      expect((flour.protein100, flour.fat100, flour.carbs100), (10.5, null, 72));
    });

    testWidgets('fehlt nur die Menge, steht „Gramm fehlen“; Salz braucht keine', (tester) async {
      final d = await read(tester, () async {
        final d = await dish('Suppe', '1 Packung Bohnen\nSalz', servings: 1);
        await worth(d, {0: 100});
        return d;
      });
      await openFood(tester);
      await openDish(tester, 'Suppe');
      await tap(tester, find.text('Gramm fehlen'));
      await write(tester, 'Gramm insgesamt', '250');
      await tap(tester, save);
      await until(tester, () => !seen(find.text('Gramm fehlen')));
      await tap(tester, find.text('Salz'));
      await tap(tester, find.text('Selbst eintragen'));
      await write(tester, 'Kilokalorien je 100 Gramm', '0');
      await tap(tester, save);
      await until(tester, () => seen(said('Zusammen etwa 250 kcal.')));
      expect([for (final p in await read(tester, () => db.dishParts(d.id))) p.grams], [250, 0]);
    });

    testWidgets('scheitert das Speichern, bleibt das Sheet mit allem offen', (tester) async {
      await tester.runAsync(() async => worth(await dish('Brot', '500 g Mehl'), {0: 100}));
      await openFood(tester);
      await openDish(tester, 'Brot');
      await tap(tester, find.text('500 g Mehl'));
      await tap(tester, find.text('Selbst eintragen'));
      await write(tester, 'Kilokalorien je 100 Gramm', '340');
      await full(tester, 'groceries');
      await tap(tester, save);
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('340'), findsOneWidget);
      await space(tester);
      await tap(tester, save);
      await until(tester, () => !seen(save));
      expect((await read(tester, db.liveGroceries)).single.kcal100, 340);
    });

    Future<void> openPot(WidgetTester tester, String name) async {
      await openFood(tester);
      await openDish(tester, name);
      await tap(tester, find.text('Kalorien im Topf'));
      await until(tester, () => seen(find.text('Wiegen')));
    }

    for (final (name, before) in [('kennt ihn der Topf noch nicht', null), ('steht im Topf ein alter', 40.0)]) {
      testWidgets('nur Gramm je Stück im Topf: der Nährwert bleibt überall, auch $name', (tester) async {
        final (d, pot) = await read(tester, () async {
          final d = await dish('Suppe', '2 Zwiebeln', servings: 1);
          if (before != null) await worth(d, {0: before});
          final pot = await db.cook(d, day);
          await worth(d, {0: 50});
          return (d, pot);
        });
        await openPot(tester, 'Suppe');
        await tap(tester, said('2 Zwiebeln'));
        await write(tester, 'Gramm je Stück', '100');
        await tap(tester, save);
        await until(tester, () => !seen(save));
        final onion = (await read(tester, db.liveGroceries)).single;
        expect((onion.kcal100, onion.pieceG, onion.source), (50, 100, KcalSource.own));
        expect((await read(tester, () => db.dishParts(d.id))).single.kcal100, 50);
        final part = potParts(await read(tester, () => db.potRow(pot.id))).single;
        expect((part.grams, part.kcal100), (200, before ?? 50));
      });
    }

    testWidgets('nur Eiweiß im alten Topf: seine Kalorien bleiben, das Lebensmittel auch', (tester) async {
      final pot = await read(tester, () async {
        final d = await dish('Chili', '400 g Hackfleisch');
        await worth(d, {0: 230});
        final pot = await db.cook(d, day);
        await worth(d, {0: 150});
        return pot;
      });
      final was = (await read(tester, db.liveGroceries)).single;
      await openPot(tester, 'Chili');
      await tap(tester, said('400 g Hackfleisch'));
      await tap(tester, find.text('Selbst eintragen'));
      expect(find.text('230'), findsOneWidget);
      await write(tester, 'Eiweiß in Gramm je 100 Gramm', '20');
      expect(said('Gilt nur für diesen Topf. Das Lebensmittel hat inzwischen 150 kcal je 100 g.'), findsOneWidget);
      await tap(tester, save);
      await until(tester, () => !seen(save));
      final fact = potFact(await read(tester, () => db.potRow(pot.id)));
      expect(potKcal(parts: fact.parts).kcal, 920);
      expect(mealMacros(pot: fact, share: 1, kind: ShareKind.portion).protein?.min, 40);
      expect((await read(tester, db.liveGroceries)).single, was);
      await tap(tester, find.text('Rückgängig'));
      final part = potParts(await read(tester, () => db.potRow(pot.id))).single;
      expect((part.kcal100, part.macros100), (230, const Macros()));
    });

    testWidgets('„1.200“ sind tausendzweihundert Gramm', (tester) async {
      final pot = await read(tester, chili);
      await openPot(tester, 'Chili');
      await tap(tester, find.text('Gewicht vom Essen'));
      await write(tester, 'Gewicht in Gramm', '1.200');
      await tap(tester, save);
      expect((await read(tester, () => db.potRow(pot.id))).weightG, 1200);
      await until(tester, () => !seen(save));
      await tap(tester, said('400 g Hackfleisch'));
      await write(tester, 'Gramm insgesamt', '1.500');
      await tap(tester, save);
      expect(potParts(await read(tester, () => db.potRow(pot.id))).single.grams, 1500);
    });

    testWidgets('ist nur das Wasser bekannt, steht nirgends „mindestens 0 kcal“', (tester) async {
      await tester.runAsync(() async {
        final d = await dish('Brühe', '500 g Wasser\n100 g Lauch');
        await worth(d, {0: 0});
        await eat('Brühe', pot: await db.cook(d, day), share: 1, kind: ShareKind.portion);
      });
      await openFood(tester);
      await tap(tester, find.widgetWithText(TrackRow, 'Brühe').last);
      await until(tester, () => seen(find.text('Mahlzeit ändern')));
      expect(saying('Ergibt'), findsNothing);
      await tester.tapAt(const Offset(180, 10));
      await settle(tester);
      await openDish(tester, 'Brühe');
      expect(saying('mindestens'), findsNothing);
      await tap(tester, find.text('Kalorien im Topf'));
      await until(tester, () => seen(said('100 g Lauch')));
      expect(saying('mindestens'), findsNothing);
      // der Satz unter den Zutaten sagt es schon
      expect(saying('ohne Nährwert'), findsOneWidget);
      expect(saying('unbekannt'), findsNothing);
    });

    testWidgets('fehlt nur eine Grammzahl, steht über dem Topf, dass die Kalorien unbekannt sind', (tester) async {
      await tester.runAsync(() async {
        final d = await dish('Suppe', '2 Zwiebeln');
        await worth(d, {0: 40});
        await db.cook(d, day);
      });
      await openPot(tester, 'Suppe');
      expect(find.text('Gramm fehlen'), findsOneWidget);
      expect(find.text('Kalorien sind noch unbekannt.'), findsOneWidget);
    });

    testWidgets('Topf: Zutat ergänzen und Gewicht, beides mit Rückgängig', (tester) async {
      final pot = await read(tester, () async {
        final d = await dish('Chili', '400 g Hackfleisch\n200 g Bohnen');
        await worth(d, {0: 230});
        return db.cook(d, day);
      });
      await openFood(tester);
      await openDish(tester, 'Chili');
      await tap(tester, find.text('Kalorien im Topf'));
      await until(tester, () => seen(said('200 g Bohnen')));
      expect(saying('Zusammen mindestens 920 kcal'), findsOneWidget);
      await tap(tester, said('200 g Bohnen'));
      await tap(tester, find.text('Selbst eintragen'));
      await write(tester, 'Kilokalorien je 100 Gramm', '100');
      await tap(tester, save);
      await until(tester, () => seen(saying('Zusammen etwa 1.120 kcal')));

      await tap(tester, find.text('Gewicht vom Essen'));
      await write(tester, 'Gewicht in Gramm', '0');
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await write(tester, 'Gewicht in Gramm', '800');
      await twice(tester, save);
      await until(tester, () => seen(said('800 g')));
      expect(find.text('Gewicht vom Essen'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('Noch nicht gewogen')));
      expect((await read(tester, () => db.potRow(pot.id))).weightG, isNull);
    });
  });

  group('Eintragen', () {
    Future<Meal> meal(WidgetTester tester) async => (await read(tester, db.liveMeals)).single;

    Future<void> change(WidgetTester tester, String name) async {
      await tap(tester, find.widgetWithText(TrackRow, name).last);
      await until(tester, () => seen(find.text('Mahlzeit ändern')));
      await tester.pump(const Duration(milliseconds: 500));
    }

    testWidgets('Anteil und Gramm, die Zeile sagt es, der Rest zählt richtig', (tester) async {
      final pot = await read(tester, chili);
      await tester.runAsync(() async {
        await db.setPotWeight(pot.id, 800);
        await eat('Chili', pot: pot, share: 1, kind: ShareKind.portion);
      });
      await openFood(tester);
      expect(find.text('1 Portion'), findsOneWidget);
      await change(tester, 'Chili');
      await tap(tester, find.widgetWithText(ChoiceChip, 'Anteil'));
      await tap(tester, find.text('Ein Viertel'));
      expect(saying('Ergibt etwa 230 kcal'), findsOneWidget);
      await tap(tester, save);
      var now = await meal(tester);
      expect((now.share, now.shareKind, now.kcalMin), (.25, ShareKind.fraction, null));
      await until(tester, () => seen(find.text('ein Viertel vom Topf')));
      expect(line(tester), 'Eingetragen: etwa 230 kcal');

      await change(tester, 'Chili');
      await write(tester, 'Anteil in Prozent', '150');
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await write(tester, 'Anteil in Prozent', '30');
      await tap(tester, save);
      now = await meal(tester);
      expect((now.share, now.shareKind), (.3, ShareKind.fraction));
      await until(tester, () => seen(said('30 % vom Topf')));

      await change(tester, 'Chili');
      await tap(tester, find.widgetWithText(ChoiceChip, 'Gramm'));
      await write(tester, 'Gegessen in Gramm', '800');
      await tap(tester, save);
      now = await meal(tester);
      expect((now.share, now.shareKind), (800, ShareKind.grams));
      await until(tester, () => seen(said('800 g')));
      expect(await read(tester, () => db.potsLeft(day, day)), isEmpty);
      await tap(tester, find.text('Rückgängig'));
      now = await meal(tester);
      expect((now.share, now.shareKind), (.3, ShareKind.fraction));
      expect(await read(tester, () => db.potsLeft(day, day)), hasLength(1));
    });

    testWidgets('Gramm ohne Gewicht vom Topf: gleich dort nachtragen', (tester) async {
      final pot = await read(tester, chili);
      await tester.runAsync(() => eat('Chili', pot: pot, share: 1, kind: ShareKind.portion));
      await openFood(tester);
      await change(tester, 'Chili');
      await tap(tester, find.widgetWithText(ChoiceChip, 'Gramm'));
      await write(tester, 'Gegessen in Gramm', '200');
      expect(find.text('Dafür fehlt noch das Gewicht vom Topf.'), findsOneWidget);
      await tap(tester, find.text('Gewicht eintragen'));
      await write(tester, 'Gewicht in Gramm', '800');
      await tap(tester, save.last);
      await until(tester, () => seen(saying('Ergibt etwa 230 kcal')));
      await tap(tester, save);
      await until(tester, () => line(tester) == 'Eingetragen: etwa 230 kcal');
    });

    testWidgets('ausgeschaltet bleiben Gramm Gramm, auch nach dem Ändern', (tester) async {
      final pot = await read(tester, chili);
      await tester.runAsync(() async {
        await eat('Chili', pot: pot, share: 300, kind: ShareKind.grams);
        await db.savePrefs(const SettingsCompanion(kcalOn: Value(false)));
      });
      await openFood(tester);
      expect(said('300 g'), findsOneWidget);
      await change(tester, 'Chili');
      await tap(tester, find.widgetWithText(ChoiceChip, 'Gern'));
      await tap(tester, save);
      final now = await meal(tester);
      expect((now.share, now.shareKind, now.liked), (300, ShareKind.grams, 3));
    });

    testWidgets('ohne Kochen: aus dem Rezept geschätzt, eigene Zahl gilt mehr', (tester) async {
      await tester.runAsync(() async {
        final d = await dish('Brot mit Hummus', '100 g Brot\n50 g Hummus', effort: Effort.none, servings: 1);
        await worth(d, {0: 250, 1: 300});
      });
      await openFood(tester);
      await tap(tester, find.widgetWithText(FilledButton, 'Eintragen').first);
      await until(tester, () => seen(find.byType(MealSheet)));
      await tester.pump(const Duration(milliseconds: 500));
      await tap(tester, find.widgetWithText(ActionChip, 'Brot mit Hummus'));
      await until(tester, () => !seen(find.byType(MealSheet)));
      var now = await meal(tester);
      expect((now.share, now.kcalMin, now.kcalMax), (1, 400, 400));
      await until(tester, () => seen(sum));
      expect(line(tester), 'Eingetragen: etwa 400 kcal');

      await change(tester, 'Brot mit Hummus');
      await tap(tester, find.byTooltip('Eine halbe Portion mehr'));
      expect(saying('Ergibt etwa 600 kcal'), findsOneWidget);
      await tap(tester, save);
      expect((await meal(tester)).kcalMin, 600);

      await change(tester, 'Brot mit Hummus');
      await write(tester, 'Kalorien der ganzen Mahlzeit', '650');
      await tap(tester, save);
      now = await meal(tester);
      expect((now.kcalMin, now.kcalMax), (650, 650));
      await change(tester, 'Brot mit Hummus');
      expect(find.text('650'), findsOneWidget);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Gern'));
      await tap(tester, save);
      expect((await meal(tester)).kcalMin, 650);
    });

    const all = 'in Gramm in der ganzen Mahlzeit';
    final three = find.widgetWithText(OutlinedButton, 'Eiweiß, Fett, Kohlenhydrate');

    testWidgets('Gramm von Hand: hinter einem Knopf, beim Ändern stehen sie wieder da', (tester) async {
      await tester.runAsync(() => eat('Döner', min: 700));
      await openFood(tester);
      await change(tester, 'Döner');
      expect(field('Eiweiß $all'), findsNothing);
      await tap(tester, three);
      expect(three, findsNothing);
      await write(tester, 'Eiweiß $all', '35');
      expect(said('Eiweiß etwa 35 g · Fett unbekannt · Kohlenhydrate unbekannt'), findsOneWidget);
      await tap(tester, save);
      var now = await meal(tester);
      expect((now.kcalMin, now.proteinMin, now.proteinMax, now.fatMin), (700, 35, 35, null));

      await change(tester, 'Döner');
      expect(tester.widget<TextField>(field('Eiweiß $all')).controller!.text, '35');
      await write(tester, 'Was gab es?', 'Salat');
      expect(tester.widget<TextField>(field('Eiweiß $all')).controller!.text, '');
      await write(tester, 'Was gab es?', 'Döner');
      expect(tester.widget<TextField>(field('Eiweiß $all')).controller!.text, '35');
      await write(tester, 'Eiweiß $all', '');
      await tap(tester, save);
      now = await meal(tester);
      expect((now.kcalMin, now.proteinMin), (700, null));
    });

    testWidgets('Eiweiß im Rezept berichtigt: bei anderer Menge wird es mit angeboten', (tester) async {
      await tester.runAsync(() async {
        final d = await dish('Brot', '100 g Brot', effort: Effort.none, servings: 1);
        Future<void> rate(double protein) async => db.pickKcal(
          LineSpot((await db.dishLines(d.id)).single.id),
          kcal100: const Value(500),
          macros: Macros(protein: protein, fat: 2, carbs: 48),
          source: const Value(KcalSource.own),
        );
        await rate(20);
        await eatDish(db, d);
        await rate(25);
      });
      await openFood(tester);
      await change(tester, 'Brot');
      final take = find.widgetWithText(OutlinedButton, 'Schätzung nehmen');
      expect(take, findsNothing);
      await tap(tester, find.byTooltip('Eine halbe Portion mehr'));
      await tap(tester, find.byTooltip('Eine halbe Portion mehr'));
      expect(saying('Ergibt etwa 1.000 kcal'), findsOneWidget);
      expect(said('Nach dem Rezept sind es bei dieser Menge etwa 50 g Eiweiß.'), findsOneWidget);
      await tap(tester, take);
      expect(take, findsNothing);
      expect(said('Eiweiß etwa 50 g · Fett etwa 4 g · Kohlenhydrate etwa 96 g'), findsOneWidget);
      await tap(tester, save);
      final now = await meal(tester);
      expect((now.share, now.kcalMin, now.proteinMin, now.fatMin), (2, 1000, 50, 4));
    });

    testWidgets('eigene Kalorien und eigenes Eiweiß: ein Tipp nimmt beides aus dem Rezept', (tester) async {
      await tester.runAsync(() async {
        final d = await dish('Brot', '100 g Brot', effort: Effort.none, servings: 1);
        await db.pickKcal(
          LineSpot((await db.dishLines(d.id)).single.id),
          kcal100: const Value(400),
          macros: const Macros(protein: 8),
          source: const Value(KcalSource.own),
        );
        await eatDish(db, d);
        final id = (await db.liveMeals()).single.id;
        await db.saveMeal(MealsCompanion(id: Value(id), kcalMin: const Value(650), proteinMin: const Value(30)));
      });
      await openFood(tester);
      await change(tester, 'Brot');
      await tap(tester, find.byTooltip('Eine halbe Portion mehr'));
      expect(said('Nach dem Rezept sind es bei dieser Menge etwa 600 kcal und etwa 12 g Eiweiß.'), findsOneWidget);
      await tap(tester, find.widgetWithText(OutlinedButton, 'Schätzung nehmen'));
      await tap(tester, save);
      final now = await meal(tester);
      expect((now.kcalMin, now.proteinMin), (600, 12));
    });

    testWidgets('Gramm aus dem Rezept folgen der Menge, Getipptes gilt mehr', (tester) async {
      await tester.runAsync(() async {
        final d = await dish('Brot', '100 g Brot', effort: Effort.none, servings: 1);
        await db.pickKcal(
          LineSpot((await db.dishLines(d.id)).single.id),
          kcal100: const Value(250),
          macros: const Macros(protein: 8, fat: 2, carbs: 48),
          source: const Value(KcalSource.own),
        );
        await eatDish(db, d);
      });
      await openFood(tester);
      await change(tester, 'Brot');
      expect(said('Eiweiß etwa 8 g · Fett etwa 2 g · Kohlenhydrate etwa 48 g'), findsOneWidget);
      await tap(tester, find.byTooltip('Eine halbe Portion mehr'));
      expect(said('Eiweiß etwa 12 g · Fett etwa 3 g · Kohlenhydrate etwa 72 g'), findsOneWidget);
      await tap(tester, three);
      await write(tester, 'Fett $all', '20');
      await tap(tester, save);
      final now = await meal(tester);
      expect((now.proteinMin, now.fatMin, now.carbsMin), (12, 20, 72));
    });

    testWidgets('aus Döner wird Salat: die eigene Zahl geht mit, bei Döner kommt sie wieder', (tester) async {
      await tester.runAsync(() => eat('Döner', min: 700));
      await openFood(tester);
      await change(tester, 'Döner');
      expect(find.text('700'), findsOneWidget);
      await write(tester, 'Was gab es?', 'Salat');
      expect(find.text('700'), findsNothing);
      await write(tester, 'Was gab es?', 'Döner');
      expect(find.text('700'), findsOneWidget);
      await write(tester, 'Was gab es?', 'Salat');
      await tap(tester, save);
      expect((await meal(tester)).kcalMin, isNull);
      await tap(tester, find.text('Rückgängig'));
      expect((await meal(tester)).kcalMin, 700);
    });

    testWidgets('eine geleerte Zahl kommt nicht wieder, nur weil der Zeiger im Namen steht', (tester) async {
      await tester.runAsync(() => eat('Döner', min: 700));
      await openFood(tester);
      await change(tester, 'Döner');
      await write(tester, 'Kalorien der ganzen Mahlzeit', '');
      final name = tester.widget<TextField>(field('Was gab es?')).controller!;
      name.selection = const TextSelection.collapsed(offset: 1);
      await tester.pumpAndSettle();
      expect(find.text('700'), findsNothing);
      await tap(tester, save);
      expect((await meal(tester)).kcalMin, isNull);
    });

    Future<void> bread(WidgetTester tester, {int? own, int? to}) async {
      await tester.runAsync(() async {
        final d = await dish('Brot mit Hummus', '100 g Brot', effort: Effort.none, servings: 1);
        await worth(d, {0: 400});
        await eatDish(db, d);
        if (own != null) {
          final id = (await db.liveMeals()).single.id;
          await db.saveMeal(MealsCompanion(id: Value(id), kcalMin: Value(own), kcalMax: Value(to ?? own)));
        }
      });
    }

    final more = find.byTooltip('Eine halbe Portion mehr');
    final less = find.byTooltip('Eine halbe Portion weniger');
    final take = find.widgetWithText(OutlinedButton, 'Schätzung nehmen');

    testWidgets('eigene Zahl bleibt bei anderer Menge, die Schätzung wird nur angeboten', (tester) async {
      await bread(tester, own: 650);
      await openFood(tester);
      await change(tester, 'Brot mit Hummus');
      expect((seen(find.text('650')), seen(take)), (true, false));
      await tap(tester, more);
      expect(find.text('650'), findsOneWidget);
      expect(said('Nach dem Rezept sind es bei dieser Menge etwa 600 kcal.'), findsOneWidget);
      await tap(tester, less);
      expect((seen(find.text('650')), seen(take)), (true, false));
      await tap(tester, more);
      await tap(tester, save);
      expect(((await meal(tester)).share, (await meal(tester)).kcalMin), (1.5, 650));

      await change(tester, 'Brot mit Hummus');
      await tap(tester, more);
      await tap(tester, take);
      expect((seen(find.text('800')), seen(take)), (true, false));
      await tap(tester, save);
      expect(((await meal(tester)).share, (await meal(tester)).kcalMin), (2, 800));

      // als Schätzung genommen, folgt sie beim nächsten Mal wieder der Menge
      await change(tester, 'Brot mit Hummus');
      expect(find.text('800'), findsNothing);
      await tap(tester, less);
      await tap(tester, save);
      expect((await meal(tester)).kcalMin, 600);
    });

    testWidgets('gerade getippte Zahl: auch sie bleibt bei anderer Menge', (tester) async {
      await bread(tester);
      await openFood(tester);
      await change(tester, 'Brot mit Hummus');
      await write(tester, 'Kalorien der ganzen Mahlzeit', '650');
      expect(take, findsNothing);
      await tap(tester, more);
      expect((seen(find.text('650')), seen(take)), (true, true));
      await tap(tester, save);
      expect((await meal(tester)).kcalMin, 650);
    });

    testWidgets('eigene Spanne bleibt bei anderer Menge, die Schätzung wird angeboten', (tester) async {
      await bread(tester, own: 500, to: 900);
      await openFood(tester);
      await change(tester, 'Brot mit Hummus');
      await tap(tester, more);
      expect(saying('Ergibt etwa 800 kcal'), findsOneWidget);
      expect(take, findsOneWidget);
      await tap(tester, save);
      final now = await meal(tester);
      expect((now.share, now.kcalMin, now.kcalMax), (1.5, 500, 900));
    });

    testWidgets('Name geändert und wieder zurück: das Gericht gilt wieder, die Schätzung folgt der Menge', (
      tester,
    ) async {
      await bread(tester);
      await openFood(tester);
      await change(tester, 'Brot mit Hummus');
      await write(tester, 'Was gab es?', 'Brot mit');
      await write(tester, 'Was gab es?', 'Brot mit Hummus');
      await tap(tester, more);
      expect(saying('Ergibt etwa 600 kcal'), findsOneWidget);
      await tap(tester, save);
      final now = await meal(tester);
      expect((now.share, now.kcalMin, now.dishId != null), (1.5, 600, true));
    });

    testWidgets('Name geändert und wieder zurück: auch der Topf gilt wieder', (tester) async {
      final pot = await read(tester, chili);
      await tester.runAsync(() => eat('Chili', pot: pot, share: 1, kind: ShareKind.portion));
      await openFood(tester);
      await change(tester, 'Chili');
      await write(tester, 'Was gab es?', 'Chil');
      await write(tester, 'Was gab es?', 'chili');
      expect(saying('Ergibt etwa 460 kcal'), findsOneWidget);
      await tap(tester, save);
      expect((await meal(tester)).potId, pot.id);
    });

    for (final (name, own, to, after) in [
      ('eine eigene Zahl bleibt', 650, 650, (650, 650)),
      ('eine eigene Spanne bleibt', 500, 900, (500, 900)),
      ('eine Schätzung folgt der Menge', null, null, (600, 600)),
    ]) {
      testWidgets('ausgeschaltet die Menge geändert: $name', (tester) async {
        await bread(tester, own: own, to: to);
        await tester.runAsync(() => db.savePrefs(const SettingsCompanion(kcalOn: Value(false))));
        await openFood(tester);
        await change(tester, 'Brot mit Hummus');
        await tap(tester, more);
        expect(saying('kcal'), findsNothing);
        expect(find.text('650'), findsNothing);
        await tap(tester, save);
        final now = await meal(tester);
        expect((now.share, (now.kcalMin, now.kcalMax)), (1.5, after));
      });
    }

    testWidgets('ausgeschaltet und nichts zu rechnen: die Zahl bleibt, bei anderem Essen geht sie mit', (tester) async {
      await tester.runAsync(() async {
        await eat('Döner', min: 700, share: 1, kind: ShareKind.portion);
        await db.savePrefs(const SettingsCompanion(kcalOn: Value(false)));
      });
      await openFood(tester);
      await change(tester, 'Döner');
      await tap(tester, more);
      await tap(tester, save);
      expect((await meal(tester)).kcalMin, 700);
      await change(tester, 'Döner');
      await write(tester, 'Was gab es?', 'Salat');
      await tap(tester, save);
      expect((await meal(tester)).kcalMin, isNull);
    });

    testWidgets('ohne Schätzung bleibt die eigene Zahl auch bei anderer Menge', (tester) async {
      await tester.runAsync(() => eat('Döner', min: 700, share: 1, kind: ShareKind.portion));
      await openFood(tester);
      await change(tester, 'Döner');
      for (final word in ['Anteil', 'Gramm', 'Wie viel?']) {
        expect(find.text(word), findsNothing, reason: 'kein Topf, von dem es ein Teil sein könnte');
      }
      await tap(tester, find.byTooltip('Eine halbe Portion mehr'));
      expect(find.text('700'), findsOneWidget);
      await tap(tester, save);
      final now = await meal(tester);
      expect((now.share, now.kcalMin), (1.5, 700));
    });

    testWidgets('Anteil ohne Topf: die Zeile nennt keinen, umgestellt bleiben die Kalorien', (tester) async {
      await tester.runAsync(() => eat('Pizza', min: 500, max: 900, share: .5, kind: ShareKind.fraction));
      await openFood(tester);
      expect(find.text('die Hälfte'), findsOneWidget);
      await change(tester, 'Pizza');
      await tap(tester, find.widgetWithText(ChoiceChip, 'Gramm'));
      await write(tester, 'Gegessen in Gramm', '300');
      expect(saying('Ergibt etwa 800 kcal'), findsOneWidget);
      await tap(tester, save);
      var now = await meal(tester);
      expect((now.share, now.shareKind, now.kcalMin, now.kcalMax), (300, ShareKind.grams, 500, 900));
      await until(tester, () => seen(said('300 g')));
      await change(tester, 'Pizza');
      await tap(tester, find.widgetWithText(ChoiceChip, 'Portionen'));
      await tap(tester, save);
      now = await meal(tester);
      expect((now.share, now.kcalMin, now.kcalMax), (null, 500, 900));
    });

    testWidgets('Portionen geleert: die Schätzung bleibt', (tester) async {
      await tester.runAsync(() async {
        final d = await dish('Brot mit Hummus', '100 g Brot', effort: Effort.none, servings: 1);
        await worth(d, {0: 250});
        await eatDish(db, d);
      });
      await openFood(tester);
      await change(tester, 'Brot mit Hummus');
      await tap(tester, find.text('Leeren'));
      expect(saying('Ergibt etwa 250 kcal'), findsOneWidget);
      await tap(tester, save);
      final now = await meal(tester);
      expect((now.share, now.kcalMin), (null, 250));
    });

    testWidgets('„Gibt es“ in „Heute“ trägt eine Portion samt Schätzung ein und zeigt keine Zahl', (tester) async {
      await tester.runAsync(() async {
        final d = await dish('Brot mit Hummus', '100 g Brot', effort: Effort.none, servings: 1);
        await worth(d, {0: 250});
      });
      await openApp(tester);
      await until(tester, () => seen(find.text('Gibt es')));
      await tap(tester, find.text('Gibt es'));
      await until(tester, () => !seen(find.text('Gibt es')));
      final now = await meal(tester);
      expect((now.name, now.share, now.shareKind), ('Brot mit Hummus', 1, ShareKind.portion));
      expect((now.kcalMin, now.kcalMax), (250, 250));
      expect(saying('kcal'), findsNothing);
    });

    testWidgets('ein Tipp in „Heute“ zählt eine Portion, ausgeschaltet bleibt es wie früher', (tester) async {
      await tester.runAsync(() async {
        final d = await dish('Brot mit Hummus', '100 g Brot', effort: Effort.none, servings: 1);
        await worth(d, {0: 250});
        await eatDish(db, d);
        await db.savePrefs(const SettingsCompanion(kcalOn: Value(false)));
        await eatDish(db, d);
      });
      expect([for (final m in await read(tester, db.liveMeals)) (m.share, m.kcalMin)], [(1, 250), (null, null)]);
    });

    testWidgets('fehlt im Rezept etwas, wird nichts geraten', (tester) async {
      await tester.runAsync(() async {
        final d = await dish('Brot mit Hummus', '100 g Brot\nHummus', effort: Effort.none, servings: 1);
        await worth(d, {0: 250});
      });
      await openFood(tester);
      await tap(tester, find.widgetWithText(FilledButton, 'Eintragen').first);
      await until(tester, () => seen(find.byType(MealSheet)));
      await tester.pump(const Duration(milliseconds: 500));
      await tap(tester, find.widgetWithText(ActionChip, 'Brot mit Hummus'));
      await until(tester, () => seen(sum));
      expect((await meal(tester)).kcalMin, isNull);
      expect(line(tester), contains('unbekannt'));
    });

    testWidgets('Spanne einer Mahlzeit bleibt beim Ändern stehen', (tester) async {
      await tester.runAsync(() => eat('Döner', min: 500, max: 900));
      await openFood(tester);
      await change(tester, 'Döner');
      expect(saying('Ergibt etwa 800 kcal'), findsOneWidget);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Gern'));
      await tap(tester, save);
      final now = await meal(tester);
      expect((now.kcalMin, now.kcalMax, now.liked), (500, 900, 3));
    });
  });

  group('Scannen', () {
    Future<Dish> open(WidgetTester tester, [String lines = '1 Packung Hackfleisch']) async {
      final d = await read(tester, () => dish('Chili', lines, servings: 1));
      await openFood(tester);
      await openDish(tester, 'Chili');
      return d;
    }

    Future<void> scan(WidgetTester tester, String line, String code) async {
      await tap(tester, find.text(line));
      await tap(tester, find.widgetWithText(OutlinedButton, 'Scannen'));
      scanners.show(code);
      await settle(tester);
    }

    final yes = find.widgetWithText(FilledButton, 'Stimmt');

    testWidgets('gefunden: bestätigen, Packung zählt als Gramm, danach geht es ohne Netz', (tester) async {
      web.known[mince] = (
        name: 'Hackfleisch gemischt',
        brand: 'Hof',
        amount: 500,
        unit: FoodUnit.g,
        kcal100: 230,
        macros100: lean,
        portion: null,
      );
      final d = await open(tester, '1 Packung Hackfleisch\n1 Packung Hack');
      await scan(tester, '1 Packung Hackfleisch', mince);
      expect(said('Hackfleisch gemischt, 500 g, 230 kcal je 100 g. Stimmt das?'), findsOneWidget);
      expect(await read(tester, db.liveGroceries), isEmpty);
      await twice(tester, yes);
      await until(tester, () => !seen(yes));
      expect(seen(save), isFalse);
      expect([for (final p in await read(tester, () => db.dishParts(d.id))) (p.grams, p.kcal100)].first, (500, 230));
      expect(web.asked, [mince]);

      web.hitch = OffHitch.offline;
      await scan(tester, '1 Packung Hack', mince);
      expect(said('Hackfleisch gemischt, 500 g, 230 kcal je 100 g. Stimmt das?'), findsOneWidget);
      expect(web.asked, [mince]);
      await tap(tester, yes);
      await until(tester, () => seen(said('Zusammen etwa 2.300 kcal.')));
      expect(await read(tester, db.liveGroceries), hasLength(1));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(said('Zusammen mindestens 1.150 kcal.')));
    });

    testWidgets('die drei Werte kommen mit, eine alte Packung holt sie nach', (tester) async {
      await tester.runAsync(() => db.savePack(mince, name: 'Hack', kcal100: 230, source: KcalSource.off));
      web.known[mince] = (
        name: 'Hack',
        brand: '',
        amount: 500,
        unit: FoodUnit.g,
        kcal100: 230,
        macros100: lean,
        portion: null,
      );
      web.known[mince2] = (
        name: 'Tofu',
        brand: '',
        amount: 200,
        unit: FoodUnit.g,
        kcal100: 120,
        macros100: const Macros(protein: 13.5),
        portion: null,
      );
      await open(tester, '1 Packung Hackfleisch\n1 Packung Tofu');
      await scan(tester, '1 Packung Hackfleisch', mince);
      expect(web.asked, [mince]);
      expect(tester.widget<TextField>(field('Eiweiß in Gramm je 100 Gramm')).controller!.text, '20');
      await tap(tester, save.last);
      await until(tester, () => !seen(save));
      await scan(tester, '1 Packung Tofu', mince2);
      expect(tester.widget<TextField>(field('Fett in Gramm je 100 Gramm')).controller!.text, '');
      await tap(tester, yes);
      await until(tester, () => !seen(yes));
      final kept = {
        for (final g in await read(tester, db.liveGroceries)) g.name: (g.protein100, g.fat100, g.carbs100, g.source),
      };
      expect(kept, {'Hack': (20.0, 17.0, 0.0, KcalSource.off), 'Tofu': (13.5, null, null, KcalSource.off)});
    });

    testWidgets('ein gelöschter Wert ist danach weg, was nie dastand, bleibt', (tester) async {
      await tester.runAsync(() => db.savePack(mince, name: 'Hack', kcal100: 230, macros: lean, source: KcalSource.off));
      await open(tester);
      Future<(double?, double?, double?)> kept() async {
        final hack = (await read(tester, db.liveGroceries)).singleWhere((g) => g.name == 'Hack');
        return (hack.protein100, hack.fat100, hack.carbs100);
      }

      await scan(tester, '1 Packung Hackfleisch', mince);
      await write(tester, 'Fett in Gramm je 100 Gramm', '');
      await tap(tester, save.last);
      await until(tester, () => !seen(save));
      expect(await kept(), (20, null, 0));

      web.known[mince2] = (
        name: 'Hack',
        brand: '',
        amount: 500,
        unit: FoodUnit.g,
        kcal100: 230,
        macros100: const Macros(fat: 16),
        portion: null,
      );
      await scan(tester, '1 Packung Hackfleisch', mince2);
      await tap(tester, yes);
      await until(tester, () => !seen(yes));
      expect(await kept(), (20, 16, 0));
    });

    testWidgets('ohne Netz bleibt die alte Packung, wie sie ist, ohne Fehler', (tester) async {
      await tester.runAsync(() => db.savePack(mince, name: 'Hack', kcal100: 230, source: KcalSource.off));
      web.hitch = OffHitch.offline;
      await open(tester);
      await scan(tester, '1 Packung Hackfleisch', mince);
      expect(find.text('Noch mal versuchen'), findsNothing);
      expect(yes, findsOneWidget);
    });

    testWidgets('900 ml zählen nicht als Gramm, wenn die Nährwerte je 100 g gelten', (tester) async {
      await tester.runAsync(
        () => db.savePack(mince2, name: 'Eis', kcal100: 240, source: KcalSource.own, amount: 500, unit: FoodUnit.g),
      );
      web.known[mince] = (
        name: 'Eis',
        brand: '',
        amount: 900,
        unit: FoodUnit.ml,
        kcal100: null,
        macros100: const Macros(),
        portion: null,
      );
      final d = await open(tester);
      await scan(tester, '1 Packung Hackfleisch', mince);
      expect(saying('Ihre Größe wird deshalb nicht gespeichert.'), findsOneWidget);
      expect(saying('zählt dann als'), findsNothing);
      await tap(tester, yes);
      await until(tester, () => !seen(yes));
      expect((await read(tester, () => db.dishParts(d.id))).single.grams, isNull);
    });

    testWidgets('andere Packungsgröße: die neue wird angeboten und gilt', (tester) async {
      web.known[mince] = (
        name: 'Hack',
        brand: '',
        amount: 400,
        unit: FoodUnit.g,
        kcal100: 230,
        macros100: const Macros(),
        portion: null,
      );
      web.known[mince2] = (
        name: 'Hack',
        brand: '',
        amount: 500,
        unit: FoodUnit.g,
        kcal100: 230,
        macros100: const Macros(),
        portion: null,
      );
      final d = await open(tester);
      await scan(tester, '1 Packung Hackfleisch', mince);
      expect(said('1 Packung zählt dann als 400 g.'), findsOneWidget);
      await tap(tester, yes);
      await until(tester, () => seen(said('Zusammen etwa 920 kcal.')));
      await scan(tester, '1 Packung Hackfleisch', mince);
      expect(saying('zählt dann'), findsNothing);
      await tester.tapAt(const Offset(180, 10));
      await settle(tester);
      await tester.tapAt(const Offset(180, 10));
      await settle(tester);
      await scan(tester, '1 Packung Hackfleisch', mince2);
      expect(said('1 Packung zählt dann als 500 g statt 400 g.'), findsOneWidget);
      await tap(tester, yes);
      await until(tester, () => seen(said('Zusammen etwa 1.150 kcal.')));
      expect((await read(tester, () => db.dishParts(d.id))).single.grams, 500);
    });

    testWidgets('Gramm von Hand lassen sich beim Scannen behalten', (tester) async {
      web.known[mince] = (
        name: 'Hack',
        brand: '',
        amount: 500,
        unit: FoodUnit.g,
        kcal100: 100,
        macros100: const Macros(),
        portion: null,
      );
      final d = await open(tester);
      await tester.runAsync(
        () async => db.fillSpot(LineSpot((await db.dishLines(d.id)).single.id), grams: const Value(240)),
      );
      await settle(tester);
      await scan(tester, '1 Packung Hackfleisch', mince);
      expect(said('1 Packung zählt dann als 500 g statt 240 g.'), findsOneWidget);
      await tap(tester, find.widgetWithText(OutlinedButton, '240\u00a0g behalten'));
      expect(said('1 Packung zählt weiter als 240 g.'), findsOneWidget);
      await tap(tester, find.widgetWithText(OutlinedButton, '500\u00a0g nehmen'));
      expect(said('1 Packung zählt dann als 500 g statt 240 g.'), findsOneWidget);
      await tap(tester, find.widgetWithText(OutlinedButton, '240\u00a0g behalten'));
      await tap(tester, yes);
      await until(tester, () => seen(said('Zusammen etwa 240 kcal.')));
      expect((await read(tester, () => db.dishParts(d.id))).single.grams, 240);
      expect((await read(tester, () => db.packOf(mince)))!.$1.packAmount, 500);
    });

    testWidgets('zugemacht fragt es nur nach, wenn etwas geändert ist', (tester) async {
      web.known[mince] = (
        name: 'Hack',
        brand: '',
        amount: null,
        unit: null,
        kcal100: 230,
        macros100: const Macros(),
        portion: null,
      );
      await tester.runAsync(() => db.savePack(mince2, name: 'Tofu', kcal100: 120, source: KcalSource.off));
      await open(tester, '400 g Hackfleisch');
      final ask = find.text('Änderungen verwerfen?');
      final sheet = find.text('Packung');
      Future<void> close() async {
        await tester.tapAt(const Offset(180, 10));
        await settle(tester);
      }

      await scan(tester, '400 g Hackfleisch', mince);
      await close();
      expect((seen(ask), seen(sheet)), (false, false));

      Future<void> again(String code) async {
        await tap(tester, find.widgetWithText(OutlinedButton, 'Scannen'));
        scanners.show(code);
        await settle(tester);
      }

      for (final (label, text) in [('Kilokalorien je 100 Gramm', '240'), ('Name des Lebensmittels', 'Tatar')]) {
        await again(mince);
        await write(tester, label, text);
        await close();
        expect(ask, findsOneWidget, reason: label);
        await tap(tester, find.text('Verwerfen'));
        expect(sheet, findsNothing);
      }

      await again(mince2);
      await tap(tester, find.text('Gehört zu etwas anderem'));
      await close();
      expect((seen(ask), seen(sheet)), (false, false));
    });

    testWidgets('scheitert die Datenbank, ist nicht die Suche im Netz schuld', (tester) async {
      web.known[mince] = (
        name: 'Hack',
        brand: '',
        amount: null,
        unit: null,
        kcal100: 230,
        macros100: const Macros(),
        portion: null,
      );
      await open(tester, '400 g Hackfleisch');
      await tester.runAsync(() => db.customStatement('ALTER TABLE barcodes RENAME TO weg'));
      await scan(tester, '400 g Hackfleisch', mince);
      expect(saying('Die Suche im Netz'), findsNothing);
      expect(find.text('Nachsehen klappt gerade nicht. Von Hand geht es trotzdem.'), findsOneWidget);
      await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO barcodes'));
      await tap(tester, find.text('Noch mal versuchen'));
      expect(said('Hack, 230 kcal je 100 g. Stimmt das?'), findsOneWidget);
    });

    testWidgets('unbekannt: „Wie heißt es?“, mit Vorschlag und eigenem Feld', (tester) async {
      final d = await open(tester, '400 g Hackfleisch');
      await scan(tester, '400 g Hackfleisch', mince);
      expect(find.text('Den kenne ich nicht. Wie heißt es?'), findsOneWidget);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Hackfleisch'));
      await write(tester, 'Kilokalorien je 100 Gramm', '240');
      await tap(tester, save.last);
      await until(tester, () => seen(said('Zusammen etwa 960 kcal.')));
      final (code, food) = (await read(tester, () => db.packOf(mince)))!;
      expect((food.name, food.kcal100, food.source, code.packAmount), ('Hackfleisch', 240, KcalSource.own, null));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(saying('Noch ohne Nährwerte.')));
      expect(await read(tester, () => db.packOf(mince)), isNull);
      expect((await read(tester, () => db.dishLines(d.id))).single.groceryId, isNull);
    });

    testWidgets('kein Netz und überlastet: der Satz dazu, noch mal versuchen oder von Hand', (tester) async {
      web.hitch = OffHitch.offline;
      await open(tester, '400 g Hackfleisch');
      await scan(tester, '400 g Hackfleisch', mince);
      expect(find.text('Gerade kein Netz. Von Hand geht es trotzdem.'), findsOneWidget);
      web.hitch = OffHitch.busy;
      await tap(tester, find.text('Noch mal versuchen'));
      const broken = 'Die Suche im Netz klappt gerade nicht. Von Hand geht es trotzdem.';
      expect(find.text(broken), findsOneWidget);
      web.hitch = OffHitch.garbled;
      await tap(tester, find.text('Noch mal versuchen'));
      expect(find.text(broken), findsOneWidget);
      web
        ..hitch = null
        ..known[mince] = (
          name: 'Hack',
          brand: '',
          amount: null,
          unit: null,
          kcal100: 230,
          macros100: const Macros(),
          portion: null,
        );
      await tap(tester, find.text('Noch mal versuchen'));
      expect(said('Hack, 230 kcal je 100 g. Stimmt das?'), findsOneWidget);
      expect(web.asked, hasLength(4));
    });

    testWidgets('ohne Kalorien: sagt es, das Feld ist frei, der bekannte Wert bleibt', (tester) async {
      web.known[mince2] = (
        name: 'Hack',
        brand: '',
        amount: 400,
        unit: FoodUnit.g,
        kcal100: null,
        macros100: const Macros(),
        portion: null,
      );
      await tester.runAsync(() => db.savePack(mince, name: 'Hack', kcal100: 230, source: KcalSource.off));
      await open(tester, '400 g Hackfleisch');
      await scan(tester, '400 g Hackfleisch', mince2);
      expect(said('Hack, 400 g. Kalorien stehen dort keine. Stimmt das?'), findsOneWidget);
      await tap(tester, yes);
      await until(tester, () => seen(said('Zusammen etwa 920 kcal.')));
      expect((await read(tester, db.liveGroceries)).single.kcal100, 230);
    });

    testWidgets('andere Sorte: warnt, bevor sie den Wert überschreibt, und schlägt einen Namen vor', (tester) async {
      web.known[mince2] = (
        name: 'Hack',
        brand: 'Hof',
        amount: null,
        unit: null,
        kcal100: 180,
        macros100: const Macros(),
        portion: null,
      );
      await tester.runAsync(() => db.savePack(mince, name: 'Hack', kcal100: 230, source: KcalSource.off));
      await open(tester, '400 g Hackfleisch');
      await scan(tester, '400 g Hackfleisch', mince2);
      expect(
        said('„Hack“ hat bisher 230 kcal je 100 g. Für eine andere Sorte nimm einen anderen Namen.'),
        findsOneWidget,
      );
      await tap(tester, find.widgetWithText(ChoiceChip, 'Hack Hof'));
      expect(saying('Für eine andere Sorte'), findsNothing);
      await tap(tester, save.last);
      await until(tester, () => seen(said('Zusammen etwa 720 kcal.')));
      expect({for (final g in await read(tester, db.liveGroceries)) g.name: g.kcal100}, {'Hack': 230, 'Hack Hof': 180});
    });

    testWidgets('gehört zu etwas anderem: die Nummer zieht um, der Nährwert bleibt', (tester) async {
      await tester.runAsync(() async {
        await db.savePack(mince, name: 'Hack', kcal100: 230, source: KcalSource.off, amount: 500, unit: FoodUnit.g);
        await db.savePack(mince2, name: 'Tofu', kcal100: 120, source: KcalSource.off);
      });
      await open(tester);
      await scan(tester, '1 Packung Hackfleisch', mince);
      await tap(tester, find.text('Gehört zu etwas anderem'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Tofu'));
      await tap(tester, save.last);
      await until(tester, () => seen(said('Zusammen etwa 600 kcal.')));
      final (code, food) = (await read(tester, () => db.packOf(mince)))!;
      expect((food.name, food.kcal100, code.packAmount), ('Tofu', 120, 500));
      await tap(tester, find.text('Rückgängig'));
      await settle(tester);
      expect((await read(tester, () => db.packOf(mince)))!.$2.name, 'Hack');
      expect(saying('Noch ohne Nährwerte.'), findsOneWidget);
    });

    testWidgets('Nummer vom Markt schlägt nichts nach', (tester) async {
      await open(tester);
      await scan(tester, '1 Packung Hackfleisch', counter);
      expect(saying('hat der Laden selbst vergeben'), findsOneWidget);
      expect(web.asked, isEmpty);
    });

    testWidgets('scheitert das Speichern, bleibt alles stehen; zugemacht wird nichts mehr geschrieben', (tester) async {
      web.known[mince] = (
        name: 'Hack',
        brand: '',
        amount: null,
        unit: null,
        kcal100: 230,
        macros100: const Macros(),
        portion: null,
      );
      await open(tester, '400 g Hackfleisch');
      await scan(tester, '400 g Hackfleisch', mince);
      await full(tester, 'barcodes', on: 'INSERT');
      await tap(tester, yes);
      expect(find.text(notSaved), findsOneWidget);
      expect(await read(tester, db.liveGroceries), isEmpty);
      await space(tester);
      await tap(tester, yes);
      await until(tester, () => seen(said('Zusammen etwa 920 kcal.')));
    });

    testWidgets('kommt die Antwort erst nach dem Zugehen, passiert nichts', (tester) async {
      web
        ..hold = Completer()
        ..known[mince] = (
          name: 'Hack',
          brand: '',
          amount: null,
          unit: null,
          kcal100: 230,
          macros100: const Macros(),
          portion: null,
        );
      await open(tester, '400 g Hackfleisch');
      await scan(tester, '400 g Hackfleisch', mince);
      expect(find.text('Schaut die Nummer nach …'), findsOneWidget);
      await tester.tapAt(const Offset(180, 10));
      await settle(tester);
      web.hold!.complete();
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(await read(tester, db.liveGroceries), isEmpty);
    });
  });

  for (final (kind, look, scale, size) in [
    ('hell', Brightness.light, 1.0, const Size(360, 1500)),
    ('200_dunkel', Brightness.dark, 2.0, const Size(360, 3400)),
  ]) {
    testWidgets('Angebote unter eigenen Zahlen: Tippflächen und Kontrast, $kind', (tester) async {
      final semantics = tester.ensureSemantics();
      Future<void> check(String name) async {
        expect(tester.takeException(), isNull, reason: name);
        await takePicture(tester, 'kcal_${name}_$kind');
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline), reason: name);
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline), reason: name);
        await expectLater(tester, meetsGuideline(textContrastGuideline), reason: name);
      }

      web.known[mince] = (
        name: 'Hackfleisch gemischt',
        brand: 'Hof',
        amount: 500,
        unit: FoodUnit.g,
        kcal100: 230,
        macros100: lean,
        portion: null,
      );
      await tester.runAsync(() async {
        final d = await dish('Chili', '1 Packung Hackfleisch', servings: 1);
        await worth(d, {0: 230});
        await db.fillSpot(LineSpot((await db.dishLines(d.id)).single.id), grams: const Value(240));
        await db.saveMeal(
          MealsCompanion(
            day: Value(day),
            name: const Value('Chili'),
            dishId: Value(d.id),
            share: const Value(1),
            shareKind: const Value(ShareKind.portion),
            kcalMin: const Value(650),
          ),
        );
      });
      await openFood(tester, scale: scale, look: look);
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      await settle(tester);
      await tap(tester, find.widgetWithText(TrackRow, 'Chili').last);
      await until(tester, () => seen(find.text('Mahlzeit ändern')));
      await tap(tester, find.byTooltip('Eine halbe Portion mehr'));
      expect(find.text('Schätzung nehmen'), findsOneWidget);
      await tap(tester, find.widgetWithText(OutlinedButton, 'Eiweiß, Fett, Kohlenhydrate'));
      await write(tester, 'Eiweiß in Gramm in der ganzen Mahlzeit', '38');
      await check('angebot');
      await tester.tapAt(const Offset(180, 10));
      await settle(tester);
      await tap(tester, find.text('Verwerfen'));
      await openDish(tester, 'Chili');
      await tap(tester, find.text('1 Packung Hackfleisch'));
      await tap(tester, find.widgetWithText(OutlinedButton, 'Scannen'));
      scanners.show(mince);
      await settle(tester);
      expect(saying('behalten'), findsOneWidget);
      await check('behalten');
      semantics.dispose();
    });
  }

  for (final (kind, look, scale, size) in [
    ('hell', Brightness.light, 1.0, const Size(360, 892)),
    ('dunkel', Brightness.dark, 1.0, const Size(360, 892)),
    ('200', Brightness.light, 2.0, const Size(360, 780)),
    ('200_dunkel', Brightness.dark, 2.0, const Size(360, 780)),
    ('quer', Brightness.light, 1.0, const Size(892, 412)),
  ]) {
    testWidgets('Bilder, Tippflächen und Kontrast, $kind', (tester) async {
      final semantics = tester.ensureSemantics();
      void high() => tester.view
        ..physicalSize = Size(size.width, scale == 1 ? 1800 : 3400)
        ..devicePixelRatio = 1;
      Future<void> shot(String name, {bool long = false}) async {
        if (!long) tester.view.physicalSize = size;
        await settle(tester);
        expect(tester.takeException(), isNull, reason: name);
        await takePicture(tester, 'kcal_${name}_$kind');
        // hoch, sonst zählt eine halb hinausgerollte Zeile als zu klein
        high();
        await settle(tester);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline), reason: name);
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline), reason: name);
        // an dünnen unterstrichenen Links misst die Prüfung nur die Kantenglättung
        if (name != 'ziel') await expectLater(tester, meetsGuideline(textContrastGuideline), reason: name);
      }

      web.known[mince] = (
        name: 'Hackfleisch gemischt',
        brand: 'Hof',
        amount: 500,
        unit: FoodUnit.g,
        kcal100: 230,
        macros100: lean,
        portion: null,
      );
      await tester.runAsync(() async {
        final d = await dish('Chili', '400 g Hackfleisch\n1 Dose Bohnen\n2 Zwiebeln\nSalz');
        await worth(d, {0: 230, 1: 110});
        await db.pickKcal(LineSpot((await db.dishLines(d.id)).first.id), macros: lean);
        final pot = await db.cook(d, day);
        await eat('Chili', pot: pot, share: 1, kind: ShareKind.portion);
        await eat('Döner', min: 2060);
        await db.setKcalGoal(2200);
      });
      await openFood(tester, scale: scale, look: look);
      high();
      await settle(tester);
      await shot('essen');
      await openDish(tester, 'Chili');
      await shot('gericht', long: true);
      await tap(tester, find.text('2 Zwiebeln'));
      await shot('naehrwert');
      tester.view.physicalSize = size;
      await settle(tester);
      // der Knopf ganz unten, so wie er beim Hinscrollen auftaucht
      Scrollable.ensureVisible(tester.element(find.text('Selbst eintragen')), alignment: 1).ignore();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Selbst eintragen'));
      await settle(tester);
      final (typing, foot) = (tester.getRect(field('Kilokalorien je 100 Gramm')), tester.getRect(save));
      expect(typing.top, greaterThan(0));
      expect(typing.bottom, lessThanOrEqualTo(foot.top), reason: 'das neue Feld ist zu sehen');
      await shot('selbst');
      await tap(tester, find.widgetWithText(OutlinedButton, 'Scannen'));
      scanners.show(mince);
      await settle(tester);
      await shot('packung');
      await tester.tapAt(const Offset(180, 10));
      await settle(tester);
      await tester.tapAt(const Offset(180, 10));
      await settle(tester);
      if (seen(find.text('Verwerfen'))) await tap(tester, find.text('Verwerfen'));
      await tap(tester, find.text('Kalorien im Topf'));
      await shot('topf');
      for (var i = 0; i < 3; i++) {
        await tap(tester, find.byType(BackButton).last);
      }
      await tap(tester, find.widgetWithText(TrackRow, 'Chili').last);
      await until(tester, () => seen(find.text('Mahlzeit ändern')));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Anteil'));
      await shot('eintragen', long: true);

      await openSettings(tester, scale: scale, look: look);
      high();
      await settle(tester);
      await shot('einstellungen');
      await tap(tester, find.text('Essen'));
      await shot('ziel', long: true);
      await tester.runAsync(() => db.saveWeight(day, 80000));
      await tap(tester, find.text('Bedarf schätzen'));
      await shot('bedarf', long: true);
      await tester.enterText(field('Größe in Zentimetern'), '180');
      await tester.enterText(field('Geburtsjahr'), '${int.parse(day.substring(0, 4)) - 30}');
      await tap(tester, find.widgetWithText(ChoiceChip, 'Männlich'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Fast nur sitzen'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Abnehmen'));
      await shot('geschaetzt', long: true);
      semantics.dispose();
    });
  }
}
