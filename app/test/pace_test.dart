import 'dart:io';

import 'package:drift/drift.dart' show TableUpdate, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/calendar/calendar.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/restore/restorer.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/pace.dart';
import 'package:schritt/sync/sync.dart';

import 'fake_link.dart';
import 'fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late CountedSyncer syncer;
  late SyncPace pace;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() {
    db = AppDb(NativeDatabase.memory());
    syncer = CountedSyncer(db);
  });
  tearDown(() => db.close());

  const minute = Duration(minutes: 1);

  // erst im Test, sonst liefen seine Uhren in echter Zeit
  void paced(String name, Future<void> Function(WidgetTester tester) body) => testWidgets(name, (tester) async {
    pace = SyncPace(syncer);
    await body(tester);
    pace.dispose();
  });

  void changed(String table) => db.notifyUpdates({TableUpdate(table)});

  paced('beim Öffnen sofort, danach alle 15 Minuten', (tester) async {
    await pace.refresh();
    expect(syncer.runs, 1);
    await tester.pump(SyncPace.often - const Duration(seconds: 1));
    expect(syncer.runs, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(syncer.runs, 2);
  });

  paced('viele Änderungen kurz nacheinander gehen zusammen hinaus', (tester) async {
    await pace.refresh();
    for (var i = 0; i < 4; i++) {
      changed('tasks');
      await tester.pump(const Duration(seconds: 1));
    }
    expect(syncer.runs, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(syncer.runs, 2);
    // was auf dem Handy bleibt, löst nichts aus
    changed('walks');
    changed('outbox');
    changed('sync_state');
    await tester.pump(minute);
    expect(syncer.runs, 2);
  });

  paced('nach einem Fehler gilt der Abstand vom Sender, nicht jede Änderung', (tester) async {
    syncer
      ..end = SyncEnd.offline
      ..again = const Duration(seconds: 30);
    await pace.refresh();
    changed('tasks');
    await tester.pump(const Duration(seconds: 29));
    expect(syncer.runs, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(syncer.runs, 2);
  });

  paced('im Hintergrund geht die letzte Änderung noch hinaus, danach ist Ruhe', (tester) async {
    await pace.refresh();
    changed('tasks');
    await tester.pump();
    pace.leave();
    await tester.pump(SyncPace.afterChange);
    expect(syncer.runs, 2);
    await tester.pump(const Duration(hours: 2));
    expect(syncer.runs, 2);
  });

  paced('unter der Sperre läuft nichts', (tester) async {
    pace.held = true;
    await pace.refresh();
    changed('tasks');
    await tester.pump(minute);
    expect((syncer.runs, syncer.held), (0, true));
    pace.held = false;
    await pace.refresh();
    expect(syncer.runs, 1);
  });

  paced('beim Einspielen hebt auch das Entsperren die Ruhe nicht auf', (tester) async {
    await pace.stop();
    pace
      ..held = true
      ..held = false;
    await pace.refresh();
    expect((syncer.runs, syncer.held), (0, true));
    pace.resume();
    await tester.pump();
    expect((syncer.runs, syncer.held), (1, false));
  });

  paced('meldet das andere Handy einmal, und ein Absturz im Sender bleibt still', (tester) async {
    var told = 0;
    pace.onMoved = () => told++;
    syncer.end = SyncEnd.moved;
    await pace.refresh();
    syncer.end = SyncEnd.off;
    await pace.refresh();
    expect(told, 1);
  });

  paced('scheitert das Einspielen, läuft der Abgleich weiter', (tester) async {
    final printed = debugPrint;
    debugPrint = (_, {wrapWidth}) {};
    addTearDown(() => debugPrint = printed);
    final messenger = tester.binding.defaultBinaryMessenger;
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(paths, (_) async => Directory.systemTemp.path);
    addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
    final replanner = Replanner(db, FakeNotifier(), FakeCalendars());
    addTearDown(replanner.dispose);
    final Calendars calendars = FakeCalendars();
    final restorer = Restorer(
      host: FakeRestoreHost(),
      live: (db: db, replanner: replanner, calendars: calendars),
      pace: pace,
      reopen: () async {},
      onReady: () {},
    );
    final held = <bool>[];
    await tester.runAsync(
      () => expectLater(
        restorer.takeOver(() async {
          held.add(syncer.held);
          throw const FormatException();
        }, onSwitched: () {}),
        throwsA(anything),
      ),
    );
    expect(held, [true]);
    expect(syncer.held, isFalse);
    // sonst plante er noch, wenn die Datenbank schon zu ist
    await tester.runAsync(replanner.stop);
  });
}
