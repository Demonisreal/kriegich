import 'dart:io';

import 'package:drift/drift.dart' show TableUpdate, Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/account/login_screen.dart';
import 'package:schritt/features/account/server_scope.dart';
import 'package:schritt/features/account/server_screen.dart';
import 'package:schritt/features/food/dish_editor.dart';
import 'package:schritt/features/pair/pair_scope.dart';
import 'package:schritt/features/today/onboarding.dart';
import 'package:schritt/features/today/today_screen.dart';
import 'package:schritt/lock/lock_screen.dart';
import 'package:schritt/lock/unlocker.dart';
import 'package:schritt/main.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/pair/pace.dart';
import 'package:schritt/pair/together.dart';
import 'package:schritt/src/rust/api/tasks.dart' show RepeatKind;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/link.dart';
import 'package:schritt/sync/pace.dart';
import 'package:schritt/sync/store.dart';
import 'package:schritt/sync/sync.dart';
import 'package:schritt/theme.dart';

import 'fake_link.dart';
import 'fake_server.dart';
import 'fakes.dart';
import 'keystore.dart';
import 'passkey_manager.dart';
import 'pictures.dart';

class _Counted extends Together {
  _Counted(AppDb db) : super(db, FakeServer(), FakeSealer());

  var runs = 0;

  @override
  Future<void> run() async => runs++;
}

// der Einbau in main.dart
void main() {
  late DatedDb db;
  late CountedSyncer syncer;
  late FakeUnlocker unlocker;
  late Keystore keys;
  late DateTime clock;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    PasskeyManager().plugIn();
    db = await bareDb();
    syncer = CountedSyncer(db);
    unlocker = FakeUnlocker(on: true);
    keys = Keystore()..plugIn();
    clock = DateTime(2026, 12, 23, 10);
  });
  tearDown(() async {
    PasskeyManager().unplug();
    keys.unplug();
    await db.close();
  });

  Future<void> show(WidgetTester tester, {bool server = true, FakeShare? shared, PairPace? pairs}) async {
    final notifier = FakeNotifier();
    final cal = FakeCalendars();
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: SchrittApp(
          db: db,
          notifier: notifier,
          calendars: cal,
          replanner: Replanner(db, notifier, cal, waker: FakeWaker(), vision: FakeVision(), dir: Directory.systemTemp),
          unlocker: unlocker,
          now: () => clock,
          pace: server ? SyncPace(syncer) : null,
          pairs: pairs,
          link: server ? Link(syncer, idleRestorer()) : null,
          shared: shared,
          recipes: FakeRecipes(),
        ),
      ),
    );
    await settled(tester, db);
  }

  Future<void> away(WidgetTester tester, Duration gone) async {
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    clock = clock.add(gone);
    for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settled(tester, db);
  }

  void rootTest(String name, Future<void> Function(WidgetTester tester) body) => testWidgets(name, (tester) async {
    try {
      await body(tester);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    }
  });

  rootTest('beim Öffnen und Zurückkommen ein Lauf, unter der Sperre keiner', (tester) async {
    await show(tester);
    expect(syncer.runs, 1);
    await away(tester, const Duration(minutes: 1));
    expect((syncer.runs, syncer.held), (2, false));

    unlocker.next = Unlock.cancelled;
    await away(tester, const Duration(minutes: 6));
    expect(find.byType(LockScreen), findsOneWidget);
    expect((syncer.runs, syncer.held), (2, true));
    unlocker.next = Unlock.done;
    await tester.tap(find.text('Entsperren'));
    await settled(tester, db);
    expect((syncer.runs, syncer.held), (3, false));
  });

  rootTest('mit App-Sperre geht die letzte Änderung noch hinaus, ab fünf Minuten steht alles', (tester) async {
    await show(tester);
    db.notifyUpdates({const TableUpdate('tasks')});
    await tester.pump();
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump(SyncPace.afterChange);
    expect(syncer.runs, 2);
    for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settled(tester, db);
    expect(syncer.runs, 3);

    db.notifyUpdates({const TableUpdate('tasks')});
    await tester.pump();
    unlocker.next = Unlock.cancelled;
    await away(tester, const Duration(minutes: 6));
    expect(find.byType(LockScreen), findsOneWidget);
    await tester.pump(const Duration(minutes: 1));
    expect((syncer.runs, syncer.held), (3, true));
  });

  rootTest('„Zu zweit“ läuft beim Öffnen mit, ruht unter der Sperre und liegt über allen Seiten', (tester) async {
    final together = _Counted(db);
    await show(tester, pairs: PairPace(together));
    expect(together.runs, 1);
    expect(PairScope.maybeOf(tester.element(find.byType(TodayScreen)))!.together, together);
    unlocker.next = Unlock.cancelled;
    await away(tester, const Duration(minutes: 6));
    expect((together.runs, together.held), (1, true));
    unlocker.next = Unlock.done;
    await tester.tap(find.text('Entsperren'));
    await settled(tester, db);
    expect((together.runs, together.held), (2, false));
  });

  group('Die Zeile in Heute', () {
    const elsewhere = 'Kriegich läuft jetzt auf einem anderen Handy. Hier wird nichts mehr gesichert.';
    const signedOut = 'Du bist nicht mehr angemeldet. Es wird nichts gesichert.';

    Future<void> phase(WidgetTester tester, SyncPhase to) =>
        tester.runAsync(() => db.customStatement('UPDATE sync_state SET phase = ?, slot = 1, epoch = 1', [to.text]));

    setUp(() async {
      final day = await db.today();
      await db.savePrefs(const SettingsCompanion(onboarded: Value(true)));
      await db.setGoal(1, day);
      await db.saveTask(
        TasksCompanion(title: const Value('Lüften'), repeatKind: const Value(RepeatKind.daily), startDay: Value(day)),
        const [],
      );
    });

    for (final (to, line, other) in [
      (SyncPhase.moved, elsewhere, signedOut),
      (SyncPhase.signedOut, signedOut, elsewhere),
    ]) {
      rootTest('${to.name}: steht da, führt zum Server und lässt sich für heute ausblenden', (tester) async {
        await show(tester);
        expect(find.text(line), findsNothing);
        // der Lauf, bei dem es auffällt
        await phase(tester, to);
        await syncer.run();
        await settled(tester, db);
        expect(find.text(line), findsOneWidget);
        expect(find.text(other), findsNothing);
        // so lange nimmt eine neue Zeile keinen Tipp an
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.bySemanticsLabel('Ansehen, $line'));
        await settled(tester, db);
        expect(find.byType(ServerScreen), findsOneWidget);
        await tester.tap(find.byType(BackButton));
        await settled(tester, db);
        await tester.tap(find.bySemanticsLabel('Nein danke, $line'));
        await settled(tester, db);
        expect(find.text(line), findsNothing);
      });
    }

    rootTest('läuft er wieder, ist sie weg', (tester) async {
      await phase(tester, SyncPhase.signedOut);
      await show(tester);
      expect(find.text(signedOut), findsOneWidget);
      await phase(tester, SyncPhase.active);
      await syncer.run();
      await settled(tester, db);
      expect(find.text(signedOut), findsNothing);
    });

    rootTest('selbst abgemeldet: keine Zeile', (tester) async {
      await phase(tester, SyncPhase.active);
      await tester.runAsync(() => SyncStore(db).leave(SyncPhase.signedOut, epoch: '1', why: leftByHand));
      await show(tester);
      expect(find.text(signedOut), findsNothing);
    });

    rootTest('an einem Tag mit Ruhe wartet sie', (tester) async {
      await phase(tester, SyncPhase.signedOut);
      final day = (await tester.runAsync(db.today))!;
      await tester.runAsync(() => db.addTokenEvent(TokenKind.quiet, forDay: day, onDay: day));
      await show(tester);
      expect(find.text(signedOut), findsNothing);
    });

    for (final look in Brightness.values) {
      for (final scale in [1.0, 2.0]) {
        rootTest('passt auf 360 dp, ${look.name}, ${(scale * 100).round()} %', (tester) async {
          tester.view.physicalSize = Size(360, scale == 1 ? 740 : 1300);
          tester.view.devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          tester.platformDispatcher.platformBrightnessTestValue = look;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearAllTestValues);
          await phase(tester, SyncPhase.moved);
          await show(tester);
          await takePicture(tester, 'heute-${look.name}-${(scale * 100).round()}');
          expect(find.text(elsewhere), findsOneWidget);
          expect(tester.takeException(), isNull);
        });
      }
    }
  });

  rootTest('wird die App geschlossen, hält der Sender an', (tester) async {
    await show(tester);
    await tester.pumpWidget(const SizedBox());
    expect(syncer.held, isTrue);
    await tester.pump(const Duration(hours: 1));
    expect(syncer.runs, 1);
  });

  rootTest('scheitert jeder Lauf, merkt man in der App nichts', (tester) async {
    syncer
      ..end = SyncEnd.offline
      ..again = const Duration(seconds: 30);
    await show(tester);
    expect(find.byType(TodayScreen), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.takeException(), isNull);
  });

  rootTest('läuft Kriegich woanders, sagt es das einmal und führt zur Seite „Server“', (tester) async {
    syncer.end = SyncEnd.moved;
    await show(tester);
    expect(find.text('Kriegich läuft jetzt auf einem anderen Handy.'), findsOneWidget);
    await tester.tap(find.text('Ansehen'));
    await settled(tester, db);
    expect(find.byType(ServerScreen), findsOneWidget);
  });

  rootTest('ohne SCHRITT_SERVER gibt es keinen Weg dorthin', (tester) async {
    await show(tester, server: false);
    expect(ServerScope.maybeOf(tester.element(find.byType(TodayScreen))), isNull);
    expect(tester.takeException(), isNull);
  });

  for (final (name, server, signedIn) in [
    ('angemeldet', true, true),
    ('abgemeldet', true, false),
    ('ohne Server', false, false),
  ]) {
    rootTest('geteilte Seite: „Aus einem Text“ gibt es nur angemeldet, $name', (tester) async {
      if (signedIn) keys.entries['sync_refresh'] = 'r0';
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(foodOn: Value(true))));
      await show(tester, server: server, shared: FakeShare()..waiting = 'https://kochen.example/suppe');
      await settled(tester, db);
      expect(find.byType(DishEditor), findsOneWidget);
      expect(find.text('Aus einem Text'), signedIn ? findsOneWidget : findsNothing);
    });
  }

  group('Beim ersten Start', () {
    Future<void> first(WidgetTester tester, {required bool server, double scale = 1}) async {
      tester.view.physicalSize = const Size(360, 2400);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      final page = Onboarding(db: db, restorer: idleRestorer());
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          builder: (_, child) {
            final framed = RepaintBoundary(key: pictureFrame, child: child);
            return server ? ServerScope(link: Link(syncer, idleRestorer()), unlocker: unlocker, child: framed) : framed;
          },
          home: page,
        ),
      );
      await settled(tester, db);
    }

    for (final scale in [1.0, 2.0]) {
      rootTest('beide Wege passen auf 360 dp, ${(scale * 100).round()} %', (tester) async {
        final talk = tester.ensureSemantics();
        await first(tester, server: true, scale: scale);
        await tester.ensureVisible(find.text('Vom Server holen'));
        await tester.pump();
        await takePicture(tester, 'einrichten-${(scale * 100).round()}');
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        talk.dispose();
      });
    }

    rootTest('„Vom Server holen“ führt zur Anmeldung', (tester) async {
      await first(tester, server: true);
      final fetch = find.widgetWithText(OutlinedButton, 'Vom Server holen');
      await tester.ensureVisible(fetch);
      await tester.tap(fetch);
      await settled(tester, db);
      expect(find.byType(LoginScreen), findsOneWidget);
    });

    rootTest('läuft der Abgleich schon, gibt es nichts mehr zu holen', (tester) async {
      await first(tester, server: true);
      final fetch = find.text('Vom Server holen');
      await tester.ensureVisible(fetch);
      await tester.tap(fetch);
      await settled(tester, db);
      await tester.runAsync(() => db.customStatement("UPDATE sync_state SET phase = 'active'"));
      await tester.tap(find.byType(BackButton));
      await settled(tester, db);
      expect(find.byType(Onboarding), findsOneWidget);
      expect(fetch, findsNothing);
      expect(find.text('Sicherung einspielen'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await first(tester, server: true);
      expect(fetch, findsNothing);
    });

    rootTest('ohne Server steht nur die Sicherung da', (tester) async {
      await first(tester, server: false);
      expect(find.text('Vom Server holen'), findsNothing);
      expect(find.text('Sicherung einspielen'), findsOneWidget);
    });
  });
}
