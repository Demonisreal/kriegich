import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/signs.dart';
import 'package:schritt/features/history/milestone_sheet.dart';
import 'package:schritt/features/map/map_screen.dart';
import 'package:schritt/features/map/ways.dart';
import 'package:schritt/features/shell/section_bar.dart';
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/tasks/editor_screen.dart';
import 'package:schritt/features/today/spot.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/today/today_screen.dart';
import 'package:schritt/notify/notifier.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/remind.dart';
import 'package:schritt/src/rust/api/tag.dart';
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';
import 'walker.dart';

void main() {
  late AppDb db;
  late FakeNotifier notifier;
  late String day;
  late Map<String, String> ids;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });

  setUp(() async {
    db = await bareDb();
    notifier = FakeNotifier();
    day = todayLocal(timeZone: 'Europe/Berlin', dayStartMin: 240);
    ids = {};
    rootBundle.clear();
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<void> write(WidgetTester tester, Future<void> Function() change) async {
    await tester.runAsync(change);
    await settle(tester);
  }

  // die Karte schreibt beim Öffnen, eine Abfrage von hier aus hinge dahinter fest
  Future<void> until(WidgetTester tester, bool Function() there) async {
    for (var i = 0; i < 200 && !there(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(there(), isTrue);
  }

  // mehr Aufgaben, als auf den Bildschirm passen, dazu ein Mittel
  Future<void> seed(WidgetTester tester, {int tasks = 14}) => tester.runAsync(() async {
    await db.savePrefs(const SettingsCompanion(onboarded: Value(true), notifyAsked: Value(true)));
    await db.setGoal(1, day);
    for (var i = 1; i <= tasks; i++) {
      ids['Aufgabe $i'] = await db.saveTask(
        TasksCompanion(title: Value('Aufgabe $i'), repeatKind: const Value(RepeatKind.daily), startDay: Value(day)),
        const [],
      );
    }
    await db.setMedsOn(true, day);
    await db.saveMed(MedsCompanion(name: const Value('Beispiel'), perIntake: const Value(1), startDay: Value(day)), [
      540,
    ]);
    ids['Beispiel'] = 'med-${(await db.liveMeds()).single.id}';
  });

  Future<void> show(
    WidgetTester tester, {
    String? launch,
    Ways? ways,
    bool still = false,
    Brightness brightness = Brightness.light,
  }) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          theme: buildTheme(brightness),
          builder: (context, page) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: still),
            child: page!,
          ),
          home: Shell(
            db: db,
            notifier: notifier,
            calendars: FakeCalendars(),
            unlocker: FakeUnlocker(),
            replanner: Replanner(
              db,
              notifier,
              FakeCalendars(),
              waker: FakeWaker(),
              vision: FakeVision(),
              dir: Directory.systemTemp,
            ),
            ways: ways,
            launchPayload: launch,
            now: () => berlin(day, 7),
          ),
        ),
      ),
    );
    if (ways == null) await settle(tester);
  }

  String row(String name) => '$rowPayload${ids[name]}';

  Future<void> tap(WidgetTester tester, String? payload) async {
    notifier.tapped.add(payload);
    await settle(tester);
  }

  List<Key?> lit(WidgetTester tester) => [
    for (final s in tester.widgetList<Spot>(find.byType(Spot)))
      if (s.lit) s.key,
  ];

  // im Bild und zwischen Kopf und Player, nicht nur im Baum
  void expectSpot(WidgetTester tester, String name) {
    expect(lit(tester), [ValueKey(ids[name]!)]);
    final box = tester.getRect(find.byWidgetPredicate((w) => w is Spot && w.lit));
    final list = tester.getRect(find.byType(CustomScrollView));
    expect(box.top, greaterThanOrEqualTo(list.top));
    expect(box.bottom, lessThanOrEqualTo(list.bottom));
  }

  Section at(WidgetTester tester) => tester.widget<SectionBar>(find.byType(SectionBar)).at;

  testWidgets('App zu: der Start führt zur Zeile weiter unten, der Rahmen geht von selbst weg', (tester) async {
    await seed(tester);
    await show(tester, launch: row('Aufgabe 12'));
    expectSpot(tester, 'Aufgabe 12');
    await takePicture(tester, 'heute-sprung');
    await tester.pump(const Duration(seconds: 3));
    expect(lit(tester), isEmpty);
  });

  testWidgets('im Dunkeln und bei 200 % Schrift', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await seed(tester);
    await show(tester, launch: row('Aufgabe 12'), brightness: Brightness.dark);
    expectSpot(tester, 'Aufgabe 12');
    await takePicture(tester, 'heute-sprung-gross-dunkel');
    expect(tester.takeException(), isNull);
  });

  testWidgets('andere Seite der Leiste offen: Heute kommt nach vorn, zweimal getippt bleibt es ein Rahmen', (
    tester,
  ) async {
    await seed(tester);
    await show(tester);
    await tester.tap(find.text('Aufgaben').last);
    await settle(tester);
    expect(at(tester), Section.tasks);
    notifier.tapped.add(row('Aufgabe 13'));
    await tap(tester, row('Aufgabe 13'));
    expect(at(tester), Section.today);
    expectSpot(tester, 'Aufgabe 13');
    // die nächste Meldung löst den Rahmen ab
    await tap(tester, row('Beispiel'));
    expectSpot(tester, 'Beispiel');
  });

  testWidgets('Meldung ohne Angabe öffnet weiter nur Heute', (tester) async {
    await seed(tester);
    await show(tester);
    await tester.tap(find.text('Mehr').last);
    await settle(tester);
    await tap(tester, null);
    expect(at(tester), Section.today);
    expect(lit(tester), isEmpty);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('offener Editor: die Zeile liegt darüber, Zurück führt zur getippten Eingabe', (tester) async {
    await seed(tester);
    await show(tester);
    await tester.tap(find.text('Aufgabe').first);
    await settle(tester);
    await tester.enterText(find.byType(TextField).first, 'Halb getippt');
    await tap(tester, row('Aufgabe 11'));
    expectSpot(tester, 'Aufgabe 11');
    expect(find.byType(EditorScreen), findsNothing);
    await takePicture(tester, 'heute-sprung-ueber-editor');

    await tap(tester, row('Aufgabe 2'));
    expectSpot(tester, 'Aufgabe 2');
    // der Abendhinweis geht nur einmal auf
    await tap(tester, eveningPayload);
    expect(find.text('Heute geht nichts'), findsOneWidget);
    await tester.tap(find.text('Abbrechen'));
    await settle(tester);
    expect(find.text('Heute geht nichts'), findsNothing);

    await tester.pageBack();
    await settle(tester);
    expect(find.byType(EditorScreen), findsOneWidget);
    expect(find.text('Halb getippt'), findsOneWidget);
  });

  // Editor, Heute aus der ersten Meldung, dort eine Aufgabe offen, darüber Heute aus der zweiten
  Future<void> stacked(WidgetTester tester) async {
    await seed(tester);
    await show(tester);
    await tester.tap(find.text('Aufgabe').first);
    await settle(tester);
    await tap(tester, row('Aufgabe 11'));
    await tester.tap(find.text('Aufgabe 11'));
    await settle(tester);
    expect(find.byType(EditorScreen), findsOneWidget);
    await tap(tester, row('Aufgabe 2'));
    expectSpot(tester, 'Aufgabe 2');
  }

  testWidgets('zwei Heute übereinander überstehen den Wechsel zwischen Hell und Dunkel', (tester) async {
    await stacked(tester);
    await show(tester, brightness: Brightness.dark);
    expect(tester.takeException(), isNull);
    expect(find.byType(TodayScreen, skipOffstage: false), findsNWidgets(3));
    await tap(tester, row('Aufgabe 3'));
    expectSpot(tester, 'Aufgabe 3');
  });

  testWidgets('ist das obere Heute wieder zu, springt das darunter, statt dass ein drittes dazukommt', (tester) async {
    await stacked(tester);
    await tester.pageBack();
    await settle(tester);
    expect(find.byType(EditorScreen), findsOneWidget);
    await tester.pageBack();
    await settle(tester);
    await tap(tester, row('Aufgabe 4'));
    expectSpot(tester, 'Aufgabe 4');
    expect(find.byType(TodayScreen, skipOffstage: false), findsNWidgets(2));

    await tester.pageBack();
    await settle(tester);
    expect(find.byType(EditorScreen), findsOneWidget);
    await tester.pageBack();
    await settle(tester);
    await tap(tester, row('Aufgabe 5'));
    expect(at(tester), Section.today);
    expectSpot(tester, 'Aufgabe 5');
  });

  testWidgets('großes Bündel: sind die ersten sechs erledigt, geht es zur siebten', (tester) async {
    await seed(tester);
    await write(tester, () async {
      for (var i = 1; i <= 6; i++) {
        await db.complete(ids['Aufgabe $i']!, day, 'Europe/Berlin');
      }
    });
    final bundle = Ping(
      atMs: 0,
      id: 0,
      kind: PingKind.task,
      evening: false,
      taskIds: [for (var i = 1; i <= 7; i++) ids['Aufgabe $i']!],
      count: 7,
    );
    await show(tester, launch: pingPayload(bundle, const []));
    expectSpot(tester, 'Aufgabe 7');
  });

  testWidgets('erledigt: unten bei den erledigten; gelöscht: ein ruhiger Satz', (tester) async {
    await seed(tester);
    await write(tester, () => db.complete(ids['Aufgabe 1']!, day, 'Europe/Berlin'));
    await show(tester, launch: row('Aufgabe 1'));
    expectSpot(tester, 'Aufgabe 1');
    // aus einem Bündel zählt, was noch offen ist
    await tap(tester, '${row('Aufgabe 1')},${ids['Aufgabe 9']}');
    expectSpot(tester, 'Aufgabe 9');
    await tester.pump(const Duration(seconds: 3));

    await write(tester, () => db.deleteTask(ids['Aufgabe 9']!));
    await tap(tester, row('Aufgabe 9'));
    expect(lit(tester), isEmpty);
    expect(find.text(spotGone), findsOneWidget);
  });

  testWidgets('„Nur eine Sache“ bleibt an und zeigt die aus der Meldung', (tester) async {
    await seed(tester);
    await write(tester, () => db.dismissHint(day, oneThingKey));
    await show(tester);
    expect(find.byKey(ValueKey(ids['Aufgabe 7']!)), findsNothing);
    await tap(tester, row('Aufgabe 7'));
    expectSpot(tester, 'Aufgabe 7');
    expect(find.byKey(ValueKey(ids['Aufgabe 1']!)), findsNothing);
    expect(find.text('Alle zeigen'), findsOneWidget);
  });

  testWidgets('„Nur eine Sache“ lässt sich nicht umstellen: ein Satz sagt, wo die Aufgabe steht', (tester) async {
    await seed(tester);
    await write(tester, () => db.dismissHint(day, oneThingKey));
    await show(tester);
    await write(
      tester,
      () => db.customStatement(
        "CREATE TRIGGER voll BEFORE INSERT ON hints_dismissed BEGIN SELECT RAISE(ABORT, 'voll'); END",
      ),
    );
    await tap(tester, row('Aufgabe 7'));
    expect(lit(tester), isEmpty);
    expect(find.text('Sie steht unter „Alle zeigen“.'), findsOneWidget);
  });

  testWidgets('weggeräumter Tag: nur diese Zeile kommt dazu, auch erledigt', (tester) async {
    await seed(tester);
    await write(tester, () => db.complete(ids['Aufgabe 1']!, day, 'Europe/Berlin'));
    await write(tester, () => db.startSmallView(day, 3));
    await show(tester);
    expect(find.byKey(ValueKey(ids['Aufgabe 5']!)), findsNothing);
    await tap(tester, row('Aufgabe 5'));
    expectSpot(tester, 'Aufgabe 5');
    expect(find.text('Aufgabe 4'), findsNothing);
    expect(find.text('Doch etwas machen'), findsOneWidget);
    await takePicture(tester, 'heute-sprung-weggeraeumt');
    await tap(tester, row('Aufgabe 1'));
    expectSpot(tester, 'Aufgabe 1');
    await tap(tester, row('Beispiel'));
    expectSpot(tester, 'Beispiel');
  });

  testWidgets('Bestand: von zwei Mitteln das, für das noch ein Rezept fehlt', (tester) async {
    await seed(tester);
    final low = (await tester.runAsync(() async {
      await db.saveMed(MedsCompanion(name: const Value('Zweites'), perIntake: const Value(1), startDay: Value(day)), [
        600,
      ]);
      final med = (await db.liveMeds()).singleWhere((m) => m.name == 'Zweites');
      final early = berlin(day, 6);
      await db
          .into(db.medCounts)
          .insert(MedCountsCompanion.insert(id: 'z', medId: med.id, amount: 2, countedAt: early, updatedAt: early));
      return ids['Zweites'] = 'med-${med.id}';
    }))!;
    await show(tester, launch: '$stockPayload${ids['Beispiel']},$low');
    expectSpot(tester, 'Zweites');
    expect(find.text('Rezept holen'), findsOneWidget);
  });

  testWidgets('weniger Bewegung: gleich da, ohne Übergang', (tester) async {
    await seed(tester);
    await show(tester, still: true);
    notifier.tapped.add(row('Aufgabe 12'));
    // ohne die Uhr der Oberfläche vorzustellen
    for (var i = 0; i < 100 && lit(tester).isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    await tester.pump();
    await tester.pump();
    expectSpot(tester, 'Aufgabe 12');
    final frame = tester.widget<AnimatedOpacity>(
      find
          .descendant(of: find.byWidgetPredicate((w) => w is Spot && w.lit), matching: find.byType(AnimatedOpacity))
          .first,
    );
    expect(frame.duration, Duration.zero);
    await settle(tester);
  });

  testWidgets('TalkBack landet auf der Zeile, nicht auf ihrem Haken', (tester) async {
    final semantics = tester.ensureSemantics();
    final focused = <int>[];
    tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler<dynamic>(SystemChannels.accessibility, (
      message,
    ) async {
      final event = message as Map<dynamic, dynamic>;
      if (event['type'] == 'focus') focused.add(event['nodeId'] as int);
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler<dynamic>(
        SystemChannels.accessibility,
        null,
      ),
    );
    await seed(tester);
    await show(tester, launch: row('Aufgabe 12'));
    expect(focused, [tester.getSemantics(find.text('Aufgabe 12')).id]);
    await tap(tester, row('Beispiel'));
    expect(focused.last, tester.getSemantics(find.text('Beispiel')).id);
    semantics.dispose();
  });

  testWidgets('der Meilenstein wartet, bis Mika an der Zeile war', (tester) async {
    await seed(tester);
    await write(tester, () async {
      var past = day;
      for (var i = 0; i < 30; i++) {
        past = daysBefore(past, 1);
      }
      final old = await db.saveTask(
        TasksCompanion(title: const Value('Alt'), repeatKind: const Value(RepeatKind.daily), startDay: Value(past)),
        const [],
      );
      await db.setGoal(1, past);
      for (; past != day; past = nextDay(past)) {
        await db.complete(old, past, 'Europe/Berlin');
      }
    });
    await show(tester, launch: row('Aufgabe 12'));
    expect(find.byType(MilestoneSheet), findsNothing);
    expectSpot(tester, 'Aufgabe 12');
    await write(tester, () => db.complete(ids['Aufgabe 12']!, day, 'Europe/Berlin'));
    expect(find.byType(MilestoneSheet), findsOneWidget);
  });

  testWidgets('„Weg wird gemerkt“ öffnet Deine Wege, kalt und offen, nie doppelt', (tester) async {
    await seed(tester);
    final ways = (await tester.runAsync(() async => Ways(db, FakeWalker())))!;
    addTearDown(ways.dispose);
    await show(tester, launch: walkPayload, ways: ways);
    bool there(Type page) => find.byType(page).evaluate().isNotEmpty;
    Future<void> back(bool Function() then) async {
      await tester.pump(const Duration(seconds: 1));
      await tester.pageBack();
      await until(tester, () => !there(MapScreen) && then());
    }

    await until(tester, () => there(MapScreen) && ways.loaded);
    notifier.tapped.add(walkPayload);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(MapScreen, skipOffstage: false), findsOneWidget);
    await back(() => there(TodayScreen) && find.text('Aufgabe').evaluate().isNotEmpty);

    await tester.tap(find.text('Aufgabe').first);
    await until(tester, () => there(EditorScreen));
    await tester.pump(const Duration(seconds: 1));
    await tester.enterText(find.byType(TextField).first, 'Halb getippt');
    notifier.tapped.add(walkPayload);
    await until(tester, () => there(MapScreen));
    await back(() => there(EditorScreen));
    expect(find.text('Halb getippt'), findsOneWidget);
    // der offene Stream des Editors hielte sonst db.close() fest
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
