import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/photo_files.dart';
import 'package:schritt/data/wardrobe.dart';
import 'package:schritt/features/wardrobe/cut_outs.dart';
import 'package:schritt/features/wardrobe/wardrobe.dart';

import 'fakes.dart';

// nur der Kopf, mehr liest das Verzeichnis nicht
Uint8List png(int width, int height) =>
    (ByteData(24)
          ..setUint32(0, 0x89504E47)
          ..setUint32(16, width)
          ..setUint32(20, height))
        .buffer
        .asUint8List();

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('schritt/cutout');
  late AppDb db;
  late Directory dir;
  late List<String> asked;
  late FutureOr<String?> Function(String big) answer;
  late CutOuts cuts;

  // wie CutOut.kt: erst die kleine Datei, dann die große
  String done(String big) {
    File(big.replaceFirst('.png', '-s.png')).writeAsBytesSync(png(200, 320));
    File(big).writeAsBytesSync(png(480, 768));
    return 'done';
  }

  var shown = 0;

  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('schritt_ausschnitt_');
    db = await bareDb(dir: dir);
    asked = [];
    shown = 0;
    answer = done;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final [jpeg as String, big as String] = call.arguments as List;
      expect((call.method, big), ('cut', jpeg.replaceFirst('.jpg', '-lay.png')));
      asked.add(jpeg.substring(dir.path.length + 1));
      return answer(big);
    });
    cuts = CutOuts(db)..addListener(() => shown++);
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    await db.close();
    dir.deleteSync(recursive: true);
  });

  List<String> pngs() => [
    for (final f in Directory('${dir.path}/$clothPhotos').listSync())
      if (f.path.endsWith('.png')) f.path.substring(dir.path.length + 1),
  ];

  Future<(String, String)> add(String name) async {
    final photo = await PhotoFiles(dir).save(clothPhotos, Uint8List.fromList([255, 216]));
    final id = await db.addCloth(clothFrom(clothIdea(name)!, today: '2026-12-24').copyWith(photo: Value(photo)));
    return (id, photo);
  }

  test('eins nach dem anderen, was schon einen Ausschnitt hat, kommt nicht noch mal', () async {
    final (_, jeans) = await add('Jeans');
    final (_, shirt) = await add('Hemd');
    await cuts.offer([jeans, shirt, 'photos/clothes/weg.jpg']);
    expect(asked, [jeans, shirt]);
    final cut = cuts.of(jeans)!;
    expect((cut.size, cut.big.path), (const Size(480, 768), '${dir.path}/${layPath(jeans)}'));
    expect(cut.small.path, '${dir.path}/${smallLayPath(jeans)}');
    await CutOuts(db).offer([jeans, shirt]);
    expect(asked, hasLength(2));
  });

  test('nichts erkannt: die leere Datei zählt nicht als Bild und verhindert die nächste Frage', () async {
    final (_, jeans) = await add('Jeans');
    answer = (big) {
      File(big).writeAsBytesSync([]);
      return 'nothing';
    };
    await cuts.offer([jeans]);
    await CutOuts(db).offer([jeans]);
    expect((asked.length, cuts.of(jeans)), (1, null));
    expect((cuts.whole(jeans), cuts.line(jeans)), (true, wholeText));
  });

  test('fehlt das Modell, wird erst beim nächsten Öffnen wieder gefragt', () async {
    final (_, jeans) = await add('Jeans');
    final (_, shirt) = await add('Hemd');
    answer = (_) => 'later';
    await cuts.offer([jeans, shirt]);
    await cuts.offer([jeans, shirt]);
    expect(asked, [jeans]);
    await CutOuts(db).offer([jeans]);
    expect(asked, [jeans, jeans]);
  });

  test('ein Fehler hält das nächste Foto nicht auf', () async {
    final (_, jeans) = await add('Jeans');
    final (_, shirt) = await add('Hemd');
    answer = (_) => throw PlatformException(code: 'notCut');
    await cuts.offer([jeans, shirt]);
    await cuts.offer([jeans, shirt]);
    expect(asked, [jeans, shirt]);
    expect((cuts.of(jeans), cuts.running, cuts.line(jeans)), (null, false, 'Noch nicht freigestellt.'));
  });

  test('inzwischen ein neues Foto: der alte Ausschnitt ist gleich wieder weg', () async {
    final (id, old) = await add('Jeans');
    final fresh = await PhotoFiles(dir).save(clothPhotos, Uint8List.fromList([255, 216]));
    answer = (big) async {
      await db.changeCloth(id, ClothesCompanion(photo: Value(fresh)));
      return done(big);
    };
    await cuts.offer([old]);
    expect(pngs(), isEmpty);
    expect(cuts.of(old), isNull);
  });

  test('weggegeben mit Rückgängig: der Ausschnitt bleibt', () async {
    final (id, jeans) = await add('Jeans');
    await db.dropCloth(id);
    await cuts.offer([jeans]);
    expect(cuts.of(jeans), isNotNull);
  });

  test('ist die Seite zu, kommt kein Foto mehr dran', () async {
    final (_, jeans) = await add('Jeans');
    final (_, shirt) = await add('Hemd');
    answer = (big) {
      shown = 0;
      cuts.dispose();
      return done(big);
    };
    await cuts.offer([jeans, shirt]);
    expect(asked, [jeans]);
    expect(shown, 0);
  });

  test('ein zweiter Aufruf während des ersten reicht die neuen Fotos nach', () async {
    final (_, jeans) = await add('Jeans');
    final (_, shirt) = await add('Hemd');
    final held = Completer<void>();
    answer = (big) async {
      await held.future;
      return done(big);
    };
    final first = cuts.offer([jeans]);
    await cuts.offer([jeans, shirt]);
    held.complete();
    await first;
    expect(asked, [jeans, shirt]);
  });

  test('running gilt nur, solange wirklich eins freigestellt wird', () async {
    final (_, jeans) = await add('Jeans');
    final (_, shirt) = await add('Hemd');
    final seen = <bool>[];
    cuts.addListener(() => seen.add(cuts.running));
    answer = (big) {
      expect((cuts.running, cuts.line(shirt)), (true, 'Das Foto wird noch freigestellt.'));
      return done(big);
    };
    await cuts.offer([jeans, shirt]);
    // gelesen, angefangen, zwei Ausschnitte, fertig
    expect(seen, [false, true, true, true, false]);
    seen.clear();
    await cuts.offer([jeans, shirt]);
    expect(seen, isEmpty);
  });

  test('was zu sehen ist, kommt zuerst dran', () async {
    final photos = [
      for (final name in ['Jeans', 'Hemd', 'Rock']) (await add(name)).$2,
    ];
    cuts.of(photos.last);
    await cuts.offer(photos);
    expect(asked, [photos[2], photos[0], photos[1]]);
  });

  test('abgebrochen nach der kleinen Datei: beide entstehen neu', () async {
    final (_, jeans) = await add('Jeans');
    File('${dir.path}/${smallLayPath(jeans)}').writeAsBytesSync(png(1, 1));
    await cuts.offer([jeans]);
    expect((asked.single, cuts.of(jeans)!.size), (jeans, const Size(480, 768)));
    expect(File('${dir.path}/${smallLayPath(jeans)}').readAsBytesSync(), png(200, 320));
  });

  test('der alte Ausschnitt steht da, bis der neue fertig ist, und geht dann', () async {
    final (_, jeans) = await add('Jeans');
    final old = File('${dir.path}/${cutPath(jeans)}')..writeAsBytesSync(png(30, 40));
    answer = (big) {
      expect((cuts.of(jeans)!.size, cuts.line(jeans)), (const Size(30, 40), null));
      expect(old.existsSync(), isTrue);
      return done(big);
    };
    await cuts.offer([jeans]);
    expect((asked.single, old.existsSync(), cuts.of(jeans)!.size), (jeans, false, const Size(480, 768)));
  });

  test('fehlt das Modell, bleibt der alte Ausschnitt', () async {
    final (_, jeans) = await add('Jeans');
    File('${dir.path}/${cutPath(jeans)}').writeAsBytesSync(png(30, 40));
    answer = (_) => 'later';
    await cuts.offer([jeans]);
    expect((cuts.of(jeans)!.size, cuts.of(jeans)!.big.path), (const Size(30, 40), '${dir.path}/${cutPath(jeans)}'));
  });

  group('im Formular', () {
    Future<String> shot() => PhotoFiles(dir).save(clothPhotos, Uint8List.fromList([255, 216]));

    test('ein Foto ohne Zeile wird freigestellt und behält sein Paar', () async {
      final fresh = await shot();
      await cuts.hold(fresh);
      expect((asked.single, cuts.of(fresh)!.size), (fresh, const Size(480, 768)));
    });

    test('währenddessen verworfen: vom Paar bleibt nichts', () async {
      final fresh = await shot();
      answer = (big) async {
        cuts.release([fresh]);
        await db.dropPhotos([fresh]);
        return done(big);
      };
      await cuts.hold(fresh);
      expect(pngs(), isEmpty);
    });

    test('„Ganzes Foto“ während des Freistellens wartet und gewinnt', () async {
      final (_, jeans) = await add('Jeans');
      final held = Completer<void>();
      answer = (big) async {
        await held.future;
        return done(big);
      };
      final cutting = cuts.offer([jeans]);
      while (asked.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      final whole = cuts.takeWhole(jeans);
      held.complete();
      await Future.wait([cutting, whole]);
      expect(pngs(), [layPath(jeans)]);
      expect((File('${dir.path}/${layPath(jeans)}').lengthSync(), cuts.of(jeans), cuts.whole(jeans)), (0, null, true));
      await cuts.offer([jeans]);
      expect(asked, [jeans]);
    });

    test('„Doch freistellen“ fragt noch mal', () async {
      final (_, jeans) = await add('Jeans');
      await cuts.offer([jeans]);
      await cuts.takeWhole(jeans);
      await cuts.cutAgain(jeans);
      await cuts.offer([jeans]);
      while (cuts.of(jeans) == null) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(asked, [jeans, jeans]);
    });
  });
}
