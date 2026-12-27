import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show PlatformException, rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/month.dart';
import 'package:schritt/features/month/month_row.dart';
import 'package:schritt/features/month/month_screen.dart';
import 'package:schritt/features/month/photo_pick.dart';
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

// der Titel steht auf dem Foto des Tages, das jeden Tag ein anderes ist
final belowHead = CustomMinimumContrastGuideline(
  finder: find.byWidgetPredicate((w) => w is Text && w.style?.color != Colors.white),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;
  late Directory store;
  late String day;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    store = Directory.systemTemp.createTempSync('heft');
    db = await bareDb(dir: store);
    await db.savePrefs(const SettingsCompanion(monthOn: Value(true)));
    await db.savePrefs(SettingsCompanion(timeZone: Value(noonZone())));
    day = await db.today();
  });
  tearDown(() async {
    await db.close();
    store.deleteSync(recursive: true);
  });

  Future<T> ask<T>(WidgetTester tester, Future<T> Function() what) async => (await tester.runAsync(what)) as T;

  Future<void> pot(String name, String on) => db
      .into(db.pots)
      .insert(
        PotsCompanion.insert(id: newId(), day: on, name: name, servings: 2, parts: '[]', updatedAt: DateTime.now()),
      );

  Future<void> done(String title, String on) async {
    final id = await db.saveTask(
      TasksCompanion(
        title: Value(title),
        area: const Value(Area.haushalt),
        repeatKind: const Value(RepeatKind.daily),
        startDay: const Value('2026-01-01'),
      ),
      const [],
    );
    await db.complete(id, on, 'Europe/Berlin');
  }

  // ein erfundenes Bild, zwei Farbflächen
  Future<String> photo(String name) async {
    final recorder = ui.PictureRecorder();
    Canvas(recorder)
      ..drawColor(const Color(0xFF8FB8C9), BlendMode.src)
      ..drawRect(const Rect.fromLTWH(0, 70, 160, 50), Paint()..color = const Color(0xFF6B8F5E));
    final image = await recorder.endRecording().toImage(160, 120);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final path = 'photos/month/$name.jpg';
    File('${store.path}/$path')
      ..createSync(recursive: true)
      ..writeAsBytesSync(png!.buffer.asUint8List());
    return path;
  }

  Future<void> show(
    WidgetTester tester,
    Widget page, {
    double scale = 1,
    Brightness look = Brightness.light,
    double tall = 1800,
  }) async {
    tester.view.physicalSize = Size(360, tall);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(key: UniqueKey(), debugShowCheckedModeBanner: false, theme: buildTheme(look), home: page),
      ),
    );
    await settled(tester, db);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settled(tester, db);
  }

  String past() => monthBefore(day);
  String within(int n) => '${past().substring(0, 8)}${'$n'.padLeft(2, '0')}';

  testWidgets('laufender Monat noch leer, vergangener leer', (tester) async {
    await show(tester, MonthScreen(db: db, month: monthOf(day)));
    expect(find.text('Hier sammelt sich, was schön war. Du musst nichts dafür tun.'), findsOneWidget);
    expect(find.text('Bearbeiten'), findsNothing);
    expect(find.text('Foto dazu'), findsNothing);
    await show(tester, MonthScreen(db: db, month: past(), addPhoto: (_) async => null));
    expect(
      find.text(
        'Ein ruhiger Monat. Nicht jeder füllt ein Heft, und das ist in Ordnung. Wenn du magst, leg ein Foto dazu.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('Heft ohne Zahlen, leere Teile fehlen', (tester) async {
    await ask(tester, () async {
      await pot('Linsensuppe', within(3));
      await pot('linsensuppe', within(9));
      await done('Wäsche', within(4));
    });
    await show(tester, MonthScreen(db: db, month: past()));
    expect(find.text('Dein ${monthName(past())}'), findsOneWidget);
    expect(find.text('Gekocht'), findsOneWidget);
    expect(find.text('Geschafft'), findsOneWidget);
    expect(find.text('Fotos'), findsNothing);
    final digits = [
      for (final t in tester.widgetList<Text>(find.byType(Text)))
        if (t.data?.contains(RegExp(r'\d')) ?? false) t.data,
    ];
    expect(digits, [past().substring(0, 4)]);
  });

  testWidgets('Bearbeiten, Weglassen, Rückgängig', (tester) async {
    await ask(tester, () => pot('Linsensuppe', within(3)));
    await show(tester, MonthScreen(db: db, month: past()));
    expect(find.text('Weglassen'), findsNothing);
    await tap(tester, find.text('Bearbeiten'));
    await tap(tester, find.text('Weglassen'));
    expect(find.text('Linsensuppe'), findsNothing);
    await tap(tester, find.text('Rückgängig'));
    expect(find.text('Linsensuppe'), findsOneWidget);
    await tap(tester, find.text('Fertig'));
    expect(find.text('Weglassen'), findsNothing);
  });

  testWidgets('Foto dazu landet im gezeigten Monat, Satz, Weglassen', (tester) async {
    final path = await ask(tester, () => photo('a'));
    await show(tester, MonthScreen(db: db, month: past(), addPhoto: (_) async => (path: path, taken: null)));
    await tap(tester, find.text('Foto dazu'));
    expect(find.text('Das Foto ist im Heft.'), findsOneWidget);
    expect((await ask(tester, () => db.select(db.monthPhotos).get())).single.day, lastDayOf(past()));
    // das Foto selbst ist kein Knopf
    expect(find.ancestor(of: find.byType(Image).last, matching: find.byType(InkWell)), findsNothing);
    await tap(tester, find.text('Bearbeiten'));
    await tap(tester, find.text('Satz dazu'));
    await tap(tester, find.text('Ein ruhiger Moment'));
    await tap(tester, find.text('Speichern'));
    expect(find.text('Ein ruhiger Moment'), findsOneWidget);
    await tap(tester, find.text('Weglassen'));
    expect(find.text('Fotos'), findsNothing);
    await tap(tester, find.text('Rückgängig'));
    expect(find.text('Fotos'), findsOneWidget);
  });

  testWidgets('Foto dazu: der Tag der Aufnahme zählt, solange er im gezeigten Monat liegt', (tester) async {
    db.day = '2026-12-03';
    final path = await ask(tester, () => photo('d'));
    PickedPhoto? picked;
    Future<String> added(String? taken) async {
      picked = (path: path, taken: taken);
      await tap(tester, find.text('Foto dazu'));
      return (await ask(tester, () => db.select(db.monthPhotos).get())).last.day;
    }

    await show(tester, MonthScreen(db: db, month: '2026-11-01', addPhoto: (_) async => picked));
    expect(
      [
        for (final taken in ['2026-11-01', '2026-11-14', '2026-10-31', '2026-12-01', '2031-01-01', null])
          await added(taken),
      ],
      ['2026-11-01', '2026-11-14', '2026-11-30', '2026-11-30', '2026-11-30', '2026-11-30'],
    );
    await show(tester, MonthScreen(db: db, month: '2026-12-01', addPhoto: (_) async => picked));
    // die Kamerauhr ging vor
    expect(await added('2026-12-20'), '2026-12-03');
    expect(await added('2026-12-02'), '2026-12-02');
  });

  group('Fotoauswahl von Android', () {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final asked = <Map<Object?, Object?>>[];

    void answer(Object? Function(String path) reply) => messenger.setMockMethodCallHandler(photoChannel, (call) async {
      expect(call.method, 'pick');
      final given = call.arguments as Map<Object?, Object?>;
      asked.add(given);
      return reply(given['path']! as String);
    });

    setUp(asked.clear);
    tearDown(() => messenger.setMockMethodCallHandler(photoChannel, null));

    testWidgets('Pfad im App-Ordner, 1600 Pixel, jedes Mal eine neue Datei', (tester) async {
      answer((_) => '2026-11-14');
      final first = await ask(tester, () => pickMonthPhoto(db));
      final second = await ask(tester, () => pickMonthPhoto(db));
      expect(first!.path, matches(RegExp(r'^photos/month/[A-Za-z0-9-]+\.jpg$')));
      expect(first.taken, '2026-11-14');
      expect(second!.path, isNot(first.path));
      expect(asked.first, {'path': '${store.path}/${first.path}', 'side': 1600});
    });

    testWidgets('abgebrochen und ohne Tag', (tester) async {
      answer((_) => null);
      expect(await ask(tester, () => pickMonthPhoto(db)), isNull);
      answer((_) => '');
      expect((await ask(tester, () => pickMonthPhoto(db)))!.taken, isNull);
    });

    for (final (code, said) in [
      ('unreadable', 'Dieses Bild lässt sich nicht öffnen. Nimm ein anderes.'),
      ('notSaved', 'Das Foto ließ sich nicht speichern. Vielleicht ist kein Platz mehr frei.'),
    ]) {
      testWidgets('$code: ein Satz, nichts eingetragen, noch mal geht', (tester) async {
        answer((_) => throw PlatformException(code: code));
        await show(tester, MonthScreen(db: db, month: past(), addPhoto: (_) => pickMonthPhoto(db)));
        await tap(tester, find.text('Foto dazu'));
        expect(find.text(said), findsOneWidget);
        expect(await ask(tester, () => db.select(db.monthPhotos).get()), isEmpty);
        answer((_) => '');
        await tap(tester, find.text('Foto dazu'));
        expect(find.text('Das Foto ist im Heft.'), findsOneWidget);
      });
    }

    testWidgets('halb geschriebene Fotos sind bei der nächsten Auswahl weg, ganze bleiben', (tester) async {
      final whole = await ask(tester, () => photo('ganz'));
      final half = File('${store.path}/photos/month/01a2.jpg.3')
        ..writeAsBytesSync([1])
        ..setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 6)));
      final other = File('${store.path}/photos/month/liesmich.txt')..writeAsBytesSync([1]);
      answer((_) => null);
      await ask(tester, () => pickMonthPhoto(db));
      expect((half.existsSync(), other.existsSync()), (false, true));
      expect(File('${store.path}/$whole').existsSync(), isTrue);
    });
  });

  testWidgets('scheitert der Eintrag, bleibt auch die Datei nicht liegen', (tester) async {
    final path = await ask(tester, () => photo('e'));
    await ask(
      tester,
      () => db.customStatement(
        "CREATE TRIGGER voll BEFORE INSERT ON month_photos BEGIN SELECT RAISE(ABORT, 'voll'); END",
      ),
    );
    await show(tester, MonthScreen(db: db, month: past(), addPhoto: (_) async => (path: path, taken: null)));
    await tap(tester, find.text('Foto dazu'));
    expect(find.text('Das Foto ließ sich nicht speichern. Versuch es noch mal.'), findsOneWidget);
    expect(File('${store.path}/$path').existsSync(), isFalse);
  });

  testWidgets('viele Fotos werden erst beim Hinscrollen geladen', (tester) async {
    await ask(tester, () async {
      for (var i = 1; i <= 20; i++) {
        await db.addMonthPhoto(within(i), await photo('viele$i'));
      }
    });
    await show(tester, MonthScreen(db: db, month: past()), tall: 780);
    final shots = find.byWidgetPredicate((w) => w is Image && w.semanticLabel == 'Foto');
    expect(find.text('Fotos'), findsOneWidget);
    expect(shots.evaluate().length, inInclusiveRange(1, 6));
  });

  testWidgets('vom 1. bis 7. führt ein Knopf zum laufenden Monat', (tester) async {
    db.day = '2026-12-03';
    final path = await ask(tester, () => photo('f'));
    await ask(tester, () => pot('Linsensuppe', '2026-11-03'));
    await show(tester, MonthScreen(db: db, addPhoto: (_) async => (path: path, taken: null)));
    expect(find.text('Dein November'), findsOneWidget);
    await tap(tester, find.text('Dezember ansehen'));
    expect(find.text('Dein Dezember'), findsOneWidget);
    expect(find.textContaining(' ansehen'), findsNothing);
    await tap(tester, find.text('Foto dazu'));
    expect((await ask(tester, () => db.select(db.monthPhotos).get())).single.day, '2026-12-03');
    db.day = '2026-12-08';
    await show(tester, MonthScreen(db: db, month: '2026-11-01'));
    expect(find.text('Dezember ansehen'), findsNothing);
  });

  testWidgets('über die Kachel gelesen: die Zeile auf „Heute“ kommt nicht mehr', (tester) async {
    db.day = '2026-12-03';
    await ask(tester, () => pot('Linsensuppe', '2026-11-03'));
    Future<String?> row() => ask(tester, () => monthRowFor(db, '2026-12-03', quiet: false, dismissed: const {}));
    expect(await row(), '2026-11-01');
    await show(tester, MonthScreen(db: db));
    expect(await row(), isNull);
  });

  testWidgets('Foto lässt sich nicht speichern', (tester) async {
    await show(tester, MonthScreen(db: db, month: past(), addPhoto: (_) async => throw const FileSystemException()));
    await tap(tester, find.text('Foto dazu'));
    expect(find.text('Das Foto ließ sich nicht speichern. Versuch es noch mal.'), findsOneWidget);
  });

  testWidgets('Satz speichern scheitert: das Sheet und der Text bleiben', (tester) async {
    await ask(tester, () async {
      await db.addMonthPhoto(within(3), await photo('b'));
      await db.customStatement(
        "CREATE TRIGGER voll BEFORE UPDATE ON month_photos BEGIN SELECT RAISE(ABORT, 'voll'); END",
      );
    });
    await show(tester, MonthScreen(db: db, month: past()));
    await tap(tester, find.text('Bearbeiten'));
    await tap(tester, find.text('Satz dazu'));
    await tester.enterText(find.byType(TextField), 'Am Wasser');
    await tap(tester, find.text('Speichern'));
    expect(find.text(notSaved), findsOneWidget);
    expect(find.text('Am Wasser'), findsOneWidget);
  });

  testWidgets('Foto fehlt auf dem Handy', (tester) async {
    final handle = tester.ensureSemantics();
    await ask(tester, () async {
      await db.addMonthPhoto(within(3), 'photos/month/weg.jpg');
      await db.captionMonthPhoto((await db.select(db.monthPhotos).get()).single.id, 'Am Wasser');
    });
    await show(tester, MonthScreen(db: db, month: past()));
    expect(find.text('Das Foto ist nicht mehr da.'), findsOneWidget);
    expect(find.semantics.byLabel(RegExp('Am Wasser')), findsOne);
    handle.dispose();
  });

  testWidgets('frühere Hefte', (tester) async {
    await show(tester, MonthScreen(db: db));
    await tap(tester, find.text('Frühere Hefte'));
    expect(find.text('Das erste Heft kommt am Ende dieses Monats.'), findsOneWidget);
    await ask(tester, () => pot('Linsensuppe', within(3)));
    await show(tester, MonthScreen(db: db));
    await tap(tester, find.text('Frühere Hefte'));
    await tap(tester, find.byType(ListTile));
    expect(find.text('Linsensuppe'), findsOneWidget);
    expect(find.text('Frühere Hefte'), findsNothing);
  });

  testWidgets('Zeile: „Nein danke“ mit Rückgängig, „Ansehen“ merkt sich das Heft', (tester) async {
    await ask(tester, () => pot('Linsensuppe', within(3)));
    await show(
      tester,
      Scaffold(
        body: MonthRow(db: db, month: past(), day: day),
      ),
    );
    expect(find.text('Dein ${monthName(past())} ist fertig.'), findsOneWidget);
    // eben stand hier noch eine andere Frage
    await tester.tap(find.text('Nein danke'));
    expect(await ask(tester, () => db.dismissedHints(day)), isEmpty);
    await tester.pump(const Duration(milliseconds: 420));
    await tap(tester, find.text('Nein danke'));
    expect(await ask(tester, () => db.dismissedHints(day)), {monthRowKey});
    await tap(tester, find.text('Rückgängig'));
    expect(await ask(tester, () => db.dismissedHints(day)), isEmpty);
    await tap(tester, find.text('Ansehen'));
    expect(find.text('Linsensuppe'), findsOneWidget);
    await tester.pageBack();
    await settled(tester, db);
    expect(await ask(tester, () => db.monthSkipsOf(past())), [seenMonth]);
  });

  for (final (name, look, scale) in [
    ('hell', Brightness.light, 1.0),
    ('dunkel', Brightness.dark, 1.0),
    ('200', Brightness.light, 2.0),
  ]) {
    testWidgets('$name: Kontrast, Tippflächen, Namen, lange Titel', (tester) async {
      final handle = tester.ensureSemantics();
      await ask(tester, () async {
        await pot('Linsensuppe', within(3));
        await pot('Kartoffelgratin mit Lauch, Käse und einem großen grünen Salat dazu', within(5));
        await done('Wäsche', within(4));
        await done('Den Keller aufräumen und das alte Regal auseinanderschrauben', within(6));
        final undo = await db.addMonthPhoto(within(7), await photo('c'));
        expect(undo, isNotNull);
        final row = (await db.select(db.monthPhotos).get()).single;
        await db.captionMonthPhoto(row.id, 'Das Licht war schön');
      });
      Future<void> check(String shot) async {
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(belowHead));
        await takePicture(tester, 'monat-$shot-$name');
      }

      await show(
        tester,
        MonthScreen(db: db, month: past(), addPhoto: (_) async => null),
        scale: scale,
        look: look,
        tall: scale == 1 ? 1000 : 1900,
      );
      await check('heft');
      await tap(tester, find.text('Bearbeiten'));
      await check('bearbeiten');
      handle.dispose();
    });
  }
}
