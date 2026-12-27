import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/ai_told.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/money.dart';
import 'package:schritt/data/receipt_photos.dart';
import 'package:schritt/data/receipts.dart';
import 'package:schritt/features/food/shopping_screen.dart';
import 'package:schritt/features/money/amounts.dart' show nearDay;
import 'package:schritt/features/month/photo_pick.dart';
import 'package:schritt/features/purchases/check_screen.dart';
import 'package:schritt/features/purchases/receipts_screen.dart';
import 'package:schritt/features/purchases/send_screen.dart';
import 'package:schritt/features/purchases/shot_editor.dart';
import 'package:schritt/features/shell/camera_screen.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/features/wake/lens.dart';
import 'package:schritt/src/rust/api/photo.dart' show Bar;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'ai_server.dart';
import 'fakes.dart';
import 'keystore.dart';
import 'pictures.dart';
import 'receipt_samples.dart';

const waiting = 'Kriegich liest den Bon … Das kann zwei Minuten dauern.';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late Directory dir;
  late Keystore store;
  late AiServer server;
  late String today;
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    lensCloser.forget();
    dir = Directory.systemTemp.createTempSync('bon');
    db = await bareDb(dir: dir);
    await db.savePrefs(const SettingsCompanion(foodOn: Value(true), shopOn: Value(true), receiptsOn: Value(true)));
    await db.noteTold(AiTold.receipt);
    store = Keystore()..plugIn();
    store.entries['sync_refresh'] = 'r0';
    server = AiServer();
    today = calendarDay(DateTime.now());
  });
  tearDown(() async {
    store.unplug();
    messenger.setMockMethodCallHandler(photoChannel, null);
    await db.close();
    dir.deleteSync(recursive: true);
  });

  List<File> left() {
    final folder = Directory('${dir.path}/$receiptFolder');
    return folder.existsSync() ? folder.listSync().whereType<File>().toList() : const [];
  }

  Map<String, Object?> weeklyScan({String? date}) =>
      jsonDecode(scan(weekly(), date: date ?? today, time: '12:00')) as Map<String, Object?>;

  Future<String> drafted([int shots = 1]) async {
    String? id;
    for (var i = 0; i < shots; i++) {
      id = await db.addShot(id, photo);
    }
    return id!;
  }

  group('Entwurf', () {
    test('Fotos und Schnitte stehen nach dem Neustart noch da', () async {
      final id = await drafted(2);
      final first = (await db.waitingDrafts()).single.shots.first;
      await db.setShot(id, (id: first.id, top: 0.1, bottom: 0.2, bars: const [Bar(from: 0.4, to: 0.5)], fits: true));
      final draft = (await db.waitingDrafts()).single;
      expect(draft.until, daysBefore(today, -14));
      expect((draft.shots.first.top, draft.shots.first.bottom, draft.shots.first.fits), (0.1, 0.2, true));
      expect(draft.shots.first.bars, const [Bar(from: 0.4, to: 0.5)]);
      expect(draft.shots.last.fits, isFalse);
      expect(left(), hasLength(2));
      expect(await db.openDrafts(), isEmpty);
    });

    test('eingetragen: Fotos weg, Rückgängig holt sie zurück', () async {
      final id = await drafted(2);
      await db.answerDraft(id, jsonEncode(weeklyScan()));
      expect((await db.checkPage(id)).shots, hasLength(2));
      final (id: _, :undo) = await db.enterReceipt(id);
      expect(left(), isEmpty);
      await undo();
      expect(left(), hasLength(2));
      expect(await left().first.readAsBytes(), photo);
      expect((await db.checkPage(id)).shots, hasLength(2));
    });

    test('aufgehoben: ganz und nur beim Bon, einzeln oder mit ihm löschbar, Rückgängig holt es zurück', () async {
      final id = await drafted(2);
      await db.answerDraft(id, jsonEncode(weeklyScan()));
      final (id: bill, :undo) = await db.enterReceipt(id, keep: true);
      Future<(int, int)> kept() async =>
          ((await db.receiptPage(bill))!.receipt.photos, (await db.keptShots(bill)).length);
      expect(await kept(), (2, 2));
      expect(left(), isEmpty);
      expect(await db.shotFile((await db.keptShots(bill)).first).readAsBytes(), photo);
      await db.tidyShots(DateTime.now().add(const Duration(days: 400)));
      expect(await kept(), (2, 2));

      final back = await db.dropKept(bill, (await db.keptShots(bill)).first);
      expect(await kept(), (1, 1));
      await back();
      expect(await kept(), (2, 2));

      final restore = await db.deleteReceipt(bill);
      expect(await db.keptShots(bill), isEmpty);
      await restore();
      expect(await kept(), (2, 2));

      await undo();
      expect(await db.keptShots(bill), isEmpty);
      expect(left(), hasLength(2));
      expect((await db.checkPage(id)).shots, hasLength(2));
    });

    test('scheitert das Eintragen, bleibt auch keine Kopie zum Aufheben liegen', () async {
      final id = await drafted();
      await db.answerDraft(id, jsonEncode(weeklyScan()));
      await db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON receipts BEGIN SELECT RAISE(ABORT, 'voll'); END");
      await expectLater(db.enterReceipt(id, keep: true), throwsA(anything));
      expect(Directory('${dir.path}/$receiptFolder/keep').listSync(), isEmpty);
      expect(left(), hasLength(1));
    });

    test('auf einem anderen Gerät gelöscht: das aufgehobene Foto geht beim nächsten Start', () async {
      final id = await drafted();
      await db.answerDraft(id, jsonEncode(weeklyScan()));
      final bill = (await db.enterReceipt(id, keep: true)).id;
      await (db.update(
        db.receipts,
      )..where((r) => r.id.equals(bill))).write(ReceiptsCompanion(deletedAt: Value(DateTime.now())));
      await db.tidyShots(DateTime.now().add(const Duration(minutes: 5)));
      expect(await db.keptShots(bill), isEmpty);
    });

    group('aufgehoben, beim Start', () {
      final now = DateTime(2026, 12, 23, 12);
      late String bill;

      setUp(() async {
        final id = await drafted(2);
        await db.answerDraft(id, jsonEncode(weeklyScan()));
        bill = (await db.enterReceipt(id, keep: true)).id;
      });

      File kept(int n, [String end = '']) => File('${dir.path}/$receiptFolder/keep/$bill-$n.jpg$end');
      void aged(int days) {
        for (final f in Directory('${dir.path}/$receiptFolder/keep').listSync().cast<File>()) {
          f.setLastModifiedSync(now.subtract(Duration(days: days)));
        }
      }

      Future<(int, int)> counted() async {
        final row = await (db.select(db.receipts)..where((r) => r.id.equals(bill))).getSingle();
        return (row.photos, (await db.keptShots(bill)).length);
      }

      Future<void> forget() async {
        await db.delete(db.receiptLines).go();
        await db.delete(db.receipts).go();
      }

      test('ohne Zeile bleiben sie, solange eine beiseitegelegte Datenbank sie kennen kann', () async {
        await forget();
        // Name, Alter der Datenbank in Tagen, Alter der Fotos
        for (final (name, db0, photos, stays) in [
          ('schritt-unlesbar-2026-12-23', 0, 40, true),
          ('schritt-unlesbar-2026-10-01', 83, 90, true),
          ('schritt-vor-einspielen-2026-12-23', 1, 40, true),
          // zuletzt lange nichts eingetragen, aber erst gestern eingespielt
          ('schritt-vor-einspielen-2026-12-22', 35, 40, true),
          // die jüngste Reserve bleibt nach ihrer Frist liegen, das Foto nicht
          ('schritt-vor-einspielen-2026-11-01', 52, 60, false),
          ('schritt-vor-einspielen-2026-12-20', 3, 2, false),
          ('schritt-unlesbar-2026-10-01', 83, 40, false),
          ('schritt-vor-v14', 1, 40, false),
          ('schritt-nicht-eingespielt-2026-12-23', 0, 40, false),
        ]) {
          kept(1).writeAsBytesSync(photo);
          aged(photos);
          final aside = File('${dir.path}/$name.db')
            ..writeAsStringSync('x')
            ..setLastModifiedSync(now.subtract(Duration(days: db0)));
          await db.tidyShots(now);
          expect(kept(1).existsSync(), stays, reason: '$name, Foto $photos Tage alt');
          aside.deleteSync();
        }
      });

      test('Gelöschtes hält auch eine beiseitegelegte Datenbank nicht', () async {
        File('${dir.path}/schritt-unlesbar-2026-12-23.db').writeAsStringSync('x');
        aged(1);
        kept(2).renameSync(kept(2, '.weg').path);
        await db.tidyShots(now);
        expect(await counted(), (1, 1));
        expect(kept(2, '.weg').existsSync(), isFalse);
        await (db.update(db.receipts)).write(ReceiptsCompanion(deletedAt: Value(now)));
        await db.tidyShots(now);
        expect(kept(1).existsSync(), isFalse);
      });

      test('endete die App beim Löschen, geht das Foto, das andere und die Zahl bleiben richtig', () async {
        for (final photos in [2, 1]) {
          kept(1).writeAsBytesSync(photo);
          kept(2).writeAsBytesSync(photo);
          aged(1);
          kept(1).renameSync(kept(1, '.weg').path);
          await db.update(db.receipts).write(ReceiptsCompanion(photos: Value(photos)));
          await db.tidyShots(now);
          expect(await counted(), (1, 1), reason: '$photos');
          expect(kept(1, '.weg').existsSync(), isFalse);
          expect(kept(2).existsSync(), isTrue);
        }
      });

      test('endete die App bei „Rückgängig“, zählt das zurückgeholte Foto wieder', () async {
        aged(1);
        await db.update(db.receipts).write(const ReceiptsCompanion(photos: Value(1)));
        await db.tidyShots(now);
        expect(await counted(), (2, 2));
      });

      test('auf einem neuen Handy bleibt die Zahl, auch ohne Dateien', () async {
        for (final n in [1, 2]) {
          kept(n).deleteSync();
        }
        await db.tidyShots(now);
        expect(await counted(), (2, 0));
      });

      test('lässt sich die Datei nicht löschen, bleibt nichts Ungezähltes liegen', () async {
        final folder = Directory('${dir.path}/$receiptFolder/keep').path;
        Process.runSync('chmod', ['555', folder]);
        addTearDown(() => Process.runSync('chmod', ['755', folder]));
        await db.dropKept(bill, (await db.keptShots(bill)).first).then((_) {}, onError: (_) {});
        final (photos, files) = await counted();
        expect(files, photos);
      });

      test('lässt sich die Zahl nicht speichern, bleibt das Foto', () async {
        await db.customStatement(
          "CREATE TRIGGER voll BEFORE UPDATE ON receipts BEGIN SELECT RAISE(ABORT, 'voll'); END",
        );
        await expectLater(db.dropKept(bill, (await db.keptShots(bill)).first), throwsA(anything));
        await expectLater(db.deleteReceipt(bill), throwsA(anything));
        expect(await counted(), (2, 2));
      });
    });

    test('scheitert das Eintragen, bleiben die Fotos', () async {
      final id = await drafted();
      await db.answerDraft(id, jsonEncode(weeklyScan()));
      await db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON receipts BEGIN SELECT RAISE(ABORT, 'voll'); END");
      await expectLater(db.enterReceipt(id), throwsA(anything));
      expect(left(), hasLength(1));
      expect((await db.checkPage(id)).shots, hasLength(1));
    });

    test('mit dem letzten Foto geht der Entwurf, Rückgängig holt beides', () async {
      final id = await drafted(2);
      final [a, b] = (await db.waitingDrafts()).single.shots;
      await db.dropShot(id, a.id);
      expect((await db.waitingDrafts()).single.shots.single.id, b.id);
      final undo = await db.dropShot(id, b.id);
      expect(await db.waitingDrafts(), isEmpty);
      expect(left(), isEmpty);
      await undo();
      expect((await db.waitingDrafts()).single.shots.single.id, b.id);
      expect(left(), hasLength(1));
    });

    test('Rückgängig nach „Foto löschen“ holt nur dieses Foto, neuere Balken bleiben', () async {
      final id = await drafted(2);
      final [a, b] = (await db.waitingDrafts()).single.shots;
      for (final s in [a, b]) {
        await db.setShot(id, (id: s.id, top: 0, bottom: 0, bars: const [], fits: true));
      }
      final undo = await db.dropShot(id, a.id);
      const bar = Bar(from: 0.4, to: 0.5);
      await db.setShot(id, (id: b.id, top: 0, bottom: 0, bars: const [bar], fits: false));
      await undo();
      final [first, second] = (await db.waitingDrafts()).single.shots;
      expect((first.id, first.fits), (a.id, false));
      expect((second.id, second.fits, second.bars.single), (b.id, false, bar));
      expect(left(), hasLength(2));
    });

    test('ist der Bon gelesen oder schon voll, bleibt ein gelöschtes Foto weg', () async {
      final read = await drafted(2);
      final late = await db.dropShot(read, (await db.waitingDrafts()).single.shots.first.id);
      await db.answerDraft(read, jsonEncode(weeklyScan()));
      await late();
      expect((await db.checkPage(read)).shots, hasLength(1));
      expect(left(), hasLength(1));

      final full = await drafted(3);
      final undo = await db.dropShot(full, (await db.waitingDrafts()).single.shots.first.id);
      await db.addShot(full, photo);
      await undo();
      expect((await db.waitingDrafts()).single.shots, hasLength(maxShots));
      expect(left(), hasLength(1 + maxShots));
    });

    test('nach 14 Tagen: ungelesen ganz weg, gelesen nur das Foto', () async {
      final read = await drafted();
      await db.answerDraft(read, jsonEncode(weeklyScan()));
      await drafted();
      final now = DateTime.now();
      await db.tidyShots(DateTime(now.year, now.month, now.day + 14, 23));
      expect(await db.waitingDrafts(), hasLength(1));
      expect(left(), hasLength(2));
      await db.tidyShots(DateTime(now.year, now.month, now.day + 15, 1));
      expect(await db.waitingDrafts(), isEmpty);
      expect(left(), isEmpty);
      expect((await db.checkPage(read)).shots, isEmpty);
      expect((await db.openDrafts()).single.id, read);
    });

    test('nach dem Einspielen auf einem anderen Handy bleiben keine Entwürfe ohne Bild', () async {
      final read = await drafted();
      await db.answerDraft(read, jsonEncode(weeklyScan()));
      await drafted();
      for (final f in left()) {
        f.deleteSync();
      }
      await db.tidyShots(DateTime.now());
      expect(await db.waitingDrafts(), isEmpty);
      expect((await db.checkPage(read)).shots, isEmpty);
    });

    test('Bilder ohne Entwurf gehen, ein fremder Pfad wird nie angefasst', () async {
      final id = await drafted();
      final stray = File('${dir.path}/$receiptFolder/alt.jpg')..writeAsBytesSync(photo);
      final own = File('${dir.path}/wichtig.jpg')..writeAsBytesSync(photo);
      stray.setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 1)));
      await db.tidyShots(DateTime.now());
      expect(stray.existsSync(), isFalse);
      expect(left(), hasLength(1));

      await (db.update(db.receiptDrafts)..where((d) => d.id.equals(id))).write(
        const ReceiptDraftsCompanion(cuts: Value('[{"id":"../wichtig","top":0,"bottom":0,"bars":[]}]')),
      );
      await db.deleteDraft(id);
      await db.tidyShots(DateTime.now());
      expect(own.existsSync(), isTrue);
    });
  });

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  Future<void> until(WidgetTester tester, bool Function() there, [String? why]) async {
    for (var i = 0; i < 60 && !there(); i++) {
      await settle(tester);
    }
    expect(there(), isTrue, reason: why);
  }

  Future<T> read<T>(WidgetTester tester, Future<T> Function() from) async => (await tester.runAsync(from)) as T;

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settle(tester);
  }

  final start = find.widgetWithText(OutlinedButton, 'Bon einlesen');
  final foto = find.widgetWithText(OutlinedButton, 'Foto');
  final send = find.widgetWithText(FilledButton, 'Senden');
  final stop = find.widgetWithText(OutlinedButton, 'Abbrechen');
  final fits = find.widgetWithText(ChoiceChip, 'Passt');

  Future<void> show(
    WidgetTester tester, {
    bool withServer = true,
    double scale = 1,
    Brightness look = Brightness.light,
    double height = 3000,
  }) async {
    tester.view.physicalSize = Size(360, height);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final account = Account(
      ApiClient(Uri.parse('https://sicherung.example/'), client: () => MockClient(server.call)),
      pauses: const [],
    );
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        debugShowCheckedModeBanner: false,
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: ShoppingScreen(
          db: db,
          ai: withServer ? (account: account, photos: PhotoKit(waker: FakeWaker(), lens: PhotoLens.new)) : null,
        ),
      ),
    );
    await until(tester, () => seen(find.text('Die Liste ist leer.')));
    await settle(tester);
  }

  Future<void> loaded(WidgetTester tester, [int shots = 1]) =>
      until(tester, () => find.text('Oben').evaluate().length == shots, 'Fotos geladen');

  Future<void> shoot(WidgetTester tester, [int shots = 1]) async {
    await tap(tester, foto);
    await until(
      tester,
      () => seen(find.byType(Shutter)) && tester.widget<Shutter>(find.byType(Shutter)).onPressed != null,
    );
    await tester.tap(find.byType(Shutter));
    await loaded(tester, shots);
  }

  Future<void> begin(WidgetTester tester) async {
    await tap(tester, start);
    await until(tester, () => seen(foto));
  }

  // öffnet einen Bon, der schon als Foto daliegt
  Future<void> openWaiting(WidgetTester tester, [int shots = 1]) async {
    await tap(tester, find.textContaining('Bon wartet'));
    await loaded(tester, shots);
  }

  Future<void> sendIt(WidgetTester tester) async {
    final before = server.asked.length;
    await tester.tap(send);
    await until(tester, () => server.asked.length > before, 'gefragt');
    await settle(tester);
  }

  Future<ui.Image> sentImage(WidgetTester tester, [int at = 0]) async {
    final jpeg = base64Decode((server.body['images']! as List)[at] as String);
    return read(tester, () async => (await (await ui.instantiateImageCodec(jpeg)).getNextFrame()).image);
  }

  Future<Color> pixel(WidgetTester tester, ui.Image image, double x, double y) async {
    final raw = (await read(tester, () => image.toByteData()))!;
    final at = ((y * image.height).floor() * image.width + (x * image.width).floor()) * 4;
    return Color.fromARGB(255, raw.getUint8(at), raw.getUint8(at + 1), raw.getUint8(at + 2));
  }

  testWidgets('abgemeldet oder ohne Server steht kein Knopf da, ein wartender Bon schon', (tester) async {
    store.entries.clear();
    await tester.runAsync(drafted);
    await show(tester);
    expect(start, findsNothing);
    expect(find.text('Bon wartet, bis ${nearDay(daysBefore(today, -14), today)}'), findsOneWidget);
    await show(tester, withServer: false);
    expect(start, findsNothing);
    expect(find.textContaining('Bon wartet'), findsNothing);
  });

  testWidgets('vom Foto bis zum Eintragen, vor dem ersten Mal der Hinweis', (tester) async {
    await tester.runAsync(() => db.delete(db.hintsDismissed).go());
    server.says(weeklyScan());
    await show(tester);
    await begin(tester);
    await tap(tester, foto);
    expect(find.text('Was verschickt wird'), findsOneWidget);
    expect(find.byType(Shutter), findsNothing);
    await tap(tester, find.text('Weiter'));
    await until(
      tester,
      () => seen(find.byType(Shutter)) && tester.widget<Shutter>(find.byType(Shutter)).onPressed != null,
    );
    await tester.tap(find.byType(Shutter));
    await loaded(tester);
    expect(find.text('Medikamente und Kartendaten schwärzen. Was du hier siehst, geht an Claude.'), findsOneWidget);
    expect(server.asked, isEmpty);
    expect(tester.widget<FilledButton>(send).onPressed, isNull);

    await tap(tester, fits);
    await sendIt(tester);
    await until(tester, () => seen(find.byType(CheckScreen)));
    expect(find.text('Foto ansehen'), findsOneWidget);
    expect(find.text('0 von 3 erkannt.'), findsOneWidget);
    await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
    await until(tester, () => seen(find.byType(ShoppingScreen)) && !seen(find.byType(CheckScreen)));
    expect((await read(tester, db.liveReceipts)).single.shop, 'REWE');
    expect(left(), isEmpty);

    // beim zweiten Mal ohne Hinweis
    await begin(tester);
    await shoot(tester);
  });

  testWidgets('verschickt wird nur, was zu sehen ist: geschwärzt, geschnitten, ohne Metadaten', (tester) async {
    server.says(weeklyScan());
    await tester.runAsync(drafted);
    await show(tester);
    await openWaiting(tester);
    final frame = tester.getRect(find.byType(Image).last);
    Offset at(double x, double y) => frame.topLeft + Offset(frame.width * x, frame.height * y);

    final swipe = await tester.startGesture(at(0.2, 0.5));
    await swipe.moveBy(const Offset(30, 0));
    await swipe.moveBy(const Offset(60, 0));
    await swipe.up();
    await settle(tester);
    expect(find.text('Balken 1'), findsOneWidget);
    await tester.drag(find.text('Unten'), Offset(0, -frame.height * 0.25));
    await settle(tester);
    final shot = (await read(tester, db.waitingDrafts)).single.shots.single;
    expect(shot.bottom, inInclusiveRange(0.15, 0.3));
    expect(shot.bars.single.from, closeTo(0.48, 0.01));

    await tap(tester, fits);
    await sendIt(tester);
    final sent = latin1.decode(base64Decode((server.body['images']! as List).single as String));
    for (final trace in ['Exif', 'GPS', place, taken]) {
      expect(sent.contains(trace), isFalse, reason: trace);
    }
    expect(server.body.keys, ['images']);
    final image = await sentImage(tester);
    // hochkant 480 × 640, unten fehlt etwas
    expect(image.width, 480);
    expect(image.height, closeTo(640 * (1 - shot.bottom), 2));
    final under = await pixel(tester, image, 0.9, 0.5 / (1 - shot.bottom));
    expect(under.computeLuminance(), lessThan(0.01));
  });

  testWidgets('jede Änderung nimmt „Passt“ zurück; ohne Wischen gehen die Knöpfe', (tester) async {
    await tester.runAsync(drafted);
    await show(tester);
    await openWaiting(tester);
    await tap(tester, fits);
    expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
    await tap(tester, find.text('Balken'));
    expect(tester.widget<FilledButton>(send).onPressed, isNull);
    Future<Bar> bar() async => (await read(tester, db.waitingDrafts)).single.shots.single.bars.single;
    final was = await bar();
    await tap(tester, find.text('Tiefer'));
    await tap(tester, find.text('Dicker'));
    final now = await bar();
    expect(now.from - was.from, closeTo(0.005, 1e-6));
    expect(now.to - was.to, closeTo(0.015, 1e-6));

    await tap(tester, find.text('Balken weg'));
    expect((await read(tester, db.waitingDrafts)).single.shots.single.bars, isEmpty);
    await tap(tester, find.text('Rückgängig'));
    expect(await bar(), now);

    await tap(tester, find.text('Oben'));
    await tap(tester, find.text('Mehr weg'));
    expect((await read(tester, db.waitingDrafts)).single.shots.single.top, closeTo(0.02, 1e-6));
  });

  // zwei Fotos, beide „Passt“, das erste gerade gelöscht
  Future<void> firstDropped(WidgetTester tester) async {
    await tester.runAsync(() => drafted(2));
    await show(tester, height: 5000);
    await openWaiting(tester, 2);
    await tap(tester, fits.first);
    await tap(tester, fits.last);
    await tap(tester, find.text('Foto löschen').first);
    await until(tester, () => find.byType(ShotEditor).evaluate().length == 1);
  }

  testWidgets('Foto löschen, schwärzen, Rückgängig: der Balken bleibt, „Senden“ wartet auf beide', (tester) async {
    await firstDropped(tester);
    await tap(tester, find.text('Balken'));
    await tap(tester, find.text('Rückgängig'));
    await loaded(tester, 2);
    final [first, second] = (await read(tester, db.waitingDrafts)).single.shots;
    expect(first.bars, isEmpty);
    expect(first.fits, isFalse);
    expect((second.bars.length, second.fits), (1, false));
    expect(tester.widget<FilledButton>(send).onPressed, isNull);
  });

  testWidgets('beim Senden gibt es kein „Rückgängig“ mehr für ein gelöschtes Foto', (tester) async {
    final held = Completer<http.Response>();
    server.answer = () => held.future;
    await firstDropped(tester);
    expect(find.text('Rückgängig'), findsOneWidget);
    await sendIt(tester);
    expect(find.text('Rückgängig'), findsNothing);
    held.complete(AiServer.reply(weeklyScan()));
    await until(tester, () => seen(find.byType(CheckScreen)));
    expect(server.body['images'], hasLength(1));
    expect(find.text('Foto ansehen'), findsOneWidget);
  });

  testWidgets('bei offener Kamera gibt es kein „Rückgängig“, sonst wäre ein Foto zu viel da', (tester) async {
    await firstDropped(tester);
    expect(find.text('Rückgängig'), findsOneWidget);
    await tap(tester, foto);
    await until(tester, () => seen(find.byType(Shutter)));
    expect(find.text('Rückgängig'), findsNothing);
  });

  testWidgets('solange ein neues Foto kommt, geht der Bon nicht ohne es hinaus', (tester) async {
    final picked = Completer<String?>();
    messenger.setMockMethodCallHandler(photoChannel, (_) => picked.future);
    await tester.runAsync(drafted);
    await show(tester);
    await openWaiting(tester);
    await tap(tester, fits);
    expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
    await tap(tester, find.text('Aus der Galerie'));
    expect(tester.widget<FilledButton>(send).onPressed, isNull);
    picked.complete(null);
    await until(tester, () => tester.widget<FilledButton>(send).onPressed != null);
  });

  testWidgets('„Groß ansehen“ zeigt, was hinausgeht: mit Balken und Schnitt', (tester) async {
    await tester.runAsync(() async {
      final id = await drafted();
      final s = (await db.waitingDrafts()).single.shots.single;
      await db.setShot(id, (id: s.id, top: 0.25, bottom: 0.25, bars: const [Bar(from: 0.45, to: 0.55)], fits: true));
    });
    await show(tester);
    await openWaiting(tester);
    await tap(tester, find.text('Groß ansehen'));
    final big = find.descendant(of: find.byType(InteractiveViewer), matching: find.byType(Image));
    await until(tester, () => seen(big));
    final jpeg = (tester.widget<Image>(big).image as MemoryImage).bytes;
    final image = await read(tester, () async => (await (await ui.instantiateImageCodec(jpeg)).getNextFrame()).image);
    expect((image.width, image.height), (480, 320));
    expect((await pixel(tester, image, 0.9, 0.5)).computeLuminance(), lessThan(0.01));
    await tap(tester, find.byType(BackButton));
    // Ansehen ändert nichts
    expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
  });

  for (final barred in [true, false]) {
    testWidgets('Summe geht nicht auf, ${barred ? 'geschwärzt' : 'nichts geschwärzt'}', (tester) async {
      server.says({...weeklyScan(), 'total_cents': 9999});
      await tester.runAsync(() async {
        final id = await drafted();
        final s = (await db.waitingDrafts()).single.shots.single;
        final bars = [if (barred) const Bar(from: 0.45, to: 0.55)];
        await db.setShot(id, (id: s.id, top: 0, bottom: 0, bars: bars, fits: true));
      });
      await show(tester);
      await openWaiting(tester);
      await sendIt(tester);
      await until(tester, () => seen(find.byType(CheckScreen)));
      expect(find.textContaining('zur Summe.'), findsOneWidget);
      expect(
        find.textContaining('Du hast etwas geschwärzt, das kann der Grund sein.'),
        barred ? findsOneWidget : findsNothing,
      );
    });
  }

  testWidgets('Foto aufheben: aus, bis Mika es antippt; danach beim Bon ansehen und löschen', (tester) async {
    server.says(weeklyScan());
    await tester.runAsync(drafted);
    await show(tester);
    await openWaiting(tester);
    await tap(tester, fits);
    await sendIt(tester);
    await until(tester, () => seen(find.byType(CheckScreen)));
    final keep = find.widgetWithText(SwitchListTile, 'Foto aufheben');
    expect(tester.widget<SwitchListTile>(keep).value, isFalse);
    expect(find.text('Zum Beispiel für die Garantie. Ungeschwärzt und nur auf diesem Handy.'), findsOneWidget);
    await tap(tester, keep);
    await tap(tester, find.widgetWithText(FilledButton, 'Eintragen'));
    await until(tester, () => !seen(find.byType(CheckScreen)));

    await settle(tester);
    List<FileSystemEntity> kept() => Directory('${dir.path}/$receiptFolder/keep').listSync();
    expect(kept(), hasLength(1));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: ReceiptsScreen(db: db),
      ),
    );
    await until(tester, () => seen(find.textContaining('mit Foto')));
    await tap(tester, find.textContaining('mit Foto'));
    await until(tester, () => seen(find.text('Foto ansehen')));
    expect(find.text('Ungeschwärzt und nur auf diesem Handy.'), findsOneWidget);
    await tap(tester, find.text('Foto löschen'));
    await until(tester, () => !seen(find.text('Foto ansehen')));
    expect(kept(), isEmpty);
    await tap(tester, find.text('Rückgängig'));
    await until(tester, () => seen(find.text('Foto ansehen')));
    expect(kept(), hasLength(1));
  });

  testWidgets('nach „Fertig“ im Laden steht „Bon einlesen“ gleich oben', (tester) async {
    await show(tester);
    await tester.runAsync(
      () => db.putOnList([(name: 'Milch', amount: null, unit: null, kind: GroceryKind.food, line: null)]),
    );
    await until(tester, () => seen(find.text('Im Laden')));
    await tap(tester, find.text('Im Laden'));
    await until(tester, () => seen(find.text('Liste öffnen')));
    await tap(tester, find.widgetWithText(ChoiceChip, 'Rewe'));
    await tap(tester, find.text('Liste öffnen'));
    await until(tester, () => seen(find.text('Noch 1 Sache')));
    // die Datenbank kennt nur ganze Sekunden
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1100)));
    await tap(tester, find.text('Milch').last);
    await until(tester, () => !seen(find.text('Noch 1 Sache')));
    await tap(tester, find.text('Fertig'));
    await until(tester, () => seen(find.text('Eingekauft: 1 Sache.')));
    expect(find.byType(SnackBar), findsNothing);
    expect(start, findsOneWidget);
    await takePicture(tester, 'fertig-bon');
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await takePicture(tester, 'fertig-bon-gross');
    await begin(tester);
    await tester.pageBack();
    await until(tester, () => !seen(find.text('Eingekauft: 1 Sache.')) && seen(start));
  });

  testWidgets('„Kassenbons fotografieren“ aus: kein „Bon einlesen“, ein wartender geht nur zu verwerfen', (
    tester,
  ) async {
    await tester.runAsync(drafted);
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(receiptsOn: Value(false))));
    await show(tester);
    expect(start, findsNothing);
    await tap(tester, find.textContaining('Bon wartet'));
    await until(tester, () => seen(find.text('Foto ansehen')));
    expect(send, findsNothing);
    expect(foto, findsNothing);
    await tap(tester, find.text('Bon verwerfen'));
    await until(tester, () => !seen(find.byType(SendScreen)));
    expect(left(), isEmpty);
    await tap(tester, find.text('Rückgängig'));
    await until(tester, () => left().length == 1);
    await tap(tester, find.textContaining('Bon wartet'));
    await until(tester, () => seen(find.text('Foto ansehen')));
    await tap(tester, find.text('Kassenbons fotografieren'));
    await until(tester, () => seen(send));
    expect(foto, findsOneWidget);
    expect(server.asked, isEmpty);
  });

  testWidgets('fehlt die Datei, gibt es kein „Passt“, nur löschen', (tester) async {
    await tester.runAsync(drafted);
    for (final f in left()) {
      f.writeAsBytesSync([1, 2, 3]);
    }
    await show(tester);
    await tap(tester, find.textContaining('Bon wartet'));
    await until(tester, () => seen(find.textContaining('lässt sich nicht anzeigen')));
    expect(fits, findsNothing);
    expect(tester.widget<FilledButton>(send).onPressed, isNull);
    await tap(tester, find.text('Foto löschen'));
    await until(tester, () => !seen(find.byType(ShotEditor)));
  });

  testWidgets('TalkBack: Griffe lassen sich verstellen, jeder Knopf nennt sein Foto', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.runAsync(() => drafted(2));
    await show(tester, height: 5000);
    await openWaiting(tester, 2);
    final handle = find.semantics.byLabel('Oben abschneiden, Foto 2');
    expect(handle.evaluate().single.value, '0 Prozent');
    tester.semantics.increase(handle);
    await settle(tester);
    expect((await read(tester, db.waitingDrafts)).single.shots.last.top, closeTo(0.02, 1e-6));
    expect(find.bySemanticsLabel('Foto 1 passt'), findsOneWidget);
    expect(find.bySemanticsLabel('Foto 2 löschen'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('aus der Galerie in voller Größe, danach liegt es nur beim Bon', (tester) async {
    Map<Object?, Object?>? asked;
    messenger.setMockMethodCallHandler(photoChannel, (call) async {
      asked = call.arguments as Map<Object?, Object?>;
      File(asked!['path']! as String)
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(photo);
      return '';
    });
    await show(tester);
    await begin(tester);
    await tap(tester, find.widgetWithText(OutlinedButton, 'Aus der Galerie'));
    await loaded(tester);
    expect(asked!['side'], 4000);
    expect(left(), hasLength(1));
    expect(File(asked!['path']! as String).existsSync(), isFalse);
  });

  testWidgets('kein Netz: der Bon wartet und geht später raus, von selbst nie', (tester) async {
    server.answer = () => throw const SocketException('weg');
    await tester.runAsync(drafted);
    await show(tester);
    await openWaiting(tester);
    await tap(tester, fits);
    await sendIt(tester);
    final last = nearDay(daysBefore(today, -14), today);
    expect(
      find.text('Gerade kein Netz, oder dein Server ist nicht zu erreichen. Der Bon bleibt hier liegen, bis $last.'),
      findsOneWidget,
    );
    await tap(tester, find.byType(BackButton));
    expect(find.text('Bon wartet, bis $last'), findsOneWidget);
    expect(server.asked, hasLength(1));

    server.says(weeklyScan());
    await openWaiting(tester);
    // „Passt“ gilt noch
    await sendIt(tester);
    await until(tester, () => seen(find.byType(CheckScreen)));
    expect(server.asked, hasLength(2));
  });

  for (final (name, answer, status, text) in [
    (
      'nichts erkannt',
      {'readable': false, 'dropped': 0, 'lines': <Object>[]},
      200,
      'Den Bon konnte ich nicht lesen. Glatt streichen und mehr Licht hilft. Lösch das Foto und mach ein neues.',
    ),
    ('zu lang', {'error': 'receipt_too_long'}, 422, 'Der Bon ist zu lang. Mach zwei daraus.'),
  ]) {
    testWidgets('$name: der Satz steht oben, der Bon bleibt', (tester) async {
      server.says(answer, status);
      await tester.runAsync(drafted);
      await show(tester);
      await openWaiting(tester);
      await tap(tester, fits);
      await sendIt(tester);
      expect(find.text(text), findsOneWidget);
      expect(await read(tester, db.waitingDrafts), hasLength(1));
      expect(await read(tester, db.openDrafts), isEmpty);
    });
  }

  group('beim Warten', () {
    late Completer<http.Response> held;
    setUp(() {
      held = Completer();
      server.answer = () => held.future;
    });

    testWidgets('Doppeltipp fragt einmal, Abbrechen lässt den Bon liegen, eine späte Antwort zählt nicht', (
      tester,
    ) async {
      await tester.runAsync(drafted);
      await show(tester);
      await openWaiting(tester);
      await tap(tester, fits);
      await tester.tap(send);
      await tester.tap(send, warnIfMissed: false);
      await until(tester, () => server.asked.isNotEmpty);
      await settle(tester);
      expect(server.asked, hasLength(1));
      expect(find.text(waiting), findsOneWidget);
      await tap(tester, stop);
      expect(find.text(waiting), findsNothing);
      held.complete(AiServer.reply(weeklyScan()));
      await settle(tester);
      expect(find.byType(SendScreen), findsOneWidget);
      expect(await read(tester, db.waitingDrafts), hasLength(1));
      expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
    });

    testWidgets('Scrollen bricht nicht ab und fragt nicht noch einmal', (tester) async {
      await tester.runAsync(() => drafted(3));
      await tester.runAsync(() async {
        final draft = (await db.waitingDrafts()).single;
        for (final s in draft.shots) {
          await db.setShot(draft.id, (id: s.id, top: 0, bottom: 0, bars: const [], fits: true));
        }
      });
      await show(tester, height: 640);
      await tap(tester, find.textContaining('Bon wartet'));
      await until(tester, () => seen(find.byType(ShotEditor)));
      await sendIt(tester);
      for (final by in [-3000.0, 3000.0, -3000.0, 3000.0]) {
        await tester.drag(find.byType(ListView).last, Offset(0, by));
        await settle(tester);
      }
      expect(server.asked, hasLength(1));
      expect(find.text(waiting), findsOneWidget);
      held.complete(AiServer.reply(weeklyScan()));
      await until(tester, () => seen(find.byType(CheckScreen)));
      expect(server.asked, hasLength(1));
    });

    testWidgets('solange lässt sich am Bild nichts ändern', (tester) async {
      await tester.runAsync(drafted);
      await show(tester);
      await openWaiting(tester);
      await tap(tester, fits);
      await sendIt(tester);
      await tester.drag(find.text('Unten'), const Offset(0, -80), warnIfMissed: false);
      await tester.tap(find.text('Foto löschen'), warnIfMissed: false);
      await settle(tester);
      final shot = (await read(tester, db.waitingDrafts)).single.shots.single;
      expect((shot.bottom, shot.fits), (0, true));
      await tap(tester, stop);
      held.complete(AiServer.reply(weeklyScan()));
      await settle(tester);
    });
  });

  testWidgets('schon eingetragen: gesagt und verworfen, auch das Foto', (tester) async {
    server.says(weeklyScan());
    await tester.runAsync(() async {
      await db.enterReceipt(await db.addDraft(jsonEncode(weeklyScan())));
      await drafted();
    });
    await show(tester);
    await openWaiting(tester);
    await tap(tester, fits);
    await sendIt(tester);
    await until(tester, () => seen(find.textContaining('hast du schon eingetragen.')));
    await tap(tester, find.widgetWithText(FilledButton, 'Verwerfen'));
    await until(tester, () => !seen(find.byType(CheckScreen)));
    expect(await read(tester, db.liveReceipts), hasLength(1));
    expect(left(), isEmpty);
  });

  testWidgets('gelesen, aber nicht gespeichert: der zweite Versuch fragt nicht noch einmal', (tester) async {
    server.says(weeklyScan());
    await tester.runAsync(drafted);
    await show(tester);
    await openWaiting(tester);
    await tap(tester, fits);
    await tester.runAsync(
      () => db.customStatement(
        "CREATE TRIGGER voll BEFORE UPDATE ON receipt_drafts BEGIN SELECT RAISE(ABORT, 'voll'); END",
      ),
    );
    await sendIt(tester);
    await until(tester, () => seen(find.text(notSaved)));
    await tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));
    await tester.tap(send);
    await until(tester, () => seen(find.byType(CheckScreen)));
    expect(server.asked, hasLength(1));
  });

  testWidgets('Foto löschen und Bon verwerfen gehen zurückzunehmen', (tester) async {
    await tester.runAsync(drafted);
    await show(tester);
    await openWaiting(tester);
    await tap(tester, find.text('Foto löschen'));
    await until(tester, () => !seen(find.byType(ShotEditor)));
    expect(left(), isEmpty);
    await tap(tester, find.text('Rückgängig'));
    await loaded(tester);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    await tap(tester, find.text('Bon verwerfen'));
    await until(tester, () => !seen(find.byType(SendScreen)));
    expect(left(), isEmpty);
    await tap(tester, find.text('Rückgängig'));
    await until(tester, () => left().length == 1);
    expect(await read(tester, db.waitingDrafts), hasLength(1));
  });

  for (final (name, look, scale) in [
    ('hell', Brightness.light, 1.0),
    ('dunkel', Brightness.dark, 1.0),
    ('200', Brightness.light, 2.0),
  ]) {
    testWidgets('Bilder und Platz, $name', (tester) async {
      server.says({'readable': false, 'dropped': 0, 'lines': <Object>[]});
      await show(tester, look: look, scale: scale, height: 740);
      await takePicture(tester, 'bon-$name-liste');
      await begin(tester);
      await takePicture(tester, 'bon-$name-start');
      await tap(tester, foto);
      await until(
        tester,
        () => seen(find.byType(Shutter)) && tester.widget<Shutter>(find.byType(Shutter)).onPressed != null,
      );
      await tester.tap(find.byType(Shutter));
      await until(tester, () => seen(send));
      await takePicture(tester, 'bon-$name-foto');
      for (var i = 0; i < 12 && !seen(find.text('Oben')); i++) {
        await tester.drag(find.byType(ListView).last, const Offset(0, -150));
        await settle(tester);
      }
      await tester.ensureVisible(find.text('Oben'));
      await tester.pumpAndSettle();
      await tester.dragFrom(Offset(40, tester.getBottomLeft(find.text('Oben')).dy + 40), const Offset(120, 0));
      await settle(tester);
      await tester.ensureVisible(find.text('Balken'));
      await tester.pumpAndSettle();
      await takePicture(tester, 'bon-$name-balken');
      await tap(tester, fits);
      await takePicture(tester, 'bon-$name-passt');
      await sendIt(tester);
      await takePicture(tester, 'bon-$name-unlesbar');
      for (var i = 0; i < 12 && !seen(find.text('Groß ansehen')); i++) {
        await tester.drag(find.byType(ListView).last, const Offset(0, -150));
        await settle(tester);
      }
      await tap(tester, find.text('Groß ansehen'));
      final big = find.descendant(of: find.byType(InteractiveViewer), matching: find.byType(RawImage));
      await until(tester, () => seen(big) && tester.widget<RawImage>(big).image != null);
      await takePicture(tester, 'bon-$name-gross');
      await tap(tester, find.byType(BackButton));
      server.says({...weeklyScan(), 'total_cents': 9999});
      await sendIt(tester);
      await until(tester, () => seen(find.textContaining('Du hast etwas geschwärzt')));
      await takePicture(tester, 'bon-$name-summe');
      Future<void> down(Finder f) async {
        for (var i = 0; i < 20 && !seen(f); i++) {
          await tester.drag(find.byType(ListView).last, const Offset(0, -150));
          await settle(tester);
        }
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
      }

      await down(find.text('Foto aufheben'));
      await takePicture(tester, 'bon-$name-aufheben');
      await tester.tap(find.text('Foto aufheben'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Eintragen'));
      await until(tester, () => !seen(find.byType(CheckScreen)));
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildTheme(look),
          builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
          home: ReceiptsScreen(db: db),
        ),
      );
      await until(tester, () => seen(find.textContaining('mit Foto')));
      await tap(tester, find.textContaining('mit Foto'));
      await down(find.text('Foto löschen'));
      await takePicture(tester, 'bon-$name-behalten');

      await tester.runAsync(drafted);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(receiptsOn: Value(false))));
      await show(tester, look: look, scale: scale, height: 740);
      await tap(tester, find.textContaining('Bon wartet'));
      await until(tester, () => seen(find.text('Foto ansehen')));
      await takePicture(tester, 'bon-$name-aus');
      expect(tester.takeException(), isNull);
    });
  }
}
