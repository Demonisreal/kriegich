import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/foundation.dart' show DebugPrintCallback, debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/backup.dart';
import 'package:schritt/data/cipher.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/film_marks.dart';
import 'package:schritt/data/fridge.dart';
import 'package:schritt/data/outing_pages.dart';
import 'package:schritt/data/outings.dart';
import 'package:schritt/data/pair_tables.dart';
import 'package:schritt/data/wardrobe.dart';
import 'package:schritt/data/prices.dart';
import 'package:schritt/data/shops.dart';
import 'package:schritt/data/proofs.dart';
import 'package:schritt/data/restore.dart';
import 'package:schritt/data/same_payment.dart';
import 'package:schritt/data/savings_tables.dart';
import 'package:schritt/data/swap.dart';
import 'package:schritt/features/restore/restorer.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/climb.dart' show Peak, PeakHeight;
import 'package:schritt/src/rust/api/shop.dart' show Aisle;
import 'package:schritt/src/rust/api/suggest.dart' show FilmId;
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/pair/vault.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart';
import 'package:schritt/sync/copy.dart';
import 'package:schritt/sync/link.dart';
import 'package:schritt/sync/sealer.dart';
import 'package:schritt/sync/store.dart';
import 'package:schritt/sync/sync.dart';
import 'package:schritt/sync/tables.dart';
import 'package:sqlite3/sqlite3.dart' show OpenMode, sqlite3;

import 'fake_server.dart';
import 'fakes.dart';
import 'keystore.dart';
import 'new_areas.dart';

const words = 'anker-birke-dose-eule-fluss-garten';
const mail = 'ich@example.org';
const sealer = RustSealer();

final keys = Keystore();
late FakeServer server;
late DateTime now;

typedef Rows = Map<String, Map<String, Map<String, Object?>>>;

class Killed implements Exception {}

// ein Handy mit eigenem Speicher; use() legt es in die Hand
class Phone {
  Phone(this.name, this.dir);

  static Phone? inHand;

  final String name;
  final Directory dir;
  final entries = <String, String>{};
  final host = FakeRestoreHost();
  final calendars = FakeCalendars();
  late AppDb db;
  late Replanner replanner;
  late Syncer syncer;
  late Link link;
  late Swap? swap;
  var switched = 0;
  var opened = false;

  // stirbt nach diesem Schritt; was dann auf der Platte liegt, findet der nächste Start
  String? dieAfter;
  Map<String, List<int>>? _left;
  Map<String, String>? _leftKeys;

  File get file => File('${dir.path}/schritt.db');
  SyncStore get store => syncer.store;

  void use() {
    if (inHand == this) return;
    if (inHand case final other?) {
      other.entries
        ..clear()
        ..addAll(keys.entries);
    }
    keys.entries
      ..clear()
      ..addAll(entries);
    inHand = this;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => dir.path,
    );
  }

  void _step(String step) {
    if (step != dieAfter) return;
    remember();
    throw Killed();
  }

  void remember() {
    _left = {
      for (final f in dir.listSync(recursive: true))
        if (f is File) f.path: f.readAsBytesSync(),
    };
    _leftKeys = {...keys.entries};
  }

  Future<void> open() async {
    use();
    opened = true;
    final (:key, :swap) = await finishSwap(file);
    this.swap = swap;
    db = await AppDb.open(file, key ?? '00' * 32);
    replanner = Replanner(db, FakeNotifier(), calendars);
    syncer = Syncer(
      db,
      Account(server, now: () => now, pauses: const []),
      server,
      sealer,
      now: () => now,
    );
    link = Link(
      syncer,
      Restorer(
        host: host,
        live: (db: db, replanner: replanner, calendars: calendars),
        reopen: () async => fail('nur auf einer Sackgasse'),
        onReady: () {},
      ),
      after: _step,
    );
  }

  Future<void> close() async {
    syncer.held = true;
    await syncer.idle;
    await replanner.stop();
    replanner.dispose();
    await db.close();
  }

  // zu und wieder auf, nach dieAfter mit dem, was in dem Augenblick auf der Platte lag
  Future<void> reopen() async {
    use();
    await close();
    if (_left case final left?) {
      dir.deleteSync(recursive: true);
      for (final MapEntry(key: path, value: bytes) in left.entries) {
        File(path)
          ..createSync(recursive: true)
          ..writeAsBytesSync(bytes);
      }
      keys.entries
        ..clear()
        ..addAll(_leftKeys!);
      _left = null;
      dieAfter = null;
    }
    await open();
  }

  Future<Next> login() {
    use();
    return link.login(mail, 'geheim');
  }

  Future<bool> take({Future<bool> Function(Gaps gaps)? ask, bool withoutBroken = false}) =>
      link.takeServer(ask: ask ?? (gaps) => fail('$gaps'), onSwitched: () => switched++, withoutBroken: withoutBroken);

  Future<SyncEnd?> send({Future<bool> Function(Gaps gaps)? ask}) => link.sendPhone(ask: ask ?? (gaps) => fail('$gaps'));

  Future<Rows> rows([Iterable<String>? names]) async => {
    for (final t in syncTables)
      if (names?.contains(t.name) ?? true) t.name: await store.rows(t, await store.keys(t)),
  };

  // was auf dem Gerät bleibt, samt den Spalten der Einstellungen
  Future<Map<String, Object?>> own() async => {
    for (final name in deviceTables.difference({'sync_state', 'outbox', 'cal_links'}))
      name: [for (final row in await db.customSelect('SELECT * FROM "$name"').get()) row.data],
    for (final MapEntry(key: c, :value) in (await db.customSelect('SELECT * FROM settings').getSingle()).data.entries)
      if (syncTables.first.local.contains(c)) c: value,
  };

  Future<void> room(String id, {String name = 'Küche', String at = '2026-12-23T10:00:00.000Z'}) => db.customStatement(
    'INSERT OR REPLACE INTO rooms (id, name, position, updated_at) VALUES (?, ?, 0, ?)',
    [id, name, at],
  );

  Future<int> waiting() async => (await store.waiting()).fold<int>(0, (sum, w) => sum + w.count);

  // die Reserven neben der Datenbank, älteste zuerst: …-23.db, …-23-2.db
  List<File> get reserves => [
    for (final f in dir.listSync())
      if (f is File && f.path.contains('vor-einspielen')) f,
  ]..sort((a, b) => a.path.length != b.path.length ? a.path.length - b.path.length : a.path.compareTo(b.path));

  List<Map<String, Object?>> inReserveRaw(String sql) {
    final raw = sqlite3.open(reserves.last.path, mode: OpenMode.readOnly);
    try {
      unlock(raw, keys.entries['db_key']!);
      return [for (final row in raw.select(sql)) Map.of(row)];
    } finally {
      raw.close();
    }
  }

  Future<Rows> inReserve(File reserve) async {
    final key = keys.entries['db_key']!;
    final raw = sqlite3.open(reserve.path, mode: OpenMode.readOnly);
    try {
      unlock(raw, key);
      return {
        for (final t in syncTables)
          t.name: {for (final row in raw.select('SELECT * FROM "${t.name}"')) rowKey(t, row): Map.of(row)},
      };
    } finally {
      raw.close();
    }
  }
}

// wie der Stand vom Server auf einem Handy aussieht, ohne das, was dort von den Einstellungen bleibt
Rows shared(Rows rows) => {
  for (final t in syncTables)
    if (rows[t.name] case final own?) t.name: {for (final MapEntry(:key, :value) in own.entries) key: rowOf(t, value)},
};

Future<Rows> onServer({bool gone = false, bool broken = false}) async {
  final master = Phone.inHand!.syncer.sealer.parseRecovery(recovery);
  final tags = {for (final t in syncTables) sealer.tableTag(master, t.name): t};
  final there = {for (final t in syncTables) t.name: <String, Map<String, Object?>>{}};
  final records = server.records.values.where((r) => r.deleted == gone && tags.containsKey(r.tbl)).toList();
  final opened = await sealer.openMany(master, [
    for (final r in records) SealItem(table: tags[r.tbl]!.name, id: r.id, deleted: r.deleted, body: r.sealed),
  ]);
  for (final (i, r) in records.indexed) {
    final t = tags[r.tbl]!;
    if (broken && !opened[i].ok) continue;
    final body = jsonDecode(opened[i].body) as Map<String, Object?>;
    there[t.name]![rowKey(t, body)] = rowOf(t, body);
  }
  return there;
}

late String recovery;

Matcher refused(LinkFault fault) => throwsA(isA<LinkRefused>().having((e) => e.fault, 'fault', fault));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory base;
  late File filled;
  late Phone a, b;
  late List<String> logs;
  late DebugPrintCallback printed;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    keys.plugIn();
    // eine Datenbank, in der jede gesendete Tabelle etwas enthält
    final home = Directory.systemTemp.createTempSync('schritt_voll_');
    addTearDown(() => home.deleteSync(recursive: true));
    filled = File('${home.path}/schritt.db');
    pickedFile(filled).parent.createSync();
    File('test/assets/db/sicherung-v13.db').copySync(pickedFile(filled).path);
    await prepareBackup(filled, password: words, key: '00' * 32);
    await switchOver(filled);
    readyFile(filled).renameSync(filled.path);
  });

  Phone phone(String name) {
    final made = Phone(name, Directory('${base.path}/$name')..createSync());
    made.entries['db_key'] = '00' * 32;
    return made;
  }

  setUp(() async {
    printed = debugPrint;
    logs = [];
    debugPrint = (text, {wrapWidth}) => logs.add(text ?? '');
    base = Directory.systemTemp.createTempSync('schritt_link_');
    keys
      ..entries.clear()
      ..sealed.clear()
      ..plugIn();
    Phone.inHand = null;
    server = FakeServer();
    now = DateTime(2026, 12, 23, 14, 32);
    a = phone('alt');
    filled.copySync(a.file.path);
    b = phone('neu');
    await a.open();
  });
  tearDown(() async {
    debugPrint = printed;
    for (final one in [a, b]) {
      try {
        await one.close();
      } on Error {
        // war nie offen
      }
    }
    keys.unplug();
    base.deleteSync(recursive: true);
  });

  Future<void> setUpA() async {
    final next = await a.login() as SetUp;
    recovery = next.text;
    expect(await a.link.setUp(), SyncEnd.done);
  }

  // ein neues Handy mit Wecker, Weg und Akte, sonst leer
  Future<void> openB() async {
    b.use();
    await b.open();
    const at = '2026-12-01T08:00:00.000Z';
    for (final sql in [
      "INSERT INTO wake_targets (id, name, threshold, updated_at) VALUES ('w', 'Wasserkocher', 0.7, '$at')",
      "INSERT INTO alarms (id, time_min, weekdays, target_id, updated_at) VALUES ('f', 390, 31, 'w', '$at')",
      "INSERT INTO walks (id, day, started_at, line, updated_at) VALUES ('g', '2026-12-01', '$at', '[]', '$at')",
      "UPDATE checkups SET title = 'Zahnarzt am Markt'",
      "UPDATE settings SET theme_mode = 'dark', wake_on = 1, map_on = 0",
    ]) {
      await b.db.customStatement(sql);
    }
  }

  // eine Reise mit Abfahrt in „Losgehen“
  Future<void> depart(AppDb db) async {
    await db
        .into(db.trips)
        .insert(
          TripsCompanion.insert(
            id: 'abfahrt',
            title: 'Berge',
            at: DateTime(2027, 2, 5, 9, 15),
            wayMin: 0,
            readyMin: 45,
            breakfastMin: 0,
            bufferMin: 0,
            updatedAt: now,
          ),
        );
    await db.customStatement("UPDATE journeys SET trip_id = 'abfahrt' WHERE id = 'berge'");
    await db.savePrefs(const SettingsCompanion(tvOn: Value(false)));
  }

  // jedes Ziel liegt an der Autobahn
  Future<void> jam(AppDb db) => db.customStatement('UPDATE ways SET roads = ?, place = ?', [
    '["A7"]',
    '{"name":"Testdorf","region":null,"country":"Deutschland","lat":50.5,"lon":8.3}',
  ]);

  // B hat denselben Schlüssel und eigene Einträge
  Future<void> bJoins() async {
    await openB();
    expect(await b.login(), isA<NeedsKey>());
    await b.link.recover(recovery);
  }

  Future<void> expectBoth(Phone one, Rows rows) async {
    expect(shared(await one.rows()), shared(rows));
    expect(await onServer(), shared(rows));
  }

  group('Einrichten und Holen', () {
    test('Handy A richtet ein, Handy B holt: alles gleich samt IDs, was auf dem Gerät bleibt, bleibt', () async {
      await a.db.customStatement('UPDATE groceries SET protein100 = 10.5, fat100 = 0, carbs100 = 72');
      await a.db.customStatement('UPDATE meals SET protein_min = 20, protein_max = 30.5, carbs_max = 90');
      final clothes = [for (final c in await a.db.liveClothes()) c.id];
      await a.db.keepMatches(clothes, [(ids: clothes.take(2).toList(), why: 'Beides ist schlicht.', style: null)]);
      // die Sicherung ist von vor den Preisen im Laden
      final rewe = await a.db.enterShop('Rewe', now);
      await a.db.notePrice((await a.db.liveGroceries()).first.id, rewe.id, 189);
      // Nachweise und Orte kamen erst mit Fassung 16
      final task = (await a.db.liveTasks()).first.id;
      await a.db.complete(task, '2026-12-22', 'Europe/Berlin', proof: ProofDraft.note('Mit Musik'));
      await a.db
          .into(a.db.places)
          .insert(PlacesCompanion.insert(id: 'ort', name: 'Sport', lat: 50.5, lon: 8.25, updatedAt: now));
      await a.db
          .into(a.db.naps)
          .insert(
            NapsCompanion.insert(id: 'nap', day: '2026-12-22', startAt: now, endAt: now, minutes: 40, updatedAt: now),
          );
      // formal, delicate, style und office mit Fassung 17
      await a.db.customStatement('UPDATE clothes SET formal = 4, delicate = 1');
      await a.db.customStatement('UPDATE cloth_matches SET style = 8');
      await a.db.savePrefs(const SettingsCompanion(office: Value(Office.smart)));
      // shop_ticks, watched, trip_id und tv_on mit Fassung 18
      await a.db
          .into(a.db.journeys)
          .insert(JourneysCompanion.insert(id: 'berge', startDay: '2027-02-05', endDay: '2027-02-08', updatedAt: now));
      await depart(a.db);
      await a.db
          .into(a.db.shopTicks)
          .insert(
            ShopTicksCompanion.insert(
              id: 'haken',
              shopId: rewe.id,
              visit: 'v',
              aisle: Aisle.bread,
              at: now,
              updatedAt: now,
            ),
          );
      await a.db
          .into(a.db.watched)
          .insert(
            WatchedCompanion.insert(
              id: 'film',
              day: '2026-12-22',
              title: 'Der stille Hafen',
              itemId: 'x1',
              updatedAt: now,
            ),
          );
      // wishes, roads und place mit Fassung 19
      await jam(a.db);
      await a.db
          .into(a.db.wishes)
          .insert(WishesCompanion.insert(id: 'wunsch', title: 'Nebel', seasons: const Value('[1]'), updatedAt: now));
      await fill20(a.db);
      await fillPair(a.db);
      // Antworten zu Angeboten mit Fassung 22
      await fillFlyers(a.db);
      await fillEnergy(a.db);
      await a.db.refuseFilm('Kater Uwe', const FilmId(series: true, number: 900002));
      final pairNow = PairSecrets(id: 'paar', key: sealer.newMaster(), mark: markOf(sealer.newMaster()));
      await writeSecrets(pairNow);
      final next = await a.login();
      recovery = (next as SetUp).text;
      expect(next.groups, hasLength(14));
      expect((next.matches(3, ' ${next.groups[3].toLowerCase()} '), next.matches(3, next.groups[4])), (true, false));
      final steps = <LinkStep>[];
      a.link.progress.addListener(() {
        if (a.link.progress.value case (:final step, rows: _)) steps.add(step);
      });
      expect(await a.link.setUp(), SyncEnd.done);
      expect(steps, [LinkStep.claiming, LinkStep.sending]);
      expect(await a.waiting(), 0);
      final rows = await a.rows();
      for (final t in syncTables) {
        expect(rows[t.name], isNotEmpty, reason: t.name);
      }
      expect(await onServer(), shared(rows));

      await openB();
      final own = await b.own();
      expect((await b.login() as NeedsKey).unreadable, isFalse);
      final fetch = await b.link.recover(recovery) as Fetch;
      expect(fetch.server.last, await lastEntry(a.db, only: {for (final t in syncTables) t.name}));
      expect(fetch.server.count, greaterThan(200));
      expect(fetch.broken, 0);
      expect(await b.take(), isTrue);
      expect(b.switched, 1);
      await b.reopen();
      expect(b.swap, Swap.done);
      await expectBoth(b, rows);
      // Schlüssel und Marke bleiben auf A
      expect(await readSecrets(), isNull);
      final copied = '${await b.rows()} ${await onServer()}';
      for (final secret in [markOf(pairNow.key), base64.encode(pairNow.key), pairNow.mark, hashOf(pairNow.mark)]) {
        expect(copied, isNot(contains(secret)));
      }
      // drüben fehlt noch alles Gemeinsame
      expect((await b.db.select(b.db.pairs).getSingle()).cursor, 0);
      expect([for (final film in await b.db.leftOutFilms()) film.title], ['Kater Uwe']);
      expect(await b.own(), {...own, 'onboarded': 1});
      final state = await b.store.state();
      expect((state.phase, state.epoch, state.slot, state.email), (SyncPhase.active, server.epoch, 1, mail));
      expect(b.reserves, hasLength(1));

      // B schreibt weiter, ohne sich neu anzumelden, A hört auf
      await b.room('neu');
      expect(await b.syncer.run(), SyncEnd.done);
      a.use();
      await a.room('zu spät');
      expect(await a.syncer.run(), SyncEnd.moved);
      expect((await onServer())['rooms']!.keys, allOf(contains('neu'), isNot(contains('zu spät'))));
      expect(logs.where((l) => l.contains('Küche') || l.contains(mail)), isEmpty);
    });

    test('Kosten am Ausflug kommen beim Holen mit, der Bon bleibt die eine Zahlung', () async {
      const day = '2026-12-22';
      await a.db.planOuting(
        const OutingsCompanion(
          id: Value('burg'),
          day: Value(day),
          title: Value('Burg Hanstein'),
          stayMin: Value(90),
          driveOwn: Value(false),
        ),
      );
      await a.db
          .into(a.db.receipts)
          .insert(
            ReceiptsCompanion.insert(
              id: 'burgbon',
              shop: 'Burgladen',
              shopKey: 'burgladen',
              day: day,
              totalCents: 1600,
              updatedAt: now,
            ),
          );
      const bon = (spend: 'burgbon', item: null, day: day, cents: 1600, what: 'Burgladen');
      await a.db.payOuting('burg', 1250, now: now, same: bon);
      await setUpA();
      await openB();
      await b.login();
      await b.link.recover(recovery);
      expect(await b.take(ask: (_) async => true), isTrue);
      await b.reopen();
      final page = (await b.db.outingPage('burg'))!;
      expect((page.outing.spendId, page.cost), ('burgbon', (cents: 1250, there: true)));
      expect(await b.db.sameInMoney(1600, day), isNull);
    });

    test('leere Tabellen auf dem Server sind danach auch hier leer', () async {
      await setUpA();
      await openB();
      await b.room('eigener', at: '2026-12-22T10:00:00.000Z');
      await b.login();
      final choose = await b.link.recover(recovery) as Choose;
      expect(choose.phone.count, 1);
      expect(await b.take(), isTrue);
      await b.reopen();
      expect((await b.rows(['rooms']))['rooms']!.keys, isNot(contains('eigener')));
      expect((await b.inReserve(b.reserves.single))['rooms']!.keys, ['eigener']);
    });

    test('nur gezeigte Ausflugsziele holen ohne Frage, ein gemerktes oder ausgeblendetes fragt', () async {
      const shown = "INSERT INTO outing_marks (spot, title, mark, shown_on, updated_at) VALUES ";
      const at = '2026-12-22T10:00:00.000Z';
      await a.db.customStatement("$shown ('Q1', 'Waldsee', NULL, '2026-12-22', '$at')");
      await setUpA();
      await openB();
      await b.db.customStatement("$shown ('Q2', 'Alte Mühle', NULL, '2026-12-22', '$at')");
      await b.login();
      final fetch = await b.link.recover(recovery) as Fetch;
      await a.db.customStatement("$shown ('Q3', 'Turm', 'hidden', NULL, '$at')");
      a.use();
      expect(await a.syncer.run(), SyncEnd.done);
      b.use();
      await b.db.customStatement("$shown ('Q4', 'Burg', 'saved', NULL, '$at')");
      await b.login();
      final choose = await b.link.recover(recovery) as Choose;
      expect((choose.phone.count, choose.phone.last), (1, DateTime.parse(at).toLocal()));
      expect(choose.server.count, fetch.server.count + 1);
    });

    test('Datensätze aus einer älteren Fassung: fehlende Spalten bekommen ihren Standardwert', () async {
      await setUpA();
      final master = sealer.parseRecovery(recovery);
      final meals = syncTables.firstWhere((t) => t.name == 'meals');
      final rows = await a.rows();
      for (final MapEntry(:key, value: row) in rows['meals']!.entries) {
        final id = serverId(sealer, master, meals, key);
        final body = jsonEncode(
          {...rowOf(meals, row), '_v': 11}..removeWhere((c, _) => c == 'stash_took' || c.startsWith('protein')),
        );
        final [sealed] = await sealer.sealMany(master, [SealItem(table: 'meals', id: id, deleted: false, body: body)]);
        final was = server.records[id]!;
        server.records[id] = Record(tbl: was.tbl, id: id, version: 2, seq: was.seq, deleted: false, sealed: sealed);
      }
      await bJoins();
      expect(await b.take(), isTrue);
      await b.reopen();
      final got = (await b.rows(['meals']))['meals']!;
      expect(got, hasLength(rows['meals']!.length));
      expect({for (final row in got.values) (row['stash_took'], row['protein_min'])}, {(0, null)});
    });

    // so liegt auf dem Server, was eine ältere Fassung gesendet hat
    Future<void> sentBy(int version, Set<String> tables, {required Set<String> without}) async {
      final master = sealer.parseRecovery(recovery);
      for (final t in syncTables.where((t) => tables.contains(t.name))) {
        for (final MapEntry(:key, value: row) in (await a.rows([t.name]))[t.name]!.entries) {
          final id = serverId(sealer, master, t, key);
          final body = jsonEncode({...rowOf(t, row), '_v': version}..removeWhere((c, _) => without.contains(c)));
          final [sealed] = await sealer.sealMany(master, [SealItem(table: t.name, id: id, deleted: false, body: body)]);
          final was = server.records[id]!;
          server.records[id] = Record(
            tbl: was.tbl,
            id: id,
            version: was.version,
            seq: was.seq,
            deleted: false,
            sealed: sealed,
          );
        }
      }
    }

    Future<void> without17() => sentBy(
      16,
      {'clothes', 'cloth_matches', 'settings'},
      without: {'formal', 'delicate', 'style', 'office', 'tv_on'},
    );

    Future<void> without18() => sentBy(17, {'journeys', 'settings'}, without: {'trip_id', 'tv_on'});

    Future<void> without19() => sentBy(18, {'ways'}, without: {'roads', 'place'});

    Future<void> without20() =>
        sentBy(19, {'dishes', 'money_items', 'settings'}, without: {'timing', 'car_id', ...settings20.keys});

    Future<void> without21() => sentBy(20, {'settings'}, without: {...settings21.keys});

    Future<void> dress() async {
      final clothes = [for (final c in await a.db.liveClothes()) c.id];
      await a.db.keepMatches(clothes, [(ids: clothes.take(2).toList(), why: 'Beides ist schlicht.', style: null)]);
    }

    test('Datensätze aus Fassung 16 holen: Kleidung und Outfits kommen an, das Neue steht ab Werk', () async {
      await dress();
      await setUpA();
      await without17();
      await bJoins();
      expect(await b.take(), isTrue);
      await b.reopen();
      final here = await a.rows(['clothes', 'cloth_matches']), got = await b.rows(['clothes', 'cloth_matches']);
      expect(got, here);
      expect({for (final c in got['clothes']!.values) (c['formal'], c['delicate'])}, {(null, 0)});
      expect({for (final m in got['cloth_matches']!.values) m['style']}, {null});
      expect((await b.db.prefs()).office, Office.neat);
    });

    test('Datensätze aus Fassung 16 auf dem Server: der Vergleich lässt hier alles und schickt es hin', () async {
      await dress();
      await setUpA();
      await without17();
      await a.db.customStatement('UPDATE clothes SET formal = 4, delicate = 1');
      await a.db.customStatement('UPDATE cloth_matches SET style = 8');
      await a.db.savePrefs(const SettingsCompanion(office: Value(Office.smart)));
      await a.db.customStatement('DELETE FROM outbox');
      final mine = await a.rows();
      final seen = await a.syncer.compare(sealer.parseRecovery(recovery), server.epoch);
      final old = mine['clothes']!.length + mine['cloth_matches']!.length + 1;
      expect(seen, (queued: old, surplus: 0, broken: 0));
      expect(await a.rows(), mine);
      expect(await a.syncer.run(), SyncEnd.done);
      expect(await onServer(), shared(mine));
      expect(await a.rows(), mine);
    });

    Future<void> travel() => a.db
        .into(a.db.journeys)
        .insert(
          JourneysCompanion.insert(
            id: 'berge',
            startDay: '2027-02-05',
            endDay: '2027-02-08',
            leaveMin: const Value(555),
            updatedAt: now,
          ),
        );

    test('Datensätze aus Fassung 17 holen: Reisen kommen ohne Abfahrt an, „Heute Abend läuft“ ist an', () async {
      await travel();
      await setUpA();
      await without18();
      await bJoins();
      expect(await b.take(), isTrue);
      await b.reopen();
      final got = (await b.rows(['journeys']))['journeys']!;
      expect(got, (await a.rows(['journeys']))['journeys']);
      expect((got['berge']!['leave_min'], got['berge']!['trip_id']), (555, null));
      expect((await b.db.prefs()).tvOn, isTrue);
    });

    test('Datensätze aus Fassung 17 auf dem Server: der Vergleich lässt hier alles und schickt es hin', () async {
      await travel();
      await setUpA();
      await without18();
      await depart(a.db);
      await a.db.customStatement('DELETE FROM outbox');
      final mine = await a.rows();
      await a.syncer.compare(sealer.parseRecovery(recovery), server.epoch);
      expect(await a.rows(), mine);
      expect(await a.syncer.run(), SyncEnd.done);
      expect(await onServer(), shared(mine));
      expect(await a.rows(), mine);
    });

    test('Datensätze aus Fassung 18 holen: Ziele kommen ohne Autobahn und Ort an', () async {
      await setUpA();
      await without19();
      await bJoins();
      expect(await b.take(), isTrue);
      await b.reopen();
      final got = (await b.rows(['ways']))['ways']!;
      expect(got, isNotEmpty);
      expect(got, (await a.rows(['ways']))['ways']);
      expect({for (final w in got.values) (w['roads'], w['place'])}, {('[]', null)});
    });

    test(
      'Datensätze aus Fassung 18 auf dem Server: der Vergleich behält Autobahn und Ort und schickt sie hin',
      () async {
        await setUpA();
        await without19();
        await jam(a.db);
        await a.db.customStatement('DELETE FROM outbox');
        final mine = await a.rows();
        final seen = await a.syncer.compare(sealer.parseRecovery(recovery), server.epoch);
        expect(seen, (queued: mine['ways']!.length, surplus: 0, broken: 0));
        expect(await a.rows(), mine);
        expect(await a.syncer.run(), SyncEnd.done);
        expect(await onServer(), shared(mine));
        expect(await a.rows(), mine);
      },
    );

    test('Datensätze aus Fassung 19 holen: Gerichte und Geld kommen an, neue Bereiche leer und an', () async {
      await setUpA();
      await without20();
      await bJoins();
      expect(await b.take(), isTrue);
      await b.reopen();
      final here = await a.rows(['dishes', 'money_items']),
          got = await b.rows(['dishes', 'money_items', ...syncedIn20]);
      expect({for (final name in here.keys) name: got[name]}, here);
      expect(got['dishes'], isNotEmpty);
      expect({for (final d in got['dishes']!.values) d['timing']}, {null});
      expect({for (final m in got['money_items']!.values) m['car_id']}, {null});
      for (final name in syncedIn20) {
        expect(got[name], isEmpty, reason: name);
      }
      final prefs = await b.db.prefs();
      expect((prefs.savingsOn, prefs.savingsKeepCents, prefs.askOn, prefs.filmNever), (true, 10000, true, null));
    });

    test('Datensätze aus Fassung 19 auf dem Server: der Vergleich lässt hier alles und schickt es hin', () async {
      await setUpA();
      await without20();
      await fill20(a.db);
      await a.db.customStatement('DELETE FROM outbox');
      final mine = await a.rows();
      await a.syncer.compare(sealer.parseRecovery(recovery), server.epoch);
      expect(await a.rows(), mine);
      expect(await a.syncer.run(), SyncEnd.done);
      expect(await onServer(), shared(mine));
      expect(await a.rows(), mine);
    });

    test('Einstellungen aus Fassung 20 holen: Kühlschrank und Preise an, die Nie-Liste leer', () async {
      await set21(a.db);
      await setUpA();
      await without21();
      await bJoins();
      expect(await b.take(), isTrue);
      await b.reopen();
      final prefs = await b.db.prefs();
      expect(
        (prefs.fridgeOn, prefs.foodNever, prefs.pricesOn, prefs.secondShopCents, prefs.togetherOn),
        (true, '[]', true, 500, true),
      );
    });

    test('Einstellungen aus Fassung 20 auf dem Server: der Vergleich lässt hier alles und schickt es hin', () async {
      await setUpA();
      await without21();
      await set21(a.db);
      await a.db.customStatement('DELETE FROM outbox');
      final mine = await a.rows();
      await a.syncer.compare(sealer.parseRecovery(recovery), server.epoch);
      expect(await a.rows(), mine);
      expect(await a.syncer.run(), SyncEnd.done);
      expect(await onServer(), shared(mine));
      expect(await a.rows(), mine);
    });

    test('eine Verbindung kommt aufs neue Handy und holt dort von vorn, ihre Zeilen bleiben hier', () async {
      await fillPair(a.db);
      await setUpA();
      final master = sealer.parseRecovery(recovery);
      final tags = {for (final r in server.records.values) r.tbl};
      expect(tags, isNot(contains(sealer.tableTag(master, 'pair_items'))));
      expect((await onServer())['pairs']!.values.single.keys, isNot(contains('cursor')));
      await a.db.customStatement('UPDATE pairs SET cursor = 43');
      expect(await a.db.customSelect('SELECT 1 FROM outbox').get(), isEmpty);

      await bJoins();
      await fillPair(b.db);
      expect(await b.take(), isTrue);
      await b.reopen();
      final pair = await b.db.select(b.db.pairs).getSingle();
      expect((pair.label, pair.place, pair.sameHome, pair.cursor, pair.state), ('Kim', 1, true, 0, PairState.open));
      expect(await b.db.select(b.db.pairItems).get(), isEmpty);
      expect((await a.db.select(a.db.pairs).getSingle()).cursor, 43);
      expect(await a.db.select(a.db.pairItems).get(), hasLength(2));
    });

    test('was Mika nie essen will, kommt aufs neue Handy, die Runde am Kühlschrank nicht', () async {
      await set21(a.db);
      await a.db.saveFridgeRound(const [FridgeThing(id: 'quark', name: 'Quark')]);
      await setUpA();
      final master = sealer.parseRecovery(recovery);
      final tags = {for (final r in server.records.values) r.tbl};
      expect(tags, isNot(contains(sealer.tableTag(master, 'fridge_rounds'))));
      await bJoins();
      await b.db.saveFridgeRound(const [FridgeThing(id: 'lauch', name: 'Lauch')]);
      expect(await b.take(), isTrue);
      await b.reopen();
      final prefs = await b.db.prefs();
      expect(
        (prefs.fridgeOn, prefs.foodNever, prefs.pricesOn, prefs.secondShopCents, prefs.togetherOn),
        (false, '["Rosenkohl"]', false, 0, false),
      );
      expect(await b.db.fridgeRound(), isNull);
      expect((await a.db.fridgeRound())!.things.single.name, 'Quark');
    });

    test('die Hausapotheke geht nie auf den Server, auch nicht, ob sie an ist', () async {
      await fillCabinet(a.db);
      await a.db.savePrefs(const SettingsCompanion(cabinetOn: Value(false)));
      await setUpA();
      final master = sealer.parseRecovery(recovery);
      expect({for (final r in server.records.values) r.tbl}, isNot(contains(sealer.tableTag(master, 'cabinet_items'))));
      expect((await onServer())['settings']!.values.single.keys, isNot(contains('cabinet_on')));
      await a.db.customStatement("UPDATE cabinet_items SET name = 'Anderes' WHERE id = 'mittel'");
      expect(await a.db.customSelect('SELECT 1 FROM outbox').get(), isEmpty);
    });

    test('Angebote bleiben auf ihrem Handy, die Antworten dazu kommen aufs neue', () async {
      await fillFlyers(a.db);
      await setUpA();
      final master = sealer.parseRecovery(recovery);
      final tags = {for (final r in server.records.values) r.tbl};
      expect(tags, contains(sealer.tableTag(master, 'flyer_names')));
      for (final table in ['flyers', 'flyer_offers']) {
        expect(tags, isNot(contains(sealer.tableTag(master, table))));
      }
      await bJoins();
      await fillFlyers(b.db);
      expect(await b.take(), isTrue);
      await b.reopen();
      expect((await b.db.select(b.db.flyerNames).getSingle()).fits, isTrue);
      expect([...await b.db.select(b.db.flyers).get(), ...await b.db.select(b.db.flyerOffers).get()], isEmpty);
      expect(await a.db.select(a.db.flyerOffers).get(), hasLength(1));
    });

    test(
      'Puls, Sauerstoff und Trainings bleiben auf ihrem Handy, ein Kochtag läuft auf dem neuen nicht weiter',
      () async {
        await fill20(a.db);
        await setUpA();
        final master = sealer.parseRecovery(recovery);
        final tags = {for (final r in server.records.values) r.tbl};
        for (final name in [...pulseTables, 'cook_runs']) {
          expect(tags, isNot(contains(sealer.tableTag(master, name))), reason: name);
        }
        expect(
          (await onServer())['settings']!.values.single.keys,
          isNot(anyOf(contains('pulse_on'), contains('pulse_shown'))),
        );
        await bJoins();
        const at = '2026-12-24T08:00:00.000Z';
        for (final sql in [
          'INSERT INTO pulse_hours (hour, bpm) VALUES (499000, 71)',
          "INSERT INTO oxygen_nights (day, percent) VALUES ('2026-12-01', 97)",
          "INSERT INTO workouts (id, day, start_at, end_at, kind) VALUES ('hier', '2026-12-01', '$at', '$at', 'bike')",
          "INSERT INTO cook_runs (id, cook_day_id, started_at) VALUES (1, 'von hier', '$at')",
          'UPDATE settings SET pulse_on = 0',
        ]) {
          await b.db.customStatement(sql);
        }
        expect(await b.take(), isTrue);
        await b.reopen();
        expect([for (final h in await b.db.select(b.db.pulseHours).get()) (h.hour, h.bpm)], [(499000, 71)]);
        expect((await b.db.select(b.db.oxygenNights).getSingle()).percent, 97);
        expect((await b.db.select(b.db.workouts).getSingle()).id, 'hier');
        final prefs = await b.db.prefs();
        expect((prefs.pulseOn, prefs.pulseShown, prefs.dogName), (false, true, 'Flocke'));
        expect(await b.db.select(b.db.cookRuns).get(), isEmpty);
      },
    );

    test('jeder gesendete Datensatz trägt seine Fassung, daran bricht eine ältere App vor dem Schreiben ab', () async {
      await setUpA();
      await fill20(a.db);
      await fillPair(a.db);
      expect(await a.syncer.run(), SyncEnd.done);
      final master = sealer.parseRecovery(recovery);
      for (final name in [...syncedIn20, 'dishes', 'money_items', 'settings', 'pairs']) {
        final tag = sealer.tableTag(master, name);
        final sent = await sealer.openMany(master, [
          for (final r in server.records.values)
            if (r.tbl == tag) SealItem(table: name, id: r.id, deleted: r.deleted, body: r.sealed),
        ]);
        expect({for (final o in sent) (jsonDecode(o.body) as Map)['_v']}, {AppDb.newest}, reason: name);
      }
    });
  });

  String idOf(String table, String key) =>
      serverId(sealer, sealer.parseRecovery(recovery), syncTables.firstWhere((t) => t.name == table), key);

  // kippt ein Bit im Umschlag und gibt ihn zurück, wie er jetzt daliegt
  String spoil(String id) {
    final was = server.records[id]!;
    final sealed = base64.encode([...base64.decode(was.sealed)]..[9] ^= 1);
    server.records[id] = Record(
      tbl: was.tbl,
      id: id,
      version: was.version,
      seq: was.seq,
      deleted: was.deleted,
      sealed: sealed,
    );
    return sealed;
  }

  test(
    'ein Stand von vor „unclear“ und „wrong“: mehrere Packungen gelten als unklar, gespeicherte Antworten bleiben',
    () async {
      const at = '2026-12-01T08:00:00.000Z';
      ServerRow row(String table, Map<String, Object?> body) =>
          (table: syncTables.firstWhere((t) => t.name == table), rowKey: '${body['id']}', gone: false, body: body);
      Map<String, Object?> line(String id, int packs, [int? unclear, int? wrong]) => {
        'id': id, 'receipt_id': 'b', 'position': 0, 'raw': id, 'kind': 'goods', 'packs': packs, 'cents': 294, //
        'updated_at': at, 'unclear': ?unclear, 'wrong': ?wrong, //
      };
      final copy = File('${base.path}/kopie.db');
      final prefs = (await a.rows())['settings']!.values.single;
      await copyWith(a.db, copy, '00' * 32, [
        row('settings', prefs),
        row('receipts', {
          'id': 'b', 'shop': 'Rewe', 'shop_key': 'REWE', 'day': '2026-12-01', 'total_cents': 1176, 'updated_at': at, //
        }),
        for (final l in [line('alt1', 1), line('alt6', 6), line('neu6', 6, 0), line('neu1', 1, 1, 1)])
          row('receipt_lines', l),
      ]);
      final raw = sqlite3.open(copy.path);
      addTearDown(raw.close);
      unlock(raw, '00' * 32);
      expect(
        {
          for (final r in raw.select('SELECT id, unclear, wrong FROM receipt_lines'))
            r['id']: (r['unclear'], r['wrong']),
        },
        {'alt1': (0, 0), 'alt6': (1, 0), 'neu6': (0, 0), 'neu1': (1, 1)},
      );
    },
  );

  group('Abbruch nach jedem Schritt', () {
    test('Einrichten', () async {
      final rows = await a.rows();
      for (final (step, next) in [
        ('Schlüssel', isA<SetUp>()),
        ('Prüfwert', isA<Continue>()),
        ('übernommen', isA<Continue>()),
        ('aktiv', null),
      ]) {
        server = FakeServer();
        a.use();
        await a.close();
        filled.copySync(a.file.path);
        keys.entries.removeWhere((name, _) => name != 'db_key');
        await a.open();
        final text = (await a.login() as SetUp).text;
        recovery = text;
        a.dieAfter = step;
        await expectLater(a.link.setUp(), refused(LinkFault.failed), reason: step);
        await a.reopen();
        expect(await a.rows(), rows, reason: step);
        if (next == null) {
          expect(await a.syncer.run(), SyncEnd.done, reason: step);
        } else {
          final again = await a.login();
          expect(again, next, reason: step);
          // vielleicht ist er schon aufgeschrieben
          if (again is SetUp) expect(again.text, text);
          expect(await (again is SetUp ? a.link.setUp() : a.link.resume()), SyncEnd.done, reason: step);
        }
        expect(keys.entries.keys.where((name) => name.startsWith('sync_key')), ['sync_key_1']);
        await expectBoth(a, rows);
      }
    });

    test('Holen, auch zwischen Übernahme und Tausch', () async {
      await setUpA();
      final rows = await a.rows();
      for (final step in ['gelesen', 'kopiert', 'übernommen', 'fertig', 'umgeschaltet']) {
        b = phone('neu-$step');
        await bJoins();
        await b.room('eigener');
        final mine = await b.rows(), own = await b.own();
        b.dieAfter = step;
        if (step == 'umgeschaltet') {
          expect(await b.link.takeServer(ask: (_) => fail('Lücken'), onSwitched: b.remember), isTrue);
        } else {
          await expectLater(b.take(), refused(LinkFault.failed), reason: step);
          // die laufende App merkt nichts davon
          expect(await b.rows(), mine, reason: step);
        }
        await b.reopen();
        if (step != 'umgeschaltet') {
          expect(await b.rows(), mine, reason: step);
          expect(await b.own(), own, reason: step);
          expect(b.reserves, isEmpty, reason: step);
          expect((await b.store.state()).phase, SyncPhase.none, reason: step);
          expect(await onServer(), shared(rows), reason: step);
          expect(await b.login(), isA<Choose>(), reason: step);
          expect(await b.take(), isTrue, reason: step);
          await b.reopen();
        }
        await expectBoth(b, rows);
        expect((await b.inReserve(b.reserves.single))['rooms'], contains('eigener'), reason: step);
        expect(await b.syncer.run(), SyncEnd.done, reason: step);
        await b.close();
      }
      a.use();
    });

    test('Hochladen nach der Frage', () async {
      await setUpA();
      final old = await a.rows();
      for (final (step, next) in [
        ('gelesen', isA<Choose>()),
        ('Reserve', isA<Choose>()),
        ('übernommen', isA<Continue>()),
        ('aktiv', null),
      ]) {
        final was = await onServer();
        b = phone('neu-$step');
        await bJoins();
        await b.room('eigener $step');
        final mine = await b.rows();
        b.dieAfter = step;
        await expectLater(b.send(), refused(LinkFault.failed), reason: step);
        await b.reopen();
        expect(await b.rows(), mine, reason: step);
        // bis hier ist auf dem Server nichts anders
        expect(await onServer(), was, reason: step);
        if (next == null) {
          expect(await b.syncer.run(), SyncEnd.done, reason: step);
        } else {
          final again = await b.login();
          expect(again, next, reason: step);
          expect(await (again is Choose ? b.send() : b.link.resume()), SyncEnd.done, reason: step);
        }
        await expectBoth(b, mine);
        expect(shared(await b.inReserve(b.reserves.last)), was, reason: step);
        expect((await b.store.state()).clearing, isFalse);
        await b.close();
      }
      // nichts davon ist auf dem Server vernichtet
      final gone = await onServer(gone: true);
      for (final MapEntry(key: table, value: rows) in shared(old).entries) {
        if (table == 'settings') continue;
        final kept = {...gone[table]!, ...(await onServer())[table]!};
        expect(kept.keys, containsAll(rows.keys), reason: table);
      }
      a.use();
    });

    test('Weiter ohne Frage', () async {
      await setUpA();
      for (final step in ['verglichen', 'übernommen', 'aktiv']) {
        await a.link.signOut();
        await a.room('nach $step');
        expect(await a.login(), isA<Continue>());
        a.dieAfter = step;
        await expectLater(a.link.resume(), refused(LinkFault.failed));
        await a.reopen();
        if (step != 'aktiv') {
          expect(await a.login(), isA<Continue>(), reason: step);
          expect(await a.link.resume(), SyncEnd.done, reason: step);
        } else {
          expect(await a.syncer.run(), SyncEnd.done);
        }
        await expectBoth(a, await a.rows());
      }
    });
  });

  group('Bergtour und Hütte beim Holen', () {
    Future<void> goals(Phone one, List<String> rows) async {
      for (final sql in rows) {
        await one.db.customStatement(sql);
      }
    }

    Future<TableRows> goalsOf(Phone one) async => {
      for (final MapEntry(key: name, value: own) in (await one.rows(goalTables)).entries) name: [...own.values],
    };

    // der Server hat danach genau das, was dieses Handy hat, und nichts darüber hinaus
    Future<void> settled(Phone one) async {
      expect(await one.syncer.run(), SyncEnd.done);
      expect(await onServer(), shared(await one.rows()));
      final left = await one.syncer.compare(sealer.parseRecovery(recovery), server.epoch);
      expect((left.queued, left.surplus), (0, 0));
    }

    test('hier 1430 m, dort 900 m und umgekehrt: es bleiben 1430 m, auch auf dem Server', () async {
      for (final (i, (here, there)) in [(on1430m, on900m), (on900m, on1430m)].indexed) {
        server = FakeServer();
        a.use();
        await a.close();
        filled.copySync(a.file.path);
        keys.entries.removeWhere((name, _) => name != 'db_key');
        await a.open();
        await goals(a, goalRows(steps: there, peaks: watzmann, hands: {'2027-01-04': 1}));
        await setUpA();
        b = phone('neu-$i');
        await bJoins();
        await goals(b, goalRows(steps: here, peaks: watzmann, hands: {'2027-01-04': 3, '2027-01-05': 2}));
        expect(await b.take(), isTrue);
        await b.reopen();
        final got = await goalsOf(b);
        expect(climbIn(got).now!.height, 1430);
        expect({for (final d in got['hut_days']!) d['day']: d['hands']}, {'2027-01-04': 3, '2027-01-05': 2});
        // nur was der Server noch nicht kennt
        expect(await b.waiting(), i == 0 ? 10 : 2);
        await settled(b);
        await b.close();
      }
      a.use();
    });

    test('auf dem Server stehen noch Tage von vor der ersten Wahl: danach zählen sie nirgends mehr', () async {
      for (final (i, here) in [const <String>[], olderIn34, sinceThePick].indexed) {
        server = FakeServer();
        a.use();
        await a.close();
        filled.copySync(a.file.path);
        keys.entries.removeWhere((name, _) => name != 'db_key');
        await a.open();
        await goals(a, storedIn34);
        await setUpA();
        b = phone('neu-$i');
        await bJoins();
        await goals(b, here);
        expect(await b.take(), isTrue);
        await b.reopen();
        final got = await goalsOf(b);
        expect(climbIn(got).begun, heightsSinceThePick, reason: '$i');
        expect(climbIn(got).summits, isEmpty, reason: '$i');
        // ein leeres Handy übernimmt alles, wie es ist, und rechnet erst beim Lesen
        final old = got['climb_days']!.where((d) => daysBeforePick.containsKey(d['day']));
        expect({for (final d in old) d['steps']}, {here.isEmpty ? 6000 : 0}, reason: '$i');
        await settled(b);
        await b.close();
      }
      a.use();
    });

    test('auf dem Server standen mehr Entscheidungen: keine alte bleibt dort übrig', () async {
      await goals(a, goalRows(steps: {'2027-01-04': 500}, peaks: [...watzmann, ('jenner', 20, '2027-01-04')]));
      await goals(a, ["INSERT INTO climb_picks VALUES (3, 'watzmann', 20, '2027-01-04', '2027-01-04T10:00:00.000Z')"]);
      await setUpA();
      await bJoins();
      await goals(b, goalRows(steps: on1430m, peaks: watzmann));
      final mine = climbIn(await goalsOf(b));
      expect(await b.take(), isTrue);
      await b.reopen();
      expect(climbIn(await goalsOf(b)).now, mine.now);
      await settled(b);
    });

    test('hier ohne Wahl weitergebaut, dort eine Wahl ohne Handgriff: gebaut wird weiter wie hier', () async {
      await goals(a, goalRows(hands: {'2027-01-04': 3}, parts: [('stove', 3, '2027-01-04')]));
      await setUpA();
      await bJoins();
      await goals(b, goalRows(hands: {'2027-01-04': 3, '2027-01-05': 2}));
      final mine = hutIn(await goalsOf(b));
      expect(await b.take(), isTrue);
      await b.reopen();
      final got = hutIn(await goalsOf(b));
      expect([got.building, got.done, got.begun], ['bench', mine.done, mine.begun]);
      await settled(b);
    });

    test('Berg und Hüttenteil aus einer neueren Fassung auf dem Server: beide bleiben, nichts wird weniger', () async {
      const steps = {'2027-01-04': 2000, '2027-01-05': 2000}, hands = {'2027-01-04': 3, '2027-01-05': 2};
      await goals(
        a,
        goalRows(
          steps: steps,
          peaks: [('neuer_berg', 0, '2027-01-04')],
          hands: hands,
          parts: [('sauna', 0, '2027-01-04')],
        ),
      );
      await setUpA();
      await bJoins();
      await goals(
        b,
        goalRows(steps: {'2027-01-12': 2000}, peaks: [('brocken', 0, '2027-01-12')], hands: {'2027-01-12': 1}),
      );
      expect(await b.take(), isTrue);
      await b.reopen();
      final got = await goalsOf(b);
      final fresh = Peak(id: 'neuer_berg', heights: Uint32List.fromList([500, 900]));
      expect(
        {
          for (final p in climbIn(got, more: [fresh]).begun) p.peak: p.height,
        },
        {'brocken': 697, 'neuer_berg': 740},
      );
      expect({for (final d in got['hut_days']!) d['day']: d['hands']}, {...hands, '2027-01-12': 1});
      expect(got['hut_picks']!.map((p) => p['part']), contains('sauna'));
      await settled(b);
    });

    test('eine Wahl mit kaputter Zeit hält das Anmelden nicht auf', () async {
      await setUpA();
      await openB();
      await goals(b, [
        ...goalRows(parts: [('stove', 0, '2027-01-04')]),
        "UPDATE hut_picks SET updated_at = 'x'",
      ]);
      expect(await b.login(), isA<NeedsKey>());
      // ohne lesbare Zeit ist das Handy trotzdem nicht leer
      expect(await b.link.recover(recovery), isA<Choose>());
    });

    test('eine Wahl vom Handy ohne lesbaren Tag senkt den Berg beim Holen nicht still', () async {
      for (final (spoil, swap) in [("updated_at = 'x'", Swap.done), ("day = 'gestern'", Swap.joinLeft)]) {
        server = FakeServer();
        a.use();
        await a.close();
        filled.copySync(a.file.path);
        keys.entries.removeWhere((name, _) => name != 'db_key');
        await a.open();
        await goals(a, goalRows(steps: on900m, peaks: watzmann));
        await setUpA();
        b = phone('neu-${swap.name}');
        await bJoins();
        await goals(b, [...goalRows(steps: on1430m, peaks: watzmann), 'UPDATE climb_picks SET $spoil']);
        expect(await b.take(), isTrue);
        await b.reopen();
        expect(b.swap, swap, reason: spoil);
        if (swap == Swap.done) expect(climbIn(await goalsOf(b)).now!.height, 1430);
        await b.close();
      }
      a.use();
    });

    test('eine Zeile auf dem Server, die niemand deuten kann, hält das Holen nicht auf', () async {
      final rows = goalRows(
        steps: {'2027-01-04': 2000, '2027-01-05': 2000},
        peaks: [...watzmann, ('jenner', 80, '2027-01-05')],
        hands: {'2027-01-04': 3, '2027-01-05': 2},
        parts: [('stove', 0, '2027-01-04')],
      );
      for (final (i, (table, sql, id)) in [
        ('climb_days', "UPDATE climb_days SET day = 'gestern' WHERE day = '2027-01-04'", 'gestern'),
        ('climb_days', "UPDATE climb_days SET steps = -1 WHERE day = '2027-01-04'", '2027-01-04'),
        ('climb_picks', "UPDATE climb_picks SET day = 'gestern' WHERE seq = 2", 2),
        ('hut_days', "UPDATE hut_days SET day = '2026-13-01' WHERE day = '2027-01-04'", '2026-13-01'),
      ].indexed) {
        server = FakeServer();
        a.use();
        await a.close();
        filled.copySync(a.file.path);
        keys.entries.removeWhere((name, _) => name != 'db_key');
        await a.open();
        await goals(a, [...rows, sql]);
        await setUpA();
        final line = (await goalsOf(a))[table]!.singleWhere((row) => row.values.first == id);
        for (final here in [
          const <String>[],
          goalRows(steps: {'2027-01-12': 2000}, peaks: [('brocken', 0, '2027-01-12')], hands: {'2027-01-12': 1}),
        ]) {
          b = phone('neu-$i-${here.length}');
          await bJoins();
          await goals(b, here);
          expect(await b.take(), isTrue, reason: sql);
          await b.reopen();
          final got = await goalsOf(b);
          expect(got[table]!.where((row) => row.values.first == id), [line], reason: sql);
          expect({for (final d in got['climb_days']!) d['day']}, contains('2027-01-05'), reason: sql);
          if (here.isNotEmpty) {
            expect({for (final d in got['climb_days']!) d['day']}, contains('2027-01-12'), reason: sql);
            expect({for (final d in got['hut_days']!) d['day']}, contains('2027-01-12'), reason: sql);
          }
          await settled(b);
          await b.close();
        }
      }
      a.use();
    });

    test('zwei Handys am selben Konto: hin und zurück verliert keins etwas', () async {
      await goals(
        a,
        goalRows(
          steps: {'2027-01-04': 2000},
          peaks: watzmann,
          hands: {'2027-01-04': 3, '2027-01-05': 3},
          parts: [('stove', 3, '2027-01-05')],
        ),
      );
      await setUpA();
      await bJoins();
      await goals(
        b,
        goalRows(steps: {'2027-01-12': 2000}, peaks: [('brocken', 0, '2027-01-12')], hands: {'2027-01-12': 1}),
      );
      expect(await b.take(), isTrue);
      await b.reopen();
      await settled(b);
      final both = await goalsOf(b);
      expect(climbIn(both).begun, const [
        PeakHeight(peak: 'brocken', height: 777),
        PeakHeight(peak: 'watzmann', height: 750),
      ]);
      expect(hutIn(both).building, 'stove');

      // A hat inzwischen noch etwas geschafft, holt sich den Stand und gibt ihn weiter
      a.use();
      expect(await a.syncer.run(), SyncEnd.moved);
      await goals(a, ["INSERT INTO hut_days VALUES ('2027-01-13', 2, '2027-01-13T10:00:00.000Z')"]);
      expect(await a.login(), isA<Choose>());
      expect(await a.take(), isTrue);
      await a.reopen();
      await settled(a);
      final back = await goalsOf(a);
      expect(climbIn(back).begun, climbIn(both).begun);
      expect(back['climb_days'], both['climb_days']);
      expect(
        {for (final d in back['hut_days']!) d['day']: d['hands']},
        {
          '2027-01-04': 3, '2027-01-05': 3, '2027-01-12': 1, '2027-01-13': 2, //
        },
      );

      // noch einmal, ohne dass etwas dazukam
      b.use();
      expect(await b.syncer.run(), SyncEnd.moved);
      expect(await b.login(), isA<Choose>());
      expect(await b.take(), isTrue);
      await b.reopen();
      expect(await goalsOf(b), back);
      expect(await b.waiting(), 0);
    });

    test('Abbruch nach jedem Schritt: hier bleibt alles, der nächste Anlauf führt zusammen', () async {
      await goals(a, goalRows(steps: on900m, peaks: watzmann));
      await setUpA();
      final there = await onServer();
      for (final step in ['gelesen', 'kopiert', 'übernommen', 'fertig']) {
        b = phone('neu-$step');
        await bJoins();
        await goals(b, goalRows(steps: on1430m, peaks: watzmann));
        final mine = await b.rows(), own = await b.own();
        b.dieAfter = step;
        await expectLater(b.take(), refused(LinkFault.failed), reason: step);
        await b.reopen();
        expect(await b.rows(), mine, reason: step);
        expect(await b.own(), own, reason: step);
        expect(await onServer(), there, reason: step);
        await b.login();
        expect(await b.take(), isTrue, reason: step);
        await b.reopen();
        expect(climbIn(await goalsOf(b)).now!.height, 1430, reason: step);
        await b.close();
      }
      a.use();
    });

    test('beim Hochladen liegt in der Reserve der Stand vom Server, nicht der gemeinsame', () async {
      await goals(a, goalRows(steps: on900m, peaks: watzmann));
      await setUpA();
      final there = await onServer();
      await bJoins();
      await goals(b, goalRows(steps: on1430m, peaks: watzmann));
      expect(await b.send(), SyncEnd.done);
      expect(shared(await b.inReserve(b.reserves.last)), there);
      await settled(b);
    });
  });

  group('Nichts verschwindet still', () {
    test('abgemeldet: gezählt wird weiter, danach geht alles ohne Frage hinaus', () async {
      await setUpA();
      final day = await a.db.today();
      final med = await a.db.saveMed(
        MedsCompanion(name: const Value('Mittel B'), perIntake: const Value(1), startDay: Value(day)),
        [480],
      );
      await a.db.take(med, day, 480, 1);
      await a.syncer.run();
      await a.link.signOut();
      expect((await a.store.state()).phase, SyncPhase.signedOut);
      expect((await a.store.state()).lastError, leftByHand);
      expect(keys.entries.keys, isNot(contains('sync_refresh')));
      final intake = (await a.db.select(a.db.intakes).get()).firstWhere((i) => i.medId == med);
      await a.db.undoIntake(intake.id);
      await a.room('abgemeldet');
      expect(await a.waiting(), 2);
      expect(await a.login(), isA<Continue>());
      expect(await a.link.resume(), SyncEnd.done);
      expect((await onServer())['intakes']![intake.id]!['deleted_at'], isNotNull);
      await expectBoth(a, await a.rows());
    });

    test('selbst abgemeldet, während gesendet wird: der Vermerk bleibt, wie auch immer der Lauf endet', () async {
      await setUpA();
      for (final offline in [true, false]) {
        await a.room('unterwegs $offline');
        server.beforeWrite = (_) async {
          server.beforeWrite = null;
          await a.link.signOut();
          if (offline) throw const Offline();
        };
        await a.syncer.run();
        final state = await a.store.state();
        expect((state.phase, state.lastError), (SyncPhase.signedOut, leftByHand), reason: '$offline');
        expect(await a.login(), isA<Continue>());
        expect(await a.link.resume(), SyncEnd.done);
      }
    });

    // schreibt eine Sicherung, trägt danach etwas ein und spielt sie wieder ein
    Future<Rows> backToBackup() async {
      final backup = await writeBackup(a.db, words, dir: () async => base);
      await a.room('nach der Sicherung');
      expect(await a.syncer.run(), SyncEnd.done);
      final newest = await a.rows();
      pickedFile(a.file).parent.createSync();
      backup.renameSync(pickedFile(a.file).path);
      await prepareBackup(a.file, password: words, key: keys.entries['db_key']!);
      await switchOver(a.file);
      await a.reopen();
      final state = await a.store.state();
      expect((state.phase, state.email, state.epoch), (SyncPhase.none, null, null));
      return newest;
    }

    test('alte Sicherung absichtlich eingespielt: der Server folgt, sein Stand liegt daneben', () async {
      await setUpA();
      final newest = await backToBackup();
      final choose = await a.login() as Choose;
      expect((choose.phoneNewer, choose.phone.waiting), (false, null));
      final mine = await a.rows();
      expect(await a.send(), SyncEnd.done);
      await expectBoth(a, mine);
      expect(mine['rooms'], isNot(contains('nach der Sicherung')));
      expect(shared(await a.inReserve(a.reserves.last)), shared(newest));
      expect((await onServer(gone: true))['rooms'], contains('nach der Sicherung'));

      // ein drittes Handy holt genau diesen Stand
      await bJoins();
      expect(await b.take(), isTrue);
      await b.reopen();
      await expectBoth(b, mine);
    });

    test('alte Sicherung aus Versehen eingespielt: vom Server ist alles wieder da', () async {
      await setUpA();
      final newest = await backToBackup();
      expect(await a.login(), isA<Choose>());
      expect(await a.take(), isTrue);
      await a.reopen();
      await expectBoth(a, newest);
    });

    test('das alte Handy hatte noch nicht alles gesendet, zurück mit beiden Antworten', () async {
      for (final fromPhone in [true, false]) {
        server = FakeServer();
        a.use();
        await a.reopen();
        await a.db.customStatement('UPDATE sync_state SET phase = ?, epoch = NULL, slot = NULL', ['none']);
        keys.entries.removeWhere((name, _) => name != 'db_key');
        await setUpA();
        for (var i = 0; i < 4; i++) {
          await a.room('noch hier $i', at: DateTime.utc(2027, 1, 1).toIso8601String());
        }
        b = phone('neu-$fromPhone');
        await bJoins();
        expect(await b.take(), isTrue);
        await b.reopen();
        await b.room('auf dem neuen', at: DateTime.utc(2027, 1, 2).toIso8601String());
        expect(await b.syncer.run(), SyncEnd.done);
        final there = await b.rows();

        a.use();
        expect(await a.syncer.run(), SyncEnd.moved);
        expect(await a.waiting(), 4);
        final mine = await a.rows();
        final choose = await a.login() as Choose;
        expect((choose.phone.waiting, choose.phoneNewer), (4, false));
        if (fromPhone) {
          expect(await a.send(), SyncEnd.done);
          await expectBoth(a, mine);
          // das neue holt noch einmal und hat alles
          b.use();
          expect(await b.syncer.run(), SyncEnd.moved);
          expect(await b.login(), isA<Choose>());
          expect(await b.take(), isTrue);
          await b.reopen();
          await expectBoth(b, mine);
        } else {
          expect(await a.take(), isTrue);
          await a.reopen();
          await expectBoth(a, there);
          expect((await a.inReserve(a.reserves.last))['rooms'], contains('noch hier 3'));
        }
        await b.close();
      }
      a.use();
    });

    test('Server zurückgespielt: das Handy ist neuer und bringt alles wieder hin', () async {
      await setUpA();
      final dump = {...server.records};
      final seq = server.lastSeq;
      await a.room('nach dem Dump', at: DateTime.utc(2027, 1, 1).toIso8601String());
      expect(await a.syncer.run(), SyncEnd.done);
      server.records
        ..clear()
        ..addAll(dump);
      server
        ..lastSeq = seq
        ..newEpoch();
      expect(await a.syncer.run(), SyncEnd.signedOut);
      final choose = await a.login() as Choose;
      expect(choose.phoneNewer, isTrue);
      expect(await a.send(), SyncEnd.done);
      await expectBoth(a, await a.rows());
      expect((await onServer())['rooms'], contains('nach dem Dump'));
    });

    test('Handy verloren: was gesendet war, kommt zurück', () async {
      await setUpA();
      final sent = await a.rows();
      await a.room('nie gesendet');
      expect(await a.waiting(), 1);
      expect((await a.store.state()).lastOkAt, isNotNull);
      await bJoins();
      expect(await b.take(), isTrue);
      await b.reopen();
      await expectBoth(b, sent);
    });
  });

  group('halber Stand auf dem Server', () {
    // das Netz fällt weg, sobald so viele Aufrufe mit Inhalt durch sind
    void cutAfter(int pushes) {
      var through = 0;
      server.beforeWrite = (req) async {
        if (req.changes.isNotEmpty && through++ >= pushes) throw const Offline();
      };
    }

    Future<Next> loginOn(Phone one) async {
      one.use();
      if (!one.opened) await one.open();
      final next = await one.login();
      return next is NeedsKey ? one.link.recover(recovery) : next;
    }

    test('Einrichten bricht nach jedem Aufruf ab: das neue Handy erfährt, wie viel fehlt', () async {
      final rows = await a.rows();
      final total = rows.values.fold<int>(0, (sum, own) => sum + own.length);
      var cut = 0;
      for (; ; cut++) {
        server = FakeServer();
        a.use();
        await a.close();
        filled.copySync(a.file.path);
        keys.entries.removeWhere((name, _) => name != 'db_key');
        await a.open();
        recovery = (await a.login() as SetUp).text;
        cutAfter(cut);
        final end = await a.link.setUp();
        if (end == SyncEnd.done) break;
        expect(end, SyncEnd.offline);

        b = phone('neu-$cut');
        final next = await loginOn(b);
        if (cut == 0) {
          expect(next, isA<NothingYet>());
        } else {
          final there = (next as Fetch).server;
          final sent = (await onServer()).values.fold<int>(0, (sum, own) => sum + own.length);
          expect(there.waiting, sent == total ? total : anyOf(isNull, total), reason: '$cut');
          final mine = await b.rows();
          Gaps? told;
          expect(
            await b.take(
              ask: (gaps) async {
                told = gaps;
                return false;
              },
            ),
            isFalse,
          );
          expect(told!.unsent, there.waiting);
          expect(await b.rows(), mine);
        }

        // das erste sendet zu Ende, dann ist nichts mehr zu fragen
        server.beforeWrite = null;
        a.use();
        await a.reopen();
        expect(await a.syncer.run(), SyncEnd.done, reason: '$cut');
        if (cut > 0) {
          final whole = await loginOn(b) as Fetch;
          expect(whole.server.waiting, 0);
          expect(await b.take(), isTrue);
          await b.reopen();
          await expectBoth(b, rows);
        }
        await b.close();
      }
      expect(cut, greaterThan(3));
      a.use();
    });

    test('Hochladen bricht nach jedem Aufruf ab: das dritte Handy hält nichts davon für vollständig', () async {
      await setUpA();
      final start = {...server.records};
      final (seq, check) = (server.lastSeq, server.keyCheck);
      for (var cut = 0; ; cut++) {
        server = FakeServer(check)
          ..lastSeq = seq
          ..records.addAll(start);
        b = phone('neu-$cut');
        await bJoins();
        await b.db.customStatement("UPDATE tasks SET title = 'anders'");
        for (var i = 0; i < 230; i++) {
          await b.room('eigener $i');
        }
        cutAfter(cut);
        final end = await b.send();
        server.beforeWrite = null;
        final c = phone('drittes-$cut');
        final there = (await loginOn(c) as Fetch).server;
        await c.close();
        if (end == SyncEnd.done) {
          expect(there.waiting, 0);
          expect(cut, greaterThan(4));
          await b.close();
          break;
        }
        // vor dem ersten Aufruf liegt dort noch ganz der alte Stand
        expect(there.waiting, cut == 0 ? 0 : isNot(0), reason: '$cut');
        b.use();
        await b.reopen();
        expect(await b.syncer.run(), SyncEnd.done);
        await b.close();
      }
      a.use();
    });

    test('was der Server nie nimmt, zählt auch nach einem fertigen Einrichten', () async {
      await a.room('groß', name: 'x' * 70000);
      await setUpA();
      await openB();
      await b.login();
      expect((await b.link.recover(recovery) as Fetch).server.waiting, 1);
      Gaps? told;
      expect(
        await b.take(
          ask: (gaps) async {
            told = gaps;
            return true;
          },
        ),
        isTrue,
      );
      expect((told!.unsent, told!.left.length), (1, 0));
      await b.reopen();
      // zugestimmt ist zugestimmt: ab jetzt gilt, was dieses Handy hat
      expect(await b.syncer.run(), SyncEnd.done);
      final c = phone('drittes');
      expect((await loginOn(c) as Fetch).server.waiting, 0);
      await c.close();
    });

    test('Vermerk defekt oder weg, Einstellungen weg: unbekannt, nicht vollständig', () async {
      await setUpA();
      final mark = sealer.keyId(sealer.parseRecovery(recovery), openMark, const ['1']);
      final whole = {...server.records};
      for (final damage in [
        () => spoil(mark),
        () => server.records.remove(mark),
        () => server.records.remove(idOf('settings', '1')),
      ]) {
        server.records
          ..clear()
          ..addAll(whole);
        damage();
        b = phone('neu-${b.name}');
        expect((await loginOn(b) as Fetch).server.waiting, isNull);
        final told = <int?>[];
        expect(
          await b.take(
            ask: (gaps) async {
              told.add(gaps.unsent);
              return false;
            },
          ),
          isFalse,
        );
        expect(told, [null]);
        await b.close();
      }
      a.use();
    });

    test('kam die eigene Übernahme nie an und übernahm ein anderes, kommt die Frage', () async {
      await setUpA();
      await a.link.signOut();
      await a.login();
      server.beforeClaim = () async => throw const Offline();
      await expectLater(a.link.resume(), refused(LinkFault.offline));
      server.beforeClaim = null;
      await bJoins();
      expect(await b.take(), isTrue);
      await b.reopen();
      expect(await b.syncer.run(), SyncEnd.done);
      await b.room('nicht gesendet');
      a.use();
      expect(await a.login(), isA<Choose>());
    });

    test('auch, wenn das andere nur weitermacht und nichts Neues hat', () async {
      await setUpA();
      await bJoins();
      expect(await b.take(), isTrue);
      await b.reopen();
      expect(await b.syncer.run(), SyncEnd.done);
      a.use();
      expect(await a.syncer.run(), SyncEnd.moved);
      expect(await a.login(), isA<Choose>());
      server.beforeClaim = () async => throw const Offline();
      await expectLater(a.send(), refused(LinkFault.offline));
      server.beforeClaim = null;
      b.use();
      await b.link.signOut();
      expect(await b.login(), isA<Continue>());
      expect(await b.link.resume(), SyncEnd.done);
      a.use();
      expect(await a.login(), isA<Choose>());
    });

    test('ein zweiter Weg zugleich wird abgewiesen, der erste geht durch', () async {
      await setUpA();
      final rows = await a.rows();
      await bJoins();
      final first = b.take();
      while (b.link.progress.value == null) {
        await Future<void>.delayed(Duration.zero);
      }
      await expectLater(b.take(), refused(LinkFault.busy));
      await expectLater(b.send(), refused(LinkFault.busy));
      expect(b.link.progress.value, isNotNull);
      expect(await first, isTrue);
      await b.reopen();
      await expectBoth(b, rows);
    });
  });

  group('Störungen beim Holen', () {
    // legt etwas auf den Server, das so nie ein ganzes Handy verlassen hätte
    Future<void> onlyServer(String table, Map<String, Object?> row) async {
      final master = sealer.parseRecovery(recovery);
      final t = syncTables.firstWhere((t) => t.name == table);
      final id = serverId(sealer, master, t, rowKey(t, row));
      final body = jsonEncode(bodyOf(t, row, AppDb.newest));
      final [sealed] = await sealer.sealMany(master, [SealItem(table: table, id: id, deleted: false, body: body)]);
      final tag = sealer.tableTag(master, table);
      server.records[id] = Record(tbl: tag, id: id, version: 1, seq: ++server.lastSeq, deleted: false, sealed: sealed);
    }

    const at = '2026-12-23T10:00:00.000Z';

    test('fehlt ein Elternteil: freiwilliger Verweis leer, Pflichtverweis ohne die Zeile, auch deren Kinder', () async {
      await setUpA();
      final rows = await a.rows();
      final task = {...rows['tasks']!.values.first, 'id': 'ohne Raum', 'room_id': 'weg'};
      await onlyServer('tasks', task);
      await onlyServer('subtasks', {...rows['subtasks']!.values.first, 'id': 'ohne Aufgabe', 'task_id': 'weg'});
      await onlyServer('ways', {...rows['ways']!.values.first, 'id': 'x'});
      await bJoins();
      Gaps? told;
      expect(
        await b.take(
          ask: (gaps) async {
            told = gaps;
            return false;
          },
        ),
        isFalse,
      );
      expect(
        [told!.left, told!.cleared],
        [
          {'subtasks': 1},
          {'tasks': 1},
        ],
      );
      expect(server.writer, 1);
      expect(b.dir.listSync().map((f) => f.uri.pathSegments.last), ['schritt.db']);
      expect(await b.take(ask: (_) async => true), isTrue);
      await b.reopen();
      final got = await b.rows();
      expect(got['tasks']!['ohne Raum'], {...task, 'room_id': null});
      expect(got['subtasks'], isNot(contains('ohne Aufgabe')));
      expect(await b.db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
    });

    test('Nachweis ohne Aufgabe bleibt liegen, der Ort kommt mit, ein eigener Timer nicht', () async {
      await setUpA();
      const proof = {'local_day': '2026-12-22', 'kind': 'note', 'note': 'Mit Musik', 'updated_at': at};
      final known = (await a.rows())['tasks']!.keys.first;
      await onlyServer('proofs', {...proof, 'task_id': known});
      await onlyServer('proofs', {...proof, 'task_id': 'weg'});
      await onlyServer('places', {'id': 'ort', 'name': 'Sport', 'lat': 50.0, 'lon': 8.0, 'updated_at': at});
      await bJoins();
      await b.db.customStatement(
        'INSERT INTO focus_runs (id, task_id, local_day, started_at, ends_at, minutes) '
        "VALUES (1, 'von hier', '2026-12-23', '$at', '$at', 10)",
      );
      Gaps? told;
      expect(
        await b.take(
          ask: (gaps) async {
            told = gaps;
            return true;
          },
        ),
        isTrue,
      );
      expect(told!.left, {'proofs': 1});
      await b.reopen();
      expect([for (final p in await b.db.select(b.db.proofs).get()) (p.taskId, p.note)], [(known, 'Mit Musik')]);
      expect((await b.db.select(b.db.places).getSingle()).id, 'ort');
      expect(await b.db.select(b.db.focusRuns).get(), isEmpty);
    });

    test('Umgelegtes bleibt mit seinem Ziel, auch wenn es den anderen Wunsch nicht mehr gibt', () async {
      await fill20(a.db);
      await setUpA();
      const moved = {'goal_id': 'v20-rad', 'at': at, 'day': '2026-12-25', 'cents': -700, 'way': 'transfer'};
      await onlyServer('save_steps', {...moved, 'id': 'ohne Ziel', 'to_goal_id': 'weg', 'updated_at': at});
      await bJoins();
      expect(await b.take(), isTrue);
      await b.reopen();
      expect(
        {
          for (final s in await b.db.select(b.db.saveSteps).get())
            if (s.way == PotWay.transfer) (s.id, s.goalId, s.toGoalId),
        },
        {('v20-um', 'v20-lampe', 'v20-rad'), ('ohne Ziel', 'v20-rad', 'weg')},
      );
      // kein Verweis hält den Wunsch fest oder nimmt fremde Schritte mit
      await b.db.customStatement("DELETE FROM save_steps WHERE goal_id = 'v20-rad'");
      await b.db.customStatement("DELETE FROM save_goals WHERE id = 'v20-rad'");
      expect({for (final s in await b.db.select(b.db.saveSteps).get()) s.id}, {'v20-kauf', 'v20-um'});
    });

    test('Nächte und Nickerchen, die sich nicht lesen lassen, kommen nicht mit und ersetzen keine von hier', () async {
      const night = 'INSERT INTO sleep (id, day, minutes, updated_at) VALUES';
      const nap = 'INSERT INTO naps (id, day, start_at, end_at, minutes, updated_at) VALUES';
      await a.db.customStatement('DELETE FROM sleep');
      await a.db.customStatement('DELETE FROM naps');
      for (final (i, id) in ['gut', 'schlecht', 'hier besser'].indexed) {
        await a.db.customStatement("$night ('$id', '2026-12-0${i + 1}', 420, '$at')");
        await a.db.customStatement("$nap ('$id', '2026-12-20', '$at', '$at', 20, '$at')");
      }
      await a.db.customStatement("UPDATE sleep SET source = 'ring' WHERE id <> 'gut'");
      await a.db.customStatement("UPDATE naps SET start_at = 'neulich' WHERE id <> 'gut'");
      await setUpA();
      await bJoins();
      await b.db.customStatement("$night ('andere id', '2026-12-03', 410, '$at')");
      await b.db.customStatement(
        'INSERT INTO sleep (id, day, minutes, updated_at, deleted_at) '
        "VALUES ('gelöscht', '2026-12-03', 300, '$at', '$at')",
      );
      await b.db.customStatement("$nap ('hier besser', '2026-12-20', '$at', '$at', 25, '$at')");
      Gaps? told;
      expect(
        await b.take(
          ask: (gaps) async {
            told = gaps;
            return true;
          },
        ),
        isTrue,
      );
      expect(told!.left, {'sleep': 1, 'naps': 1});
      await b.reopen();
      expect({for (final s in await b.db.select(b.db.sleep).get()) s.id: s.minutes}, {'gut': 420, 'andere id': 410});
      expect({for (final n in await b.db.select(b.db.naps).get()) n.id: n.minutes}, {'gut': 20, 'hier besser': 25});
      // die bessere von hier ersetzt danach die kaputte dort
      expect(await b.waiting(), 2);
      expect(await b.syncer.run(), SyncEnd.done);
      expect((await onServer())['sleep']!['andere id']!['minutes'], 410);
      expect((await onServer())['naps']!['hier besser']!['minutes'], 25);
    });

    test(
      'ist die kaputte Nacht hier gelöscht, kommt auch die gültige daneben mit; Gelöschtes bleibt gelöscht',
      () async {
        const night = 'INSERT INTO sleep (id, day, minutes, updated_at, deleted_at) VALUES';
        await a.db.customStatement('DELETE FROM sleep');
        await a.db.customStatement(
          "$night ('x', '2026-12-21', -5, '$at', NULL), ('weg', '2026-12-22', -5, '$at', '$at')",
        );
        await setUpA();
        await bJoins();
        await b.db.customStatement('DELETE FROM sleep');
        await b.db.customStatement(
          "$night ('x', '2026-12-21', 300, '$at', '$at'), ('uhr', '2026-12-21', 433, '$at', NULL), "
          "('hier', '2026-12-22', 410, '$at', NULL)",
        );
        Gaps? told;
        expect(
          await b.take(
            ask: (gaps) async {
              told = gaps;
              return true;
            },
          ),
          isTrue,
        );
        expect(told!.left, {'sleep': 1});
        await b.reopen();
        final nights = await b.db.customSelect('SELECT id, deleted_at FROM sleep').get();
        expect({for (final n in nights) n.data['id']: n.data['deleted_at']}, {'x': at, 'uhr': null});
        expect(await b.waiting(), 2);
        expect(await b.syncer.run(), SyncEnd.done);
        final there = (await onServer())['sleep']!;
        expect((there['x']!['deleted_at'], there['uhr']!['minutes']), (at, 433));
      },
    );

    test('ein Ausflug behält seine Ausgabe, auch gelöscht oder wenn es sie nirgends mehr gibt', () async {
      await fill20(a.db);
      for (final (id, gone) in [('bleibt', 'NULL'), ('gelöscht', "'$at'")]) {
        await a.db.customStatement(
          'INSERT INTO expenses (id, at, day, cents, updated_at, deleted_at) '
          "VALUES ('$id', '$at', '2026-12-28', 350, '$at', $gone)",
        );
      }
      for (final spend in ['bleibt', 'gelöscht', 'weg']) {
        await a.db.customStatement(
          'INSERT INTO outings (id, day, title, stay_min, spend_id, updated_at) '
          "VALUES ('$spend', '2026-12-28', 'Mühle', 60, '$spend', '$at')",
        );
      }
      await setUpA();
      await bJoins();
      expect(await b.take(), isTrue);
      await b.reopen();
      expect(
        {for (final o in await b.db.select(b.db.outings).get()) o.id: o.spendId},
        {'v20-see': 'v20-eintritt', 'bleibt': 'bleibt', 'gelöscht': 'gelöscht', 'weg': 'weg'},
      );
    });

    test('beim Hochladen nennt die Frage, was nicht in die Reserve passt', () async {
      await setUpA();
      final rows = await a.rows();
      await onlyServer('subtasks', {...rows['subtasks']!.values.first, 'id': 'ohne Aufgabe', 'task_id': 'weg'});
      await bJoins();
      final told = <Gaps>[];
      Future<bool> tell(Gaps gaps) async {
        told.add(gaps);
        return told.length > 1;
      }

      expect(await b.send(ask: tell), isNull);
      expect(server.writer, 1);
      expect(b.reserves, isEmpty);
      expect(await b.send(ask: tell), SyncEnd.done);
      expect(told.last.left, {'subtasks': 1});
      expect(b.reserves, hasLength(1));
    });

    test('zwei Zeilen an einer Eindeutig-Regel: die später geänderte gilt', () async {
      await setUpA();
      Map<String, Object?> mood(String id, String changed, int value) => {
        'id': id,
        'day': '2036-12-23',
        'mood': value,
        'updated_at': changed,
      };
      // in verschiedenen Zeitzonen, als Text wäre die Reihenfolge falsch
      await onlyServer('moods', mood('früher', '2036-12-23T12:00:00.000+01:00', 2));
      await onlyServer('moods', mood('später', '2036-12-23T11:30:00.000Z', 4));
      await onlyServer('moods', mood('dazwischen', '2036-12-23T11:15:00.000Z', 3));
      await bJoins();
      Gaps? told;
      expect(
        await b.take(
          ask: (gaps) async {
            told = gaps;
            return true;
          },
        ),
        isTrue,
      );
      expect(told!.left, {'moods': 2});
      expect(told!.cleared, isEmpty);
      await b.reopen();
      final got = (await b.rows(['moods']))['moods']!;
      expect((got['später']?['mood'], got['früher'], got['dazwischen']), (4, null, null));
    });

    test('ein defekter Datensatz: geholt wird nichts, hochladen geht nach einer zweiten Frage', () async {
      await setUpA();
      final rows = await a.rows();
      final victim = server.records[idOf('rooms', rows['rooms']!.keys.first)]!;
      server.records[victim.id] = Record(
        tbl: victim.tbl,
        id: victim.id,
        version: 1,
        seq: victim.seq,
        deleted: false,
        sealed: base64.encode([...base64.decode(victim.sealed)]..[9] ^= 1),
      );
      await bJoins();
      await b.room('eigener');
      expect((await b.login() as Choose).broken, 1);
      final mine = await b.rows(), epoch = server.epoch;
      await expectLater(
        b.take(),
        throwsA(isA<LinkRefused>().having((e) => (e.fault, e.count), 'Fehler', (LinkFault.broken, 1))),
      );
      expect(await b.rows(), mine);
      expect((server.epoch, server.writer), (epoch, 1));
      expect(b.reserves, isEmpty);

      expect(await b.send(ask: (gaps) async => gaps.broken.length != 1), isNull);
      expect(server.writer, 1);
      expect(await b.send(ask: (gaps) async => gaps.broken.length == 1), SyncEnd.done);
      await expectLater(b.link.login(mail, ''), completion(isA<Continue>()));
      expect(await b.link.resume(), SyncEnd.done);
      expect(b.syncer.compared, (queued: 0, surplus: 0, broken: 0));
      expect(rows, isNotEmpty);
    });

    void untouched(Map<String, String> spoiled) => expect(
      {for (final id in spoiled.keys) id: (server.records[id]!.sealed, server.records[id]!.deleted)},
      {for (final MapEntry(key: id, value: sealed) in spoiled.entries) id: (sealed, false)},
    );

    Matcher broken(LinkFault fault, Map<String, int> tables) => throwsA(
      isA<LinkRefused>()
          .having((e) => e.fault, 'fault', fault)
          .having((e) => e.count, 'count', tables.values.fold<int>(0, (sum, n) => sum + n))
          .having((e) => e.broken, 'broken', tables),
    );

    // ändert etwas, sendet und lässt einen Vollvergleich laufen
    Future<void> everyday(Phone one, String room) async {
      await one.room(room);
      expect(await one.syncer.run(), SyncEnd.done);
      now = now.add(const Duration(days: 31));
      expect(await one.syncer.run(), SyncEnd.done);
      expect(await one.syncer.run(), SyncEnd.done);
      expect((await onServer(broken: true))['rooms'], contains(room));
    }

    test('ohne den einen defekten: der Rest kommt, er selbst bleibt liegen und wird weiter genannt', () async {
      await setUpA();
      await onlyServer('rooms', {'id': 'kaputt', 'name': 'Bad', 'position': 9, 'updated_at': at, 'deleted_at': null});
      final spoiled = {idOf('rooms', 'kaputt'): spoil(idOf('rooms', 'kaputt'))};
      final rows = await a.rows();
      await bJoins();
      await expectLater(b.take(), broken(LinkFault.broken, {'rooms': 1}));
      final told = <Gaps>[];
      Future<bool> tell(Gaps gaps) async {
        told.add(gaps);
        return told.length > 1;
      }

      expect(await b.take(ask: tell, withoutBroken: true), isFalse);
      expect(server.writer, 1);
      expect(await b.take(ask: tell, withoutBroken: true), isTrue);
      expect(
        [told.last.left, told.last.cleared, told.last.broken],
        [
          isEmpty,
          isEmpty,
          {'rooms': 1},
        ],
      );
      await b.reopen();
      expect(shared(await b.rows()), shared(rows));
      final state = await b.store.state();
      expect((state.phase, state.broken), (SyncPhase.active, 1));
      expect(state.spared, {'rooms': spoiled.keys.toList()});

      await everyday(b, 'neu');
      untouched(spoiled);
      expect(b.syncer.compared, (queued: 0, surplus: 0, broken: 1));
      expect((await b.store.state()).broken, 1);
      expect(await b.waiting(), 0);

      // auch nach Abmelden und Weiter
      await b.link.signOut();
      expect(await b.login(), isA<Continue>());
      expect(await b.link.resume(), SyncEnd.done);
      untouched(spoiled);
      expect((await b.store.state()).spared, isNotEmpty);
      expect(await b.store.state().then((s) => s.broken), 1);
    });

    test('viele defekte, auch Eltern: Pflichtkinder fehlen, freiwillige Verweise sind leer', () async {
      await a.room('eltern');
      final any = await a.rows();
      final task = {...any['tasks']!.values.first, 'id': 'kind', 'room_id': 'eltern'};
      final parent = {...any['tasks']!.values.first, 'id': 'weg', 'room_id': null};
      await setUpA();
      await onlyServer('tasks', task);
      await onlyServer('tasks', parent);
      await onlyServer('subtasks', {...any['subtasks']!.values.first, 'id': 'enkel', 'task_id': 'weg'});
      final meals = any['meals']!.keys.toList();
      final spoiled = {
        for (final id in [idOf('rooms', 'eltern'), idOf('tasks', 'weg'), for (final key in meals) idOf('meals', key)])
          id: spoil(id),
      };
      await bJoins();
      final tables = {'rooms': 1, 'tasks': 1, 'meals': meals.length};
      await expectLater(b.take(), broken(LinkFault.broken, tables));
      late Gaps told;
      expect(
        await b.take(
          ask: (gaps) async {
            told = gaps;
            return true;
          },
          withoutBroken: true,
        ),
        isTrue,
      );
      expect(told.broken, tables);
      expect((told.left['subtasks'], told.cleared['tasks']), (1, 1));
      await b.reopen();
      final got = await b.rows();
      expect((got['tasks']!['kind']!['room_id'], got['subtasks']!['enkel'], got['meals']!.length), (null, null, 0));
      expect(await b.db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
      await everyday(b, 'neu');
      untouched(spoiled);
      expect((await b.store.state()).broken, spoiled.length);
      expect(server.records[idOf('subtasks', 'enkel')]!.deleted, isFalse);
    });

    test('dieselbe Nummer wie ein defekter: der eigene Eintrag wartet sichtbar, überschrieben wird nichts', () async {
      await setUpA();
      final spoiled = {idOf('settings', '1'): spoil(idOf('settings', '1'))};
      await bJoins();
      expect(await b.take(ask: (_) async => true, withoutBroken: true), isTrue);
      await b.reopen();
      await b.db.savePrefs(const SettingsCompanion(dailyGoal: Value(5)));
      await everyday(b, 'neu');
      untouched(spoiled);
      expect([for (final w in await b.store.waiting()) (w.part, w.stuck, w.count)], [(SyncPart.settings, true, 1)]);
      expect((await b.store.state()).broken, 1);

      // das alte Handy hat es noch und macht es nach seiner Frage heil
      a.use();
      expect(await a.syncer.run(), SyncEnd.moved);
      expect((await a.login() as Choose).broken, 1);
      expect(await a.send(ask: (gaps) async => gaps.broken.length == 1), SyncEnd.done);
      await expectBoth(a, await a.rows());
    });

    test('nach „Hochladen“ gilt die Schonung nicht mehr, der alte Umschlag bleibt im Datensatz', () async {
      await setUpA();
      await onlyServer('rooms', {'id': 'kaputt', 'name': 'Bad', 'position': 9, 'updated_at': at, 'deleted_at': null});
      final id = idOf('rooms', 'kaputt');
      final sealed = spoil(id);
      await bJoins();
      expect(await b.take(ask: (_) async => true, withoutBroken: true), isTrue);
      await b.reopen();
      a.use();
      expect(await a.syncer.run(), SyncEnd.moved);
      await a.login();
      expect(await a.take(ask: (_) async => true, withoutBroken: true), isTrue);
      await a.reopen();
      b.use();
      expect(await b.syncer.run(), SyncEnd.moved);
      expect(await b.login(), isA<Choose>());
      expect(await b.send(ask: (gaps) async => gaps.broken.length == 1), SyncEnd.done);
      final state = await b.store.state();
      expect((state.spared.length, state.broken, state.clearing), (0, 0, false));
      final [opened] = await sealer.openMany(sealer.parseRecovery(recovery), [
        SealItem(table: 'rooms', id: id, deleted: true, body: server.records[id]!.sealed),
      ]);
      expect(jsonDecode(opened.body), {'_gone': 1, '_lost': sealed});
    });

    test('alles defekt: auch mit Zustimmung wird nichts geholt', () async {
      await setUpA();
      await bJoins();
      final mine = await b.rows();
      final settings = idOf('settings', '1');
      final mark = sealer.tableTag(sealer.parseRecovery(recovery), openMark);
      final data = [
        for (final r in server.records.values)
          if (r.tbl != mark) r.id,
      ];
      for (final id in data.where((id) => id != settings)) {
        spoil(id);
      }
      for (final last in [null, settings]) {
        if (last != null) spoil(last);
        await b.login();
        await expectLater(
          b.take(ask: (_) => fail('gefragt'), withoutBroken: true),
          throwsA(
            isA<LinkRefused>()
                .having((e) => e.fault, 'fault', LinkFault.allBroken)
                .having((e) => e.count, 'count', data.length - (last == null ? 1 : 0)),
          ),
        );
      }
      expect(await b.rows(), mine);
      expect(server.writer, 1);
      expect(b.reserves, isEmpty);
    });

    test('ohne defekte holen, Abbruch nach jedem Schritt', () async {
      await setUpA();
      await onlyServer('rooms', {'id': 'kaputt', 'name': 'Bad', 'position': 9, 'updated_at': at, 'deleted_at': null});
      final id = idOf('rooms', 'kaputt');
      final spoiled = {id: spoil(id)};
      final rows = await a.rows();
      for (final step in ['gelesen', 'kopiert', 'übernommen', 'fertig']) {
        b = phone('neu-$step');
        await bJoins();
        await b.room('eigener');
        final mine = await b.rows();
        b.dieAfter = step;
        await expectLater(b.take(ask: (_) async => true, withoutBroken: true), refused(LinkFault.failed));
        await b.reopen();
        expect(await b.rows(), mine, reason: step);
        expect((await b.store.state()).spared, isEmpty, reason: step);
        await b.login();
        await expectLater(b.take(), refused(LinkFault.broken), reason: step);
        expect(await b.take(ask: (_) async => true, withoutBroken: true), isTrue, reason: step);
        await b.reopen();
        expect(shared(await b.rows()), shared(rows), reason: step);
        expect(await b.syncer.run(), SyncEnd.done, reason: step);
        untouched(spoiled);
        await b.close();
      }
      a.use();
    });

    test('Datensätze aus einer neueren Fassung: nichts ändert sich', () async {
      await setUpA();
      final rows = await a.rows();
      final master = sealer.parseRecovery(recovery);
      final rooms = syncTables.firstWhere((t) => t.name == 'rooms');
      final row = {...rows['rooms']!.values.first, 'id': 'neuer'};
      final id = serverId(sealer, master, rooms, 'neuer');
      final body = jsonEncode(bodyOf(rooms, row, AppDb.newest + 1));
      final [sealed] = await sealer.sealMany(master, [SealItem(table: 'rooms', id: id, deleted: false, body: body)]);
      server.records[id] = Record(
        tbl: sealer.tableTag(master, 'rooms'),
        id: id,
        version: 1,
        seq: ++server.lastSeq,
        deleted: false,
        sealed: sealed,
      );
      await openB();
      final mine = await b.rows();
      await b.login();
      await expectLater(b.link.recover(recovery), refused(LinkFault.newer));
      await expectLater(b.take(), refused(LinkFault.newer));
      expect(await b.rows(), mine);
      expect(server.writer, 1);
      // der Schlüssel liegt jetzt da, ein zweiter kommt nicht dazu
      await expectLater(b.link.recover(recovery), refused(LinkFault.newer));
      expect(keys.entries.keys.where((name) => name.startsWith('sync_key')), ['sync_key_1']);
    });

    // das alte Handy sendet kurz vor claim noch etwas, so oft wie verlangt
    void lateFrom(Phone late, int times) {
      final back = Phone.inHand!;
      var turn = 0;
      server.beforeClaim = () async {
        if (turn == times) return;
        late.use();
        await late.room('gerade noch ${turn++}');
        expect(await late.syncer.run(), SyncEnd.done);
        back.use();
      };
    }

    test('das alte Handy sendet zwischen Kopieren und Übernehmen noch etwas: es kommt mit', () async {
      await setUpA();
      await bJoins();
      lateFrom(a, 2);
      expect(await b.take(), isTrue);
      await b.reopen();
      final rows = await a.rows();
      expect(rows['rooms'], contains('gerade noch 1'));
      await expectBoth(b, rows);
    });

    test('auch beim Hochladen: es liegt in der Reserve', () async {
      await setUpA();
      await bJoins();
      await b.room('eigener');
      lateFrom(a, 2);
      expect(await b.send(), SyncEnd.done);
      expect((await b.inReserve(b.reserves.last))['rooms'], contains('gerade noch 1'));
      await expectBoth(b, await b.rows());
    });

    test('hört das alte nicht auf zu senden, ändert sich nichts', () async {
      await setUpA();
      await bJoins();
      final mine = await b.rows();
      lateFrom(a, 3);
      await expectLater(b.take(), refused(LinkFault.signInAgain));
      expect(await b.rows(), mine);
      expect(server.writer, 1);
    });

    test(
      'Antwort auf die Übernahme verloren: nach dem Anmelden weiter, nur beim Holen kommt die Frage wieder',
      () async {
        Future<void> lost(Phone one, Future<Object?> Function() way, Matcher next) async {
          server.loseClaims = 1;
          final mine = await one.rows();
          await expectLater(way(), refused(LinkFault.offline));
          await expectLater(way(), refused(LinkFault.signInAgain));
          expect(await one.rows(), mine);
          expect(await one.login(), next);
        }

        recovery = (await a.login() as SetUp).text;
        await lost(a, a.link.setUp, isA<Continue>());
        expect(await a.link.resume(), SyncEnd.done);
        await a.link.signOut();
        await a.room('abgemeldet');
        expect(await a.login(), isA<Continue>());
        await lost(a, a.link.resume, isA<Continue>());
        expect(await a.link.resume(), SyncEnd.done);
        final rows = await a.rows();
        await expectBoth(a, rows);

        await bJoins();
        await b.room('eigener');
        await lost(b, b.take, isA<Choose>());
        expect(await onServer(), shared(rows));
        await lost(b, b.send, isA<Continue>());
        expect(await b.link.resume(), SyncEnd.done);
        await expectBoth(b, await b.rows());
        expect((await onServer())['rooms'], contains('eigener'));
      },
    );

    test('Holen gewählt, Antwort verloren, früher einmal Hochladen begonnen: es kommt trotzdem die Frage', () async {
      await setUpA();
      await bJoins();
      await b.room('eigener');
      server.beforeClaim = () async => throw const Offline();
      await expectLater(b.send(), refused(LinkFault.offline));
      server
        ..beforeClaim = null
        ..loseClaims = 1;
      await expectLater(b.take(), refused(LinkFault.offline));
      expect(await b.login(), isA<Choose>());
    });

    test('kein Netz, klingelt gleich, zu wenig Rechte im Keystore: hier gilt weiter das Alte', () async {
      await setUpA();
      await bJoins();
      final mine = await b.rows(), own = await b.own();
      server.faults.add(const Offline());
      await expectLater(b.take(), refused(LinkFault.offline));
      b.host.soon.add(true);
      await expectLater(b.take(), refused(LinkFault.wakeSoon));
      expect(server.writer, 1);
      b.host.kept.add(false);
      await expectLater(b.take(), refused(LinkFault.failed));
      expect(await b.rows(), mine);
      expect(await b.own(), own);
      expect(b.reserves, isEmpty);
      // ohne neue Anmeldung geht es gleich noch einmal
      expect(await b.take(), isTrue);
      await b.reopen();
      await expectBoth(b, await b.rows());
    });

    test('was ein Wecker während der Frage einträgt, geht nicht verloren', () async {
      await setUpA();
      await onlyServer('subtasks', {...(await a.rows())['subtasks']!.values.first, 'id': 'x', 'task_id': 'weg'});
      await bJoins();
      expect(
        await b.take(
          ask: (_) async {
            await b.db.customStatement(
              "INSERT INTO wake_log (id, alarm_id, started_at, ended_at, how) VALUES ('k', 'f', '$at', '$at', 'photo')",
            );
            return true;
          },
        ),
        isTrue,
      );
      await b.reopen();
      expect(await b.db.select(b.db.wakeLog).get(), hasLength(1));
    });

    test('Termine im Kalender: die alten gehen weg, die Verweise auch', () async {
      await setUpA();
      await bJoins();
      final task = await b.db.saveTask(
        const TasksCompanion(title: Value('Müll'), repeatKind: Value(RepeatKind.daily), startDay: Value('2026-12-23')),
        const [],
      );
      final start = DateTime.now().add(const Duration(days: 1));
      b.calendars.invite('termin', 'Müll', start, start.add(const Duration(hours: 1)), null);
      await b.db.customStatement(
        'INSERT INTO cal_links (task_id, local_day, calendar_id, event_id, wrote_start_ms, wrote_end_ms, task_min) '
        "VALUES (?, '2099-12-31', 'g', 'termin', 0, 0, 600)",
        [task],
      );
      expect(await b.take(), isTrue);
      expect(b.calendars.stored, isEmpty);
      await b.reopen();
      expect(await b.db.customSelect('SELECT * FROM cal_links').get(), isEmpty);
      final [link] = b.inReserveRaw('SELECT event_id FROM cal_links');
      expect(link, {'event_id': 'termin'});
    });
  });

  group('Schlüssel', () {
    test('vertippt, von einem anderen Konto, unlesbar: gespeichert wird nur der richtige', () async {
      await setUpA();
      await openB();
      await b.login();
      final wrong = recovery.replaceFirst(recovery[0], recovery[0] == 'A' ? 'B' : 'A');
      await expectLater(b.link.recover(wrong), refused(LinkFault.typo));
      await expectLater(b.link.recover('abc'), refused(LinkFault.typo));
      await expectLater(b.link.recover(sealer.recoveryText(sealer.newMaster())), refused(LinkFault.wrongKey));
      expect(keys.entries.keys.where((name) => name.startsWith('sync_key')), isEmpty);
      expect(await b.link.recover(recovery.toLowerCase()), isA<Fetch>());
      expect(await b.take(), isTrue);
      await b.reopen();

      // da, aber nicht zu entschlüsseln: es entsteht ein zweiter Eintrag, der alte bleibt
      final old = keys.entries['sync_key_1'];
      keys.sealed.add('sync_key_1');
      expect(await b.syncer.run(), SyncEnd.keyUnreadable);
      expect((await b.login() as NeedsKey).unreadable, isTrue);
      expect(await b.link.recover(recovery), isA<Continue>());
      expect(await b.link.resume(), SyncEnd.done);
      expect((keys.entries['sync_key_1'], (await b.store.state()).slot), (old, 2));
    });

    test('nach reset-keys: ein neuer Schlüssel, alles geht neu hinaus', () async {
      await setUpA();
      final first = recovery;
      server.resetKeys();
      expect(await a.syncer.run(), SyncEnd.signedOut);
      final next = await a.login() as SetUp;
      expect(next.text, isNot(first));
      recovery = next.text;
      expect(await a.link.setUp(), SyncEnd.done);
      await expectBoth(a, await a.rows());
      expect((await a.store.state()).slot, 2);
    });

    test('falsches Passwort, zu oft, kein Netz', () async {
      for (final (fault, seen) in [
        (const ApiError('bad_login'), LinkFault.badLogin),
        (const ApiError('too_many', Duration(minutes: 9)), LinkFault.tooMany),
        (const ApiError('internal'), LinkFault.server),
        (const Offline(), LinkFault.offline),
        (const Untrusted(), LinkFault.untrusted),
        (const ApiError('garbled'), LinkFault.server),
      ]) {
        server.loginFaults.add(fault);
        await expectLater(a.login(), refused(seen));
        expect(a.link.progress.value, isNull);
      }
      expect(keys.entries.keys, ['db_key']);
    });

    test('abtippen verzeiht, was sich auf Papier gleicht', () {
      final next = SetUp(['0000', '1111', ...List.filled(12, 'ABCD')].join('-'));
      expect([next.matches(0, 'oO0o'), next.matches(1, 'iIlL'), next.matches(0, '1111')], [true, true, false]);
    });

    test('nur anmelden: gemerkt werden Token und E-Mail, gesichert wird nichts', () async {
      await a.login();
      await a.link.signInOnly();
      expect(keys.entries.keys, unorderedEquals(['db_key', 'sync_refresh', 'sync_email']));
      expect((await a.store.state()).phase, SyncPhase.none);
      expect(server.records, isEmpty);

      // abgebrochen beim Einschalten: die Anmeldung für die Fotos gilt weiter
      final kept = keys.entries['sync_refresh'];
      await a.login();
      await a.link.cancel();
      expect(keys.entries['sync_refresh'], kept);
      expect(await a.syncer.account.signedIn(), isTrue);
    });

    test('der Schlüssel lässt sich noch einmal zeigen, solange er lesbar ist', () async {
      await setUpA();
      expect(await a.link.showKey(), recovery);
      keys.sealed.add('sync_key_1');
      await expectLater(a.link.showKey(), refused(LinkFault.keyUnreadable));
    });

    test('abbrechen beim Lesen und beim Kopieren: hier bleibt alles, danach geht es noch mal', () async {
      await setUpA();
      await bJoins();
      final before = await b.rows();
      final epoch = server.epoch;
      for (final step in [LinkStep.reading, LinkStep.copying]) {
        void stopThen() {
          if (b.link.progress.value?.step == step) b.link.stop();
        }

        b.link.progress.addListener(stopThen);
        await expectLater(b.take(ask: (_) async => true), refused(LinkFault.paused));
        b.link.progress.removeListener(stopThen);
        expect((b.syncer.held, b.switched, server.epoch), (false, 0, epoch));
        expect(await b.rows(), before);
      }
      expect(await b.take(), isTrue);
    });

    test('abgebrochen nach der Anmeldung: hier bleibt nichts zurück', () async {
      await setUpA();
      await openB();
      await b.login();
      await b.link.cancel();
      expect(keys.entries.keys, ['db_key']);
      a.use();
      await a.room('weiter');
      expect(await a.syncer.run(), SyncEnd.done);
    });
  });

  test('Sicherung bei laufendem Abgleich: keine Spur vom Konto, und sie kommt ganz zurück', () async {
    await setUpA();
    await a.room('wartet');
    final rows = await a.rows();
    final backup = await writeBackup(a.db, words, dir: () async => base);
    final raw = sqlite3.open(backup.path);
    unlockWith(raw, words);
    expect(raw.select('SELECT * FROM outbox'), isEmpty);
    final [state] = raw.select('SELECT * FROM sync_state');
    expect({...state}..removeWhere((_, value) => value == null || value == 0), {'id': 1, 'phase': 'none'});
    raw.execute("PRAGMA rekey = ''");
    raw.close();
    final plain = latin1.decode(backup.readAsBytesSync());
    final token = keys.entries['sync_refresh']!;
    for (final secret in [mail, server.epoch, token, keys.entries['sync_key_1']!]) {
      expect(plain.contains(secret), isFalse);
    }
    backup.deleteSync();

    final again = await writeBackup(a.db, words, dir: () async => base);
    pickedFile(a.file).parent.createSync();
    again.renameSync(pickedFile(a.file).path);
    await prepareBackup(a.file, password: words, key: keys.entries['db_key']!);
    await switchOver(a.file);
    await a.reopen();
    expect(a.swap, Swap.done);
    expect(shared(await a.rows()), shared(rows));
  });
}
