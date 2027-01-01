import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/key.dart';
import 'package:schritt/features/restore/restorer.dart';
import 'package:schritt/features/start/locked_out_screen.dart';
import 'package:schritt/features/wake/ring_main.dart' show ringMain;
import 'package:schritt/lock/lock_screen.dart';
import 'package:schritt/main.dart' as app;
import 'package:schritt/theme.dart';
import 'package:schritt/update/update_run.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import 'fakes.dart';

void main() {
  late FakeUpdater fake;
  late UpdateRun run;

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    fake = FakeUpdater();
    run = UpdateRun(fake);
    app.updates = run;
  });
  tearDown(() {
    app.updates = null;
    run.dispose();
  });

  // jeder Fehlerbildschirm muss zum Update führen, sonst hilft nur noch Neuinstallieren
  Future<void> leadsToUpdate(WidgetTester tester, String why) async {
    expect(find.byType(FilledButton), findsOneWidget, reason: why);
    await tester.tap(find.widgetWithText(FilledButton, 'Nach Update suchen'));
    await tester.pumpAndSettle();
    expect(find.text('Version 1.0.13 ist da.'), findsOneWidget, reason: why);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
  }

  Future<void> show(WidgetTester tester, Widget home, {double scale = 1}) async {
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildTheme(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: home,
      ),
    );
    await tester.pumpAndSettle();
  }

  // hier lädt niemand die Rust-Bibliothek, main muss trotzdem etwas zeigen
  testWidgets('scheitert RustLib.init, kommt der Notbildschirm', (tester) async {
    await tester.runAsync(app.main);
    await tester.pumpAndSettle();
    expect(find.text('Kriegich lässt sich gerade nicht öffnen.'), findsOneWidget);
    await leadsToUpdate(tester, 'RustLib');
    await tester.tap(find.text('Hilfe'));
    await tester.pumpAndSettle();
    expect(find.text('0800 111 0 111'), findsOneWidget);
  });

  testWidgets('hängt schon Rust, kommt der Bildschirm auch', (tester) async {
    final hangs = Completer<void>();
    unawaited(app.boot(() => hangs.future));
    await tester.pump(slowAfter);
    await tester.pumpAndSettle();
    expect(find.text('Das Öffnen dauert gerade länger.'), findsOneWidget);
    await leadsToUpdate(tester, 'Rust hängt');

    hangs.completeError(StateError('geheim'));
    await tester.pumpAndSettle();
    expect(find.text('Kriegich lässt sich gerade nicht öffnen.'), findsOneWidget);
    expect(find.text('Fehler: StateError'), findsOneWidget);
    expect(find.textContaining('geheim'), findsNothing);
  });

  testWidgets('nach dem Start blinkt kein Textcursor', (tester) async {
    addTearDown(() => EditableText.debugDeterministicCursor = false);
    await tester.runAsync(app.main);
    await tester.pumpAndSettle();
    await show(tester, const Scaffold(body: TextField(autofocus: true)));
    final field = tester.state<EditableTextState>(find.byType(EditableText));
    for (var i = 0; i < 6; i++) {
      expect(field.cursorCurrentlyVisible, isTrue, reason: 'nach ${i * 250} ms');
      await tester.pump(const Duration(milliseconds: 250));
    }
  });

  group('Start mit echter Datei', () {
    const key = '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    const keystore = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    late Directory dir;
    late File file;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('schritt_start_');
      file = File('${dir.path}/schritt.db');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    Future<void> start(WidgetTester tester, {String? Function(String name)? read}) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger
        ..setMockMethodCallHandler(paths, (_) async => dir.path)
        ..setMockMethodCallHandler(keystore, (call) async => read?.call((call.arguments as Map)['key'] as String));
      addTearDown(() {
        messenger
          ..setMockMethodCallHandler(paths, null)
          ..setMockMethodCallHandler(keystore, null);
      });
      await tester.runAsync(app.start);
      await tester.pumpAndSettle();
    }

    Future<void> write(WidgetTester tester, {int version = 1}) => tester.runAsync(() async {
      final db = await AppDb.open(file, key);
      await db.customStatement('PRAGMA user_version = $version');
      await db.close();
    });

    testWidgets('Schlüssel fehlt, Datei da: Update vor Neu anfangen, kein neuer Schlüssel', (tester) async {
      await write(tester);
      final before = file.readAsBytesSync();
      await start(tester);
      expect(find.text('Deine Daten lassen sich gerade nicht öffnen.'), findsOneWidget);
      expect(find.text('Fehler: KeyMissing'), findsOneWidget);
      final update = tester.getTopLeft(find.text('Nach Update suchen'));
      expect(update.dy, lessThan(tester.getTopLeft(find.widgetWithText(OutlinedButton, 'Neu anfangen')).dy));
      await leadsToUpdate(tester, 'Schlüssel fehlt');
      expect(file.readAsBytesSync(), before);
    });

    testWidgets('falscher Schlüssel', (tester) async {
      await write(tester);
      await start(tester, read: (name) => name == 'db_key' ? key.replaceFirst('00', 'ff') : null);
      expect(find.text('Fehler: WrongKey'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'Neu anfangen'), findsOneWidget);
      await leadsToUpdate(tester, 'falscher Schlüssel');
    });

    testWidgets('Keystore liest nicht', (tester) async {
      await write(tester);
      await start(
        tester,
        read: (_) => throw PlatformException(code: 'Exception encountered', message: key),
      );
      expect(find.text('Fehler: KeyUnreadable'), findsOneWidget);
      await leadsToUpdate(tester, 'Keystore');
    });

    testWidgets('neuere Datei: kein Neu anfangen', (tester) async {
      await write(tester, version: 99);
      await start(tester, read: (name) => name == 'db_key' ? key : null);
      expect(find.text('Fehler: NewerData'), findsOneWidget);
      expect(find.text('Neu anfangen'), findsNothing);
      await leadsToUpdate(tester, 'neuere Datei');
    });
  });

  group('Geteilte Dateien räumt jeder Start weg', () {
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    const keystore = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    late Directory dir;
    late File export;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('schritt_start_');
      export = File('${dir.path}/share_plus/kriegich-export-2026-12-22.json')..createSync(recursive: true);
    });
    tearDown(() => dir.deleteSync(recursive: true));

    Future<void> boot(
      WidgetTester tester, {
      Future<String?> Function()? path,
      Future<void> Function()? rust,
      bool locked = false,
    }) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger
        ..setMockMethodCallHandler(paths, (_) => path?.call() ?? Future.value(dir.path))
        ..setMockMethodCallHandler(
          keystore,
          (call) async => locked && (call.arguments as Map)['key'] == 'lock_on' ? 'true' : null,
        );
      addTearDown(() {
        messenger
          ..setMockMethodCallHandler(paths, null)
          ..setMockMethodCallHandler(keystore, null);
      });
      await tester.runAsync(() async {
        await app.boot(rust ?? () async {});
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
    }

    testWidgets('auch gesperrt, ohne Ordner oder ohne Antwort kommt die Sperre trotzdem', (tester) async {
      await boot(tester, locked: true);
      expect(find.byType(LockScreen), findsOneWidget);
      expect(export.existsSync(), isFalse);

      await boot(tester, locked: true, path: () async => throw PlatformException(code: 'weg'));
      expect(find.byType(LockScreen), findsOneWidget);
      await boot(tester, locked: true, path: () => Completer<String?>().future);
      expect(find.byType(LockScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('auch ohne Rust', (tester) async {
      await boot(tester, rust: () async => throw StateError('x'));
      expect(find.text('Kriegich lässt sich gerade nicht öffnen.'), findsOneWidget);
      expect(export.existsSync(), isFalse);
    });

    testWidgets('auch mit kaputter Datenbank', (tester) async {
      File('${dir.path}/schritt.db').writeAsStringSync('keine Datenbank');
      await boot(tester);
      expect(find.text('Fehler: KeyMissing'), findsOneWidget);
      expect(export.existsSync(), isFalse);
    });
  });

  testWidgets('Bildschirm und Log nennen Typ und Zahl, nie die Meldung', (tester) async {
    final broken = SqliteException(
      extendedResultCode: 1299,
      message: 'NOT NULL constraint failed: meds.name',
      causingStatement: "INSERT INTO meds VALUES ('Captopril')",
      parametersToStatement: ['Captopril'],
    );
    final log = <String?>[];
    final before = debugPrint;
    debugPrint = (line, {wrapWidth}) => log.add(line);
    try {
      await show(tester, LockedOutScreen(onStartOver: () async => throw broken, updates: run));
      await tester.tap(find.text('Neu anfangen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Neu anfangen').last);
      await tester.pumpAndSettle();
    } finally {
      debugPrint = before;
    }
    expect(log, ['Neu anfangen gescheitert: SqliteException 1299']);
    expect(
      find.textContaining(
        'endgültig. Danach kannst du eine gespeicherte Sicherung einspielen. Gesundheitsakte und Hausapotheke '
        'kommen nur zurück, wenn sie darin stehen.',
      ),
      findsOneWidget,
    );
    await tester.scrollUntilVisible(find.text('Fehler: SqliteException 1299'), 50);
    for (final secret in ['Captopril', 'meds']) {
      expect(find.textContaining(secret), findsNothing);
    }
  });

  testWidgets('hängt das Öffnen, kommt nach 10 Sekunden ein Bildschirm, start läuft dahinter weiter', (tester) async {
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = tester.binding.defaultBinaryMessenger;
    final hangs = Completer<String?>();
    messenger.setMockMethodCallHandler(paths, (_) => hangs.future);
    addTearDown(() => messenger.setMockMethodCallHandler(paths, null));

    unawaited(app.start());
    await tester.pump(const Duration(seconds: 9));
    expect(find.text('Das Öffnen dauert gerade länger.'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Das Öffnen dauert gerade länger.'), findsOneWidget);
    await leadsToUpdate(tester, 'hängt');

    hangs.completeError(PlatformException(code: 'weg'));
    await tester.pumpAndSettle();
    expect(find.text('Kriegich lässt sich gerade nicht öffnen.'), findsOneWidget);
    await leadsToUpdate(tester, 'Ordner fehlt');
  });

  testWidgets('der Wecker klingelt auch ohne Rust: kein Foto, aber beide Ausgänge', (tester) async {
    const wake = MethodChannel('schritt/wake');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      wake,
      (call) async => call.method != 'ringing'
          ? null
          : {
              'targetId': 'x',
              'atMs': DateTime.now().millisecondsSinceEpoch,
              'startedAt': DateTime.now().millisecondsSinceEpoch,
              'escapeMin': 5,
              'escapeOpen': true,
              'emergencyLeft': 2,
            },
    );
    addTearDown(() => messenger.setMockMethodCallHandler(wake, null));

    await tester.runAsync(ringMain);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
    expect(find.textContaining('Heute klappt das Foto nicht.'), findsOneWidget);
    expect(find.text('Geht heute nicht'), findsOneWidget);
    expect(find.textContaining('Notabschaltung halten'), findsWidgets);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('jede Sackgasse führt zum Update, auch bei einem Error', (tester) async {
    for (final cause in [
      const CipherMissing(),
      const CipherBroken(1),
      const WrongKey(),
      const KeyMissing(),
      const KeyUnreadable(),
      const NewerData(),
      const CopyFailed(),
      StateError('x'),
      ArgumentError('x'),
      const FormatException(),
    ]) {
      await show(tester, stuckOn(cause, updates: run, onStartOver: () async {}));
      final restart = cause is WrongKey || cause is KeyMissing || cause is KeyUnreadable;
      expect(find.text('Neu anfangen'), restart ? findsOneWidget : findsNothing, reason: '$cause');
      await leadsToUpdate(tester, '$cause');
    }
  });

  testWidgets('ohne Adresse fehlt der Knopf überall', (tester) async {
    for (final home in [
      const CantOpenScreen(),
      const NoCipherScreen(),
      LockScreen(unlocker: FakeUnlocker(on: true), onUnlocked: ({plan = false}) {}),
    ]) {
      await show(tester, home);
      expect(find.text('Nach Update suchen'), findsNothing);
      expect(find.text('Hilfe'), findsOneWidget);
    }
  });

  testWidgets('gesperrt: Update geht ohne Entsperren', (tester) async {
    final unlocker = FakeUnlocker(on: true);
    await show(tester, LockScreen(unlocker: unlocker, onUnlocked: ({plan = false}) {}, updates: run));
    await tester.tap(find.text('Nach Update suchen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Aktualisieren'));
    await tester.pumpAndSettle();
    expect(fake.calls.last, 'install');
    expect(unlocker.asked, 0);
  });

  testWidgets('alle Knöpfe passen auch bei 200 % und schmal', (tester) async {
    tester.view
      ..physicalSize = const Size(320, 600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final home in [
      LockedOutScreen(onStartOver: () async {}, updates: run, unreadable: true),
      LockedOutScreen(
        onStartOver: () async {},
        updates: run,
        restorer: Restorer(host: FakeRestoreHost(), reopen: () async {}, onReady: () {}),
      ),
      LockScreen(unlocker: FakeUnlocker(on: true), onUnlocked: ({plan = false}) {}, updates: run),
    ]) {
      final semantics = tester.ensureSemantics();
      await show(tester, home, scale: 2);
      expect(tester.takeException(), isNull);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      semantics.dispose();
    }
  });
}
