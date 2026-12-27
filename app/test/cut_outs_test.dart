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

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('schritt/cutout');
  late AppDb db;
  late Directory dir;
  late List<String> asked;
  late FutureOr<String?> Function(String png) answer;
  late CutOuts cuts;
  var shown = 0;

  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('schritt_ausschnitt_');
    db = await bareDb(dir: dir);
    asked = [];
    shown = 0;
    answer = (png) {
      File(png).writeAsBytesSync([1]);
      return 'done';
    };
    messenger.setMockMethodCallHandler(channel, (call) async {
      final [jpeg as String, png as String] = call.arguments as List;
      expect((call.method, png), ('cut', jpeg.replaceFirst('.jpg', '-cut.png')));
      asked.add(jpeg.substring(dir.path.length + 1));
      return answer(png);
    });
    cuts = CutOuts(db)..addListener(() => shown++);
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    await db.close();
    dir.deleteSync(recursive: true);
  });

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
    expect(shown, 2);
    expect(cutFile(dir, jeans)!.path, '${dir.path}/${cutPath(jeans)}');
    await CutOuts(db).offer([jeans, shirt]);
    expect(asked, hasLength(2));
  });

  test('nichts erkannt: die leere Datei zählt nicht als Bild und verhindert die nächste Frage', () async {
    final (_, jeans) = await add('Jeans');
    answer = (png) {
      File(png).writeAsBytesSync([]);
      return 'nothing';
    };
    await cuts.offer([jeans]);
    await CutOuts(db).offer([jeans]);
    expect((asked.length, shown, cutFile(dir, jeans)), (1, 0, null));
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
    expect(shown, 0);
  });

  test('inzwischen ein neues Foto: der alte Ausschnitt ist gleich wieder weg', () async {
    final (id, old) = await add('Jeans');
    final fresh = await PhotoFiles(dir).save(clothPhotos, Uint8List.fromList([255, 216]));
    answer = (png) async {
      await db.changeCloth(id, ClothesCompanion(photo: Value(fresh)));
      File(png).writeAsBytesSync([1]);
      return 'done';
    };
    await cuts.offer([old]);
    expect((File('${dir.path}/${cutPath(old)}').existsSync(), shown), (false, 0));
  });

  test('weggegeben mit Rückgängig: der Ausschnitt bleibt', () async {
    final (id, jeans) = await add('Jeans');
    await db.dropCloth(id);
    await cuts.offer([jeans]);
    expect(cutFile(dir, jeans), isNotNull);
  });

  test('ist die Seite zu, kommt kein Foto mehr dran', () async {
    final (_, jeans) = await add('Jeans');
    final (_, shirt) = await add('Hemd');
    answer = (png) {
      cuts.dispose();
      File(png).writeAsBytesSync([1]);
      return 'done';
    };
    await cuts.offer([jeans, shirt]);
    expect(asked, [jeans]);
    expect(shown, 0);
  });

  test('ein zweiter Aufruf während des ersten reicht die neuen Fotos nach', () async {
    final (_, jeans) = await add('Jeans');
    final (_, shirt) = await add('Hemd');
    final held = Completer<void>();
    answer = (png) async {
      await held.future;
      File(png).writeAsBytesSync([1]);
      return 'done';
    };
    final first = cuts.offer([jeans]);
    await cuts.offer([jeans, shirt]);
    held.complete();
    await first;
    expect(asked, [jeans, shirt]);
  });
}
