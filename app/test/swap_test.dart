import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/cipher.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/key.dart';
import 'package:schritt/data/swap.dart';
import 'package:sqlite3/sqlite3.dart';

import 'keystore.dart';

const key = '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';
final wrong = key.replaceFirst('00', 'ff');

const before = 3;
const restored = 7;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = Keystore();
  late Directory templates;
  late Directory dir;
  late File file;
  late File ready;

  Database open(File f, {String key = key}) {
    final raw = sqlite3.open(f.path);
    unlock(raw, key);
    return raw;
  }

  // am Tagesziel erkennt man, welche der beiden Datenbanken es ist
  int goal(File f, {String key = key}) {
    final raw = open(f, key: key);
    try {
      expect(raw.select('PRAGMA integrity_check').single.columnAt(0), 'ok');
      return raw.select('SELECT daily_goal FROM settings').single.columnAt(0) as int;
    } finally {
      raw.close();
    }
  }

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    templates = Directory.systemTemp.createTempSync('schritt_swap_vorlage_');
    for (final (name, mark) in [('alt', before), ('neu', restored)]) {
      final f = File('test/assets/db/schritt-v1.db').copySync('${templates.path}/$name.db');
      await (await AppDb.open(f, key)).close();
      open(f)
        ..execute('UPDATE settings SET daily_goal = $mark')
        ..close();
    }
  });
  tearDownAll(() => templates.deleteSync(recursive: true));

  void fill({bool old = true, bool fresh = true}) {
    for (final f in dir.listSync()) {
      f.deleteSync(recursive: true);
    }
    if (old) File('${templates.path}/alt.db').copySync(file.path);
    if (fresh) File('${templates.path}/neu.db').copySync(ready.path);
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('schritt_swap_');
    file = File('${dir.path}/schritt.db');
    ready = readyFile(file);
    store
      ..entries.clear()
      ..sealed.clear()
      ..writesLeft = null
      ..plugIn();
    store.entries['db_key'] = key;
    fill();
  });
  tearDown(() {
    store.unplug();
    dir.deleteSync(recursive: true);
  });

  String day() {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  Set<String> names() => {for (final f in dir.listSync()) f.uri.pathSegments.lastWhere((s) => s.isNotEmpty)};

  // wie _start: tauschen, dann öffnen oder neu anlegen
  Future<int> launch() async {
    final (:key, swap: _) = await finishSwap(file);
    final db = await AppDb.open(file, key ?? await createDbKey());
    try {
      return (await db.prefs()).dailyGoal;
    } finally {
      await db.close();
    }
  }

  // Datei und Journal mitten in einer Transaktion, wie nach einem Absturz
  void halfWritten(File f) {
    final busy = File('${dir.path}/offen.db');
    File('${templates.path}/alt.db').copySync(busy.path);
    final raw = open(busy)
      ..execute('PRAGMA cache_size = 1')
      ..execute('BEGIN')
      ..execute('UPDATE settings SET daily_goal = 9')
      ..execute('CREATE TABLE halb (x TEXT)');
    for (var i = 0; i < 60; i++) {
      raw.execute('INSERT INTO halb VALUES (?)', ['x' * 3000]);
    }
    busy.copySync(f.path);
    File('${busy.path}-journal').copySync('${f.path}-journal');
    raw
      ..execute('ROLLBACK')
      ..close();
    busy.deleteSync();
  }

  test('ohne vorbereitete Datei bleibt alles, nur der Arbeitsordner geht', () async {
    fill(fresh: false);
    File('${workDir(file).path}/thumbs/a.jpg').createSync(recursive: true);
    final bytes = file.readAsBytesSync();
    expect(await finishSwap(file), (key: key, swap: null));
    expect(names(), {'schritt.db'});
    expect(file.readAsBytesSync(), bytes);
  });

  test('frisch installiert: kein Schlüssel, keine Datei, kein Fehler', () async {
    fill(old: false, fresh: false);
    store.entries.clear();
    expect(await finishSwap(file), (key: null, swap: null));
    expect(names(), isEmpty);
    expect(store.entries, isEmpty);
  });

  test('tauscht und legt die alte Datei vollständig beiseite', () async {
    expect(await finishSwap(file), (key: key, swap: Swap.done));
    expect(names(), {'schritt.db', 'schritt-vor-einspielen-${day()}.db'});
    expect(goal(file), restored);
    expect(goal(File('${dir.path}/schritt-vor-einspielen-${day()}.db')), before);
    expect(store.entries, {'db_key': key});

    File('${templates.path}/neu.db').copySync(ready.path);
    expect((await finishSwap(file)).swap, Swap.done);
    expect(names(), contains('schritt-vor-einspielen-${day()}-2.db'));
  });

  test('fehlt danach etwas aus der Akte, zählt nur das Zeichen für Mikas Wahl als gewollt', () async {
    for (final (mark, swap, aside) in [
      (0, Swap.healthLeft, 'schritt-unlesbar'),
      (0x73636872, Swap.healthLeft, 'schritt-unlesbar'),
      (healthChosen, Swap.done, 'schritt-vor-einspielen'),
      (joinLeft, Swap.healthLeft, 'schritt-unlesbar'),
      (healthChosen ^ joinLeft, Swap.joinLeft, 'schritt-unlesbar'),
    ]) {
      fill();
      store.entries
        ..remove('health_left')
        ..remove('join_left');
      open(file)
        ..execute("UPDATE checkups SET last_day = '2026-07-14'")
        ..close();
      open(ready)
        ..execute('PRAGMA application_id = $mark')
        ..close();
      expect((await finishSwap(file)).swap, swap, reason: '$mark');
      expect(names(), {'schritt.db', '$aside-${day()}.db'}, reason: '$mark');
      expect(store.entries.containsKey('health_left'), swap == Swap.healthLeft, reason: '$mark');
      final short = mark == joinLeft || mark == healthChosen ^ joinLeft;
      expect(store.entries.containsKey('join_left'), short, reason: '$mark');
      // fehlt beides, sagt es der nächste Start
      await dropLeft(Left.health);
      expect((await finishSwap(file)).swap, short ? Swap.joinLeft : isNull, reason: '$mark');
    }
  });

  test('Absturz nach jedem Schritt, wenn ein Bereich fehlt: der Satz kommt, die alte Datei hat keine Frist', () async {
    for (final step in ['T0', 'T1', 'T2', 'T3', 'T4', 'T5']) {
      fill();
      store.entries.remove('join_left');
      open(ready)
        ..execute('PRAGMA application_id = $joinLeft')
        ..close();
      await expectLater(
        finishSwap(file, after: (at) => at == step ? throw StateError('Absturz') : null),
        throwsStateError,
      );
      expect((await finishSwap(file)).swap, Swap.joinLeft, reason: step);
      expect(goal(file), restored, reason: step);
      expect(names(), {'schritt.db', 'schritt-unlesbar-${day()}.db'}, reason: step);

      // gleich noch einmal, diesmal kam alles mit
      File('${templates.path}/neu.db').copySync(ready.path);
      expect((await finishSwap(file)).swap, Swap.joinLeft, reason: step);
      expect(names(), contains('schritt-vor-einspielen-${day()}.db'), reason: step);
      await dropLeft(Left.join);
      expect((await finishSwap(file)).swap, isNull, reason: step);
    }
  });

  group('Lesestand', () {
    // so schreibt ihn Daily
    const daily =
        '{"steps":{"denials":1},"pulse":{"readAt":1798200000000,"denials":2},"oxygen":{"readAt":1798200000000},'
        '"workouts":{},"stepsDay":"2026-12-24"}';
    const dropped = {
      'steps': {'denials': 1},
      'pulse': {'denials': 2},
      'oxygen': <String, Object?>{},
      'workouts': <String, Object?>{},
      'stepsDay': '2026-12-24',
    };

    test('nach dem Tausch gelöscht, die Ablehnungen und der Schlaf bleiben; ohne Tausch bleibt alles', () async {
      fill(fresh: false);
      store.entries.addAll({'daily': daily, 'watch': '{"syncedAt":1}'});
      await finishSwap(file);
      expect(store.entries['daily'], daily);

      fill();
      expect((await finishSwap(file)).swap, Swap.done);
      expect(jsonDecode(store.entries['daily']!), dropped);
      expect(store.entries['watch'], '{"syncedAt":1}');
    });

    test('ein kaputter Eintrag hält nichts auf', () async {
      for (final torn in ['', '{"pulse":{"readAt":1', '[]', '{"pulse":7}']) {
        fill();
        store.entries['daily'] = torn;
        expect((await finishSwap(file)).swap, Swap.done, reason: torn);
        expect(names(), isNot(contains('lesestand-alt')), reason: torn);
      }
    });

    test('geht es nicht, gilt der Tausch trotzdem, und der nächste Start versucht es wieder', () async {
      for (final closed in [store.stuck, store.sealed]) {
        fill();
        store.entries['daily'] = daily;
        closed.add('daily');
        expect((await finishSwap(file)).swap, Swap.done);
        expect(goal(file), restored);
        expect(await finishSwap(file), (key: key, swap: null));
        expect(store.entries['daily'], daily);

        closed.clear();
        expect(await finishSwap(file), (key: key, swap: null));
        expect(jsonDecode(store.entries['daily']!), dropped);

        // danach gilt wieder, was gelesen wird
        store.entries['daily'] = daily;
        await finishSwap(file);
        expect(store.entries['daily'], daily);
        expect(names(), {'schritt.db', 'schritt-vor-einspielen-${day()}.db'});
      }
    });
  });

  test('auch ohne alte Datei', () async {
    fill(old: false);
    expect((await finishSwap(file)).swap, Swap.done);
    expect(names(), {'schritt.db'});
    expect(goal(file), restored);
  });

  test('Absturz nach jedem Schritt: beide Datenbanken sind da, der nächste Start kommt ans Ziel', () async {
    final steps = <String>[];
    await finishSwap(file, after: steps.add);
    expect(steps, ['T0', 'T1', 'T2', 'T3', 'T4', 'T5']);

    for (final step in steps) {
      fill();
      await expectLater(
        finishSwap(file, after: (at) => at == step ? throw StateError('Absturz') : null),
        throwsStateError,
      );
      final goals = [
        for (final f in dir.listSync().whereType<File>())
          if (f.path.endsWith('.db')) goal(f),
      ];
      expect(goals..sort(), [before, restored], reason: step);
      expect(await launch(), restored, reason: step);
      expect(names(), {'schritt.db', 'schritt-vor-einspielen-${day()}.db'}, reason: step);
    }
  });

  test('ein altes Journal gehört zur alten Datei und erreicht die neue nie', () async {
    for (final step in ['', 'T0', 'T1', 'T2', 'T3', 'T4']) {
      fill();
      halfWritten(file);
      if (step.isNotEmpty) {
        await expectLater(finishSwap(file, after: (at) => at == step ? throw StateError('') : null), throwsStateError);
      }
      expect(await launch(), restored, reason: 'nach $step');
      expect(goal(File('${dir.path}/schritt-vor-einspielen-${day()}.db')), before, reason: 'nach $step');
      expect(names().where((n) => n.startsWith('schritt.db-')), isEmpty, reason: 'nach $step');
    }
  });

  test('-wal und -shm ziehen mit, auch ohne schritt.db', () async {
    File('${file.path}-wal').writeAsStringSync('');
    File('${file.path}-shm').writeAsStringSync('');
    expect(await launch(), restored);
    expect(goal(File('${dir.path}/schritt-vor-einspielen-${day()}.db')), before);

    fill(old: false);
    for (final end in ['-wal', '-shm', '-journal']) {
      File('${file.path}$end').writeAsStringSync('Rest');
    }
    expect(await launch(), restored);
    expect(names().where((n) => n.startsWith('schritt.db-')), isEmpty);

    // die Reste kommen nie neben eine spätere alte Datei
    File('${templates.path}/neu.db').copySync(ready.path);
    expect(await launch(), restored);
    expect(goal(File('${dir.path}/schritt-vor-einspielen-${day()}.db')), restored);
    expect(names(), isNot(contains('schritt-vor-einspielen-${day()}.db-journal')));
  });

  test('Absturz mitten im Beiseitelegen: Journal und Datei finden wieder zusammen', () async {
    // seit gestern liegt das Journal schon drüben
    File('${dir.path}/schritt-unlesbar-2026-12-01.db-journal').writeAsStringSync('Journal');
    file.writeAsStringSync('beschädigt');
    expect(await launch(), restored);
    expect(names(), {'schritt.db', 'schritt-unlesbar-2026-12-01.db', 'schritt-unlesbar-2026-12-01.db-journal'});
  });

  test('eine kaputte alte Datei hält den Tausch nicht auf und bleibt ohne Frist', () async {
    final whole = file.readAsBytesSync();
    final breaks = <String, void Function()>{
      '26': () => file.writeAsBytesSync(List.filled(8192, 65)),
      '11': () => file.writeAsBytesSync(whole.sublist(0, whole.length ~/ 2)),
      '14': () => Process.runSync('chmod', ['000', file.path]),
    };
    for (final MapEntry(key: code, value: damage) in breaks.entries) {
      fill();
      damage();
      expect(await launch(), restored, reason: code);
      expect(names(), {'schritt.db', 'schritt-unlesbar-${day()}.db'}, reason: code);
      expect(store.entries['db_key_of_schritt-unlesbar-${day()}'], 'db_key', reason: code);
    }
  });

  test('ist die alte Datei noch offen, bricht der Start ab und nichts bewegt sich', () async {
    final other = open(file)..execute('BEGIN EXCLUSIVE');
    await expectLater(
      finishSwap(file),
      throwsA(isA<SqliteException>().having((e) => e.resultCode, 'Code', SqlError.SQLITE_BUSY)),
    );
    expect(names(), containsAll(['schritt.db', 'schritt-einspielen.db']));
    other
      ..execute('ROLLBACK')
      ..close();
    expect(await launch(), restored);
  });

  group('vorbereitete Datei unbrauchbar', () {
    final whole = <int>[];
    final breaks = <String, void Function()>{
      'falscher Schlüssel': () => ready.writeAsBytesSync(List.filled(8192, 65)),
      'abgeschnitten': () => ready.writeAsBytesSync(whole.sublist(0, whole.length ~/ 2)),
      'leer': () => ready.writeAsBytesSync([]),
      'Fassung 0': () => open(ready)
        ..execute('PRAGMA user_version = 0')
        ..close(),
    };
    setUp(() => whole.addAll(ready.readAsBytesSync()));
    tearDown(whole.clear);

    test('die alte öffnet, die andere liegt mit Vermerk daneben', () async {
      for (final MapEntry(key: how, value: damage) in breaks.entries) {
        fill();
        store.entries.removeWhere((name, _) => name.startsWith('db_key_of_'));
        damage();
        expect(await finishSwap(file), (key: key, swap: Swap.unusable), reason: how);
        expect(names(), {'schritt.db', 'schritt-nicht-eingespielt-${day()}.db'}, reason: how);
        expect(goal(file), before, reason: how);
        expect(store.entries['db_key_of_schritt-nicht-eingespielt-${day()}'], 'db_key', reason: how);
      }
    });

    test('ist die alte schon beiseite, bleibt alles liegen und es entsteht keine leere Datenbank', () async {
      for (final MapEntry(key: how, value: damage) in breaks.entries) {
        fill(old: false);
        damage();
        await expectLater(finishSwap(file), throwsA(anyOf(isA<WrongKey>(), isA<SqliteException>())), reason: how);
        expect(names(), {'schritt-einspielen.db'}, reason: how);
      }
    });
  });

  test('ist sie nur gerade nicht lesbar, bleibt alles liegen', () async {
    Process.runSync('chmod', ['000', ready.path]);
    await expectLater(finishSwap(file), throwsA(isA<SqliteException>()));
    expect(names(), {'schritt.db', 'schritt-einspielen.db'});
    Process.runSync('chmod', ['600', ready.path]);
    expect(await launch(), restored);
  });

  test('neuer als die App: nichts bewegt sich', () async {
    open(ready)
      ..execute('PRAGMA user_version = 99')
      ..close();
    await expectLater(finishSwap(file), throwsA(isA<NewerData>()));
    expect(names(), {'schritt.db', 'schritt-einspielen.db'});
  });

  test('älter, weil ein Update dazwischenkam: der normale Weg migriert', () async {
    File('test/assets/db/schritt-v1.db').copySync(ready.path);
    await launch();
    final raw = open(file);
    expect(raw.userVersion, AppDb.newest);
    raw.close();
    expect(names(), contains('schritt-vor-v${AppDb.newest}.db'));
  });

  test('Schlüssel fehlt oder ist unlesbar: nichts bewegt sich, kein neuer entsteht', () async {
    store.sealed.add('db_key');
    await expectLater(finishSwap(file), throwsA(isA<KeyUnreadable>()));
    store.entries.clear();
    store.sealed.clear();
    for (final old in [true, false]) {
      fill(old: old);
      await expectLater(finishSwap(file), throwsA(isA<KeyMissing>()));
      expect(ready.existsSync(), isTrue);
      expect(file.existsSync(), old);
    }
    expect(store.entries, isEmpty);
  });

  test('scheitert ein Umbenennen, bricht der Start ab und läuft danach durch', () async {
    for (final blocked in ['schritt-vor-einspielen-${day()}.db', 'schritt.db']) {
      fill(old: blocked != 'schritt.db');
      final way = Directory('${dir.path}/$blocked')..createSync();
      await expectLater(finishSwap(file), throwsA(isA<FileSystemException>()), reason: blocked);
      expect(goal(ready), restored);
      way.deleteSync();
      expect(await launch(), restored);
    }
  });

  group('Neu anfangen', () {
    const states = ['vor dem Tausch', 'mittendrin', 'kurz vor Schluss'];

    void set(String state) {
      fill(old: state == states.first, fresh: state != states.last);
      if (state != states.first) {
        File('${templates.path}/alt.db').copySync('${dir.path}/schritt-vor-einspielen-${day()}.db');
      }
      if (state == states.last) File('${templates.path}/neu.db').copySync(file.path);
      store.entries
        ..clear()
        ..['db_key'] = key;
    }

    // jede Datei daneben geht mit dem Schlüssel auf, den ihr Vermerk nennt
    List<int> kept() => [
      for (final f in dir.listSync().whereType<File>())
        if (f.path.endsWith('.db') && f.path != file.path && f.path != ready.path)
          goal(
            f,
            key:
                store.entries[store.entries['db_key_of_${f.uri.pathSegments.last.replaceAll('.db', '')}'] ?? 'db_key']!,
          ),
    ]..sort();

    test('aus jedem Zustand nach dem Schaltpunkt startet Kriegich leer', () async {
      for (final state in states) {
        set(state);
        await startFresh(file);
        expect(ready.existsSync(), isFalse, reason: state);
        expect(await launch(), 1, reason: state);
        expect(await launch(), 1, reason: state);
        expect(kept(), [before, restored], reason: state);
      }
    });

    test('Abbruch nach jedem Schreibzugriff führt nie in eine Schleife', () async {
      for (final state in states) {
        for (var n = 0; n < 6; n++) {
          set(state);
          store.writesLeft = n;
          var died = false;
          try {
            await startFresh(file);
          } catch (_) {
            died = true;
          }
          store.writesLeft = null;
          if (!died) break;
          // von hier geht es noch einmal genauso
          await startFresh(file);
          expect(await launch(), 1, reason: '$state, $n');
          expect(kept(), [before, restored], reason: '$state, $n');
        }
      }
    });
  });

  test('Reserven gehen nach 30 Tagen, Unlesbares nie', () async {
    fill(fresh: false);
    final now = DateTime(2026, 12, 31, 12);
    void put(String name, {DateTime? changed}) => File('${dir.path}/$name')
      ..writeAsStringSync('x')
      ..setLastModifiedSync(changed ?? DateTime(2020));

    final gone = [
      'schritt-vor-einspielen-2026-11-30.db',
      'schritt-vor-einspielen-2026-11-30.db-journal',
      'schritt-vor-einspielen-2026-11-30-2.db',
      'schritt-vor-einspielen-2026-11-30-rest.db-wal',
    ];
    final stay = [
      'schritt-vor-einspielen-2026-12-02.db',
      'schritt-vor-einspielen-2026-12-02-2.db',
      'schritt-unlesbar-2020-01-01.db',
      'schritt-unlesbar-2020-01-01-2.db',
      'schritt-nicht-eingespielt-2020-01-01.db',
      'schritt.db',
      'schritt-einspielen.db',
    ];
    for (final name in [...gone, ...stay]) {
      put(name);
    }
    put('schritt-vor-v3.db', changed: now.subtract(const Duration(days: 31)));
    put('schritt-vor-v5.db', changed: now.subtract(const Duration(days: 29)));
    await clearReserves(dir, now);
    expect(names(), {...stay, 'schritt-vor-v5.db'});
  });

  test('eine Kopie vor einer Migration verdrängt die Reserve vom Einspielen nicht', () async {
    fill(fresh: false);
    File('${dir.path}/schritt-vor-einspielen-2026-12-20.db')
      ..writeAsStringSync('x')
      ..setLastModifiedSync(DateTime(2026, 12, 20));
    File('${dir.path}/schritt-vor-v5.db')
      ..writeAsStringSync('x')
      ..setLastModifiedSync(DateTime(2026, 12, 21));
    await clearReserves(dir, DateTime(2027, 12, 22));
    expect(names(), {'schritt.db', 'schritt-vor-einspielen-2026-12-20.db', 'schritt-vor-v5.db'});
  });

  test('eine verstellte Uhr löscht nicht die einzige Reserve', () async {
    fill(fresh: false);
    final now = DateTime(2026, 12, 31, 12);
    // beim Tausch ging die Uhr zwei Jahre nach
    final reserve = File('${dir.path}/schritt-vor-einspielen-2024-12-01.db')..writeAsStringSync('x');
    File('${reserve.path}-journal').writeAsStringSync('x');
    File('${dir.path}/schritt-vor-v5.db')
      ..writeAsStringSync('x')
      ..setLastModifiedSync(DateTime(2026, 11));
    reserve.setLastModifiedSync(now.subtract(const Duration(days: 2)));
    await clearReserves(dir, now);
    expect(names(), {
      'schritt.db',
      'schritt-vor-einspielen-2024-12-01.db',
      'schritt-vor-einspielen-2024-12-01.db-journal',
      'schritt-vor-v5.db',
    });
    // und jetzt geht sie zwei Jahre vor
    await clearReserves(dir, now.add(const Duration(days: 730)));
    expect(names(), hasLength(4));
  });
}
