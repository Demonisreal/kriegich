import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/cipher.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/proofs.dart';
import 'package:schritt/src/rust/api/tasks.dart' show RepeatKind;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/store.dart';
import 'package:schritt/sync/tables.dart';
import 'package:sqlite3/sqlite3.dart' show OpenMode, sqlite3;

import 'fake_server.dart';

const key = '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';

Future<void> goal(AppDb db, String day, int stars) =>
    db.into(db.goals).insertOnConflictUpdate(GoalsCompanion.insert(fromDay: day, goal: stars));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late SyncStore store;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  Future<void> phase(String text) => db.customStatement("UPDATE sync_state SET phase = ?, epoch = 'e'", [text]);

  Future<List<(int, String, String)>> outbox() async => [
    for (final row in await db.customSelect('SELECT * FROM outbox ORDER BY n').get())
      (row.read<int>('n'), row.read<String>('tbl'), row.read<String>('row_key')),
  ];

  Future<void> put(String table, Map<String, Object?> row, {String how = 'INSERT'}) => db.customStatement(
    '$how INTO "$table" (${row.keys.map((c) => '"$c"').join(', ')}) VALUES (${List.filled(row.length, '?').join(', ')})',
    [...row.values],
  );

  setUp(() async {
    db = AppDb(NativeDatabase.memory());
    store = SyncStore(db);
    await phase('active');
  });
  tearDown(() => db.close());

  test('Einfügen und Ändern in jeder Tabelle ergibt genau einen Eintrag, auf dem Gerät Bleibendes keinen', () async {
    await db.customStatement('PRAGMA foreign_keys = OFF');
    await db.customStatement('PRAGMA ignore_check_constraints = ON');
    for (final t in syncTables) {
      final row = await someRow(db, t.name, 3);
      await put(t.name, row);
      final [(first, tbl, rowKeyText)] = await outbox();
      expect((tbl, rowKeyText), (t.name, rowKey(t, row)));
      for (final column in row.keys.where((c) => !t.local.contains(c))) {
        await db.customStatement('UPDATE "${t.name}" SET "$column" = "$column" WHERE "${t.pk.first}" = ?', [
          row[t.pk.first],
        ]);
      }
      final [(n, _, again)] = await outbox();
      expect(again, rowKeyText, reason: t.name);
      expect(n, greaterThan(first), reason: t.name);
      await store.settle([n]);
    }
    for (final name in deviceTables.difference({'sync_state', 'outbox'})) {
      await put(name, await someRow(db, name, 3));
      expect(await outbox(), isEmpty, reason: name);
    }
  });

  test('was von den Einstellungen auf dem Handy bleibt, löst nichts aus', () async {
    final local = syncTables.firstWhere((t) => t.name == 'settings').local;
    expect(local, hasLength(14));
    for (final column in local) {
      await db.customStatement('UPDATE settings SET "$column" = "$column"');
    }
    expect(await outbox(), isEmpty);
    await db.savePrefs(const SettingsCompanion(onboarded: Value(true), foodOn: Value(false)));
    expect(await outbox(), [(1, 'settings', '1')]);
  });

  test('zweimal am Tag mit Notiz abgehakt ist eine Zeile und ein Eintrag, Rückgängig ohne Nachweis keiner', () async {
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
    Future<List<String>> sent() async => [
      for (final (_, table, row) in await outbox())
        if (table == 'proofs') row,
    ];
    await db.complete('a', '2026-12-23', 'Europe/Berlin');
    await db.undo('a', '2026-12-23');
    expect(await sent(), isEmpty);
    for (final note in ['Nur kurz', 'Mit Musik']) {
      await db.complete('a', '2026-12-23', 'Europe/Berlin', proof: ProofDraft.note(note));
    }
    expect((await db.select(db.proofs).getSingle()).note, 'Mit Musik');
    expect(await sent(), ['a\u001f2026-12-23']);
  });

  test('ohne Einrichtung zählt nichts, abgemeldet und auf dem alten Handy zählt es weiter', () async {
    for (final (text, count) in [('none', 0), ('signed_out', 1), ('moved', 1), ('active', 1)]) {
      await phase(text);
      await goal(db, '2026-12-23', 5);
      expect(await outbox(), hasLength(count), reason: text);
      await db.customStatement('DELETE FROM outbox');
    }
  });

  test('ein verworfenes Einfügen ergibt keinen Eintrag, ein Rückgängig in der Transaktion auch nicht', () async {
    final med = await db.saveMed(
      const MedsCompanion(name: Value('Mittel A'), perIntake: Value(1), startDay: Value('2026-12-23')),
      [480],
    );
    await db.customStatement('DELETE FROM outbox');
    await db.take(med, '2026-12-23', 480, 1);
    final once = await outbox();
    expect(once, hasLength(1));
    await db.take(med, '2026-12-23', 480, 1);
    expect(await outbox(), once);

    // die Zahl der Treffer kommt weiter vom Befehl, nicht aus dem Trigger
    final id = (await db.select(db.intakes).getSingle()).id;
    expect(await db.undoIntake(id), isTrue);
    expect(await db.undoIntake(id), isFalse);

    final before = await outbox();
    await expectLater(
      db.transaction(() async {
        await goal(db, '2026-12-24', 7);
        throw StateError('abgebrochen');
      }),
      throwsStateError,
    );
    expect(await outbox(), before);
  });

  test('in der verschlüsselten Datei gelten die Trigger, gespeichert sind sie nicht', () async {
    final dir = Directory.systemTemp.createTempSync('schritt_sync_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/schritt.db');
    var real = await AppDb.open(file, key);
    await real.customStatement("UPDATE sync_state SET phase = 'active'");
    await goal(real, '2026-12-23', 5);
    expect(await SyncStore(real).pending(after: 0, limit: 9), [(n: 1, table: 'goals', rowKey: '2026-12-23')]);
    final options = [
      for (final row in await real.customSelect('PRAGMA compile_options').get()) '${row.data.values.first}',
    ];
    // sonst bräuchten so viele Trigger unter Android einen Ordner für Zwischendateien
    expect(options, anyElement(anyOf('TEMP_STORE=2', 'TEMP_STORE=3')));
    await real.close();

    final raw = sqlite3.open(file.path, mode: OpenMode.readOnly);
    unlock(raw, key);
    expect(raw.select("SELECT name FROM sqlite_master WHERE type = 'trigger'"), isEmpty);
    raw.close();
    real = await AppDb.open(file, key);
    await goal(real, '2026-12-24', 5);
    expect(await SyncStore(real).pending(after: 0, limit: 9), hasLength(2));
    await real.close();
  });

  test('alles einreihen: jede Zeile einmal und mit neuer Nummer', () async {
    await goal(db, '2026-12-23', 5);
    final [(old, _, _)] = await outbox();
    await fillAll(db, 2);
    await store.enqueueAll();
    final all = await outbox();
    expect(all.map((e) => e.$1), everyElement(greaterThan(old)));
    var rows = 0;
    for (final t in syncTables) {
      final keys = await store.keys(t);
      rows += keys.length;
      expect(
        {
          for (final (_, tbl, k) in all)
            if (tbl == t.name) k,
        },
        keys,
        reason: t.name,
      );
      if (keys.isNotEmpty) expect((await store.rows(t, keys)).keys.toSet(), keys, reason: t.name);
    }
    expect(all, hasLength(rows));
    expect(rows, greaterThan(5));
  });

  test('die Reihenfolge des ersten Hochladens sagt nichts über die Tabellen', () async {
    await fillAll(db, 20);
    await store.enqueueAll();
    final order = [for (final (_, tbl, _) in await outbox()) tbl];
    var turns = 0;
    for (var i = 1; i < order.length; i++) {
      if (order[i] != order[i - 1]) turns++;
    }
    // nach Tabellen geordnet wären es 81
    expect(turns, greaterThan(order.length * 0.9));
    await store.enqueueAll();
    expect([for (final (_, tbl, _) in await outbox()) tbl], isNot(order));
  });

  test('der Vergleich: bis er durch ist, wartet niemand auf das, was er noch nicht gesehen hat', () async {
    final goals = syncTables.firstWhere((t) => t.name == 'goals');
    Future<List<String>> waiting() async => [for (final p in await store.pending(after: 0, limit: 99)) p.rowKey];
    await phase('none');
    for (final day in ['2026-12-20', '2026-12-21', '2026-12-22']) {
      await goal(db, day, 5);
    }
    await phase('active');
    await goal(db, '2026-12-23', 5);
    await goal(db, '2026-12-24', 5);
    final [first, second] = await outbox();
    await store.stick([second.$1]);

    await store.startCheck();
    expect(await waiting(), ['2026-12-23']);
    expect((await store.waiting()).single.count, 1);
    var state = await store.state();
    expect((state.checking, state.checkCursor), (true, 0));

    // die eine Zeile ändert sich, während ihre Seite gelesen wird
    await goal(db, '2026-12-21', 6);
    await store.sawPage(
      same: {
        goals: ['2026-12-20', '2026-12-21'],
      },
      differs: {
        goals: ['2026-12-22'],
      },
      cursor: 40,
      surplus: 2,
      broken: 1,
    );
    expect((await waiting()).toSet(), {'2026-12-21', '2026-12-22', '2026-12-23'});
    expect((await outbox()).map((e) => e.$3), isNot(contains('2026-12-20')));
    expect((await outbox()).first, first);
    await store.sawPage(same: const {}, differs: const {}, cursor: 50, surplus: 1);
    state = await store.state();
    expect((state.checkCursor, state.surplus, state.broken), (50, 3, 1));

    // Hängendes und alles, was auf dem Server fehlt, ist jetzt dran
    final next = DateTime(2027, 1, 22);
    expect(await store.checked(next: next, cleared: true), greaterThan(1));
    expect(await waiting(), contains('2026-12-24'));
    state = await store.state();
    expect((state.checking, state.checkDue, state.surplus), (false, next, 3));
    await store.startCheck();
    expect((await store.state()).surplus, 0);
  });

  test('Wartendes nach Bereich und App-Tag, Hängendes getrennt', () async {
    await db.customStatement('PRAGMA foreign_keys = OFF');
    Future<void> room(String id, String at) => put('rooms', {'id': id, 'name': 'x', 'position': 0, 'updated_at': at});
    final zone = DateTime(2026, 12, 23, 3).toUtc().toIso8601String();
    await room('a', DateTime(2026, 12, 22, 12).toIso8601String());
    // 03:00 gehört noch zum Tag davor
    await room('b', zone);
    await room('c', DateTime(2026, 12, 23, 12).toUtc().toIso8601String());
    await goal(db, '2026-12-24', 5);
    await put('shops', {
      ...await someRow(db, 'shops', 3),
      'updated_at': DateTime(2026, 12, 23, 12).toUtc().toIso8601String(),
    });
    await store.stick([(await outbox()).last.$1]);
    expect(await store.waiting(), [
      (part: SyncPart.everyday, day: '2026-12-23', stuck: false, count: 1),
      (part: SyncPart.everyday, day: '2026-12-22', stuck: false, count: 2),
      (part: SyncPart.everyday, day: null, stuck: false, count: 1),
      (part: SyncPart.food, day: '2026-12-23', stuck: true, count: 1),
    ]);
  });

  test('Zustand: nur die eigene Epoche ändert ihn, ein Erfolg löscht den Fehler', () async {
    await store.leave(SyncPhase.moved, epoch: 'andere');
    expect((await store.state()).phase, SyncPhase.active);
    final at = DateTime(2026, 12, 23, 14, 32);
    await store.note('offline');
    expect((await store.state()).lastError, 'offline');
    await store.succeeded(at);
    expect((await store.state()).lastOkAt!.isAtSameMomentAs(at), isTrue);
    expect((await store.state()).lastError, isNull);
    await store.recheck(at);
    expect((await store.state()).recheckAt, at);
    await store.recheck(null);
    expect((await store.state()).recheckAt, isNull);
    await store.leave(SyncPhase.signedOut, epoch: 'e');
    expect((await store.state()).phase, SyncPhase.signedOut);
  });

  test('gefüllte Datenbank: so lange dauern Trigger und Einreihen', () async {
    final dir = Directory.systemTemp.createTempSync('schritt_sync_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final real = await AppDb.open(File('${dir.path}/schritt.db'), key);
    addTearDown(real.close);
    await fillAll(real, 400);
    for (final t in await real.customSelect("SELECT name FROM temp.sqlite_master WHERE type = 'trigger'").get()) {
      await real.customStatement('DROP TRIGGER temp."${t.read<String>('name')}"');
    }

    final watch = Stopwatch()..start();
    int lap() {
      final ms = watch.elapsedMilliseconds;
      watch.reset();
      return ms;
    }

    Future<void> rooms(int from) async {
      for (var i = 0; i < 500; i++) {
        await real.customStatement('INSERT INTO rooms (id, name, position, updated_at) VALUES (?, ?, 0, ?)', [
          'neu-$from-$i',
          'x',
          '2026-12-23T10:00:00.000Z',
        ]);
      }
    }

    await rooms(0);
    final plain = lap();
    await SyncStore(real).installTriggers();
    final triggers = lap();
    await rooms(1);
    final off = lap();
    await real.customStatement("UPDATE sync_state SET phase = 'active'");
    lap();
    await rooms(2);
    final on = lap();
    await SyncStore(real).enqueueAll();
    final queue = lap();
    final count = (await real.customSelect('SELECT count(*) AS n FROM outbox').getSingle()).read<int>('n');
    lap();
    final waiting = await SyncStore(real).waiting();
    final list = lap();
    expect(waiting.fold(0, (sum, w) => sum + w.count), count);
    expect(count, greaterThan(25000));
    // ignore: avoid_print
    print(
      'Trigger $triggers ms, $count Zeilen einreihen $queue ms, Liste $list ms, '
      '500 Einfügungen ohne $plain, mit Triggern aus $off, an $on ms',
    );
  });

  test('ein echter Eintrag steht mit seinem Bereich in der Liste', () async {
    await db.saveTask(
      TasksCompanion(
        title: const Value('Müll'),
        repeatKind: const Value(RepeatKind.daily),
        startDay: Value(await db.today()),
      ),
      const [],
    );
    expect({for (final (_, tbl, _) in await outbox()) tbl}, containsAll(['tasks', 'task_rules']));
    expect((await store.waiting()).map((w) => w.part).toSet(), {SyncPart.everyday});
  });
}
