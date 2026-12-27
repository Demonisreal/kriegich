import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/health/practice_screen.dart';
import 'package:schritt/features/food/dish_editor.dart';
import 'package:schritt/features/food/link_sheet.dart';
import 'package:schritt/features/help/hotlines.dart';
import 'package:schritt/features/map/map_screen.dart';
import 'package:schritt/features/map/ways.dart' show Ways;
import 'package:schritt/features/settings/lock_settings_screen.dart';
import 'package:schritt/features/shell/section_bar.dart';
import 'package:schritt/features/tasks/editor_screen.dart';
import 'package:schritt/features/today/spot.dart';
import 'package:schritt/features/today/today_screen.dart';
import 'package:schritt/features/today/token_sheet.dart';
import 'package:schritt/lock/lock_screen.dart';
import 'package:schritt/lock/unlocker.dart';
import 'package:schritt/main.dart';
import 'package:schritt/notify/notifier.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/watch/daily.dart';
import 'package:schritt/watch/watch.dart';

import 'fake_daily.dart';
import 'fakes.dart';
import 'walker.dart';

void main() {
  late AppDb db;
  late FakeNotifier notifier;
  late FakeUnlocker unlocker;
  late DateTime clock;
  late FakeRecipes recipes;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async {
    db = await bareDb();
    notifier = FakeNotifier();
    unlocker = FakeUnlocker(on: true);
    clock = DateTime(2026, 12, 8, 10);
    recipes = FakeRecipes();
    rootBundle.clear();
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<void> show(
    WidgetTester tester, {
    FakeWaker? waker,
    Watch? watch,
    Daily? daily,
    Ways? ways,
    FakeShare? shared,
  }) async {
    final cal = FakeCalendars();
    await tester.pumpWidget(
      SchrittApp(
        db: db,
        notifier: notifier,
        calendars: cal,
        replanner: Replanner(db, notifier, cal, waker: waker, vision: FakeVision(), dir: Directory.systemTemp),
        unlocker: unlocker,
        now: () => clock,
        watch: watch,
        daily: daily,
        ways: ways,
        shared: shared,
        recipes: recipes,
      ),
    );
    await settle(tester);
  }

  // drift schließt den Einstellungs-Stream der Wurzel per Timer, der muss vor Testende laufen
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  // räumt auch nach einem Fehlschlag ab, sonst hinge db.close() im tearDown am offenen Timer
  void rootTest(String name, Future<void> Function(WidgetTester tester) body) {
    testWidgets(name, (tester) async {
      try {
        await body(tester);
      } finally {
        await close(tester);
      }
    });
  }

  // so wie Android es schickt: erst weg, dann nach einer Weile wieder da
  Future<void> away(WidgetTester tester, Duration gone) async {
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    clock = clock.add(gone);
    for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settle(tester);
  }

  // neue Aufgabe, Titel getippt, noch nicht gespeichert
  Future<void> edit(WidgetTester tester, String title) async {
    final prefs = (await tester.runAsync(db.prefs))!;
    tester
        .state<NavigatorState>(find.byType(Navigator))
        .push(
          MaterialPageRoute<void>(
            builder: (_) => EditorScreen(db: db, prefs: prefs),
          ),
        );
    await settle(tester);
    await tester.enterText(find.byType(TextField).first, title);
  }

  rootTest('nach 5 Minuten im Hintergrund ist wieder gesperrt, vorher nicht', (tester) async {
    await show(tester);
    expect(find.byType(TodayScreen), findsOneWidget);

    await away(tester, const Duration(minutes: 4, seconds: 59));
    expect(find.byType(TodayScreen), findsOneWidget);
    expect(find.byType(LockScreen), findsNothing);

    await away(tester, const Duration(minutes: 5));
    expect(find.byType(LockScreen), findsOneWidget);
    expect(find.byType(TodayScreen), findsNothing);
  });

  group('Geteilter Link', () {
    const text = 'Linsensuppe\nhttps://kochen.example/suppe';

    String address(WidgetTester tester) => tester
        .widget<TextField>(find.descendant(of: find.byType(LinkSheet), matching: find.byType(TextField)))
        .controller!
        .text;

    Future<void> foodOn(WidgetTester tester) =>
        tester.runAsync(() => db.savePrefs(const SettingsCompanion(foodOn: Value(true))));

    rootTest('beim Start: neues Gericht mit der Adresse, geholt wird erst auf Tipp', (tester) async {
      await foodOn(tester);
      final shared = FakeShare()..waiting = text;
      await show(tester, shared: shared);
      await settle(tester);
      expect(address(tester), 'https://kochen.example/suppe');
      expect(recipes.asked, isEmpty);
      expect(shared.waiting, isNull);
    });

    rootTest('bei offener App: über dem, was gerade offen ist, und nur einmal', (tester) async {
      await foodOn(tester);
      final shared = FakeShare();
      await show(tester, shared: shared);
      await edit(tester, 'Müll rausbringen');
      shared.waiting = text;
      await away(tester, const Duration(seconds: 10));
      await settle(tester);
      expect(find.byType(LinkSheet), findsOneWidget);
      await away(tester, const Duration(seconds: 10));
      await settle(tester);
      expect(find.byType(DishEditor), findsOneWidget);
      for (var i = 0; i < 2; i++) {
        await tester.binding.handlePopRoute();
        await settle(tester);
      }
      expect(find.byType(DishEditor), findsNothing);
      expect(find.widgetWithText(TextField, 'Müll rausbringen'), findsOneWidget);
    });

    rootTest('unter der Sperre wartet er bis nach dem Entsperren', (tester) async {
      await foodOn(tester);
      unlocker.next = Unlock.cancelled;
      final shared = FakeShare();
      await show(tester, shared: shared);
      shared.waiting = text;
      await away(tester, const Duration(minutes: 6));
      await settle(tester);
      expect(find.byType(LockScreen), findsOneWidget);
      expect(find.byType(DishEditor, skipOffstage: false), findsNothing);
      expect(shared.waiting, text);
      unlocker.next = Unlock.done;
      await tester.tap(find.text('Entsperren'));
      await settle(tester);
      await settle(tester);
      expect(address(tester), 'https://kochen.example/suppe');
    });

    rootTest('mit „Essen“ aus sagt die App, woran es liegt', (tester) async {
      final shared = FakeShare()..waiting = text;
      await show(tester, shared: shared);
      await settle(tester);
      expect(
        find.text(
          '„Essen“ ist ausgeschaltet. Einschalten geht in den Einstellungen unter „Bereiche“, '
          'danach teilst du die Seite noch mal.',
        ),
        findsOneWidget,
      );
      await tester.pumpAndSettle(const Duration(seconds: 5));
      shared.waiting = '- 2 l Milch';
      await away(tester, const Duration(seconds: 10));
      await settle(tester);
      expect(
        find.text(
          '„Essen“ ist ausgeschaltet. Einschalten geht in den Einstellungen unter „Bereiche“, '
          'danach teilst du den Text noch mal.',
        ),
        findsOneWidget,
      );
      expect(find.text('Das steht darin'), findsNothing);
    });

    rootTest('ohne Adresse geht es um die Einkaufsliste, auf die Liste kommt nur Angehaktes', (tester) async {
      await foodOn(tester);
      await show(tester, shared: FakeShare()..waiting = 'Einkaufsliste:\n- 2 l Milch\n3. Brot');
      await settle(tester);
      expect(find.text('Das steht darin'), findsOneWidget);
      await tester.tap(find.widgetWithText(CheckboxListTile, 'Brot'));
      await tester.pump();
      await tester.tap(find.text('1 Sache aufschreiben'));
      await settle(tester);
      expect(find.text('Auf der Liste: 1 Sache'), findsOneWidget);
      expect(find.byType(DishEditor), findsNothing);
      final list = (await tester.runAsync(db.shoppingList))!;
      expect([for (final (row, g) in list) (g.name, row.amount)], [('Milch', 2000)]);
    });

    rootTest('geteilte Datei ohne Text: auch das sagt die App', (tester) async {
      await foodOn(tester);
      await show(tester, shared: FakeShare()..waiting = '');
      await settle(tester);
      expect(find.text('Darin steht nichts für die Liste.'), findsOneWidget);
    });
  });

  rootTest('ohne Sperre bleibt die Heute-Ansicht auch nach langer Zeit', (tester) async {
    unlocker.on = false;
    await show(tester);
    await away(tester, const Duration(hours: 2));
    expect(find.byType(TodayScreen), findsOneWidget);
  });

  rootTest('die Antwort auf die Frage nach dem Recht liest erst nach dem Entsperren', (tester) async {
    const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    final messenger = tester.binding.defaultBinaryMessenger..setMockMethodCallHandler(storage, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(sleepOn: Value(true), watchOn: Value(true))));
    final health = FakeHealth()
      ..now = HealthState.denied
      ..grants = true
      ..holdAsk = Completer();
    final watch = Watch(db, health);
    await show(tester, watch: watch);
    unawaited(watch.ask());
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    clock = clock.add(const Duration(minutes: 6));
    // Android schickt die Antwort noch vor der Rückkehr
    health.holdAsk!.complete();
    await settle(tester);
    expect(health.asked, isEmpty);
    for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settle(tester);
    expect(find.byType(LockScreen), findsOneWidget);
    expect(health.asked, isEmpty);
    await tester.tap(find.text('Entsperren'));
    await settle(tester);
    await settle(tester);
    expect(health.asked, isNotEmpty);

    // kurz weg ist nicht gesperrt, danach wird wieder gelesen
    await away(tester, const Duration(minutes: 1));
    expect(watch.held, isFalse);
  });

  rootTest('was Samsung Health inzwischen freigab, kommt gleich nach dem Entsperren', (tester) async {
    const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    final messenger = tester.binding.defaultBinaryMessenger..setMockMethodCallHandler(storage, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(pulseOn: Value(true))));
    final source = FakeDaily();
    final daily = Daily(db, source, Watch(db, FakeHealth(), now: () => clock), now: () => clock);
    await show(tester, daily: daily);
    await settle(tester);
    expect(source.read, isNotEmpty);
    source.read.clear();
    await away(tester, const Duration(minutes: 6));
    expect(find.byType(LockScreen), findsOneWidget);
    expect(source.read, isEmpty);
    await tester.tap(find.text('Entsperren'));
    await settle(tester);
    await settle(tester);
    expect({for (final (kind, _) in source.read) kind}, bodyKinds);
  });

  rootTest('liegen gebliebene Wege: beim Start, nach kurzer Pause und erst nach dem Entsperren', (tester) async {
    final walker = FakeWalker()..raw['start'] = trackAlong(ahornweg);
    final ways = Ways(db, walker);
    addTearDown(ways.dispose);
    Future<Set<String>> taken() async => {
      for (final w in (await tester.runAsync(() => db.select(db.walks).get()))!) w.id,
    };

    // sonst schriebe das erste Zurückkommen den Stempel und läse die Wege zufällig mit ein
    await tester.runAsync(() => db.noteOpened(DateTime.now()));
    await show(tester, ways: ways);
    await settle(tester);
    expect(await taken(), {'start'});

    walker.raw['kurz'] = trackAlong(ahornweg);
    await away(tester, const Duration(minutes: 1));
    await settle(tester);
    expect(await taken(), {'start', 'kurz'});

    walker.raw['lang'] = trackAlong(ahornweg);
    await away(tester, const Duration(minutes: 6));
    await settle(tester);
    expect(find.byType(LockScreen), findsOneWidget);
    expect(await taken(), {'start', 'kurz'});
    await tester.tap(find.text('Entsperren'));
    await settle(tester);
    await settle(tester);
    expect(await taken(), {'start', 'kurz', 'lang'});
  });

  rootTest('liegt „Deine Wege“ offen, liest auch „Fertig“ in der Meldung erst nach dem Entsperren ein', (tester) async {
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(mapOn: Value(true))));
    final walker = FakeWalker();
    final ways = Ways(db, walker);
    addTearDown(ways.dispose);
    await show(tester, ways: ways);
    openMap(tester.element(find.byType(TodayScreen)), ways).ignore();
    await settle(tester);
    await tester.tap(find.text('Weg merken'));
    await settle(tester);
    walker.track = trackAlong(ahornweg);

    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    clock = clock.add(const Duration(minutes: 6));
    walker
      ..end()
      ..told.add(null);
    await settle(tester);
    Future<int> taken() async => (await tester.runAsync(() => db.select(db.walks).get()))!.length;
    expect((await taken(), walker.raw.length), (0, 1));

    for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settle(tester);
    walker.told.add(null);
    await settle(tester);
    expect(find.byType(LockScreen), findsOneWidget);
    expect((await taken(), walker.raw.length), (0, 1));

    await tester.tap(find.text('Entsperren'));
    await settle(tester);
    await settle(tester);
    expect((await taken(), walker.raw.length), (1, 0));
    expect(find.text('Diesen Weg löschen'), findsOneWidget);
  });

  rootTest('gesperrt: Hilfe zeigt die Nummern, Heute erst nach dem Entsperren', (tester) async {
    await show(tester);
    await away(tester, const Duration(minutes: 10));

    await tester.tap(find.text('Hilfe'));
    await tester.pumpAndSettle();
    expect(find.text('0800 111 0 111'), findsOneWidget);
    expect(find.text('Heute geht nichts'), findsNothing);
    expect(find.byType(TodayScreen), findsNothing);
    expect(unlocker.asked, 0);

    // pageBack sucht den englischen Tooltip „Back“
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Entsperren'));
    await settle(tester);
    expect(unlocker.asked, 1);
    expect(find.byType(TodayScreen), findsOneWidget);
  });

  rootTest('Sperren verdeckt geöffnete Seiten, nach dem Entsperren sind sie wieder da', (tester) async {
    await show(tester);
    tester
        .state<NavigatorState>(find.byType(Navigator))
        .push(MaterialPageRoute<void>(builder: (_) => const HotlinesPage()));
    await tester.pumpAndSettle();
    expect(find.byType(HotlinesPage), findsOneWidget);

    await away(tester, const Duration(minutes: 6));
    expect(find.byType(LockScreen), findsOneWidget);
    expect(find.byType(HotlinesPage), findsNothing);

    await tester.tap(find.text('Entsperren'));
    await settle(tester);
    expect(find.byType(HotlinesPage), findsOneWidget);
  });

  rootTest('halb ausgefüllter Editor übersteht die Sperre, die Tastatur geht zu', (tester) async {
    await show(tester);
    await edit(tester, 'Altglas wegbringen');
    expect(tester.testTextInput.isVisible, isTrue);

    await away(tester, const Duration(minutes: 6));
    expect(find.byType(LockScreen), findsOneWidget);
    expect(find.byType(EditorScreen), findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);
    // greift etwas darunter nach dem Fokus, bleibt die Tastatur trotzdem zu
    tester.state<EditableTextState>(find.byType(EditableText, skipOffstage: false).first).requestKeyboard();
    await tester.pump();
    expect(tester.testTextInput.isVisible, isFalse);

    await tester.tap(find.text('Entsperren'));
    await settle(tester);
    expect(find.byType(EditorScreen), findsOneWidget);
    expect(find.text('Altglas wegbringen'), findsOneWidget);
  });

  rootTest('Zurück während der Sperre schließt nur die Hilfe, darunter bleibt alles', (tester) async {
    await show(tester);
    await edit(tester, 'Altglas wegbringen');
    await away(tester, const Duration(minutes: 6));

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(LockScreen), findsOneWidget);
    expect(find.text('Änderungen verwerfen?', skipOffstage: false), findsNothing);
    expect(find.byType(EditorScreen, skipOffstage: false), findsOneWidget);

    await tester.tap(find.text('Hilfe'));
    await tester.pumpAndSettle();
    expect(find.byType(HotlinesPage), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(HotlinesPage), findsNothing);
    expect(find.byType(LockScreen), findsOneWidget);
    expect(find.text('Änderungen verwerfen?', skipOffstage: false), findsNothing);

    await tester.tap(find.text('Entsperren'));
    await settle(tester);
    expect(find.text('Altglas wegbringen'), findsOneWidget);
    expect(find.text('Änderungen verwerfen?'), findsNothing);
  });

  rootTest('Zurück-Wischgeste während der Sperre zieht darunter keine Seite weg', (tester) async {
    Future<void> swipeBack() async {
      for (final call in const [
        MethodCall('startBackGesture', {
          'touchOffset': [5.0, 300.0],
          'progress': 0.0,
          'swipeEdge': 0,
        }),
        MethodCall('commitBackGesture'),
      ]) {
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          SystemChannels.backGesture.name,
          SystemChannels.backGesture.codec.encodeMethodCall(call),
          (_) {},
        );
      }
      await settle(tester);
    }

    await show(tester);
    tester
        .state<NavigatorState>(find.byType(Navigator))
        .push(MaterialPageRoute<void>(builder: (_) => const HotlinesPage()));
    await tester.pumpAndSettle();
    await away(tester, const Duration(minutes: 6));

    await tester.tap(find.text('Hilfe'));
    await tester.pumpAndSettle();
    await swipeBack();
    expect(find.byType(LockScreen), findsOneWidget);
    expect(find.byType(HotlinesPage), findsNothing);
    await swipeBack();

    await tester.tap(find.text('Entsperren'));
    await settle(tester);
    expect(find.byType(HotlinesPage), findsOneWidget);
  });

  rootTest('gesperrt landet Zurück bei Kriegich, danach wieder beim Navigator darunter', (tester) async {
    final handles = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.setFrameworkHandlesBack') handles.add(call.arguments);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await show(tester);
    await away(tester, const Duration(minutes: 6));
    expect(handles.last, isTrue);

    await tester.tap(find.text('Entsperren'));
    await settle(tester);
    expect(handles.last, isFalse);
  });

  Future<void> onWake(WidgetTester tester) async {
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(onboarded: Value(true))));
    await show(tester, waker: FakeWaker());
    // vorher schickt Flutter dem System nichts zum Zurück
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.tap(find.text('Wecker'));
    await settle(tester);
  }

  rootTest('auf „Wecker“ nimmt nach dem Entsperren wieder Kriegich das Zurück', (tester) async {
    final handles = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.setFrameworkHandlesBack') handles.add(call.arguments);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await onWake(tester);
    expect(handles.last, isTrue);
    await away(tester, const Duration(minutes: 6));
    expect(find.byType(SectionBar), findsNothing);
    handles.clear();

    await tester.tap(find.text('Entsperren'));
    await settle(tester);
    expect(handles, isNotEmpty);
    expect(handles.last, isTrue);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(TodayScreen), findsOneWidget);
    expect(handles.last, isFalse);
  });

  rootTest('Tipp ohne Payload während der Sperre führt nach dem Entsperren zu Heute', (tester) async {
    await onWake(tester);
    await away(tester, const Duration(minutes: 7));
    notifier.tapped.add(null);
    await settle(tester);

    await tester.tap(find.text('Entsperren'));
    await settle(tester);
    expect(find.byType(TodayScreen), findsOneWidget);

    // ohne Tipp bleibt der Punkt stehen
    await tester.tap(find.text('Wecker'));
    await settle(tester);
    await away(tester, const Duration(minutes: 7));
    await tester.tap(find.text('Entsperren'));
    await settle(tester);
    expect(find.byType(TodayScreen), findsNothing);
  });

  rootTest('mit offenem Editor nimmt nach dem Entsperren wieder Kriegich das Zurück', (tester) async {
    final handles = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.setFrameworkHandlesBack') handles.add(call.arguments);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await show(tester);
    await edit(tester, 'Altglas wegbringen');
    await away(tester, const Duration(minutes: 6));
    handles.clear();

    await tester.tap(find.text('Entsperren'));
    await settle(tester);
    expect(find.byType(EditorScreen), findsOneWidget);
    expect(handles, isNotEmpty);
    expect(handles.last, isTrue);
  });

  rootTest('gesperrt wird erst nach dem Entsperren neu geplant', (tester) async {
    await show(tester);
    final before = notifier.runs;

    await away(tester, const Duration(minutes: 5));
    await settle(tester);
    expect(notifier.runs, before);

    await tester.tap(find.text('Entsperren'));
    await settle(tester);
    expect(notifier.runs, before + 1);
  });

  rootTest('Tipp kommt vor der Rückkehr in den Vordergrund und wartet aufs Entsperren', (tester) async {
    await show(tester);
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    clock = clock.add(const Duration(minutes: 8));
    notifier.tapped.add(eveningPayload);
    await tester.pump();
    for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settle(tester);
    expect(find.byType(LockScreen), findsOneWidget);
    expect(find.byType(TokenSheet, skipOffstage: false), findsNothing);

    await tester.tap(find.text('Entsperren'));
    await settle(tester);
    expect(find.byType(TokenSheet), findsOneWidget);
  });

  rootTest('Abendhinweis während der Sperre öffnet nach dem Entsperren das Token-Sheet, genau einmal', (tester) async {
    await show(tester);
    await away(tester, const Duration(minutes: 7));
    notifier.tapped.add(eveningPayload);
    await settle(tester);
    expect(find.byType(TokenSheet, skipOffstage: false), findsNothing);

    await tester.tap(find.text('Entsperren'));
    await settle(tester);
    expect(find.byType(TokenSheet), findsOneWidget);

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(TokenSheet), findsNothing);

    // beim nächsten Entsperren ohne Tipp nicht noch einmal
    await away(tester, const Duration(minutes: 7));
    await tester.tap(find.text('Entsperren'));
    await settle(tester);
    expect(find.byType(TokenSheet), findsNothing);
  });

  rootTest('Tipp auf eine Aufgabe während der Sperre: erst entsperren, dann steht die Zeile da', (tester) async {
    final id = (await tester.runAsync(() async {
      final day = await db.today();
      return db.saveTask(
        TasksCompanion(title: const Value('Lüften'), repeatKind: const Value(RepeatKind.daily), startDay: Value(day)),
        const [],
      );
    }))!;
    await show(tester);
    await away(tester, const Duration(minutes: 7));
    notifier.tapped.add('$rowPayload$id');
    await settle(tester);
    bool lit() => find.byWidgetPredicate((w) => w is Spot && w.lit, skipOffstage: false).evaluate().isNotEmpty;
    expect(lit(), isFalse);
    await tester.tap(find.text('Entsperren'));
    await settle(tester);
    expect(lit(), isTrue);
  });

  rootTest('ohne Sperre öffnet der Abendhinweis das Sheet sofort', (tester) async {
    await show(tester);
    notifier.tapped.add(eveningPayload);
    await settle(tester);
    expect(find.byType(TokenSheet), findsOneWidget);
  });

  group('Praxis-Ansicht', () {
    Future<void> showing(WidgetTester tester) async {
      unawaited(showPractice(tester.element(find.byType(TodayScreen)), db));
      await settle(tester);
      expect(find.byType(PracticeScreen), findsOneWidget);
    }

    rootTest('ein Tipp auf eine Meldung wartet, bis sie zu ist', (tester) async {
      await show(tester);
      await showing(tester);
      notifier.tapped.add(eveningPayload);
      await settle(tester);
      expect(find.byType(TokenSheet), findsNothing);
      await tester.tap(find.text('Schließen'));
      await tester.pumpAndSettle();
      await settle(tester);
      expect(find.byType(TokenSheet), findsOneWidget);
    });

    rootTest('auch über die Sperre hinweg', (tester) async {
      await show(tester);
      await showing(tester);
      await away(tester, const Duration(minutes: 7));
      notifier.tapped.add(eveningPayload);
      await tester.tap(find.text('Entsperren'));
      await settle(tester);
      expect(find.byType(PracticeScreen), findsOneWidget);
      expect(find.byType(TokenSheet), findsNothing);
      await tester.tap(find.text('Schließen'));
      await tester.pumpAndSettle();
      await settle(tester);
      expect(find.byType(TokenSheet), findsOneWidget);
    });

    rootTest('Geteiltes wartet ebenso', (tester) async {
      final shared = FakeShare();
      await show(tester, shared: shared);
      await showing(tester);
      shared.waiting = 'ohne Adresse';
      await away(tester, const Duration(seconds: 5));
      expect(shared.waiting, isNotNull);
      await tester.tap(find.text('Schließen'));
      await tester.pumpAndSettle();
      await settle(tester);
      expect(shared.waiting, isNull);
    });
  });

  group('Sperrbildschirm', () {
    Future<void> lock(WidgetTester tester, VoidCallback onUnlocked) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: LockScreen(unlocker: unlocker, onUnlocked: ({plan = false}) => onUnlocked()),
        ),
      );
    }

    testWidgets('Abbrechen bleibt still gesperrt', (tester) async {
      var open = false;
      unlocker.next = Unlock.cancelled;
      await lock(tester, () => open = true);
      await tester.tap(find.text('Entsperren'));
      await tester.pumpAndSettle();
      expect(open, isFalse);
      expect(find.textContaining('Versuch'), findsNothing);
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNotNull);
    });

    testWidgets('zu viele Versuche sagt, dass es gleich wieder geht', (tester) async {
      var open = false;
      unlocker.next = Unlock.wait;
      await lock(tester, () => open = true);
      await tester.tap(find.text('Entsperren'));
      await tester.pumpAndSettle();
      expect(open, isFalse);
      expect(find.text('Zu viele Versuche. Warte kurz, dann geht es wieder.'), findsOneWidget);
      expect(find.text('Hilfe'), findsOneWidget);
    });

    testWidgets('Fehler und gesperrter Fingerabdruck sagen, wie es weitergeht', (tester) async {
      unlocker.next = Unlock.failed;
      await lock(tester, () {});
      await tester.tap(find.text('Entsperren'));
      await tester.pumpAndSettle();
      expect(find.text('Das hat nicht geklappt. Versuch es noch mal.'), findsOneWidget);

      unlocker.next = Unlock.pin;
      await tester.tap(find.text('Entsperren'));
      await tester.pumpAndSettle();
      expect(find.text('Nimm die PIN deines Handys.'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNotNull);
    });

    testWidgets('ohne Displaysperre geht es ohne Abfrage weiter', (tester) async {
      var open = false;
      unlocker.next = Unlock.noLock;
      await lock(tester, () => open = true);
      await tester.tap(find.text('Entsperren'));
      await tester.pumpAndSettle();
      expect(open, isTrue);
    });

    testWidgets('200 % Schrift, dunkel und Meldung: nichts läuft über', (tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      unlocker.next = Unlock.wait;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.dark),
          home: LockScreen(unlocker: unlocker, onUnlocked: ({plan = false}) {}),
        ),
      );
      await tester.tap(find.text('Entsperren'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Hilfe'), findsOneWidget);
    });

    testWidgets('Knöpfe haben 48 dp und TalkBack-Namen', (tester) async {
      final semantics = tester.ensureSemantics();
      await lock(tester, () {});
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      expect(find.bySemanticsLabel('Kriegich ist gesperrt.'), findsOneWidget);
      semantics.dispose();
    });
  });

  group('Einstellungen', () {
    Future<void> settings(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          locale: const Locale('de'),
          supportedLocales: const [Locale('de')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: LockSettingsScreen(unlocker),
        ),
      );
      await settle(tester);
    }

    testWidgets('einschalten nur nach einer Probe-Entsperrung', (tester) async {
      unlocker.on = false;
      await settings(tester);
      await tester.tap(find.text('Kriegich sperren'));
      await tester.pumpAndSettle();
      expect(unlocker.asked, 1);
      expect(unlocker.on, isTrue);
    });

    testWidgets('Probe abgebrochen oder gescheitert: die Sperre bleibt aus', (tester) async {
      unlocker
        ..on = false
        ..next = Unlock.cancelled;
      await settings(tester);
      await tester.tap(find.text('Kriegich sperren'));
      await tester.pumpAndSettle();
      expect(unlocker.on, isFalse);
      expect(find.byType(SnackBar), findsNothing);

      unlocker.next = Unlock.failed;
      await tester.tap(find.text('Kriegich sperren'));
      await tester.pumpAndSettle();
      expect(unlocker.on, isFalse);
      expect(find.text('Entsperren hat nicht geklappt, die Sperre bleibt aus.'), findsOneWidget);
      expect(tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, 'Kriegich sperren')).value, isFalse);
    });

    testWidgets('lässt sich lockOn nicht speichern, springt der Schalter zurück', (tester) async {
      unlocker
        ..on = false
        ..broken = true;
      await settings(tester);
      await tester.tap(find.text('Kriegich sperren'));
      await tester.pumpAndSettle();
      expect(unlocker.on, isFalse);
      expect(tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, 'Kriegich sperren')).value, isFalse);
      expect(find.text('Das hat nicht geklappt. Versuch es noch mal.'), findsOneWidget);
    });

    testWidgets('ohne Displaysperre lässt er sich nicht einschalten', (tester) async {
      unlocker
        ..on = false
        ..device = false;
      await settings(tester);
      final tile = tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, 'Kriegich sperren'));
      expect(tile.onChanged, isNull);
      expect(find.textContaining('braucht dein Handy eine Displaysperre'), findsOneWidget);
    });

    testWidgets('an und keine Displaysperre mehr: ausschalten geht noch', (tester) async {
      unlocker.device = false;
      await settings(tester);
      expect(find.textContaining('keine Displaysperre'), findsOneWidget);
      await tester.tap(find.text('Kriegich sperren'));
      await tester.pumpAndSettle();
      expect(unlocker.on, isFalse);
      expect(unlocker.asked, 0);
    });
  });

  group('Zuletzt verwendet', () {
    final hidden = <Object?>[];

    setUp(() {
      hidden.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('schritt/system'),
        (call) async {
          if (call.method == 'hideInRecents') hidden.add(call.arguments);
          return null;
        },
      );
    });
    tearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('schritt/system'),
        null,
      ),
    );

    test('ohne Sperre bleibt das Vorschaubild', () async {
      FlutterSecureStorage.setMockInitialValues({});
      await PluginUnlocker().load();
      expect(hidden, [false]);
    });

    test('Sperre an verbirgt es schon beim Start, Umschalten folgt', () async {
      FlutterSecureStorage.setMockInitialValues({'lock_on': 'true'});
      final real = PluginUnlocker();
      await real.load();
      expect(real.on, isTrue);
      await real.setOn(false);
      await real.setOn(true);
      expect(hidden, [true, false, true]);
    });
  });
}
