import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/calendar/calendar.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/trips.dart';
import 'package:schritt/features/household/rooms.dart';
import 'package:schritt/features/shell/photos.dart';
import 'package:schritt/features/wall/wall_screen.dart';
import 'package:schritt/features/wall/wall_view.dart';
import 'package:schritt/src/rust/api/food.dart' show Effort;
import 'package:schritt/src/rust/api/tasks.dart' show RepeatKind;
import 'package:schritt/src/rust/api/therapy.dart' show ApptKind;
import 'package:schritt/src/rust/api/weather.dart' show DayWeather;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/weather/weather.dart';

import 'fakes.dart';
import 'pictures.dart';

const _day = '2026-12-26';
const _free = 'Heute steht nichts an.';

class _Rainy extends PlacedWeather {
  @override
  DayWeather? dayWeather(String day) => day == _day ? const DayWeather(max: 3.2, min: -1, rain: true) : null;
}

void main() {
  late DatedDb db;
  late FakeCalendars calendars;
  late DateTime clock;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await dbOn(_day);
    calendars = FakeCalendars()
      ..cals.add(const Cal(id: 'g', name: 'Kalender', account: 'ich@example.com', writable: true, local: false));
    clock = DateTime(2026, 12, 26, 9);
  });
  tearDown(() => db.close());

  DateTime at(int hour, [int min = 0, int days = 0]) => DateTime(2026, 12, 26 + days, hour, min);

  void event(String title, DateTime start, DateTime end, {bool allDay = false, bool canceled = false, String? id}) =>
      calendars.stored.add(
        CalEvent(
          id: id ?? title,
          calendarId: 'g',
          title: title,
          start: start,
          end: end,
          allDay: allDay,
          canceled: canceled,
        ),
      );

  Future<void> calendarOn() =>
      db.savePrefs(const SettingsCompanion(calendarOn: Value(true), readCalendarIds: Value('["g"]')));

  Future<List<(int, bool)>?> entries() async => switch (await wallEntries(calendars, db, at(0), at(0, 0, 7))) {
    null => null,
    final all => [
      for (final e in all) (DateTime.fromMillisecondsSinceEpoch(e.atMs).difference(at(0)).inHours, e.shown),
    ],
  };

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pumpAndSettle();
    }
  }

  Future<void> show(
    WidgetTester tester,
    Widget page, {
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(780, 360),
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1
      ..padding = size.width > size.height
          ? const FakeViewPadding(left: 32)
          : const FakeViewPadding(top: 28, bottom: 24);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(debugShowCheckedModeBanner: false, theme: buildTheme(look), home: page),
      ),
    );
    await tester.runAsync(
      () => precacheImage(AssetImage(headPhoto('wand', clock)), tester.element(find.byType(Scaffold))),
    );
    await settle(tester);
  }

  Future<void> preview(WidgetTester tester, {double scale = 1, Brightness look = Brightness.light, Weather? weather}) =>
      show(
        tester,
        WallPreview(db: db, calendars: calendars, weather: weather, now: () => clock),
        scale: scale,
        look: look,
      );

  // alles, was dasteht oder vorgelesen wird
  String words(WidgetTester tester) =>
      [for (final t in tester.widgetList<Text>(find.byType(Text))) '${t.data} ${t.semanticsLabel ?? ''}'].join('\n');

  group('Kalender', () {
    test('ohne Schalter, Auswahl, Recht oder bei einem Fehler ist nichts gelesen', () async {
      expect(await entries(), isNull);
      await db.savePrefs(const SettingsCompanion(calendarOn: Value(true)));
      expect(await entries(), isNull);
      await calendarOn();
      expect(await entries(), isEmpty);
      calendars.allowed = false;
      expect(await entries(), isNull);
    });

    test('Fremdes mit Uhrzeit wird gezeigt, der Rest belegt nur den Tag', () async {
      await calendarOn();
      event('Zahnarzt', at(14), at(15));
      event('Abgesagt', at(16), at(17), canceled: true);
      event('Geburtstag', at(0, 0, 1), at(0, 0, 2), allDay: true);
      // am Abend davor angefangen, geht bis morgen früh
      event('Hüttentour', at(20, 0, -1), at(8, 0, 1));
      await db.saveAppointment(title: 'Therapie', at: at(11), kind: ApptKind.other);
      expect((await entries())!..sort((a, b) => a.$1.compareTo(b.$1)), [
        (0, false),
        (11, false),
        (14, true),
        (24, false),
        (24, false),
      ]);
    });

    test('was Kriegich selbst eingetragen hat, bleibt verborgen', () async {
      await calendarOn();
      event('Müll rausbringen', at(18), at(18, 30), id: 'eigen');
      final task = await db.saveTask(
        const TasksCompanion(
          title: Value('Müll rausbringen'),
          area: Value(Area.haushalt),
          repeatKind: Value(RepeatKind.once),
          startDay: Value(_day),
        ),
        [],
      );
      await db.saveLink(task, _day, 'g', 'eigen', at(18), at(18, 30), 18 * 60);
      expect(await entries(), [(18, false)]);
    });
  });

  group('Vorschau', () {
    testWidgets('von Terminen steht nur die Uhrzeit da', (tester) async {
      await tester.runAsync(() async {
        await calendarOn();
        event('Zahnarzt Dr. Muster', at(14, 30), at(15));
        event('Urlaub in Musterstadt', at(0), at(0, 0, 1), allDay: true);
        await db.saveAppointment(title: 'Therapie bei Muster', at: at(16), kind: ApptKind.other);
        await db.savePrefs(const SettingsCompanion(tripsOn: Value(true)));
        await db.saveTrip(
          TripsCompanion(
            title: const Value('Musterklinik'),
            at: Value(at(11)),
            appointmentId: const Value(null),
            wayMin: const Value(60),
            readyMin: const Value(0),
            breakfastMin: const Value(0),
            bufferMin: const Value(0),
            items: const Value('[]'),
          ),
        );
      });
      await preview(tester);
      expect(find.text('Termin um 14:30'), findsOneWidget);
      expect(find.text('Als Nächstes: Los um 10:00'), findsOneWidget);
      expect(words(tester).toLowerCase(), isNot(contains('muster')));
      expect(words(tester), isNot(contains('16:00')));
      expect(find.text(_free), findsNothing);
    });

    testWidgets('eine eigene Haushaltssache wird nicht genannt', (tester) async {
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(householdOn: Value(true)));
        await addChore(db, await db.addRoom('Bad'), (title: 'Tabletten sortieren', every: 7, minutes: 5));
      });
      await preview(tester);
      expect(find.text('Als Nächstes: Eine Sache im Haushalt'), findsOneWidget);
      expect(words(tester), isNot(contains('Tabletten')));
    });

    testWidgets('„nichts an“ nur mit gelesenem Kalender', (tester) async {
      await preview(tester);
      expect(find.text(_free), findsNothing);
      expect(find.text('09:00'), findsOneWidget);
      expect(find.text('Samstag, 26.\u00a0Dezember'), findsOneWidget);
      await tester.runAsync(calendarOn);
      await tester.pumpWidget(const SizedBox());
      await preview(tester);
      expect(find.text(_free), findsOneWidget);
    });

    testWidgets('die Uhr geht mit, ein vergangener Termin verschwindet', (tester) async {
      await tester.runAsync(() async {
        await calendarOn();
        event('Zahnarzt', at(9), at(10));
      });
      await preview(tester);
      expect(find.text('Termin um 09:00'), findsOneWidget);
      clock = at(9, 31);
      await tester.pump(const Duration(minutes: 1));
      expect(find.text('09:31'), findsOneWidget);
      expect(find.text('Termin um 09:00'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('stellt quer und beim Schließen zurück', (tester) async {
      final asked = <(String, Object?)>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method.contains('Orientations') || call.method.contains('SystemUIMode')) {
          asked.add((call.method.split('.').last, call.arguments));
        }
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await show(
        tester,
        WallScreen(db: db, calendars: calendars, now: () => clock),
        size: const Size(360, 780),
      );
      expect(asked, isEmpty);
      await tester.tap(find.text('Vorschau ansehen'));
      await settle(tester);
      expect(asked.first.$2, ['DeviceOrientation.landscapeLeft', 'DeviceOrientation.landscapeRight']);
      expect(asked.last.$2, 'SystemUiMode.immersiveSticky');
      asked.clear();
      await tester.tap(find.text('Schließen'));
      await settle(tester);
      expect(find.byType(WallPreview), findsNothing);
      expect([for (final (_, how) in asked) how], [isEmpty, 'SystemUiMode.edgeToEdge']);
    });

    test('Weiß bleibt auch über einem weißen Foto lesbar', () {
      final ground = Color.alphaBlend(wallGround, Colors.white).computeLuminance();
      expect(1.05 / (ground + 0.05), greaterThan(7));
    });
  });

  Future<void> fullDay(WidgetTester tester) => tester.runAsync(() async {
    await calendarOn();
    for (var n = 0; n < 6; n++) {
      event('Termin $n', at(18, 10 + n), at(19));
      event('Morgen $n', at(9 + n, 0, 1), at(9 + n, 30, 1));
    }
    await db.savePrefs(const SettingsCompanion(foodOn: Value(true), householdOn: Value(true)));
    final soup = await db.saveDish(
      const DishesCompanion(name: Value('Linsensuppe mit Kartoffeln und Möhren'), effort: Value(Effort.cook)),
      '',
    );
    await db.planDish(_day, soup);
    await addChore(db, await db.addRoom('Bad'), (title: 'Staub wischen', every: 7, minutes: 5));
  });

  for (final (look, scale) in [(Brightness.light, 1.0), (Brightness.dark, 1.0), (Brightness.light, 2.0)]) {
    final name = '${look.name}-$scale';
    testWidgets('Seite: $name', (tester) async {
      final semantics = tester.ensureSemantics();
      await show(
        tester,
        WallScreen(db: db, calendars: calendars, now: () => clock),
        scale: scale,
        look: look,
        size: Size(360, scale > 1 ? 1300 : 780),
      );
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await takePicture(tester, 'wand-seite-$name');
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });

    testWidgets('Vorschau, voller Abend: $name', (tester) async {
      clock = at(18, 5);
      await fullDay(tester);
      await preview(tester, scale: scale, look: look, weather: _Rainy());
      expect(find.text('und 2 weitere'), findsNWidgets(2));
      expect(find.text('etwa 3°, Regen möglich'), findsOneWidget);
      expect(find.text('Als Nächstes: Staub wischen'), findsOneWidget);
      // nichts liegt unter „Schließen“ oder außerhalb
      final close = tester.getRect(find.bySubtype<FilledButton>());
      expect(close.height, greaterThanOrEqualTo(48));
      for (final line in find.descendant(of: find.byType(WallView), matching: find.byType(Text)).evaluate()) {
        final spot = tester.getRect(find.byWidget(line.widget));
        expect(const Rect.fromLTWH(32, 0, 748, 360).contains(spot.topLeft), isTrue, reason: '${line.widget}');
        expect(spot.bottom, lessThanOrEqualTo(360));
        expect(spot.overlaps(close), isFalse, reason: '${line.widget}');
      }
      final panel = find.byWidgetPredicate((w) => w is ColoredBox && w.color == wallGround);
      expect(tester.getRect(panel).width, moreOrLessEquals(780));
      final clockAt = tester.getRect(find.text('18:05'));
      expect(clockAt.left, moreOrLessEquals(32, epsilon: 1));
      await takePicture(tester, 'wand-abend-$name');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('Vorschau am Vormittag, auch im Hochformat', (tester) async {
    await tester.runAsync(() async {
      await calendarOn();
      event('Arzt', at(10), at(11));
      event('Kaffee', at(14, 30), at(15));
    });
    await preview(tester, weather: _Rainy());
    await takePicture(tester, 'wand-morgen');
    double shown() => tester.getRect(find.text('Termin um 10:00')).height;
    final before = shown();
    await preview(tester, scale: 2, weather: _Rainy());
    expect(shown(), greaterThan(before * 1.5));
    await takePicture(tester, 'wand-morgen-2.0');
    tester.platformDispatcher.textScaleFactorTestValue = 1;
    await show(
      tester,
      WallPreview(db: db, calendars: calendars, now: () => clock),
      size: const Size(360, 780),
    );
    await takePicture(tester, 'wand-hoch');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
