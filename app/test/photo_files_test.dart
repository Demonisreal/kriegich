import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/month.dart';
import 'package:schritt/data/photo_files.dart';
import 'package:schritt/data/plants.dart';
import 'package:schritt/data/proofs.dart';
import 'package:schritt/data/restore.dart' show lastEntry;
import 'package:schritt/data/wardrobe.dart';
import 'package:schritt/debug/sample_data.dart';
import 'package:schritt/features/wardrobe/wardrobe.dart';
import 'package:schritt/src/rust/api/photo.dart';
import 'package:schritt/src/rust/api/plants.dart' show PlantAct;
import 'package:schritt/src/rust/api/tasks.dart' show RepeatKind;
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

void main() {
  late Directory dir;
  late PhotoFiles files;
  final start = DateTime(2026, 12, 22, 9);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() {
    dir = Directory.systemTemp.createTempSync('schritt_fotos_');
    files = PhotoFiles(dir);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  final jpeg = Uint8List.fromList([255, 216, 1]);

  void put(String path, {DateTime? at}) {
    final file = File('${dir.path}/$path')
      ..createSync(recursive: true)
      ..writeAsBytesSync(jpeg);
    file.setLastModifiedSync(at ?? start.subtract(const Duration(days: 90)));
  }

  bool there(String path) => File('${dir.path}/$path').existsSync();

  test('speichern legt den Ordner an und gibt den Pfad für die Tabelle zurück', () async {
    final path = await files.save(clothPhotos, jpeg);
    expect(path, matches(RegExp(r'^photos/clothes/[A-Za-z0-9-]+\.jpg$')));
    expect(ownPhoto.hasMatch(path), isTrue);
    expect(File('${dir.path}/$path').readAsBytesSync(), jpeg);
    expect(await files.save(clothPhotos, jpeg), isNot(path));
  });

  test('das Verkleinern nimmt Ort, Zeit und Vorschaubild heraus und dreht mit', () async {
    final raw = File('../crates/vision/tests/img/exif_6.jpg').readAsBytesSync();
    bool holds(Uint8List bytes, String word) => String.fromCharCodes(bytes).contains(word);
    expect(holds(raw, 'Exif'), isTrue);
    final small = await photoShrink(jpeg: raw, maxSide: 64);
    expect(small.take(2), [255, 216]);
    expect(holds(small, 'Exif'), isFalse);
    await expectLater(photoShrink(jpeg: jpeg, maxSide: 64), throwsA(anything));
  });

  test('löschen fasst nur eigene Pfade an, eine fehlende Datei ist kein Fehler', () async {
    put('photos/clothes/a.jpg');
    put('schritt.db');
    put('photos/schritt.jpg');
    await files.drop([
      'photos/clothes/a.jpg',
      'photos/clothes/weg.jpg',
      'schritt.db',
      'photos/clothes/../../schritt.db',
      'photos/clothes/../schritt.jpg',
      '',
    ]);
    expect(there('photos/clothes/a.jpg'), isFalse);
    expect((there('schritt.db'), there('photos/schritt.jpg')), (true, true));
  });

  test('Fotos der Akte lassen sich löschen und gehören in die Sicherung', () async {
    final path = await files.save(healthPhotos, jpeg);
    expect(
      (ownPhoto.hasMatch(path), isHealthPhoto(path), isHealthPhoto('photos/health/../x.jpg')),
      (true, true, false),
    );
    await files.drop([path]);
    expect(there(path), isFalse);
  });

  test('ein Nachweis-Foto lässt sich löschen, gehört aber in keine Sicherung', () async {
    final path = await files.save(proofPhotos, jpeg);
    expect(ownPhoto.hasMatch(path), isFalse);
    await files.drop([path]);
    expect(there(path), isFalse);
  });

  test('der Ausschnitt geht mit seinem Foto und steht in keiner Sicherung', () async {
    const cuts = ['photos/clothes/a-cut.png', 'photos/clothes/a-lay-s.png', 'photos/clothes/a-lay.png'];
    expect(cutPaths('photos/clothes/a.jpg'), cuts.toSet());
    expect(cuts.where(ownPhoto.hasMatch), isEmpty);
    const others = ['photos/clothes/b-cut.png', 'photos/clothes/b-lay.png', 'photos/plants/a-lay.png'];
    for (final path in ['photos/clothes/a.jpg', ...cuts, ...others]) {
      put(path);
    }
    await files.drop(['photos/clothes/a.jpg', 'photos/plants/a.jpg']);
    expect([
      for (final path in ['photos/clothes/a.jpg', ...cuts]) there(path),
    ], everyElement(isFalse));
    expect(others.map(there), everyElement(isTrue));
  });

  test('einen alten Ausschnitt löscht drop allein, Foto und neues Paar bleiben', () async {
    const stay = ['photos/clothes/a.jpg', 'photos/clothes/a-lay-s.png', 'photos/clothes/a-lay.png'];
    for (final path in [...stay, 'photos/clothes/a-cut.png']) {
      put(path);
    }
    await files.drop(['photos/clothes/a-cut.png']);
    expect(stay.map(there), everyElement(isTrue));
    expect(there('photos/clothes/a-cut.png'), isFalse);
  });

  test('liegt noch schritt-vor-v22.db da, bleiben fremde Ausschnitte, die vom weggegebenen Teil gehen', () async {
    final db = await bareDb(dir: dir);
    addTearDown(db.close);
    final jeans = clothFrom(clothIdea('Jeans')!, today: '2026-12-01');
    await db.addCloth(jeans.copyWith(photo: const Value('photos/clothes/hier.jpg')));
    final gone = await db.addCloth(jeans.copyWith(photo: const Value('photos/clothes/fort.jpg')));
    await (db.update(db.clothes)..where((c) => c.id.equals(gone))).write(
      ClothesCompanion(deletedAt: Value(start.subtract(const Duration(days: 31)))),
    );
    put('schritt-vor-v22.db');
    for (final name in ['hier', 'fort', 'fremd']) {
      for (final ending in ['.jpg', '-cut.png', '-lay-s.png', '-lay.png', '-lay.png.part']) {
        put('photos/clothes/$name$ending');
      }
    }
    await sweepPhotos(db, start);
    expect(
      Directory('${dir.path}/photos/clothes').listSync().map((f) => f.uri.pathSegments.last),
      unorderedEquals([
        for (final name in ['hier', 'fremd'])
          for (final ending in ['.jpg', '-cut.png', '-lay-s.png', '-lay.png']) '$name$ending',
      ]),
    );
  });

  test('Ausschnitte: der von einem Foto bleibt, ein verwaister und ein halber gehen', () async {
    final db = await bareDb(dir: dir);
    addTearDown(db.close);
    await db.addCloth(
      clothFrom(clothIdea('Jeans')!, today: '2026-12-01').copyWith(photo: const Value('photos/clothes/jeans.jpg')),
    );
    for (final name in ['jeans.jpg', 'jeans-lay.png', 'weg-lay.png', 'jeans-cut.png.part', 'jeans-lay-s.png.part']) {
      put('photos/clothes/$name');
    }
    put('photos/clothes/neu-lay.png.part', at: start.add(const Duration(minutes: 1)));
    await sweepPhotos(db, start);
    expect(
      Directory('${dir.path}/photos/clothes').listSync().map((f) => f.uri.pathSegments.last),
      unorderedEquals(['jeans.jpg', 'jeans-lay.png', 'neu-lay.png.part']),
    );
  });

  test('Fotos von Sparzielen und Zimmern gehören in die Sicherung, gelöscht gehen sie nach der Frist', () async {
    final db = await bareDb(dir: dir);
    addTearDown(db.close);
    await fillSample(db, today: await db.today(), days: 5);
    await db.customStatement("DELETE FROM makeover_ideas");
    await db.customStatement("UPDATE save_goals SET photo = 'photos/savings/' || position || '.jpg'");
    await db.customStatement(
      "UPDATE makeovers SET photo = 'photos/makeover/vorher.jpg', after_photo = 'photos/makeover/danach.jpg'",
    );
    final gone = start.subtract(const Duration(days: 31)).toUtc().toIso8601String();
    await db.customStatement("UPDATE save_goals SET deleted_at = '$gone' WHERE position = 1");
    const kept = ['photos/savings/0.jpg', 'photos/makeover/vorher.jpg', 'photos/makeover/danach.jpg'];
    for (final path in [...kept, 'photos/savings/1.jpg', 'photos/makeover/fremd.jpg']) {
      expect(ownPhoto.hasMatch(path), isTrue, reason: path);
      put(path);
    }
    await sweepPhotos(db, start);
    expect([for (final path in kept) there(path)], everyElement(isTrue));
    expect((there('photos/savings/1.jpg'), there('photos/makeover/fremd.jpg')), (false, false));
    await db.customStatement("UPDATE makeovers SET deleted_at = '$gone'");
    await sweepPhotos(db, start);
    expect((there(kept[1]), there(kept[2])), (false, false));
  });

  group('Aufräumen', () {
    const path = 'photos/clothes/a.jpg';

    test('gelöschte Zeile: nach 29 Tagen bleibt das Foto, nach 31 geht es', () async {
      for (final (days, stays) in [(29, true), (30, true), (31, false)]) {
        put(path);
        await files.sweep([(path, start.subtract(Duration(days: days)))], start);
        expect(there(path), stays, reason: '$days');
      }
    });

    test('hält eine lebende Zeile dasselbe Foto, bleibt es', () async {
      put(path);
      await files.sweep([(path, start.subtract(const Duration(days: 60))), (path, null)], start);
      await files.sweep([(path, null), (path, start.subtract(const Duration(days: 60)))], start);
      expect(there(path), isTrue);
    });

    test('ohne Zeile geht es nur, wenn keine Datenbank beiseiteliegt', () async {
      for (final kept in [
        'schritt-vor-einspielen-1.db',
        'schritt-vor-v11.db',
        'schritt-unlesbar-1.db',
        'schritt-einspielen.db',
      ]) {
        put(path);
        put(kept);
        await files.sweep(const [], start);
        expect(there(path), isTrue, reason: kept);
        File('${dir.path}/$kept').deleteSync();
      }
      put('schritt.db');
      await files.sweep(const [], start);
      expect(there(path), isFalse);
    });

    test('Fotos der Akte hält eine beiseitegelegte Datenbank nur, wenn sie sie kennen kann', () async {
      const paper = 'photos/health/a.jpg';
      for (final (kept, stays) in [
        ('schritt-vor-v14.db', false),
        ('schritt-vor-v15.db', false),
        ('schritt-nicht-eingespielt-2026-12-01.db', false),
        ('schritt-vor-einspielen-2026-12-01.db', true),
        ('schritt-unlesbar-2020-01-01.db', true),
      ]) {
        put(paper);
        put(path);
        put(kept);
        await files.sweep(const [], start);
        expect((there(paper), there(path)), (stays, true), reason: kept);
        File('${dir.path}/$kept').deleteSync();
      }
    });

    test('nach dem Einspielen bleiben Fotos der alten Akte 30 Tage, jüngere ohne Zeile gehen gleich', () async {
      const paper = 'photos/health/a.jpg';
      final swapped = DateTime(2026, 12, 1, 12);
      for (final (made, now, stays) in [
        (swapped.subtract(const Duration(days: 200)), swapped.add(const Duration(days: 29)), true),
        (swapped, swapped.add(const Duration(days: 29)), true),
        (swapped.add(const Duration(minutes: 1)), swapped.add(const Duration(days: 29)), false),
        (swapped.subtract(const Duration(days: 200)), swapped.add(const Duration(days: 31)), false),
      ]) {
        put(paper, at: made);
        put('schritt-vor-einspielen-2026-12-01.db', at: swapped);
        await files.sweep(const [], now);
        expect(there(paper), stays, reason: '$made $now');
      }
    });

    test('nach 31 Tagen geht es auch mit beiseitegelegter Datenbank', () async {
      put(path);
      put('schritt-vor-einspielen-1.db');
      await files.sweep([(path, start.subtract(const Duration(days: 31)))], start);
      expect(there(path), isFalse);
    });

    test('wartet eine Sicherung auf den Neustart, bleibt alles liegen', () async {
      put(path);
      put('schritt-einspielen.db');
      await files.sweep([(path, start.subtract(const Duration(days: 60)))], start);
      expect(there(path), isTrue);
    });

    test('eben Aufgenommenes ohne Zeile bleibt, auch in der Sekunde des Starts', () async {
      put(path, at: start.add(const Duration(minutes: 1)));
      put('photos/plants/b.jpg', at: start);
      await files.sweep(const [], start);
      expect((there(path), there('photos/plants/b.jpg')), (true, true));
    });

    test('fremde Dateien bleiben liegen', () async {
      const others = ['wake/targets.json', 'wake/thumbs/notiz.txt', 'photos/clothes/notiz.txt', 'photos/alt.jpg'];
      for (final other in others) {
        put(other);
      }
      await files.sweep(const [], start);
      for (final other in others) {
        expect(there(other), isTrue, reason: other);
      }
    });

    test('Monatsfotos: gelöschte nach 30 Tagen, halbe sofort, die anderen bleiben', () async {
      final db = await bareDb(dir: dir);
      addTearDown(db.close);
      final (kept, gone, half) = ('photos/month/a.jpg', 'photos/month/b.jpg', 'photos/month/c.jpg.2');
      for (final path in [kept, gone, half]) {
        put(path);
      }
      await db.addMonthPhoto('2026-12-05', kept);
      await (await db.addMonthPhoto('2026-12-06', gone))();
      Future<Map<String, (String, DateTime)>> captions() async => {
        for (final f in await db.select(db.monthPhotos).get()) f.path: (f.caption, f.updatedAt),
      };
      for (final f in await db.select(db.monthPhotos).get()) {
        await db.captionMonthPhoto(f.id, 'Das Licht war schön');
      }
      final before = await captions();
      await sweepPhotos(db, DateTime.now());
      expect((there(kept), there(gone), there(half)), (true, true, false));
      expect(await captions(), before);
      await sweepPhotos(db, DateTime.now().add(const Duration(days: 31)));
      expect((there(kept), there(gone)), (true, false));
      expect(await captions(), {kept: before[kept], gone: ('', before[gone]!.$2)});
    });

    test('vergessene Orte: nach 30 Tagen sind Name und Koordinaten weg, auch für den Abgleich', () async {
      final db = await bareDb(dir: dir);
      addTearDown(db.close);
      for (final id in ['a', 'b']) {
        await db
            .into(db.tasks)
            .insert(
              TasksCompanion.insert(
                id: id,
                title: 'Sport',
                repeatKind: RepeatKind.daily,
                startDay: '2026-12-01',
                updatedAt: DateTime(2026, 12),
              ),
            );
      }
      final kept = await db.savePlace('a', 'Halle', (lat: 50, lon: 8, accuracyM: 20));
      final gone = await db.savePlace('b', 'Bad', (lat: 51, lon: 9, accuracyM: 20));
      final back = await db.forgetPlace('b');
      Future<Map<String, (String, double, double)>> places() async => {
        for (final p in await db.select(db.places).get()) p.id: (p.name, p.lat, p.lon),
      };
      Future<int> waiting() async => (await db.customSelect('SELECT * FROM outbox').get()).length;
      Future<void> after(int days) => sweepPhotos(db, DateTime.now().add(Duration(days: days)));
      await db.customStatement("UPDATE sync_state SET phase = 'active', epoch = 'e'");

      await after(29);
      expect(((await places())[gone], await waiting()), (('Bad', 51, 9), 0));
      await back();
      expect((await db.place(gone))?.lat, 51);
      await db.forgetPlace('b');
      await db.customStatement('DELETE FROM outbox');
      final entry = await lastEntry(db);
      await after(31);
      expect(await places(), {kept: ('Halle', 50, 8), gone: ('', 0, 0)});
      expect((await waiting(), await lastEntry(db)), (1, entry));
      await db.customStatement('DELETE FROM outbox');
      await after(31);
      expect(await waiting(), 0);
    });

    test('eine nicht löschbare Datei hält die Orte nicht auf, ein Fehler dort nicht die Fotos', () async {
      final db = await bareDb(dir: dir);
      addTearDown(db.close);
      final at = DateTime(2026, 10);
      await db
          .into(db.places)
          .insert(PlacesCompanion.insert(id: 'ort', name: 'Bad', lat: 51, lon: 9, updatedAt: at, deletedAt: Value(at)));
      Future<String> name() async => (await db.select(db.places).getSingle()).name;
      void allow(String mode) => Process.runSync('chmod', [mode, '${dir.path}/photos/clothes']);
      put(path);

      await db.customStatement("CREATE TRIGGER halt BEFORE UPDATE ON places BEGIN SELECT RAISE(ABORT, 'voll'); END");
      await sweepPhotos(db, start);
      expect((there(path), await name()), (false, 'Bad'));

      await db.customStatement('DROP TRIGGER halt');
      put(path);
      allow('555');
      addTearDown(() => allow('755'));
      await expectLater(sweepPhotos(db, start), throwsA(isA<FileSystemException>()));
      expect((there(path), await name()), (true, ''));
    });

    group('Weckerbilder', () {
      String thumb(String name) => 'wake/thumbs/$name.jpg';
      const names = ['zeile', 'geplant', 'offen', 'verwaist'];
      late AppDb db;

      setUp(() async {
        db = await bareDb(dir: dir);
        for (final name in names) {
          put(thumb(name), at: name == 'offen' ? start.add(const Duration(minutes: 1)) : null);
        }
        await db.saveTarget(
          name: 'Kanne',
          refs: [
            for (final id in ['a', 'b', 'c'])
              RefDraft(id: id, thumbPath: thumb('zeile'), embedding: Float32List(3), model: 'm'),
          ],
          threshold: 0.7,
        );
      });
      tearDown(() => db.close());

      List<String> left() => [
        for (final name in names)
          if (there(thumb(name))) name,
      ];
      void plan(String text) => File('${dir.path}/wake/targets.json').writeAsStringSync(text);

      test('nur das verwaiste geht', () async {
        plan(
          jsonEncode({
            'targets': [
              {'id': 'alt', 'until': 1},
              {
                'id': 'k',
                'thumbs': [thumb('geplant')],
              },
            ],
          }),
        );
        await sweepPhotos(db, start);
        expect(left(), ['zeile', 'geplant', 'offen']);
      });

      test('ohne Klingelplan zählen nur die Zeilen', () async {
        await sweepPhotos(db, start);
        expect(left(), ['zeile', 'offen']);
      });

      test('ist der Klingelplan unlesbar, bleiben sie, das übrige Aufräumen läuft', () async {
        put(path);
        for (final broken in ['{"targets": [', '[]', '{"targets": [{"thumbs": 3}]}']) {
          plan(broken);
          await sweepPhotos(db, start);
          expect(left(), names, reason: broken);
        }
        expect(there(path), isFalse);
      });
    });

    group('Nachweise', () {
      const shot = 'photos/proofs/a.jpg';
      late AppDb db;

      setUp(() async {
        db = await bareDb(dir: dir);
        await db
            .into(db.tasks)
            .insert(
              TasksCompanion.insert(
                id: 'a',
                title: 'Lüften',
                repeatKind: RepeatKind.daily,
                startDay: '2026-12-01',
                updatedAt: DateTime(2026, 12),
              ),
            );
        await db.complete('a', '2026-12-22', 'Europe/Berlin', proof: const ProofDraft.photo(shot));
        put(shot);
      });
      tearDown(() => db.close());

      Future<bool> after(int days) async {
        await sweepPhotos(db, DateTime.now().add(Duration(days: days)));
        return there(shot);
      }

      test('lebt der Abschluss, bleibt das Foto für immer', () async {
        expect(await after(400), isTrue);
      });

      test('zurückgenommen oder Aufgabe gelöscht: nach 29 Tagen noch da, nach 31 weg', () async {
        await db.undo('a', '2026-12-22');
        expect((await after(29), await after(31)), (true, false));
        await db.restoreDone('a', '2026-12-22');
        put(shot);
        expect(await after(31), isTrue);
        await db.deleteTask('a');
        expect((await after(29), await after(31)), (true, false));
      });

      test('ohne Zeile bleibt es, solange eine beiseitegelegte Datenbank es kennen kann', () async {
        // Name, Alter der Datenbank in Tagen, Alter des Fotos
        for (final (name, db0, photo, stays) in [
          ('schritt-unlesbar-2026-10-01', 82, 90, true),
          ('schritt-vor-einspielen-2026-12-21', 1, 40, true),
          ('schritt-vor-einspielen-2026-11-01', 51, 60, false),
          ('schritt-vor-einspielen-2026-12-19', 3, 2, false),
          ('schritt-vor-v16', 1, 40, false),
        ]) {
          put(shot, at: start.subtract(Duration(days: photo)));
          put('$name.db', at: start.subtract(Duration(days: db0)));
          await files.sweep(const [], start);
          expect(there(shot), stays, reason: '$name, Foto $photo Tage alt');
          File('${dir.path}/$name.db').deleteSync();
        }
        put(shot);
        put('schritt-einspielen.db');
        await files.sweep(const [], start);
        expect(there(shot), isTrue);
      });
    });

    test('ohne Fotoordner passiert nichts', () => files.sweep(const [], start));

    test('die Zeilen kommen aus allen Spalten, mit der Pflanze gehen ihre alten Fotos', () async {
      final db = await bareDb(dir: dir);
      addTearDown(db.close);
      final cloth = await db.addCloth(
        clothFrom(clothIdea('Jeans')!, today: '2026-12-01').copyWith(
          photo: const Value('photos/clothes/jeans.jpg'),
          labelPhoto: const Value('photos/clothes/etikett.jpg'),
        ),
      );
      final plant = await db.addPlant(
        const PlantsCompanion(
          name: Value('Monstera'),
          addedDay: Value('2026-12-01'),
          photo: Value('photos/plants/alt.jpg'),
        ),
      );
      await db.changePlant(plant, const PlantsCompanion(photo: Value('photos/plants/neu.jpg')), '2026-12-10');
      expect((await db.photoRows()).toSet(), {
        ('photos/clothes/jeans.jpg', null),
        ('photos/clothes/jeans-cut.png', null),
        ('photos/clothes/jeans-lay-s.png', null),
        ('photos/clothes/jeans-lay.png', null),
        ('photos/clothes/etikett.jpg', null),
        ('photos/plants/neu.jpg', null),
        ('photos/plants/alt.jpg', null),
      });
      await db.dropCloth(cloth);
      await db.dropPlant(plant);
      expect([for (final (_, gone) in await db.photoRows()) gone], everyElement(isNotNull));

      put('photos/plants/alt.jpg');
      await sweepPhotos(db, DateTime.now());
      expect(there('photos/plants/alt.jpg'), isTrue);
      await sweepPhotos(db, DateTime.now().add(const Duration(days: 31)));
      expect(there('photos/plants/alt.jpg'), isFalse);
      expect((await db.plantEvents()).where((e) => e.what == PlantAct.photo), hasLength(2));
    });
  });
}
