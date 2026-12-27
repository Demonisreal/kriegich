import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show DebugPrintCallback, debugPrint;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/data/key.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart';
import 'package:schritt/sync/sealer.dart';
import 'package:schritt/sync/store.dart';
import 'package:schritt/sync/sync.dart';
import 'package:schritt/sync/tables.dart';

import 'fake_server.dart';
import 'keystore.dart';

final master = Uint8List.fromList(List.filled(32, 7));

SyncTable table(String name) => syncTables.firstWhere((t) => t.name == name);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const sealer = RustSealer();
  late AppDb db;
  late FakeServer server;
  late Syncer syncer;
  late SyncStore store;
  late Keystore keys;
  late Account account;
  late DateTime now;
  late List<String> logs;
  late DebugPrintCallback printed;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  Future<String> claim(Account by) async => (await by.authed(
    (a) => server.claim(a, ClaimReq(epoch: server.epoch, keyCheck: server.keyCheck!, cursor: server.lastSeq)),
  )).epoch;

  Future<void> signIn() async {
    await account.login('', '');
    await account.keep();
    await db.customStatement("UPDATE sync_state SET phase = 'active', slot = 1, epoch = ?", [await claim(account)]);
  }

  Future<void> otherPhone() async {
    final other = Account(server);
    await other.login('', '');
    await claim(other);
  }

  setUp(() async {
    db = AppDb(NativeDatabase.memory());
    keys = Keystore()..plugIn();
    expect(await newSyncKey(master), 1);
    server = FakeServer(sealer.keyCheck(master));
    now = DateTime(2026, 12, 23, 14, 32);
    account = Account(server, now: () => now, pauses: const []);
    await signIn();
    syncer = Syncer(db, account, server, sealer, now: () => now);
    store = syncer.store;
    logs = [];
    printed = debugPrint;
    debugPrint = (text, {wrapWidth}) => logs.add(text ?? '');
  });
  tearDown(() async {
    debugPrint = printed;
    syncer.held = true;
    await syncer.idle;
    await db.close();
    keys.unplug();
  });

  // einmal alles gesendet, danach zählt nur noch, was der Test tut
  Future<void> settled() async {
    expect(await syncer.run(), SyncEnd.done);
    expect(await store.pending(after: 0, limit: 1), isEmpty);
    server.pushes.clear();
    server.pulls.clear();
    logs.clear();
  }

  Future<int> waiting() async => (await store.waiting()).fold<int>(0, (sum, w) => sum + w.count);

  Future<Map<String, Object?>?> onServer(String name, String rowKey) async {
    final record = server.records[serverId(sealer, master, table(name), rowKey)];
    if (record == null) return null;
    final [opened] = await sealer.openMany(master, [
      SealItem(table: name, id: record.id, deleted: record.deleted, body: record.sealed),
    ]);
    expect(opened.ok, isTrue);
    return jsonDecode(opened.body) as Map<String, Object?>;
  }

  // je Tabelle liegt genau das auf dem Server, was auf dem Handy steht
  Future<void> expectSame() async {
    var rows = 0;
    for (final t in syncTables) {
      final mine = await store.rows(t, await store.keys(t));
      rows += mine.length;
      for (final MapEntry(key: rowKey, value: row) in mine.entries) {
        final there = await onServer(t.name, rowKey);
        expect(there == null ? null : rowOf(t, there), rowOf(t, row), reason: t.name);
      }
    }
    final mark = sealer.tableTag(master, openMark);
    expect(server.records.values.where((r) => !r.deleted && r.tbl != mark), hasLength(rows));
  }

  Future<void> goal(String day, int stars) =>
      db.into(db.goals).insertOnConflictUpdate(GoalsCompanion.insert(fromDay: day, goal: stars));

  Future<String> room(String id, {String name = 'Küche'}) async {
    await db.customStatement('INSERT INTO rooms (id, name, position, updated_at) VALUES (?, ?, 0, ?)', [
      id,
      name,
      '2026-12-23T10:00:00.000Z',
    ]);
    return id;
  }

  Future<void> rooms(int count, {String name = 'Küche'}) => db.transaction(() async {
    for (var i = 0; i < count; i++) {
      await room('raum-$i', name: name);
    }
  });

  group('Senden', () {
    test('der erste Lauf bringt jede Zeile auf den Server, der zweite fragt nur nach dem Schreibrecht', () async {
      expect(await syncer.run(), SyncEnd.done);
      await expectSame();
      final state = await store.state();
      expect(state.lastOkAt!.isAtSameMomentAs(now), isTrue);
      expect(state.lastError, isNull);
      expect(state.checkDue, now.add(const Duration(days: 30)));

      server.pushes.clear();
      server.pulls.clear();
      final seq = server.lastSeq;
      expect(await syncer.run(), SyncEnd.done);
      expect(server.pushes.single.changes, isEmpty);
      expect(server.pulls, isEmpty);
      expect(server.lastSeq, seq);
    });

    test('immer keyed und ohne Basis, Tabelle und ID nie im Klartext', () async {
      await syncer.run();
      final sent = [for (final push in server.pushes) ...push.changes];
      expect(sent, isNotEmpty);
      for (final c in sent) {
        expect((c.keyed, c.base, c.deleted), (true, 0, false));
        expect(c.tbl, startsWith('~'));
        for (final t in syncTables) {
          expect(await store.keys(t), isNot(contains(c.id)));
        }
      }
      final there = (await onServer('settings', '1'))!;
      expect(there['_v'], db.schemaVersion);
      expect(there.keys.toSet().intersection(table('settings').local), isEmpty);
    });

    test('Einnahme doppelt getippt, zurückgenommen, Zeit verschoben: je Zeile ein Datensatz', () async {
      final day = await db.today();
      final med = await db.saveMed(
        MedsCompanion(name: const Value('Mittel A'), perIntake: const Value(1), startDay: Value(day)),
        [480],
      );
      await settled();
      await Future.wait([db.take(med, day, 480, 1), db.take(med, day, 480, 1)]);
      await syncer.run();
      final [row] = await db.select(db.intakes).get();
      await expectSame();

      await db.saveMed(MedsCompanion(id: Value(med)), [540]);
      expect((await db.select(db.intakes).getSingle()).slotMin, 540);
      await syncer.run();
      expect((await onServer('intakes', row.id))!['slot_min'], 540);
      await expectSame();

      await db.undoIntake(row.id);
      await syncer.run();
      expect((await onServer('intakes', row.id))!['deleted_at'], isNotNull);
      await db.take(med, day, 540, 1);
      await syncer.run();
      await expectSame();
      final tag = sealer.tableTag(master, 'intakes');
      expect(server.records.values.where((r) => r.tbl == tag), hasLength(2));
    });

    test('ein Bon-Name mit neuem Schlüssel bleibt ein Datensatz', () async {
      await db
          .into(db.receiptNames)
          .insert(
            ReceiptNamesCompanion.insert(
              id: 'n1',
              shopKey: 'markt',
              rawKey: 'bio milch',
              skip: const Value(true),
              updatedAt: now,
            ),
          );
      await settled();
      // so vergisst die App den gelernten Text
      await (db.update(db.receiptNames)..where((n) => n.id.equals('n1'))).write(
        ReceiptNamesCompanion(rawKey: const Value('n1'), skip: const Value(false), deletedAt: Value(now)),
      );
      await syncer.run();
      expect(server.pushes.single.changes, hasLength(1));
      expect((await onServer('receipt_names', 'n1'))!['raw_key'], 'n1');
      await expectSame();
    });

    test('Antwort verloren: der Eintrag bleibt und geht noch einmal', () async {
      await settled();
      await goal('2026-12-23', 5);
      server.loseAnswers = 1;
      expect(await syncer.run(), SyncEnd.offline);
      expect(await waiting(), 1);
      expect((await store.state()).lastError, 'offline');
      expect(await syncer.run(), SyncEnd.done);
      expect(await waiting(), 0);
      expect((await store.state()).lastError, isNull);
      await expectSame();
    });

    test('Änderung während des Sendens: die Bestätigung löscht nur die alte Nummer', () async {
      await settled();
      await goal('2026-12-23', 5);
      final seen = <int>[];
      server.beforeAnswer = (req) async {
        if (req.changes.isEmpty) return;
        seen.add((await onServer('goals', '2026-12-23'))!['goal']! as int);
        if (seen.length == 1) await goal('2026-12-23', 6);
      };
      expect(await syncer.run(), SyncEnd.done);
      expect(seen, [5, 6]);
      expect(await waiting(), 0);
      await expectSame();
    });

    test('Abgelehntes hängt, der Rest geht weiter, eine Änderung gibt die nächste Gelegenheit', () async {
      await settled();
      await rooms(3);
      final bad = serverId(sealer, master, table('rooms'), 'raum-1');
      server.refuse = (c) => c.id == bad;
      expect(await syncer.run(), SyncEnd.done);
      expect(await onServer('rooms', 'raum-0'), isNotNull);
      expect(await onServer('rooms', 'raum-2'), isNotNull);
      expect((await store.waiting()).single.stuck, isTrue);

      server.pushes.clear();
      await syncer.run();
      expect(server.pushes.single.changes, isEmpty);
      server.refuse = null;
      await db.customStatement("UPDATE rooms SET name = 'Bad' WHERE id = 'raum-1'");
      await syncer.run();
      expect(await waiting(), 0);
      await expectSame();
    });

    test('was sich nicht verpacken lässt, hängt allein', () async {
      await settled();
      await db.customStatement(
        "INSERT INTO groceries (id, name, kind, kcal100, updated_at) VALUES ('g', 'Mehl', 'food', 9e999, '2026-12-23T10:00:00.000Z')",
      );
      await room('klein');
      expect(await syncer.run(), SyncEnd.done);
      expect(await onServer('rooms', 'klein'), isNotNull);
      expect((await store.waiting()).single, (part: SyncPart.food, day: '2026-12-23', stuck: true, count: 1));
    });

    test('zu großer Inhalt hängt, genau an der Grenze geht er', () async {
      await settled();
      await room('grenze', name: '');
      final spare =
          bodyMax -
          utf8
              .encode(
                jsonEncode(
                  bodyOf(
                    table('rooms'),
                    (await store.rows(table('rooms'), ['grenze'])).values.single,
                    db.schemaVersion,
                  ),
                ),
              )
              .length;
      await db.customStatement("UPDATE rooms SET name = ? WHERE id = 'grenze'", ['a' * spare]);
      await room('drüber', name: 'a' * (spare + 1));
      await room('klein');
      expect(await syncer.run(), SyncEnd.done);
      expect(await onServer('rooms', 'grenze'), isNotNull);
      expect(await onServer('rooms', 'klein'), isNotNull);
      expect(await onServer('rooms', 'drüber'), isNull);
      final over = serverId(sealer, master, table('rooms'), 'drüber');
      expect([for (final push in server.pushes) ...push.changes.map((c) => c.id)], isNot(contains(over)));
      expect((await store.waiting()).single, (part: SyncPart.everyday, day: '2026-12-23', stuck: true, count: 1));
    });

    test('Stapel bleiben unter 200 Einträgen und 1,5 MiB, bei 413 wird halbiert', () async {
      await settled();
      await rooms(450);
      await syncer.run();
      expect([for (final push in server.pushes) push.changes.length], [1, 200, 200, 50, 1]);

      server.pushes.clear();
      await db.customStatement("UPDATE rooms SET name = ? WHERE id IN ('raum-1','raum-2')", ['b' * 40000]);
      await db.customStatement("UPDATE rooms SET name = ? WHERE id > 'raum-3'", ['b' * 20000]);
      await syncer.run();
      for (final push in server.pushes) {
        expect(push.changes.fold(0, (sum, c) => sum + c.sealed.length), lessThanOrEqualTo(3 << 19));
      }
      expect(server.pushes.length, greaterThan(3));

      server.callMax = 40000;
      await db.customStatement("UPDATE rooms SET name = 'c' WHERE id < 'raum-3'");
      await room('allein', name: 'd' * 50000);
      expect(await syncer.run(), SyncEnd.done);
      expect((await onServer('rooms', 'raum-1'))!['name'], 'c');
      expect((await store.waiting()).single, (part: SyncPart.everyday, day: '2026-12-23', stuck: true, count: 1));
    });

    test('der Vermerk über Fehlendes: vor einem großen Lauf und danach, bei Kleinem nie', () async {
      Future<List<Object?>> marks() async {
        final tag = sealer.tableTag(master, openMark);
        final sent = [for (final push in server.pushes) ...push.changes.where((c) => c.tbl == tag)];
        final opened = await sealer.openMany(master, [
          for (final c in sent) SealItem(table: openMark, id: c.id, deleted: false, body: c.sealed),
        ]);
        return [for (final o in opened) (jsonDecode(o.body) as Map<String, Object?>)['open']];
      }

      await settled();
      await rooms(16);
      expect(await syncer.run(), SyncEnd.done);
      expect(await marks(), isEmpty);
      expect(server.pushes, hasLength(1));

      await db.customStatement("UPDATE rooms SET name = 'anders'");
      final all = await waiting();
      server.pushes.clear();
      for (var i = 0; i < 20; i++) {
        await room('neu-$i');
      }
      expect(await syncer.run(), SyncEnd.done);
      expect(await marks(), [all + 20, 0]);
      expect(server.pushes.first.changes, hasLength(1));

      // eine Zeile, die der Server nicht nimmt, bleibt vermerkt, sonst geht nichts zusätzlich hinaus
      server.pushes.clear();
      await room('groß', name: 'x' * 70000);
      expect(await syncer.run(), SyncEnd.done);
      expect(await marks(), [1]);
      server.pushes.clear();
      await room('klein');
      expect(await syncer.run(), SyncEnd.done);
      expect(await marks(), isEmpty);
      await db.customStatement("UPDATE rooms SET name = 'kurz' WHERE id = 'groß'");
      expect(await syncer.run(), SyncEnd.done);
      expect(await marks(), [0]);
    });

    test('ging der Vermerk verloren oder kam ein alter verspätet an, geht er neu hinaus', () async {
      await settled();
      final id = sealer.keyId(master, openMark, const ['1']);
      server.records.remove(id);
      now = now.add(const Duration(days: 31));
      expect(await syncer.run(), SyncEnd.done);
      expect(server.records, contains(id));

      final answers = [true, false];
      server.beforeAnswer = (req) async {
        if (req.changes.length == 1 && req.changes.single.id == id && answers.removeAt(0)) throw const Offline();
      };
      await rooms(30);
      expect(await syncer.run(), SyncEnd.offline);
      expect((await store.state()).announced, isNull);
      server.beforeAnswer = null;
      expect(await syncer.run(), SyncEnd.done);
      expect((await store.state()).announced, 0);
    });

    test('fehlt die Zeile, bleibt der Datensatz auf dem Server', () async {
      await room('weg', name: 'Geheimes');
      await settled();
      await db.customStatement("UPDATE rooms SET name = 'Noch geheimer' WHERE id = 'weg'");
      await db.customStatement("DELETE FROM rooms WHERE id = 'weg'");
      expect(await syncer.run(), SyncEnd.done);
      expect(await store.pending(after: 0, limit: 9), isEmpty);
      expect((await onServer('rooms', 'weg'))!['name'], 'Geheimes');
      expect([for (final push in server.pushes) ...push.changes], isEmpty);
      expect(logs, ['Abgleich: rooms, 1 Einträge ohne Zeile']);
    });
  });

  group('Zustände', () {
    test('angehalten unterwegs: der alte Stand kommt nie nach dem neuen an', () async {
      await settled();
      final free = Completer<void>();
      server.beforeWrite = (req) => req.changes.isEmpty ? Future.value() : free.future;
      await goal('2026-12-23', 5);
      final first = syncer.run();
      while (server.pushes.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      server.beforeWrite = null;
      syncer.held = true;
      expect(await first.timeout(const Duration(seconds: 5)), SyncEnd.held);
      await goal('2026-12-23', 6);
      syncer.held = false;
      final second = syncer.run();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(server.pushes, hasLength(1));
      // auch jetzt wartet Anhalten nicht
      syncer.held = true;
      expect(await second.timeout(const Duration(seconds: 5)), SyncEnd.held);
      syncer.held = false;
      final third = syncer.run();
      free.complete();
      expect(await third, SyncEnd.done);
      expect((await onServer('goals', '2026-12-23'))!['goal'], 6);
      await expectSame();
    });

    test('kommt ein verloren geglaubter Aufruf erst nach dem nächsten an, fällt es auf', () async {
      await settled();
      await db.customStatement('UPDATE sync_state SET check_due = 0');
      await settled();
      await goal('2026-12-23', 5);
      server.strand = 1;
      expect(await syncer.run(), SyncEnd.offline);
      await goal('2026-12-23', 6);
      expect(await syncer.run(), SyncEnd.done);
      await server.arrive();
      expect((await onServer('goals', '2026-12-23'))!['goal'], 5);
      now = now.add(const Duration(minutes: 11));
      server.pulls.clear();
      expect(await syncer.run(), SyncEnd.done);
      expect((await onServer('goals', '2026-12-23'))!['goal'], 6);
      await expectSame();
      // nur was seit dem letzten Vergleich dazukam
      expect(server.pulls.first.cursor, greaterThan(0));
      server.pulls.clear();
      now = now.add(const Duration(minutes: 11));
      await syncer.run();
      expect(server.pulls, isEmpty);
    });

    test('verlorene Antwort auf ein neues Token: der nächste Lauf geht weiter, die Sitzung bleibt', () async {
      await settled();
      await goal('2026-12-23', 5);
      now = now.add(const Duration(hours: 1));
      server.loseTokens = 1;
      expect(await syncer.run(), SyncEnd.offline);
      expect(await syncer.run(), SyncEnd.done);
      await expectSame();
    });

    test('offline und Serverfehler: nichts geht verloren, der Abstand wächst bis 15 Minuten', () async {
      await settled();
      await goal('2026-12-23', 5);
      final steps = <int>[];
      for (final fault in [
        const Offline(),
        const ApiError('internal'),
        const ApiError('too_many'),
        const ApiError('internal'),
        const Offline(),
        const Offline(),
        const Offline(),
      ]) {
        server.faults.add(fault);
        expect(await syncer.run(), SyncEnd.offline);
        steps.add(syncer.retryIn!.inSeconds);
      }
      expect(steps, [30, 60, 120, 240, 480, 900, 900]);
      expect(await waiting(), 1);
      server.faults.add(const ApiError('too_many', Duration(seconds: 540)));
      expect(await syncer.run(), SyncEnd.offline);
      expect(await syncer.run(), SyncEnd.done);
      expect(syncer.retryIn, isNull);
      server.faults.add(const ApiError('too_many', Duration(seconds: 540)));
      await syncer.run();
      expect(syncer.retryIn!.inSeconds, 540);
    });

    test('was nichts mit dem Netz zu tun hat, heißt nicht offline', () async {
      await settled();
      await goal('2026-12-23', 5);
      for (final code in ['bad_request', 'not_found', 'garbled', 'spaeter_erfunden']) {
        server.faults.add(ApiError(code));
        expect(await syncer.run(), SyncEnd.refused, reason: code);
        expect(syncer.retryIn, isNotNull);
        expect((await store.state()).lastError, 'refused');
        expect(await waiting(), 1);
      }
      expect(await syncer.run(), SyncEnd.done);
      expect((await store.state()).lastError, isNull);
    });

    test('ein anderes Handy hat übernommen: moved, sendet nicht mehr, zählt weiter', () async {
      await settled();
      await otherPhone();
      final seq = server.lastSeq;
      await goal('2026-12-23', 5);
      expect(await syncer.run(), SyncEnd.moved);
      expect((await store.state()).phase, SyncPhase.moved);
      await goal('2026-12-24', 5);
      server.pushes.clear();
      expect(await syncer.run(), SyncEnd.off);
      expect(server.pushes, isEmpty);
      expect(await waiting(), 2);
      expect(server.lastSeq, seq);
    });

    test('die Übernahme fällt auch ohne Änderung, vor dem Vollvergleich und mitten darin auf', () async {
      for (final during in [null, 'davor', 'mittendrin']) {
        await signIn();
        await settled();
        if (during != null) await db.customStatement('UPDATE sync_state SET check_due = 1');
        if (during == 'mittendrin') {
          server.beforePage = (_) async {
            server.beforePage = null;
            await otherPhone();
          };
        } else {
          await otherPhone();
        }
        expect(await syncer.run(), SyncEnd.moved, reason: during);
        expect((await store.state()).phase, SyncPhase.moved);
      }
    });

    test('neue Epoche, anderer Schlüssel und beendete Sitzung melden ab, der Ausgang bleibt', () async {
      await settled();
      await goal('2026-12-23', 5);
      final check = server.keyCheck;
      for (final change in <FutureOr<void> Function()>[
        // die Antwort auf die eigene Übernahme ging verloren
        () => claim(account),
        () => server.keyCheck = 'anderer',
        server.newEpoch,
        () => server.faults.add(const ApiError('refresh_invalid')),
      ]) {
        await change();
        expect(await syncer.run(), SyncEnd.signedOut);
        expect((await store.state()).phase, SyncPhase.signedOut);
        expect(await waiting(), 1);
        server.keyCheck = check;
        await signIn();
      }
      expect(await syncer.run(), SyncEnd.done);
    });

    test('neu angemeldet ohne claim darf auch dasselbe Handy nicht senden', () async {
      await settled();
      await account.login('', '');
      await account.keep();
      expect(await syncer.run(), SyncEnd.moved);
      server.newEpoch();
      expect(server.writer, isNotNull);
    });

    test('eine Anmeldung während des Laufs wird nicht wieder abgemeldet', () async {
      await settled();
      await goal('2026-12-23', 5);
      await claim(account);
      final running = syncer.run();
      await Future<void>.delayed(Duration.zero);
      await db.customStatement("UPDATE sync_state SET epoch = 'neu'");
      await running;
      expect((await store.state()).phase, SyncPhase.active);
    });

    test('abgelaufenes Token: einmal frisch holen und weiter', () async {
      await settled();
      await goal('2026-12-23', 5);
      server.expireAccess();
      expect(await syncer.run(), SyncEnd.done);
      expect(server.pushes, hasLength(2));
      expect(await waiting(), 0);
    });

    test('Schlüssel nicht lesbar: kein Aufruf', () async {
      await settled();
      for (final gone in [false, true]) {
        gone ? keys.entries.remove('sync_key_1') : keys.sealed.add('sync_key_1');
        expect(await syncer.run(), SyncEnd.keyUnreadable);
        keys.sealed.clear();
      }
      expect((await store.state()).phase, SyncPhase.active);
      expect(server.pushes, isEmpty);
      expect((await store.state()).lastError, 'key');
    });

    test('nicht eingerichtet und angehalten: kein Aufruf', () async {
      await db.customStatement("UPDATE sync_state SET phase = 'none'");
      expect(await syncer.run(), SyncEnd.off);
      await db.customStatement("UPDATE sync_state SET phase = 'active'");
      syncer.held = true;
      expect(await syncer.run(), SyncEnd.held);
      expect(server.pushes, isEmpty);
      syncer.held = false;
      expect(await syncer.run(), SyncEnd.done);
    });

    test('Anhalten wartet nicht auf das Netz und verliert nichts', () async {
      await settled();
      await goal('2026-12-23', 5);
      final hangs = Completer<void>();
      server.beforeAnswer = (_) => hangs.future;
      final running = syncer.run();
      while (server.pushes.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      syncer.held = true;
      expect(await running.timeout(const Duration(seconds: 5)), SyncEnd.held);
      expect(await waiting(), 1);
      hangs.complete();
      server.beforeAnswer = null;
      syncer.held = false;
      expect(await syncer.run(), SyncEnd.done);
      await expectSame();
    });

    test('nie zwei Läufe zugleich, wer dazwischenruft, bekommt einen danach', () async {
      await settled();
      await goal('2026-12-23', 5);
      var inside = 0, most = 0;
      server.beforeAnswer = (_) async {
        most = most < ++inside ? inside : most;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        inside--;
      };
      final first = syncer.run();
      await Future<void>.delayed(Duration.zero);
      final second = syncer.run(), third = syncer.run();
      expect(identical(second, third), isTrue);
      expect(
        await Future.wait([first, second, third, syncer.compare(master, server.epoch).then((_) => SyncEnd.done)]),
        everyElement(SyncEnd.done),
      );
      expect(most, 1);
      expect(server.pushes, hasLength(2));
    });

    test('ein unerwarteter Fehler steht nur mit Art im Log', () async {
      await settled();
      await goal('2026-12-23', 5);
      server.faults.add(const FormatException('Geheimes'));
      expect(await syncer.run(), SyncEnd.failed);
      expect(logs, ['Abgleich: FormatException']);
      expect((await store.state()).lastError, 'failed');
    });
  });

  group('Vollvergleich', () {
    // an Triggern und Ausgang vorbei, wie es eine Umstellung tut
    Future<void> quietly(String sql) async {
      await db.customStatement("UPDATE sync_state SET phase = 'none'");
      await db.customStatement(sql);
      await db.customStatement("UPDATE sync_state SET phase = 'active', check_due = 1");
    }

    test('was wartet, geht vor dem Vergleich hinaus, auch wenn er abbricht', () async {
      for (final fault in [const Offline(), const NewerRecords()]) {
        await settled();
        await db.customStatement('UPDATE sync_state SET check_due = 1');
        await goal('2026-12-23', fault is Offline ? 5 : 6);
        server.beforePage = (_) => throw fault;
        await syncer.run();
        server.beforePage = null;
        expect(await waiting(), 0);
        await expectSame();
      }
    });

    test('immer nur eine Seite weit gekommen: irgendwann ist er trotzdem durch', () async {
      await rooms(1700);
      await settled();
      await quietly("UPDATE rooms SET name = 'Bad' WHERE id IN ('raum-3', 'raum-1600')");
      await quietly("INSERT INTO rooms SELECT 'neu', name, position, updated_at, deleted_at FROM rooms LIMIT 1");
      var visits = 0;
      while (server.pulls.isEmpty || (await store.state()).checkDue.isBefore(now)) {
        expect(++visits, lessThan(12));
        var pages = 0;
        server.beforePage = (_) async {
          if (++pages > 1) throw const Offline();
        };
        await syncer.run();
        // so geht die App zu und wieder auf
        syncer = Syncer(db, account, server, sealer, now: () => now);
      }
      expect(visits, greaterThan(2));
      server.beforePage = null;
      expect(await syncer.run(), SyncEnd.done);
      await expectSame();
    });

    test('war die Uhr einmal vorgestellt, ist er trotzdem fällig', () async {
      await settled();
      final real = now;
      now = now.add(const Duration(days: 900));
      await db.customStatement('UPDATE sync_state SET check_due = 1');
      await syncer.run();
      now = real;
      server.pulls.clear();
      await syncer.run();
      expect(server.pulls, isNotEmpty);
      expect((await store.state()).checkDue, now.add(const Duration(days: 30)));
    });

    test('was fehlt oder abweicht, geht hinaus, der Rest nicht', () async {
      await rooms(4);
      await settled();
      await quietly("UPDATE rooms SET name = 'Bad' WHERE id = 'raum-1'");
      server.records.remove(serverId(sealer, master, table('rooms'), 'raum-2'));
      expect(await syncer.run(), SyncEnd.done);
      expect(syncer.compared, (queued: 2, surplus: 0, broken: 0));
      expect([for (final push in server.pushes) ...push.changes], hasLength(2));
      await expectSame();
      expect((await store.state()).checkDue, now.add(const Duration(days: 30)));
    });

    test('fällig nach 30 Tagen, vorher nicht', () async {
      await settled();
      now = now.add(const Duration(days: 29));
      await syncer.run();
      expect(server.pulls, isEmpty);
      now = now.add(const Duration(days: 1));
      await syncer.run();
      expect(server.pulls, hasLength(1));
    });

    test('nur auf dem Server: ohne Frage nur gemeldet, nach der Frage als gelöscht markiert', () async {
      await rooms(3);
      await settled();
      await quietly("DELETE FROM rooms WHERE id = 'raum-1'");
      final seq = server.lastSeq;
      expect(await syncer.run(), SyncEnd.done);
      expect(syncer.compared, (queued: 0, surplus: 1, broken: 0));
      expect(server.lastSeq, seq);
      expect((await store.state()).surplus, 1);

      final was = (await onServer('rooms', 'raum-1'))!;
      await db.customStatement('UPDATE sync_state SET clearing = 1, check_due = 0');
      expect(await syncer.run(), SyncEnd.done);
      expect(syncer.compared, (queued: 0, surplus: 0, broken: 0));
      expect((await store.state()).clearing, isFalse);
      expect(server.records[serverId(sealer, master, table('rooms'), 'raum-1')]!.deleted, isTrue);
      expect(await onServer('rooms', 'raum-1'), {...was, '_gone': 1});
      await expectSame();
      expect((await syncer.compare(master, server.epoch)).surplus, 0);

      // kommt die Zeile zurück, lebt auch der Datensatz wieder
      await quietly("INSERT INTO rooms SELECT 'raum-1', name, position, updated_at, deleted_at FROM rooms LIMIT 1");
      expect(await syncer.run(), SyncEnd.done);
      await expectSame();
    });

    test('mehrere Seiten, und nach einer Störung mittendrin geht jede Zeile nur einmal hinaus', () async {
      await rooms(1100);
      await settled();
      await quietly("UPDATE rooms SET name = 'Bad'");
      server.faults.addAll([null, null, null, const Offline()]);
      expect(await syncer.run(), SyncEnd.offline);
      final found = await waiting();
      expect(found, inExclusiveRange(500, 1100));
      final from = (await store.state()).checkCursor;
      expect(await syncer.run(), SyncEnd.done);
      expect(server.pulls.last.cursor, greaterThanOrEqualTo(from));
      // dazu der Vermerk: vor den Funden der ersten Seiten, vor dem Rest und am Ende
      expect([for (final push in server.pushes) ...push.changes], hasLength(1100 + 3));
      await expectSame();
    });

    test('ohne Zeile auf dem Handy nicht zu öffnen, mit Zeile neu gesendet', () async {
      await rooms(2);
      await settled();
      for (final id in ['raum-0', 'raum-1']) {
        final record = server.records[serverId(sealer, master, table('rooms'), id)]!;
        server.records[record.id] = Record(
          tbl: record.tbl,
          id: record.id,
          version: 1,
          seq: record.seq,
          deleted: false,
          sealed: base64.encode([...base64.decode(record.sealed)]..[5] ^= 1),
        );
      }
      await quietly("DELETE FROM rooms WHERE id = 'raum-1'");
      expect(await syncer.compare(master, server.epoch), (queued: 1, surplus: 0, broken: 1));
      expect((await store.state()).broken, 1);

      // nur nach der Frage: der alte Umschlag bleibt im Datensatz, zählt aber nicht mehr
      final id = serverId(sealer, master, table('rooms'), 'raum-1');
      final was = server.records[id]!.sealed;
      await db.customStatement('UPDATE sync_state SET clearing = 1, check_due = 0');
      expect(await syncer.run(), SyncEnd.done);
      final now = server.records[id]!;
      final [opened] = await sealer.openMany(master, [
        SealItem(table: 'rooms', id: id, deleted: now.deleted, body: now.sealed),
      ]);
      expect(now.deleted, isTrue);
      expect(jsonDecode(opened.body), {'_gone': 1, '_lost': was});
      expect(await syncer.compare(master, server.epoch), (queued: 0, surplus: 0, broken: 0));
      await expectSame();
    });

    test('ein vertauschter Inhalt gilt als nicht zu öffnen', () async {
      await rooms(1);
      await settled();
      final id = serverId(sealer, master, table('rooms'), 'raum-0');
      final body = jsonEncode({...(await onServer('rooms', 'raum-0'))!, 'id': 'raum-9'});
      final [sealed] = await sealer.sealMany(master, [SealItem(table: 'rooms', id: id, deleted: false, body: body)]);
      final was = server.records[id]!;
      server.records[id] = Record(tbl: was.tbl, id: id, version: 1, seq: was.seq, deleted: false, sealed: sealed);
      expect(await syncer.compare(master, server.epoch), (queued: 1, surplus: 0, broken: 0));
    });

    test('Einträge aus einer neueren Fassung: nichts wird geändert', () async {
      await rooms(1);
      await settled();
      await quietly("UPDATE rooms SET name = 'Bad'");
      final id = serverId(sealer, master, table('rooms'), 'raum-0');
      final was = server.records[id]!;
      final body = jsonEncode({...(await onServer('rooms', 'raum-0'))!, '_v': db.schemaVersion + 1});
      final [sealed] = await sealer.sealMany(master, [SealItem(table: 'rooms', id: id, deleted: false, body: body)]);
      for (final record in [
        Record(tbl: was.tbl, id: id, version: 2, seq: was.seq, deleted: false, sealed: sealed),
        Record(tbl: '~AAAAAAAAAAAAAAAA', id: id, version: 2, seq: was.seq, deleted: false, sealed: was.sealed),
      ]) {
        server.records[id] = record;
        final seq = server.lastSeq;
        expect(await syncer.run(), SyncEnd.newer);
        expect((await store.state()).lastError, 'newer');
        expect(server.lastSeq, seq);
        expect(await store.pending(after: 0, limit: 9), isEmpty);
      }
    });

    test('nach dem Zurücksetzen auf dem Server geht alles neu hinaus', () async {
      await rooms(3);
      await settled();
      server.resetKeys();
      server.keyCheck = sealer.keyCheck(master);
      await signIn();
      await db.customStatement('UPDATE sync_state SET check_due = 1');
      expect(await syncer.run(), SyncEnd.done);
      await expectSame();
    });
  });

  test('gefüllte Datenbank: erster Lauf und Vollvergleich', () async {
    await db.customStatement("UPDATE sync_state SET phase = 'none'");
    await fillAll(db, 100);
    await db.customStatement("UPDATE sync_state SET phase = 'active'");
    final watch = Stopwatch()..start();
    expect(await syncer.run(), SyncEnd.done);
    final first = watch.elapsedMilliseconds;
    expect(syncer.compared!.queued, server.records.length - 1);
    watch.reset();
    expect(await syncer.compare(master, server.epoch), (queued: 0, surplus: 0, broken: 0));
    // ignore: avoid_print
    print('${server.records.length} Zeilen: erster Lauf $first ms, Vollvergleich ${watch.elapsedMilliseconds} ms');
  });

  group('der Server im Speicher', () {
    test('behind bei neuem Datensatz, nach dem Lesen nicht mehr', () async {
      await rooms(1);
      await settled();
      Future<ClaimResp> at(int cursor) => account.authed(
        (a) => server.claim(a, ClaimReq(epoch: server.epoch, keyCheck: server.keyCheck!, cursor: cursor)),
      );
      Matcher refused(String code) => throwsA(isA<ApiError>().having((e) => e.code, 'code', code));
      await expectLater(at(0), refused('behind'));
      await expectLater(at(server.lastSeq + 1), refused('resync'));
      final last = await syncer.pages(master, server.epoch).last;
      expect((await at(last.cursor)).epoch, server.epoch);
      expect(server.epochSeq, server.lastSeq);
    });

    test('ohne keyed gewinnt die Löschung gegen eine alte Basis', () async {
      Change change({required bool deleted, required bool keyed, int base = 0}) => Change(
        tbl: sealer.tableTag(master, 'rooms'),
        id: serverId(sealer, master, table('rooms'), 'x'),
        base: base,
        keyed: keyed,
        deleted: deleted,
        sealed: 'AQID',
      );
      Future<PushResult> put(Change c) async => (await server.push(
        await account.access(),
        PushReq(epoch: server.epoch, keyCheck: server.keyCheck!, changes: [c]),
      )).results.single;
      await put(change(deleted: true, keyed: true));
      expect((await put(change(deleted: false, keyed: false))).reason, Reason.deleted);
      expect((await put(change(deleted: false, keyed: false, base: 1))).status, PushStatus.ok);
      await put(change(deleted: true, keyed: true));
      expect((await put(change(deleted: false, keyed: true))).status, PushStatus.ok);
    });
  });
}
