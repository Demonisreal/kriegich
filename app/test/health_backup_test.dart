import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/backup.dart';
import 'package:schritt/data/cipher.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/health.dart';
import 'package:schritt/data/health_tables.dart';
import 'package:schritt/data/photo_files.dart' show sweepPhotos;
import 'package:schritt/data/restore.dart';
import 'package:schritt/data/swap.dart';
import 'package:schritt/features/health/health.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/copy.dart';
import 'package:sqlite3/sqlite3.dart';

import 'keystore.dart';

const key = '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';
final other = key.replaceFirst('00', 'ff');
const words = 'anker-birke-dose-eule-fluss-garten';
// erfunden, kommt sonst nirgends vor
const secret = 'Quastenflosserpraxis Vorsorge';
const photo = 'photos/health/quastenflosser.jpg';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = Keystore();
  late Directory dir;
  late File file;
  late File picked;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('schritt_akte_');
    file = File('${dir.path}/app/schritt.db')..parent.createSync();
    picked = pickedFile(file)..parent.createSync();
    store
      ..entries.clear()
      ..entries['db_key'] = key
      ..plugIn();
  });
  tearDown(() {
    store.unplug();
    dir.deleteSync(recursive: true);
  });

  Database open(File f, {String key = key, OpenMode mode = OpenMode.readOnly}) {
    final raw = sqlite3.open(f.path, mode: mode);
    addTearDown(raw.close);
    unlock(raw, key);
    return raw;
  }

  List<Map<String, Object?>> akte(File f, {String key = key}) => [
    for (final table in healthTables)
      for (final row in open(f, key: key).select('SELECT * FROM $table ORDER BY id')) Map.of(row),
  ];

  Set<String> names() => {for (final f in file.parent.listSync()) f.uri.pathSegments.lastWhere((s) => s.isNotEmpty)};

  // so viele, dass sie über mehrere Seiten der Datei reichen
  Future<void> fill(AppDb db, {String title = secret, int rows = 60}) async {
    for (var i = 0; i < rows; i++) {
      final id = '$title $i';
      await db.addCheckup(
        CheckupsCompanion(title: Value(id), lastDay: const Value('2026-07-14'), months: const Value(6)),
      );
    }
    await db.saveLab(
      day: '2026-07-14',
      lab: title,
      note: title,
      lines: [(name: title, raw: '42', unit: 'ng/ml', refLow: '30', refHigh: '100')],
    );
    await db.saveShot(name: title, day: '2026-07-14');
    await db.saveFinding(day: '2026-07-14', title: title, place: title, note: title, photos: [photo]);
    final [first, ...] = (await db.liveCheckups()).where((c) => c.title.startsWith(title)).toList();
    await db.quietCheckup(first.id, '2027-02-09');
  }

  Future<File> save(AppDb db, {String key = key}) =>
      writeBackup(db, words, readKey: () async => key, dir: () async => dir);

  // das Handy mit eigener Akte, daneben liegt eine Sicherung von ihm zum Einspielen
  Future<AppDb> phone() async {
    final db = await AppDb.open(file, key);
    await fill(db);
    (await save(db)).renameSync(picked.path);
    return db;
  }

  Matcher refused(BackupFault fault) => throwsA(isA<BackupRefused>().having((e) => e.fault, 'fault', fault));

  // entschlüsselt, damit sich in den rohen Bytes suchen lässt
  String bare(File backup) {
    sqlite3.open(backup.path)
      ..execute("PRAGMA cipher = 'chacha20'")
      ..execute('PRAGMA key = ${quoted(words)}')
      ..execute("PRAGMA rekey = ''")
      ..close();
    return latin1.decode(backup.readAsBytesSync());
  }

  Map<String, List<int>> thumbs(File backup) {
    final raw = sqlite3.open(backup.path, mode: OpenMode.readOnly);
    try {
      unlockWith(raw, words);
      return {
        for (final row in raw.select('SELECT path, jpeg FROM $backupThumbs'))
          row['path'] as String: row['jpeg'] as List<int>,
      };
    } finally {
      raw.close();
    }
  }

  File paper(String name, [String text = 'Bild vom Quastenflosser']) =>
      File('${file.parent.path}/photos/health/$name.jpg')
        ..createSync(recursive: true)
        ..writeAsStringSync(text);

  group('Sichern', () {
    test('die Akte ist mit jeder Zeile und ihren Fotos darin, lesbar nur mit dem Passwort', () async {
      final shot = paper('quastenflosser');
      final db = await AppDb.open(file, key);
      await fill(db, rows: 400);
      final before = akte(file);
      final backup = await save(db);
      expect(latin1.decode(backup.readAsBytesSync()), isNot(anyOf(contains('Quastenflosser'), contains('photos/'))));

      final sealed = sqlite3.open(backup.path);
      unlockWith(sealed, words);
      expect([
        for (final table in healthTables)
          for (final row in sealed.select('SELECT * FROM $table ORDER BY id')) Map.of(row),
      ], before);
      sealed.close();
      expect(thumbs(backup), {photo: shot.readAsBytesSync()});
      expect(akte(file), before);
      await db.close();
    });

    test('Gelöschtes und ein beendeter Timer stehen auch nicht in freien Seiten', () async {
      final db = await AppDb.open(file, key);
      await fill(db, rows: 200);
      for (final c in await db.liveCheckups()) {
        await db.dropCheckup(c.id);
      }
      // so lang, dass er allein mehrere Seiten füllt
      await db.customStatement(
        'INSERT INTO focus_runs (local_day, started_at, ends_at, minutes, run_id) '
        "VALUES ('2026-12-22', '2026-12-22T14:00:00.000Z', '2026-12-22T14:10:00.000Z', 10, '${'Zeitmesser' * 4000}')",
      );
      final backup = await save(db);
      await db.close();
      // vor dem Entsperren geprüft, das räumt freie Seiten selbst weg
      final sealed = sqlite3.open(backup.path);
      unlockWith(sealed, words);
      expect(sealed.select('PRAGMA freelist_count').single.columnAt(0), 0);
      sealed.close();
      final bytes = bare(backup);
      expect(bytes, startsWith('SQLite format 3'));
      expect(bytes, contains(secret));
      expect(bytes, isNot(anyOf(contains('$secret 7'), contains('Zeitmesser'))));
    });

    test('ein Foto, das fehlt oder sich nicht lesen lässt, hält die Sicherung nicht auf', () async {
      paper('da');
      final locked = paper('gesperrt');
      Process.runSync('chmod', ['000', locked.path]);
      final db = await AppDb.open(file, key);
      await db.saveFinding(
        day: '2026-07-14',
        title: secret,
        place: '',
        note: '',
        photos: [
          for (final name in ['da', 'gesperrt', 'weg']) 'photos/health/$name.jpg',
        ],
      );
      final backup = await save(db);
      await db.close();
      expect(thumbs(backup).keys, ['photos/health/da.jpg']);
    });

    test('kaputte Listen und fremde Pfade bei einem Befund bleiben draußen, der Rest geht', () async {
      paper('da');
      for (final other in ['wake/thumbs/tasse.jpg', 'schritt.jpg']) {
        File('${file.parent.path}/$other')
          ..createSync(recursive: true)
          ..writeAsStringSync('fremd');
      }
      final db = await AppDb.open(file, key);
      for (final (i, list) in [
        '["photos/health/da.jpg", 7, null]',
        '["photos/health/da.jpg"',
        '{"a": 1}',
        '',
        '["../x", "photos/health/../../schritt.jpg", "wake/thumbs/tasse.jpg"]',
      ].indexed) {
        await db.customStatement(
          'INSERT INTO findings (id, day, title, photos, updated_at) '
          "VALUES ('$i', '2026-07-14', 'Befund', ?, '2026-07-14T08:00:00.000Z')",
          [list],
        );
      }
      final backup = await save(db);
      await db.close();
      expect(thumbs(backup).keys, ['photos/health/da.jpg']);
    });
  });

  group('Einspielen auf demselben Handy', () {
    test('behält jede Zeile der Akte samt Ruhe und Schalter', () async {
      final db = await phone();
      await db.savePrefs(const SettingsCompanion(healthOn: Value(false)));
      final before = akte(file);
      await prepareBackup(file, password: words, key: key);
      await switchOver(file);
      await db.close();
      expect(await finishSwap(file), (key: key, swap: Swap.done));
      expect(akte(file), before);
      expect(before, hasLength(65));
      expect(open(file).select('SELECT health_on FROM settings').single.columnAt(0), 0);
      expect(names().where((n) => n.startsWith('schritt-unlesbar')), isEmpty);
    });

    test('ein Foto der Akte, das noch daliegt, überschreibt die Sicherung nicht', () async {
      final shot = paper('quastenflosser');
      final db = await phone();
      shot.writeAsStringSync('nachgeschärft');
      await prepareBackup(file, password: words, key: key);
      await switchOver(file);
      await db.close();
      await finishSwap(file);
      expect(shot.readAsStringSync(), 'nachgeschärft');
      expect(open(file).select('SELECT photos FROM findings').single.columnAt(0), '["$photo"]');
    });

    test('auch mit einer Sicherung von vor der Akte', () async {
      final db = await phone();
      final before = akte(file);
      File('test/assets/db/sicherung-v9.db').copySync(picked.path);
      await prepareBackup(file, password: words, key: key);
      await switchOver(file);
      await db.close();
      await finishSwap(file);
      expect(akte(file), before);
    });

    test('ein Abbruch an jeder Stelle verliert nichts', () async {
      final db = await phone();
      final before = akte(file);
      final copy = picked.readAsBytesSync();
      await prepareBackup(file, password: words, key: key);
      // noch vor dem Schaltpunkt aus: die alte Datei gilt weiter
      await finishSwap(file);
      expect(akte(file), before);
      picked
        ..createSync(recursive: true)
        ..writeAsBytesSync(copy);
      await prepareBackup(file, password: words, key: key);
      await switchOver(file);
      await db.close();
      for (final step in ['T0', 'T1', 'T2', 'T3', 'T4']) {
        await expectLater(
          finishSwap(file, after: (at) => at == step ? throw StateError(step) : null),
          throwsStateError,
        );
        expect([file, readyFile(file)].where((f) => f.existsSync() && akte(f).length == 65), isNotEmpty, reason: step);
      }
      expect((await finishSwap(file)).swap, Swap.done);
      expect(akte(file), before);
    });

    test('scheitert das Vorbereiten, bleibt die Akte, wie sie war', () async {
      final db = await phone();
      final before = akte(file);
      for (final spoil in <Future<AppDb> Function(File, String)>[
        (f, k) => throw const FileSystemException('', '', OSError('', 28)),
        (f, k) async {
          final db = await AppDb.open(f, k);
          await db.customStatement('DELETE FROM settings');
          return db;
        },
      ]) {
        final copy = picked.readAsBytesSync();
        await expectLater(prepareBackup(file, password: words, key: key, open: spoil), throwsA(isA<BackupRefused>()));
        expect(akte(file), before);
        expect(names(), {'schritt.db'});
        picked
          ..createSync(recursive: true)
          ..writeAsBytesSync(copy);
      }
      await db.close();
    });

    test('klemmt das Lesen nur kurz, wird nichts eingespielt', () async {
      await (await phone()).close();
      final before = akte(file);
      final locked = open(file, mode: OpenMode.readWrite)..execute('BEGIN EXCLUSIVE');
      await expectLater(prepareBackup(file, password: words, key: key), refused(BackupFault.failed));
      locked.execute('ROLLBACK');
      expect(akte(file), before);
      expect(names().where((n) => !n.startsWith('schritt.db')), isEmpty);
    });

    test('aus der Sackgasse hält auch eine belegte Datei das Vorbereiten nicht auf', () async {
      await (await phone()).close();
      final locked = open(file, mode: OpenMode.readWrite)..execute('BEGIN EXCLUSIVE');
      await prepareBackup(file, password: words, key: key, rescue: true);
      locked.execute('ROLLBACK');
      expect(akte(freshFile(file)), akte(file));
    });

    test('bleibt die Akte unlesbar, kommt die aus der Sicherung, und „Heute“ meldet, was fehlt', () async {
      final db = await phone();
      final saved = akte(file);
      await db.saveShot(name: 'Spät', day: '2026-12-01');
      await db.close();
      Process.runSync('chmod', ['000', file.path]);
      await prepareBackup(file, password: words, key: key);
      Process.runSync('chmod', ['600', file.path]);
      await switchOver(file);
      expect((await finishSwap(file)).swap, Swap.healthLeft);
      expect(akte(file), saved);
      expect(names().where((n) => n.startsWith('schritt-unlesbar-')), hasLength(1));
    });

    test('gewählt war die vom Handy: lässt sie sich nicht lesen, kommt keine andere', () async {
      await (await phone()).close();
      final before = file.readAsBytesSync();
      Process.runSync('chmod', ['000', file.path]);
      for (final rescue in [false, true]) {
        final copy = picked.readAsBytesSync();
        await expectLater(
          prepareBackup(file, password: words, key: key, rescue: rescue, health: HealthSide.phone),
          refused(BackupFault.failed),
        );
        picked
          ..createSync(recursive: true)
          ..writeAsBytesSync(copy);
      }
      Process.runSync('chmod', ['600', file.path]);
      expect(file.readAsBytesSync(), before);
    });

    test('lässt sich der Vermerk nicht schreiben, geht der Tausch trotzdem durch', () async {
      final db = await phone();
      await prepareBackup(file, password: words, key: key);
      await switchOver(file);
      await db.addCheckup(const CheckupsCompanion(title: Value('Spät'), lastDay: Value('2026-12-01')));
      await db.close();
      store.stuck.add('health_left');
      addTearDown(store.stuck.clear);
      expect((await finishSwap(file)).swap, Swap.healthLeft);
      expect(akte(file), hasLength(65));
    });

    test('auch aus der Sackgasse kommt mit, was sich lesen lässt', () async {
      await (await phone()).close();
      final before = akte(file);
      await prepareBackup(file, password: words, key: key, rescue: true);
      await switchOver(file);
      expect((await finishSwap(file)).swap, Swap.done);
      expect(akte(file), before);
    });

    test('ist nur der Schalter nicht lesbar, kommt die Akte trotzdem mit', () async {
      await (await phone()).close();
      final before = akte(file);
      open(file, mode: OpenMode.readWrite).execute('ALTER TABLE settings RENAME COLUMN health_on TO weg');
      await prepareBackup(file, password: words, key: key, rescue: true);
      await switchOver(file);
      expect((await finishSwap(file)).swap, Swap.done);
      expect(akte(file), before);
      expect(open(file).select('SELECT health_on FROM settings').single.columnAt(0), 1);
    });

    test('ist die Akte beschädigt, kommt der Rest zurück, und die alte Datei bleibt ohne Frist', () async {
      await (await phone()).close();
      open(file, mode: OpenMode.readWrite).execute('PRAGMA user_version = 11');
      final broken = file.readAsBytesSync();
      // jede Seite nach der ersten, der Schlüssel passt also noch
      for (var at = 4096 + 9; at < broken.length; at += 4096) {
        broken[at] ^= 4;
      }
      file.writeAsBytesSync(broken);
      final copy = picked.readAsBytesSync();
      for (final rescue in [false, true]) {
        file.writeAsBytesSync(broken);
        picked
          ..createSync(recursive: true)
          ..writeAsBytesSync(copy);
        await prepareBackup(file, password: words, key: key, rescue: rescue);
        expect(file.readAsBytesSync(), broken);
        await switchOver(file);
        expect((await finishSwap(file)).swap, Swap.healthLeft);
        expect(akte(file), hasLength(65));
      }
      final aside = names().firstWhere((n) => n != 'schritt.db');
      expect(names(), hasLength(3));
      expect(names().where((n) => n.startsWith('schritt-unlesbar-')), hasLength(2));
      await clearReserves(file.parent, DateTime.now().add(const Duration(days: 400)));
      expect(names(), contains(aside));
    });

    test('steht in der alten Datei mehr, bleibt sie ohne Frist, auch nach einem Absturz an jeder Stelle', () async {
      for (final step in ['', 'T0', 'T1', 'T2', 'T3', 'T4']) {
        for (final f in file.parent.listSync()) {
          f.deleteSync(recursive: true);
        }
        store.entries
          ..clear()
          ..['db_key'] = key;
        picked.parent.createSync(recursive: true);
        final db = await phone();
        // von einem früheren Einspielen, gehört nicht dazu
        final early = File('${file.parent.path}/schritt-unlesbar-2026-01-02.db')..writeAsStringSync('alt');
        early.setLastModifiedSync(DateTime(2026, 1, 2));
        await prepareBackup(file, password: words, key: key);
        await switchOver(file);
        // nach dem Vorbereiten noch eingetragen
        await db.addCheckup(const CheckupsCompanion(title: Value('Spät'), lastDay: Value('2026-12-01')));
        await db.close();
        final before = akte(file);
        if (step.isNotEmpty) {
          await expectLater(
            finishSwap(file, after: (at) => at == step ? throw StateError(step) : null),
            throwsStateError,
          );
        }
        expect((await finishSwap(file)).swap, Swap.healthLeft, reason: step);
        expect(akte(file), hasLength(65), reason: step);
        final aside = names().singleWhere((n) => n.startsWith('schritt-unlesbar-') && !n.contains('2026-01-02'));
        expect(akte(File('${file.parent.path}/$aside')), before, reason: step);
        await clearReserves(file.parent, DateTime.now().add(const Duration(days: 400)));
        expect(names(), contains(aside), reason: step);
        // die App ging zu, bevor „Heute“ es zeigen konnte
        expect(await finishSwap(file), (key: key, swap: Swap.healthLeft), reason: step);
        store.entries.remove('health_left');
        expect(await finishSwap(file), (key: key, swap: null), reason: step);
      }
    });

    test('nach einem Absturz sagt eine alte unlesbare Datei nichts über die übernommene Akte', () async {
      for (final step in ['T3', 'T4']) {
        final db = await phone();
        final early = File('${file.parent.path}/schritt-unlesbar-2026-01-02.db')..writeAsStringSync('alt');
        early.setLastModifiedSync(DateTime(2026, 1, 2));
        await prepareBackup(file, password: words, key: key);
        await switchOver(file);
        await db.close();
        await expectLater(
          finishSwap(file, after: (at) => at == step ? throw StateError(step) : null),
          throwsStateError,
        );
        expect((await finishSwap(file)).swap, Swap.done, reason: step);
        picked.parent.createSync(recursive: true);
      }
    });

    test('lässt sich nicht vergleichen, scheitert der Start nicht', () async {
      final db = await phone();
      // unendlich, daran scheitert jsonEncode mit einem Error
      await db.customStatement('UPDATE checkups SET months = 9e999');
      await expectLater(prepareBackup(file, password: words, key: key), refused(BackupFault.health));
      await prepareBackup(file, password: words, key: key, health: HealthSide.phone);
      await switchOver(file);
      await db.close();
      expect((await finishSwap(file)).swap, Swap.healthLeft);
    });
  });

  Object? healthOn(File f) => open(f).select('SELECT health_on FROM settings').single.columnAt(0);

  // ein anderes Handy; danach liegt eine Sicherung von ihm zum Einspielen da
  Future<List<Map<String, Object?>>> elsewhere(
    Future<void> Function(AppDb db) live, {
    Map<String, String> papers = const {},
  }) async {
    final from = File('${dir.path}/alt/schritt.db')..parent.createSync();
    for (final MapEntry(key: name, value: text) in papers.entries) {
      File('${from.parent.path}/photos/health/$name.jpg')
        ..createSync(recursive: true)
        ..writeAsStringSync(text);
    }
    final old = await AppDb.open(from, other);
    await live(old);
    (await save(old, key: other)).renameSync(picked.path);
    await old.close();
    final there = akte(from, key: other);
    from.parent.deleteSync(recursive: true);
    return there;
  }

  Future<Swap?> restore({HealthSide? health, bool rescue = false}) async {
    await prepareBackup(file, password: words, key: key, health: health, rescue: rescue);
    await switchOver(file);
    return (await finishSwap(file)).swap;
  }

  Future<void> own(Future<void> Function(AppDb db) live) async {
    final db = await AppDb.open(file, key);
    await live(db);
    await db.close();
  }

  Future<HealthSide?> sure() async =>
      sureSide(phone: await phoneHealth(file, key), backup: (await lookInto(file, words)).health);

  const off = SettingsCompanion(healthOn: Value(false));

  test('auf einem neuen Handy ist jede Zeile der Akte wieder da, samt Fotos und Schalter', () async {
    final there = await elsewhere((db) async {
      await fill(db);
      await db.savePrefs(off);
    }, papers: {'quastenflosser': 'Bild vom Quastenflosser'});
    await own((db) async {});
    expect(await sure(), HealthSide.backup);
    expect(await restore(), Swap.done);
    expect(akte(file), there);
    expect(there, hasLength(65));
    expect({for (final table in healthTables) open(file).select('SELECT * FROM $table').isEmpty}, {false});
    expect(File('${file.parent.path}/$photo').readAsStringSync(), 'Bild vom Quastenflosser');
    expect(healthOn(file), 0);
    expect(names(), contains(startsWith('schritt-vor-einspielen-')));
    await own((db) async {
      expect(await restoredText(db), 'Deine Einträge sind wieder da.');
      await db.savePrefs(const SettingsCompanion(healthOn: Value(true)));
      expect(await restoredText(db), 'Deine Einträge sind wieder da, auch die Gesundheitsakte.');
      await db.customStatement('DROP TABLE checkups');
      expect(await restoredText(db), 'Deine Einträge sind wieder da.');
    });
  });

  // wie die anderen eingefroren, mit writeBackup aus sicherung-v18.db und dem Schreiben aus Fassung 19
  test('aus der eingefrorenen Sicherung der Fassung 19 kommt die Akte Wort für Wort', () async {
    File('test/assets/db/sicherung-v19.db').copySync(picked.path);
    await own((db) async {});
    expect(await restore(), Swap.done);
    const at = '2026-12-25T09:30:00.000Z';
    expect(akte(file), [
      {
        'id': 'v19-zahnarzt', 'title': 'Zahnarzt', 'preset': 'dentist', 'last_day': '2026-07-14', 'months': 6, //
        'next_day': '2027-01-14', 'quiet_until': '2027-01-02', 'updated_at': at,
      },
      {'id': 'v19-bericht', 'day': '2026-11-03', 'lab': 'Labor Musterhafen', 'note': 'nüchtern', 'updated_at': at},
      {
        'id': 'v19-wert', 'report_id': 'v19-bericht', 'position': 0, 'name': 'Musterwert', 'raw': '<1,5', //
        'value': 1.5, 'sign': 'below', 'unit': 'mg/l', 'ref_low': '', 'ref_high': '5', 'updated_at': at,
      },
      {'id': 'v19-impfung', 'name': 'Musterimpfung', 'day': '2026-10-01', 'updated_at': at},
      {
        'id': 'v19-befund', 'day': '2026-09-12', 'title': 'Musterbefund', 'place': 'Praxis Beispiel', //
        'note': 'ohne Befund', 'photos': '["photos/health/v19-blatt.jpg"]', 'updated_at': at,
      },
    ]);
    expect(File('${file.parent.path}/photos/health/v19-blatt.jpg').readAsBytesSync(), [255, 216, 19, 25, 12]);
  });

  test('jede ausgelieferte Fassung lässt sich einspielen, die Akte vom Handy bleibt', () async {
    paper('quastenflosser');
    await own(fill);
    final before = akte(file);
    for (final version in [1, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18]) {
      picked.parent.createSync();
      File('test/assets/db/sicherung-v$version.db').copySync(picked.path);
      expect((await lookInto(file, words)).health.own, isFalse, reason: '$version');
      expect(await restore(), Swap.done, reason: '$version');
      expect(akte(file), before, reason: '$version');
    }
    expect(File('${file.parent.path}/$photo').existsSync(), isTrue);
  });

  group('Welche Akte gilt', () {
    // beide haben etwas, das der anderen fehlt
    Future<({List<Map<String, Object?>> here, List<Map<String, Object?>> there})> two() async {
      final there = await elsewhere((db) async {
        await fill(db, title: 'Andere Praxis', rows: 2);
        await db.savePrefs(off);
      }, papers: {'quastenflosser': 'aus der Sicherung', 'nur-dort': 'fremd'});
      paper('hier');
      await own((db) async {
        await fill(db, rows: 3);
        await db.saveFinding(day: '2026-08-01', title: secret, place: '', note: '', photos: ['photos/health/hier.jpg']);
      });
      return (here: akte(file), there: there);
    }

    test('Sicherung ohne eigene Einträge: die vom Handy, samt Schalter und Fotos', () async {
      await elsewhere((db) async {});
      paper('quastenflosser');
      await own((db) async {
        await fill(db);
        await db.savePrefs(off);
      });
      final here = akte(file);
      expect(await sure(), HealthSide.phone);
      expect(await restore(), Swap.done);
      expect(akte(file), here);
      expect(healthOn(file), 0);
      expect(File('${file.parent.path}/$photo').existsSync(), isTrue);
    });

    test('auf beiden Seiten nichts: der Zahnarzt ab Werk zählt nicht', () async {
      await elsewhere((db) async {});
      await own((db) async {});
      final (:health, last: _, password: _, tasks: _, alarms: _, calendar: _) = await lookInto(file, words);
      expect((health.own, health.last), (false, null));
      expect(await restore(), Swap.done);
      await own((db) async {
        expect([for (final c in await db.liveCheckups()) c.title], ['Zahnarzt']);
        expect(await restoredText(db), 'Deine Einträge sind wieder da. In der Gesundheitsakte steht noch nichts.');
      });
    });

    test('steht auf dem Handy alles und mehr: die vom Handy, ein verlorenes Foto kommt zurück', () async {
      final shot = paper('quastenflosser');
      final db = await phone();
      await db.saveShot(name: 'Später', day: '2026-12-01');
      await db.savePrefs(off);
      await db.close();
      shot.deleteSync();
      final here = akte(file);
      expect(await sure(), HealthSide.phone);
      // eine Wahl zählt hier nicht
      expect(await restore(health: HealthSide.backup), Swap.done);
      expect(akte(file), here);
      expect(healthOn(file), 0);
      expect(shot.readAsStringSync(), 'Bild vom Quastenflosser');
    });

    test('steht in der Sicherung alles und mehr: die aus der Sicherung', () async {
      final shot = paper('quastenflosser');
      final db = await phone();
      final there = akte(file);
      await db.dropFinding((await db.liveFindings()).single.id);
      await db.savePrefs(off);
      await db.close();
      shot.deleteSync();
      expect(await sure(), HealthSide.backup);
      expect(await restore(), Swap.done);
      expect(akte(file), there);
      expect(healthOn(file), 1);
      expect(shot.existsSync(), isTrue);
    });

    test('kommt dann zwischen Vorbereiten und Tausch etwas dazu, fällt es auf', () async {
      final db = await phone();
      await db.dropFinding((await db.liveFindings()).single.id);
      await prepareBackup(file, password: words, key: key);
      await switchOver(file);
      await db.saveShot(name: 'Dazwischen', day: '2026-12-01');
      await db.close();
      expect((await finishSwap(file)).swap, Swap.healthLeft);
      expect(names(), contains(startsWith('schritt-unlesbar-')));
    });

    test('unterscheiden sich beide, bricht es ohne Wahl ab, und die Auswahl liegt noch da', () async {
      final (:here, there: _) = await two();
      final bytes = (file.readAsBytesSync(), picked.readAsBytesSync());
      for (final rescue in [false, true]) {
        await expectLater(prepareBackup(file, password: words, key: key, rescue: rescue), refused(BackupFault.health));
        expect(file.readAsBytesSync(), bytes.$1);
        expect(picked.readAsBytesSync(), bytes.$2);
        expect(names(), {'schritt.db', 'einspielen', 'photos'});
      }
      expect(await sure(), isNull);
      expect(await restore(health: HealthSide.phone), Swap.done);
      expect(akte(file), here);
      expect(healthOn(file), 1);
      expect(
        Directory('${file.parent.path}/photos/health').listSync().map((f) => f.uri.pathSegments.last),
        unorderedEquals(['hier.jpg', 'quastenflosser.jpg']),
      );
      expect(names(), contains(startsWith('schritt-vor-einspielen-')));
    });

    test('auch aus der Sackgasse gilt die Wahl, solange sich die alte Datei lesen lässt', () async {
      final (here: _, :there) = await two();
      expect(await restore(health: HealthSide.backup, rescue: true), Swap.done);
      expect(akte(file), there);
      expect(healthOn(file), 0);
    });

    test('will Mika die aus der Sicherung, meldet „Heute“ nichts, auch nach einem Absturz an jeder Stelle', () async {
      for (final step in ['', 'T0', 'T1', 'T2', 'T3', 'T4', 'T5']) {
        for (final f in file.parent.listSync()) {
          f.deleteSync(recursive: true);
        }
        picked.parent.createSync(recursive: true);
        final (:here, :there) = await two();
        await prepareBackup(file, password: words, key: key, health: HealthSide.backup);
        await switchOver(file);
        if (step.isNotEmpty) {
          await expectLater(
            finishSwap(file, after: (at) => at == step ? throw StateError(step) : null),
            throwsStateError,
          );
        }
        expect((await finishSwap(file)).swap, step == 'T5' ? null : Swap.done, reason: step);
        expect(store.entries, {'db_key': key}, reason: step);
        expect(akte(file), there, reason: step);
        expect(healthOn(file), 0, reason: step);
        final aside = names().singleWhere((n) => n.startsWith('schritt-vor-einspielen-'));
        expect(akte(File('${file.parent.path}/$aside')), here, reason: step);

        final db = await AppDb.open(file, key);
        bool lies(String name) => File('${file.parent.path}/photos/health/$name.jpg').existsSync();
        await sweepPhotos(db, DateTime.now().add(const Duration(days: 29)));
        expect((lies('hier'), lies('quastenflosser')), (true, true), reason: step);
        await sweepPhotos(db, DateTime.now().add(const Duration(days: 32)));
        expect((lies('hier'), lies('quastenflosser')), (false, true), reason: step);
        await db.close();
      }
    });

    test('nach so einem Wechsel fällt ein später Eintrag beim Holen vom Server wieder auf', () async {
      await two();
      expect(await restore(health: HealthSide.backup), Swap.done);
      expect(open(file).select('PRAGMA application_id').single.columnAt(0), healthChosen);
      final db = await AppDb.open(file, key);
      await copyWith(db, freshFile(file), key, const []);
      await switchOver(file);
      await db.saveShot(name: 'Spät', day: '2026-12-24');
      await db.close();
      expect((await finishSwap(file)).swap, Swap.healthLeft);
    });

    test('kennt die alte Datei noch keine Befunde, bleibt keiner aus der Sicherung daneben stehen', () async {
      await elsewhere((db) => fill(db, title: 'Andere Praxis', rows: 2));
      File('test/assets/db/sicherung-v13.db').copySync(file.path);
      sqlite3.open(file.path)
        ..execute("PRAGMA cipher = 'chacha20'")
        ..execute('PRAGMA key = ${quoted(words)}')
        ..execute('DROP TABLE $backupThumbs')
        ..execute('PRAGMA application_id = 0')
        ..execute(
          "INSERT INTO checkups (id, title, last_day, updated_at) "
          "VALUES ('a', 'Sehtest', '2026-07-14', '2026-07-14T08:00:00.000Z')",
        )
        ..execute('PRAGMA rekey = "x\'$key\'"')
        ..close();
      expect(open(file).userVersion, 13);
      expect(await restore(health: HealthSide.phone, rescue: true), Swap.done);
      expect([for (final row in akte(file)) row['title']], ['Sehtest']);
    });

    test('lässt sich nicht vergleichen, wird gefragt; danach gilt jede Wahl', () async {
      for (final side in HealthSide.values) {
        if (file.existsSync()) file.deleteSync();
        picked.parent.createSync(recursive: true);
        final db = await phone();
        await db.customStatement('UPDATE checkups SET months = 9e999');
        await db.close();
        final here = await phoneHealth(file, key);
        expect((here.own, here.last == null, here.marks), (true, false, null));
        expect(await sure(), isNull);
        expect(await restore(health: side), side == HealthSide.phone ? Swap.healthLeft : Swap.done);
        expect(akte(file), hasLength(65));
        store.entries.remove('health_left');
      }
    });

    test('als letzte Änderung zählt der jüngste eigene Eintrag, auch über Zeitzonen hinweg', () async {
      await own((db) async {
        await fill(db, rows: 2);
        await db.customStatement("UPDATE checkups SET updated_at = '2026-12-20T10:00:00.000Z'");
        for (final table in ['lab_reports', 'lab_values', 'findings']) {
          await db.customStatement("UPDATE $table SET updated_at = '2026-12-01T10:00:00.000Z'");
        }
        await db.customStatement("UPDATE shots SET updated_at = '2026-12-20T09:30:00.000 -02:00'");
        await db.customStatement(
          "UPDATE checkups SET updated_at = '2026-12-24T10:00:00.000Z' WHERE preset = 'dentist'",
        );
      });
      expect((await phoneHealth(file, key)).last!.toUtc(), DateTime.utc(2026, 12, 20, 11, 30));
    });

    test(
      'hat nur eine Seite eigene Einträge, wird auch dann nicht gefragt, wenn sie sich nicht vergleichen lassen',
      () {
        const empty = (own: false, last: null, marks: <String>{});
        const odd = (own: true, last: null, marks: null);
        expect(sureSide(phone: odd, backup: empty), HealthSide.phone);
        expect(sureSide(phone: empty, backup: odd), HealthSide.backup);
        expect(sureSide(phone: odd, backup: odd), isNull);
      },
    );

    test('vorgewählt ist die jüngere, bei Gleichstand die vom Handy', () {
      HealthLook at(int? day) =>
          (own: true, last: day == null ? null : DateTime(2026, 12, day), marks: const <String>{});
      for (final (here, there, side) in [
        (3, 4, HealthSide.backup),
        (4, 3, HealthSide.phone),
        (4, 4, HealthSide.phone),
        (null, 4, HealthSide.backup),
        (4, null, HealthSide.phone),
        (null, null, HealthSide.phone),
      ]) {
        expect(
          newerSide(phone: at(here), backup: at(there)),
          side,
          reason: '$here $there',
        );
      }
    });
  });

  test('ein Foto der Akte, das in keinem Befund steht, kommt nicht auf das Handy', () async {
    await elsewhere((db) async {
      await fill(db, rows: 1);
      for (final (id, list) in [('kaputt', '["photos/health/'), ('fremd', '["../x", "wake/thumbs/tasse.jpg"]')]) {
        await db.customStatement(
          'INSERT INTO findings (id, day, title, photos, updated_at) '
          "VALUES ('$id', '2026-07-14', 'Befund', ?, '2026-07-14T08:00:00.000Z')",
          [list],
        );
      }
    }, papers: {'quastenflosser': 'Bild'});
    final raw = sqlite3.open(picked.path);
    unlockWith(raw, words);
    for (final path in ['photos/health/lose.jpg', '../x', 'photos/health/../../x.jpg']) {
      raw.execute('INSERT INTO $backupThumbs VALUES (?, ?)', [
        path,
        [1, 2, 3],
      ]);
    }
    raw.close();
    await own((db) async {});
    expect(await restore(), Swap.done);
    expect(open(file).select('SELECT id FROM findings'), hasLength(3));
    // eine kaputte oder fremde Liste hält weder das Aufräumen auf noch löscht sie andere Fotos
    final db = await AppDb.open(file, key);
    expect({for (final f in await db.liveFindings()) ...findingPhotos(f)}, {photo});
    await sweepPhotos(db, DateTime.now());
    await db.close();
    expect(
      [
        for (final f in file.parent.listSync(recursive: true).whereType<File>())
          if (!f.path.endsWith('.db')) f.path.substring(file.parent.path.length + 1),
      ],
      [photo],
    );
  });

  test('mit neuem Schlüssel kommt die Akte aus der Sicherung, die alte Datei bleibt liegen', () async {
    await (await phone()).close();
    await prepareBackup(file, password: words, key: other, rescue: true);
    await switchOver(file, newKey: 'db_key_2');
    store.entries['db_key_2'] = other;
    store.entries['db_key_now'] = 'db_key_2';
    expect((await finishSwap(file)).swap, Swap.healthLeft);
    final aside = names().singleWhere((n) => n.startsWith('schritt-unlesbar-'));
    expect(akte(File('${file.parent.path}/$aside')), hasLength(65));
    expect(akte(file, key: other), hasLength(65));
  });

  test('ein Eintrag in der Akte zählt nicht als letzter Eintrag vor dem Einspielen', () async {
    final db = await AppDb.open(file, key);
    expect(await lastEntry(db), isNull);
    await fill(db, rows: 1);
    expect(await lastEntry(db), isNull);
    await db.close();
  });
}
