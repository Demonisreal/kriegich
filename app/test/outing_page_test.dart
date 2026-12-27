import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/ideas.dart';
import 'package:schritt/data/month.dart';
import 'package:schritt/data/outing_pages.dart';
import 'package:schritt/data/outing_tables.dart';
import 'package:schritt/data/outings.dart';
import 'package:schritt/data/trips.dart';
import 'package:schritt/features/ideas/ideas.dart' show loadIdeas, openQuestion;
import 'package:schritt/features/month/photo_pick.dart' show photoChannel;
import 'package:schritt/features/outing/outing_after.dart';
import 'package:schritt/features/outing/outing_ask.dart';
import 'package:schritt/features/outing/outing_page_screen.dart';
import 'package:schritt/features/outing/outing_photos.dart';
import 'package:schritt/features/shell/suggestions.dart' show PickChip;
import 'package:schritt/features/trips/jam_lines.dart' show WordButton;
import 'package:schritt/src/rust/api/booklet.dart';
import 'package:schritt/src/rust/api/ideas.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

const _day = '2026-12-26';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory store;
  late DatedDb db;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    store = Directory.systemTemp.createTempSync('ausflug');
    db = await bareDb(dir: store);
    db.day = '2026-12-27';
    final zone = DateTime(2026, 12, 26).timeZoneOffset == Duration.zero ? 'UTC' : 'Europe/Berlin';
    await db.savePrefs(SettingsCompanion(outingsOn: const Value(true), timeZone: Value(zone)));
  });
  tearDown(() async {
    await db.close();
    store.deleteSync(recursive: true);
  });

  // 11:00 da, 90 Minuten bleiben, Essen dabei: um 14:05 wieder zu Hause
  Future<void> planned({String id = 'a', String day = _day, String title = 'Burg Hanstein', bool door = false}) =>
      db.planOuting(
        OutingsCompanion(
          id: Value(id),
          day: Value(day),
          spot: Value(door ? null : 'Q3'),
          title: Value(title),
          lat: Value(door ? null : 51.34),
          lon: Value(door ? null : 9.93),
          size: Value(door ? OutingSize.small : OutingSize.big),
          stayMin: const Value(90),
          food: const Value(OutingFood.take),
          driveOwn: const Value(false),
        ),
        trip: door
            ? null
            : TripsCompanion(
                title: Value(title),
                at: Value(DateTime.parse('$day 11:00')),
                wayMin: const Value(50),
                readyMin: const Value(45),
                breakfastMin: const Value(20),
                bufferMin: const Value(10),
                items: Value(packJson(const [])),
              ),
      );

  Future<List<String>> inBook(BookPart part) async => [
    for (final page in (await db.monthBook(_day)).pages)
      if (page.part_ == part) ...[for (final e in page.entries) e.title],
  ];

  Future<OutingPage> page() async => (await db.outingPage('a'))!;

  group('Daten', () {
    test('das erste Mal: dort gewesen, eine Idee und ein Eintrag am Tag des Ausflugs', () async {
      await planned();
      final undo = await db.writeOutingPage('a', liked: const Value(3), words: const Value(' Schöner Blick '));
      final OutingPage(:outing, :photos, :liked) = await page();
      expect((outing.words, photos.length, liked), ('Schöner Blick', 0, 3));
      expect(outing.wentAt, isNotNull);
      final idea = (await db.liveIdeas()).single;
      expect((idea.title, idea.kind, idea.dry), ('Burg Hanstein', IdeaKind.place, true));
      expect((await db.liveIdeaLog()).single.day, _day);
      expect(await inBook(BookPart.out), ['Burg Hanstein']);
      // die Ideen fragen nicht noch mal
      expect(openQuestion(await loadIdeas(db), const {}), isNull);

      await undo();
      final back = await page();
      expect((back.outing.words, back.outing.wentAt, back.outing.ideaLogId, back.liked), ('', null, null, null));
      expect(await db.liveIdeas(), isEmpty);
      expect(await db.liveIdeaLog(), isEmpty);
    });

    test('eine Idee mit dem Namen wird genommen, geändert wird derselbe Eintrag', () async {
      await planned();
      final idea = await db.saveIdea(const IdeasCompanion(title: Value('burg hanstein '), kind: Value(IdeaKind.place)));
      await db.writeOutingPage('a');
      expect((await db.liveIdeaLog()).single.ideaId, idea);
      final undo = await db.writeOutingPage('a', liked: const Value(1));
      expect((await db.liveIdeaLog()).single.liked, 1);
      // „eher nicht“ kommt nicht ins Heft
      expect(await inBook(BookPart.out), isEmpty);
      await undo();
      expect((await page()).liked, isNull);
      expect(await db.liveIdeas(), hasLength(1));
      expect(await db.liveIdeaLog(), hasLength(1));
    });

    test('ein Satz lässt die Bewertung stehen und umgekehrt', () async {
      await planned();
      await db.writeOutingPage('a', liked: const Value(2));
      await db.writeOutingPage('a', words: const Value('Gute Luft'));
      await db.writeOutingPage('a', liked: const Value(3));
      final now = await page();
      expect((now.liked, now.outing.words), (3, 'Gute Luft'));
    });

    test('Fotos stehen einmal im Heft und auf der Seite, höchstens zwölf', () async {
      await planned();
      final first = await db.addOutingPhotos('a', [for (var i = 0; i < 10; i++) 'photos/month/$i.jpg']);
      expect(first.taken, hasLength(10));
      final more = await db.addOutingPhotos('a', ['photos/month/x.jpg', 'photos/month/y.jpg', 'photos/month/z.jpg']);
      expect(more.taken, ['photos/month/x.jpg', 'photos/month/y.jpg']);
      expect((await db.addOutingPhotos('a', ['photos/month/z.jpg'])).taken, isEmpty);
      final photos = (await page()).photos;
      expect(photos.map((f) => f.path).take(2), ['photos/month/0.jpg', 'photos/month/1.jpg']);
      expect({for (final f in photos) f.day}, {_day});
      expect(await inBook(BookPart.photos), hasLength(12));

      await more.undo();
      expect((await page()).photos, hasLength(10));
      expect((await page()).outing.wentAt, isNotNull);
      await first.undo();
      expect((await page()).photos, isEmpty);
      expect((await page()).outing.wentAt, isNull);
    });

    test('scheitert ein Foto, ist gar nichts eingetragen', () async {
      await planned();
      await db.customStatement(
        "CREATE TRIGGER voll BEFORE INSERT ON month_photos BEGIN SELECT RAISE(ABORT, 'voll'); END",
      );
      await expectLater(db.addOutingPhotos('a', ['photos/month/0.jpg']), throwsA(anything));
      expect((await page()).outing.wentAt, isNull);
      expect(await db.liveIdeas(), isEmpty);
    });
  });

  group('Wann gefragt wird', () {
    final home = DateTime(2026, 12, 26, 14, 5);
    Future<String?> asking(DateTime at) async => (await askingOuting(db, at))?.id;

    test('die Seite ab der Rückkehr, 14 Tage lang, ohne Weg erst nach dem Tag', () async {
      await planned();
      expect(await asking(home.subtract(const Duration(minutes: 1))), isNull);
      expect(await asking(home), 'a');
      expect(await asking(home.add(const Duration(days: 13, hours: 23))), 'a');
      expect(await asking(home.add(const Duration(days: 14))), isNull);
      await planned(id: 'b', day: '2026-12-27', title: 'Runde', door: true);
      expect(await asking(DateTime(2026, 12, 27, 23)), 'a');
      // der jüngste zuerst
      expect(await asking(DateTime(2026, 12, 28)), 'b');
    });

    test('nicht nach der Seite, nach „Schließen“, nach dem Absagen und wenn der Bereich aus ist', () async {
      await planned();
      final open = await db.closeOutingPage((await page()).outing);
      expect(await asking(home), isNull);
      // das Aufräumen eines anderen Hinweises holt die Frage nicht zurück
      await db.dismissHint('2026-12-30', 'anderes');
      expect(await asking(home), isNull);
      await open();
      expect(await asking(home), 'a');
      final undo = await db.writeOutingPage('a');
      expect(await asking(home), isNull);
      await undo();
      final back = await db.cancelOuting('a');
      expect(await asking(home), isNull);
      expect(await db.liveIdeas(), isEmpty);
      await back();
      await db.savePrefs(const SettingsCompanion(outingsOn: Value(false)));
      expect(await asking(home), isNull);
    });

    test('„Heute“ nur am Tag danach und nach einer Antwort nicht noch mal', () async {
      await planned();
      Future<String?> today(String day) async => (await db.outingToAsk(day))?.id;
      expect(
        [
          for (final d in [_day, '2026-12-27', '2026-12-28']) await today(d),
        ],
        [null, 'a', null],
      );
      final undo = await db.closeOutingPage((await page()).outing);
      expect(await today('2026-12-27'), isNull);
      expect(await asking(home), isNull);
      await undo();
      await db.outingAnswered('2026-12-27');
      expect(await today('2026-12-27'), isNull);
      // auf „Ausflug“ geht die Seite trotzdem noch
      expect(await asking(home), 'a');
    });

    test('gestern zwei: „Heute“ fragt trotzdem nur einmal', () async {
      await planned();
      await planned(id: 'b', title: 'Karlsaue');
      Future<String?> today() async => (await db.outingToAsk('2026-12-27'))?.id;
      // am Abend auf „Ausflug“ geschlossen, der andere ist noch offen
      final undo = await db.closeOutingPage((await db.outing('a'))!);
      expect(await today(), 'b');
      await undo();
      final again = await db.refusePhotos((await db.outing('a'))!, '2026-12-27');
      expect(await today(), isNull);
      await again();
      expect(await today(), 'a');
    });

    test('„Heute“ fragt nicht, wenn die Seite schon steht oder der Bereich aus ist', () async {
      await planned();
      final undo = await db.writeOutingPage('a');
      expect(await db.outingToAsk('2026-12-27'), isNull);
      await undo();
      await db.savePrefs(const SettingsCompanion(outingsOn: Value(false)));
      expect(await db.outingToAsk('2026-12-27'), isNull);
    });
  });

  test('Reihen: das erste groß, dann zwei nebeneinander und eins breit im Wechsel', () {
    List<int> sizes(int n, {bool pairs = true}) => [
      for (final row in photoRows([for (var i = 0; i < n; i++) i], pairs: pairs)) row.length,
    ];
    expect(
      [
        for (final n in [0, 1, 2, 3, 6, 7]) sizes(n),
      ],
      [
        isEmpty,
        [1],
        [1, 1],
        [1, 2],
        [1, 2, 1, 2],
        [1, 2, 1, 2, 1],
      ],
    );
    expect(sizes(3, pairs: false), [1, 1, 1]);
  });

  Future<T> run<T>(WidgetTester tester, Future<T> Function() ask) async => (await tester.runAsync(ask)) as T;

  // ein erfundenes Bild, zwei Farbflächen
  Future<String> photo(String name, {double wide = 160, double tall = 120}) async {
    final recorder = ui.PictureRecorder();
    Canvas(recorder)
      ..drawColor(const Color(0xFF8FB8C9), BlendMode.src)
      ..drawRect(Rect.fromLTWH(0, tall * .6, wide, tall), Paint()..color = const Color(0xFF6B8F5E));
    final image = await recorder.endRecording().toImage(wide.round(), tall.round());
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final path = 'photos/month/$name.jpg';
    File('${store.path}/$path')
      ..createSync(recursive: true)
      ..writeAsBytesSync(png!.buffer.asUint8List());
    return path;
  }

  Future<void> show(
    WidgetTester tester,
    Widget home, {
    double scale = 1,
    Brightness look = Brightness.light,
    double tall = 2400,
  }) async {
    tester.view
      ..physicalSize = Size(360, tall)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          key: UniqueKey(),
          debugShowCheckedModeBanner: false,
          theme: buildTheme(look),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: scale == 1 ? null : AndroidScaler(scale)),
            child: child!,
          ),
          home: home,
        ),
      ),
    );
    await settled(tester, db);
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(finder);
    await settled(tester, db);
    await tester.pump(const Duration(milliseconds: 500));
  }

  Finder chip(String text) => find.byWidgetPredicate((w) => w is PickChip && w.text == text);
  Finder word(String text) => find.byWidgetPredicate((w) => w is WordButton && w.word == text);
  bool picked(WidgetTester tester, String text) => tester.widget<PickChip>(chip(text)).selected;

  group('Fotoauswahl von Android', () {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(photoChannel, null));

    testWidgets('je Foto ein eigener Pfad, unlesbare zählen extra, abgebrochen ist null', (tester) async {
      late Map<Object?, Object?> given;
      List<bool>? read = [true, false, true];
      messenger.setMockMethodCallHandler(photoChannel, (call) async {
        expect(call.method, 'pickMany');
        given = call.arguments as Map<Object?, Object?>;
        return read;
      });
      final got = (await run(tester, () => pickOutingPhotos(db)))!;
      final paths = (given['paths']! as List).cast<String>();
      expect((paths.toSet().length, given['side']), (12, 1600));
      expect(got.lost, 1);
      expect([for (final p in got.paths) '${store.path}/$p'], [paths[0], paths[2]]);
      expect(got.paths.first, matches(RegExp(r'^photos/month/[A-Za-z0-9-]+\.jpg$')));
      read = null;
      expect(await run(tester, () => pickOutingPhotos(db)), isNull);
    });

    testWidgets('was eine frühere Auswahl gerade noch schreibt, bleibt liegen', (tester) async {
      messenger.setMockMethodCallHandler(photoChannel, (_) async => null);
      final old = File('${store.path}/photos/month/a.jpg.1'), fresh = File('${store.path}/photos/month/b.jpg.2');
      for (final half in [old, fresh]) {
        half
          ..createSync(recursive: true)
          ..writeAsBytesSync([1]);
      }
      old.setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 6)));
      await run(tester, () => pickOutingPhotos(db));
      expect((old.existsSync(), fresh.existsSync()), (false, true));
    });
  });

  group('Seite', () {
    OutingPageScreen screen({bool writing = true, PickPhotos? pick}) =>
        OutingPageScreen(db: db, id: 'a', writing: writing, pick: pick ?? (_) async => null);

    testWidgets('jeder Tipp ist gespeichert, „Fertig“ zeigt die Seite, „Ändern“ führt zurück', (tester) async {
      await run(tester, planned);
      await show(tester, screen());
      expect(find.text('Samstag, 26. Dez. 2026'), findsOneWidget);
      await tap(tester, chip('gern'));
      await tap(tester, chip('Gute Luft'));
      expect((picked(tester, 'gern'), picked(tester, 'Gute Luft')), (true, true));
      expect((await run(tester, page)).liked, 3);
      // noch mal getippt ist es wieder offen
      await tap(tester, chip('gern'));
      expect((await run(tester, page)).liked, isNull);
      await tap(tester, find.text('Rückgängig'));
      expect(picked(tester, 'gern'), isTrue);
      await tap(tester, find.widgetWithText(FilledButton, 'Fertig'));
      expect(find.text('Wie war es?'), findsNothing);
      expect(find.text('Gute Luft'), findsOneWidget);
      await tap(tester, word('Ändern'));
      expect(picked(tester, 'gern'), isTrue);
    });

    testWidgets('ohne eine einzige Angabe ist es auch eine Seite', (tester) async {
      await run(tester, planned);
      await show(tester, screen());
      expect((await run(tester, page)).outing.wentAt, isNull);
      await tap(tester, find.widgetWithText(FilledButton, 'Fertig'));
      expect((await run(tester, page)).outing.wentAt, isNotNull);
      expect(find.text('Burg Hanstein'), findsOneWidget);
    });

    testWidgets('eigener Satz: scheitert das Speichern, bleibt er stehen', (tester) async {
      await run(tester, planned);
      await show(tester, screen());
      await tap(tester, find.text('Eigener Satz'));
      await tester.enterText(find.byType(TextField), 'Oben war Wind, unten Suppe.');
      await run(
        tester,
        () => db.customStatement("CREATE TRIGGER voll BEFORE UPDATE ON outings BEGIN SELECT RAISE(ABORT, 'voll'); END"),
      );
      await tap(tester, find.text('Speichern'));
      expect(find.byType(TextField), findsOneWidget);
      await run(tester, () => db.customStatement('DROP TRIGGER voll'));
      await tap(tester, find.text('Speichern'));
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Oben war Wind, unten Suppe.'), findsOneWidget);
      expect(find.text('Satz ändern'), findsOneWidget);
    });

    testWidgets('Fotos: was nicht lesbar war, wird gesagt, „Weglassen“ lässt sich zurücknehmen', (tester) async {
      await run(tester, planned);
      final paths = [
        for (final n in ['a', 'b']) await run(tester, () => photo(n)),
      ];
      var asked = 0;
      await show(tester, screen(pick: (_) async => (paths: asked++ == 0 ? paths : const <String>[], lost: 1)));
      await tap(tester, find.text('Fotos aussuchen'));
      expect(find.text('2 Fotos sind dabei. Eins ließ sich nicht öffnen.'), findsOneWidget);
      expect(word('Weglassen'), findsNWidgets(2));
      await tap(tester, word('Weglassen').first);
      expect(word('Weglassen'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect(word('Weglassen'), findsNWidgets(2));
      await tap(tester, find.text('Noch mehr Fotos'));
      expect(find.text('Kein Foto dazugekommen. Eins ließ sich nicht öffnen.'), findsOneWidget);
      expect(asked, 2);
    });

    testWidgets('scheitert das Eintragen, liegen auch keine Dateien herum', (tester) async {
      await run(tester, planned);
      final path = await run(tester, () => photo('a'));
      await run(
        tester,
        () => db.customStatement(
          "CREATE TRIGGER voll BEFORE INSERT ON month_photos BEGIN SELECT RAISE(ABORT, 'voll'); END",
        ),
      );
      await show(tester, screen(pick: (_) async => (paths: [path], lost: 0)));
      await tap(tester, find.text('Fotos aussuchen'));
      expect(find.textContaining('ließen sich nicht speichern'), findsOneWidget);
      expect(File('${store.path}/$path').existsSync(), isFalse);
      expect(find.text('Fotos aussuchen'), findsOneWidget);
    });

    testWidgets('sind die Dateien weg, sagt die Seite es', (tester) async {
      await run(tester, planned);
      await run(tester, () => db.addOutingPhotos('a', ['photos/month/weg.jpg']));
      await show(tester, screen(writing: false));
      expect(find.text('Das Foto ist nicht mehr da.'), findsOneWidget);
    });

    for (final (look, scale, tall) in [
      (Brightness.light, 1.0, 1700.0),
      (Brightness.dark, 1.0, 1700.0),
      (Brightness.light, 2.0, 3600.0),
    ]) {
      final name = '${look.name}-$scale';
      testWidgets('Bilder in $name', (tester) async {
        await run(tester, () => planned(title: 'Schloss Friedrichstein (Bad Wildungen)'));
        await run(tester, () async {
          await db.addOutingPhotos('a', [
            await photo('1', wide: 320, tall: 240),
            await photo('2', wide: 240, tall: 320),
            await photo('3', wide: 320, tall: 240),
            await photo('4', wide: 240, tall: 320),
          ]);
          await db.writeOutingPage('a', liked: const Value(3), words: const Value('Oben war Wind, unten Suppe.'));
        });
        for (final writing in [true, false]) {
          await show(
            tester,
            screen(writing: writing),
            look: look,
            scale: scale,
            tall: tall,
          );
          for (var i = 0; i < 5; i++) {
            await run(tester, () => Future<void>.delayed(const Duration(milliseconds: 60)));
            await tester.pump();
          }
          expect(tester.takeException(), isNull);
          await takePicture(tester, 'danach-${writing ? 'fragen' : 'seite'}-$name');
        }
        final outing = (await run(tester, page)).outing;
        await show(
          tester,
          Scaffold(
            body: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                OutingAskCard(db: db, outing: outing),
                const SizedBox(height: 24),
                OutingPhotosRow(db: db, outing: outing, day: '2026-12-27'),
              ],
            ),
          ),
          look: look,
          scale: scale,
          tall: 900,
        );
        expect(tester.takeException(), isNull);
        await takePicture(tester, 'danach-karten-$name');
        // die Frage auf „Heute“ sperrt sich kurz
        await tester.pump(const Duration(seconds: 1));
      });
    }
  });

  group('Fragen', () {
    Future<void> card(WidgetTester tester) async {
      await run(tester, planned);
      final outing = (await run(tester, page)).outing;
      await show(
        tester,
        Scaffold(
          body: OutingAskCard(db: db, outing: outing, pick: (_) async => null),
        ),
      );
    }

    testWidgets('„Seite machen“ öffnet die Fragen, eingetragen ist damit noch nichts', (tester) async {
      await card(tester);
      await tap(tester, find.text('Seite machen'));
      expect(find.text('Wie war es?'), findsOneWidget);
      expect((await run(tester, page)).outing.wentAt, isNull);
    });

    testWidgets('„Doch nicht dort gewesen“ legt keine Idee an und lässt sich zurücknehmen', (tester) async {
      await card(tester);
      await tap(tester, word('Doch nicht dort gewesen'));
      expect(await run(tester, () => db.outingPage('a')), isNull);
      expect(await run(tester, db.liveIdeas), isEmpty);
      expect((await run(tester, () => db.spotMarks(SpotMark.saved))).single.title, 'Burg Hanstein');
      await tap(tester, find.text('Rückgängig'));
      expect(await run(tester, () => db.outingPage('a')), isNotNull);
    });

    testWidgets('„Schließen“ und „Nein“ beenden beide Fragen', (tester) async {
      await card(tester);
      await tap(tester, word('Schließen'));
      expect(await run(tester, () => db.outingToAsk('2026-12-27')), isNull);
      await tap(tester, find.text('Rückgängig'));
      final outing = (await run(tester, () => db.outingToAsk('2026-12-27')))!;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: Scaffold(
            body: OutingPhotosRow(db: db, outing: outing, day: '2026-12-27', pick: (_) async => null),
          ),
        ),
      );
      // der Doppeltipp von der Frage davor
      await tester.tap(find.text('Nein'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(await run(tester, () => db.outingToAsk('2026-12-27')), isNotNull);
      await tap(tester, find.text('Nein'));
      expect(await run(tester, () => db.outingToAsk('2026-12-27')), isNull);
      expect(await run(tester, () => askingOuting(db, DateTime(2026, 12, 27, 12))), isNull);
    });

    testWidgets('„Fotos dazu“ auf „Heute“ öffnet die Seite und fragt danach nicht noch mal', (tester) async {
      await run(tester, planned);
      final outing = (await run(tester, page)).outing;
      await show(
        tester,
        Scaffold(
          body: OutingPhotosRow(db: db, outing: outing, day: '2026-12-27', pick: (_) async => null),
        ),
      );
      await tap(tester, find.text('Fotos dazu'));
      expect(find.text('Fotos aussuchen'), findsOneWidget);
      await tester.pageBack();
      await settled(tester, db);
      expect(await run(tester, () => db.outingToAsk('2026-12-27')), isNull);
      expect(await run(tester, () => askingOuting(db, DateTime(2026, 12, 27, 12))), isNotNull);
    });
  });
}
