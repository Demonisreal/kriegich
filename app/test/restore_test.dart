import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/internal/versioned_schema.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/backup.dart';
import 'package:schritt/data/cipher.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/film_marks.dart';
import 'package:schritt/data/fridge.dart';
import 'package:schritt/data/health.dart';
import 'package:schritt/data/health_tables.dart';
import 'package:schritt/data/journeys.dart';
import 'package:schritt/data/key.dart' show Left, dropLeft;
import 'package:schritt/data/money.dart';
import 'package:schritt/data/month.dart';
import 'package:schritt/data/outing_pages.dart';
import 'package:schritt/data/outings.dart';
import 'package:schritt/data/plants.dart';
import 'package:schritt/data/prices.dart';
import 'package:schritt/data/purchases.dart';
import 'package:schritt/data/receipts.dart';
import 'package:schritt/data/restore.dart';
import 'package:schritt/data/same_payment.dart';
import 'package:schritt/data/shops.dart';
import 'package:schritt/data/stash.dart';
import 'package:schritt/data/swap.dart';
import 'package:schritt/data/trips.dart';
import 'package:schritt/data/wardrobe.dart';
import 'package:schritt/debug/sample_data.dart';
import 'package:schritt/features/today/today.dart' show motivationInput;
import 'package:schritt/features/wardrobe/wardrobe.dart';
import 'package:schritt/src/rust/api/climb.dart';
import 'package:schritt/src/rust/api/motivation.dart' show standing;
import 'package:schritt/src/rust/api/shop.dart' show Aisle;
import 'package:schritt/src/rust/api/suggest.dart' show FilmId;
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/api/wake.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/wake/wake.dart';
import 'package:sqlite3/sqlite3.dart';

import 'fakes.dart';
import 'keystore.dart';
import 'new_areas.dart';

const key = '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';
final other = key.replaceFirst('00', 'ff');
const words = 'anker-birke-dose-eule-fluss-garten';

const _off = '2026-12-23T09:00:00.000Z';

// gelten nur auf dem alten Handy
const _reset = {'read_calendar_ids', 'target_calendar_id', 'notify_asked'};

// so schrieb die App ihre Sicherung in Fassung 2 und 3
class OlderDb extends AppDb {
  OlderDb(super.e, this.version, {super.dir});

  final int version;

  @override
  int get schemaVersion => version;
}

class BrokenDb extends AppDb {
  BrokenDb(super.e, {super.dir});

  @override
  int get schemaVersion => 23;

  @override
  MigrationStepWithVersion get upgrades => (from, db) async {
    if (from < 22) return super.upgrades(from, db);
    await db.customStatement('DROP TABLE moods');
    throw StateError('mittendrin');
  };
}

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
    dir = Directory.systemTemp.createTempSync('schritt_restore_');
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

  void pick(String name) => File('test/assets/db/$name').copySync(picked.path);

  // ändert die Sicherung, wie es ein Fehler oder eine andere App täte
  void edit(void Function(Database raw) change) {
    final raw = sqlite3.open(picked.path);
    unlockWith(raw, words);
    change(raw);
    raw.close();
  }

  void putTarget(Database raw) => raw.execute(
    "INSERT INTO wake_targets (id, name, threshold, updated_at) VALUES ('t', 'Tasse', 0.7, '2026-12-01T00:00:00.000Z')",
  );

  Database open(File f, {String key = key}) {
    final raw = sqlite3.open(f.path, mode: OpenMode.readOnly);
    addTearDown(raw.close);
    unlock(raw, key);
    return raw;
  }

  Map<String, List<Map<String, Object?>>> tables(Database raw) => {
    for (final t in raw.select("SELECT name FROM sqlite_master WHERE type = 'table'"))
      t['name'] as String: [for (final row in raw.select('SELECT * FROM "${t['name']}"')) Map.of(row)],
  };

  Map<String, List<Map<String, Object?>>> rows(File f, {String key = key}) {
    return tables(open(f, key: key));
  }

  Set<String> names(Directory d) => {for (final f in d.listSync()) f.uri.pathSegments.lastWhere((s) => s.isNotEmpty)};

  Matcher refused(BackupFault fault) => throwsA(isA<BackupRefused>().having((e) => e.fault, 'fault', fault));

  Future<void> restore({String password = words, String key = key}) async {
    await prepareBackup(file, password: password, key: key);
    await switchOver(file);
  }

  test('Rundreise: jede Zeile kommt an, nur was am alten Gerät hängt, ist weg', () async {
    final from = File('${dir.path}/vorher/schritt.db')..parent.createSync();
    final photo = Uint8List.fromList([255, 216, 1, 2, 3]);
    final old = await AppDb.open(from, other);
    await fillSample(old, today: await old.today(), boegen: testBoegen);
    File('${from.parent.path}/wake/thumbs/a-1.jpg')
      ..createSync(recursive: true)
      ..writeAsBytesSync(photo);
    await old.saveTarget(
      name: 'Kaffeemaschine',
      threshold: 0.7,
      refs: [
        for (final id in ['a-1', 'b-2', 'c-3'])
          RefDraft(id: id, thumbPath: 'wake/thumbs/$id.jpg', embedding: Float32List(2), model: 'm'),
      ],
    );
    final task = (await old.liveTasks()).first.id;
    await old.customStatement(
      "UPDATE settings SET read_calendar_ids = '[\"7\"]', target_calendar_id = '7', calendar_on = 1, notify_asked = 1",
    );
    await old.customStatement(
      'INSERT INTO cal_links (task_id, local_day, calendar_id, event_id, wrote_start_ms, wrote_end_ms, task_min) '
      "VALUES ('$task', '2026-12-22', '7', 'e1', 1, 2, 3)",
    );
    await old.dismissHint('2026-12-22', 'week-row');
    await old.savePlanItem(stage: PlanStage.crisis, kind: PlanKind.person, body: 'Meine Praxis', phone: '0000 1234');
    await old.shiftTask(task, null);
    await old.savePack('4006381333931', name: 'Hack', kcal100: 230, source: KcalSource.off);
    await old.eatStashed((await old.stashed()).firstWhere((s) => s.item.kind == StashKind.food).item.id);
    final rewe = await old.enterShop('Rewe', DateTime.now());
    await old.notePrice((await old.liveGroceries()).first.id, rewe.id, 189);
    await old.usedUp((await old.homePage()).things.first.grocery.id);
    await old
        .into(old.shopTicks)
        .insert(
          ShopTicksCompanion.insert(
            id: 'h',
            shopId: rewe.id,
            visit: 'v',
            aisle: Aisle.bread,
            at: rewe.usedAt!,
            updatedAt: rewe.usedAt!,
          ),
        );
    await old.saveLab(
      day: '2026-07-14',
      lab: 'Musterlabor',
      note: '',
      lines: [(name: 'Musterwert', raw: '42', unit: 'ng/ml', refLow: '30', refHigh: '100')],
    );
    await old.saveShot(name: 'Musterimpfung', day: '2026-07-14');
    await old.saveFinding(day: '2026-07-14', title: 'Musterbefund', place: '', note: '', photos: const []);
    final draft = (await old.openDrafts()).single.id;
    final sheet = await old.checkPage(draft);
    await old.pickLine(draft, sheet.lines.first.key, pickNew('Milch', household: false));
    await old.enterReceipt(draft);
    (await writeBackup(old, words, readKey: () async => other, dir: () async => dir)).renameSync(picked.path);
    await old.close();

    await restore();
    expect((await finishSwap(file)).swap, Swap.done);

    final expected = rows(from, key: other);
    expect(expected.remove('cal_links'), hasLength(1));
    expected['settings'] = [
      {...expected['settings']!.single, 'read_calendar_ids': '[]', 'target_calendar_id': null, 'notify_asked': 0},
    ];
    final got = rows(file);
    expect(got.remove('cal_links'), isEmpty);
    expect(got, expected);
    for (final table in healthTables) {
      expect(got[table], isNotEmpty, reason: table);
    }
    expect(got['hints_dismissed'], hasLength(1));
    expect(got['walks']!.single['line'], '[[[0.01,0.02],[0.01,0.0204]]]');
    for (final table in [
      'purchases', 'grocery_marks', 'receipts', 'receipt_lines', 'receipt_names', 'receipt_drafts', //
      'stash_items', 'shops', 'shop_ticks', 'shelf_prices', 'watched', 'wishes',
      ...syncedIn20, ...pulseTables,
    ]) {
      expect(got[table], isNotEmpty, reason: table);
    }
    expect(got['meals']!.where((m) => m['stash_id'] != null).single['stash_took'], 1);
    expect((got['plan_items']!.length, got['task_aways']!.length, got['barcodes']!.length), (6, 1, 1));
    expect(open(file).select('PRAGMA application_id').single.columnAt(0), 0);
    expect(File('${file.parent.path}/wake/thumbs/a-1.jpg').readAsBytesSync(), photo);
    expect(names(file.parent), {'schritt.db', 'wake'});

    // die nächste Sicherung geht wieder, und auch aus ihr kommt alles zurück
    final db = await AppDb.open(file, key);
    final again = await writeBackup(db, words, readKey: () async => key, dir: () async => dir);
    await db.close();
    picked.parent.createSync();
    again.renameSync(picked.path);
    expect((await lookInto(file, words)).tasks, greaterThan(0));
  });

  test('laufender Timer, laufender Kochtag und Kühlschrank-Runde in der Sicherung kommen nicht mit', () async {
    final from = File('${dir.path}/vorher/schritt.db')..parent.createSync();
    final old = await AppDb.open(from, other);
    await fillSample(old, today: await old.today(), boegen: testBoegen);
    (await writeBackup(old, words, readKey: () async => other, dir: () async => dir)).renameSync(picked.path);
    await old.close();
    edit(
      (raw) => raw.execute(
        'INSERT INTO focus_runs (task_id, local_day, started_at, ends_at, minutes) '
        "SELECT id, '2026-12-22', '2026-12-22T14:00:00.000Z', '2026-12-22T14:10:00.000Z', 10 FROM tasks LIMIT 1",
      ),
    );
    edit(
      (raw) => raw.execute(
        "INSERT INTO cook_runs (id, cook_day_id, started_at) VALUES (1, 'k', '2026-12-22T14:00:00.000Z')",
      ),
    );
    edit(
      (raw) => raw.execute(
        "INSERT INTO fridge_rounds (id, day, here, updated_at) VALUES ('heute', '2026-12-22', '[]', '2026-12-22T14:00:00.000Z')",
      ),
    );
    await restore();
    expect((await finishSwap(file)).swap, Swap.done);
    expect([...rows(file)['focus_runs']!, ...rows(file)['cook_runs']!, ...rows(file)['fridge_rounds']!], isEmpty);
  });

  test('jede ausgelieferte Fassung lässt sich einspielen', () async {
    for (final version in [1, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22]) {
      picked.parent.createSync();
      pick('sicherung-v$version.db');
      await restore();
      final got = rows(readyFile(file));
      expect(open(readyFile(file)).userVersion, AppDb.newest, reason: '$version');
      final before = rows(File('test/assets/db/schritt-v1.db'));
      for (final MapEntry(key: table, value: lines) in before.entries) {
        // ab Fassung 11 liegen mehr Zeilen in der Sicherung
        final kept = table == 'cal_links' ? 0 : lines.length;
        expect(
          got[table],
          version < 11 ? hasLength(kept) : hasLength(greaterThanOrEqualTo(kept)),
          reason: '$version $table',
        );
      }
      expect(got, isNot(contains(backupThumbs)));
    }
  });

  test('aus jeder ausgelieferten Fassung ist danach jede Zeile Wort für Wort da', () async {
    for (final version in [1, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22]) {
      picked.parent.createSync();
      pick('sicherung-v$version.db');
      late final Map<String, List<Map<String, Object?>>> before;
      edit((raw) => before = tables(raw));
      await restore();
      final got = rows(readyFile(file));
      for (final MapEntry(key: table, value: lines) in before.entries) {
        if (['cal_links', 'sqlite_sequence', backupThumbs].contains(table)) continue;
        final now = got[table]!;
        // die legt das Umstellen selbst an
        final grows = const ['area_switches', 'diary_fields', 'hints_dismissed'].contains(table);
        expect(now.length, grows ? greaterThanOrEqualTo(lines.length) : lines.length, reason: '$version $table');
        for (final (i, line) in lines.indexed) {
          final same = {
            for (final column in line.keys)
              if (table != 'settings' || !_reset.contains(column) && (version >= 5 || !column.endsWith('_on')))
                column: line[column],
          };
          if (table == 'settings' && version < 5) same.remove('questionnaires');
          expect({for (final column in same.keys) column: now[i][column]}, same, reason: '$version $table');
        }
      }
      expect(got['outbox'], isEmpty);
      expect(got['sync_state']!.single['phase'], 'none');
    }
  });

  // wecker-v14.json hat der Code aus Fassung 14 gerechnet, mit Reihe, Zufall und beiden Zeitumstellungen
  test('aus Fassung 14 klingelt jeder Wecker danach zu denselben Terminen', () async {
    pick('sicherung-v14.db');
    await restore();
    readyFile(file).copySync(file.path);
    final db = await AppDb.open(file, key);
    final wake = await db.activeWake();
    final earlier = jsonDecode(File('test/assets/db/wecker-v14.json').readAsStringSync()) as Map<String, dynamic>;
    for (final MapEntry(key: from, value: rings) in earlier.entries) {
      final slots = await wakeShuffle(
        slots: await wakeNextSlots(
          alarms: [for (final a in wake.alarms) wakeAlarm(a)],
          nowMs: DateTime.parse(from).millisecondsSinceEpoch,
          timeZone: 'Europe/Berlin',
          days: 9,
          max: 4000,
        ),
        shuffled: [
          for (final a in wake.alarms)
            if (a.shuffle) a.id,
        ],
        targets: [for (final (t, _) in wake.targets) t.id],
        known: const [],
        silent: const [],
        timeZone: 'Europe/Berlin',
      );
      expect(slots, isNotEmpty);
      expect(
        [
          for (final s in slots) [s.alarmId, s.targetId, s.atMs, s.count, s.gapMin],
        ],
        rings,
        reason: from,
      );
    }
    await db.close();
  });

  // punkte-v15.json hat der Code aus Fassung 15 gerechnet, je Tag Streak, Gesamt, Tokens, Punkte, geschafft und Status
  test('aus Fassung 15 stehen Punkte, Tokens und Serie danach an jedem Tag gleich', () async {
    pick('sicherung-v15.db');
    await restore();
    readyFile(file).copySync(file.path);
    final db = await AppDb.open(file, key);
    final earlier = jsonDecode(File('test/assets/db/punkte-v15.json').readAsStringSync()) as Map<String, dynamic>;
    expect(earlier, hasLength(71));
    for (final MapEntry(key: day, value: counted) in earlier.entries) {
      final s = await standing(input: (await motivationInput(db, day))!);
      expect([s.streak, s.total, s.tokens, s.points, s.doneToday, s.today.name], counted, reason: day);
    }
    await db.close();
  });

  test('aus Fassung 16 kommen Kleidung und Outfits an, neue Angaben überstehen die nächste Sicherung', () async {
    pick('sicherung-v16.db');
    await restore();
    readyFile(file).copySync(file.path);
    final db = await AppDb.open(file, key);
    final clothes = {for (final c in await db.liveClothes()) c.id: c};
    for (final (id, name) in [('v16-hemd', 'Hemd'), ('v16-hoodie', 'Hoodie'), ('v16-wollpulli', 'Wollpulli')]) {
      final cloth = clothes[id]!;
      expect((cloth.name, cloth.formal, cloth.delicate), (name, null, false));
    }
    final outfits = [
      for (final m in await db.liveMatches())
        if (matchPieces(m).contains('v16-stoffhose')) m,
    ];
    expect(
      {for (final m in outfits) (matchPieces(m).first, m.refused, m.style)},
      {('v16-hemd', false, null), ('v16-hoodie', true, null)},
    );
    expect((await db.prefs()).office, Office.neat);

    await db.changeCloth('v16-hemd', const ClothesCompanion(formal: Value(4), delicate: Value(true)));
    await (db.update(
      db.clothMatches,
    )..where((m) => m.id.equals(outfits.first.id))).write(const ClothMatchesCompanion(style: Value(8)));
    await db.savePrefs(const SettingsCompanion(office: Value(Office.smart)));
    final again = await writeBackup(db, words, readKey: () async => key, dir: () async => dir);
    await db.close();
    picked.parent.createSync();
    again.renameSync(picked.path);
    await restore();
    final got = rows(readyFile(file));
    final shirt = got['clothes']!.singleWhere((c) => c['id'] == 'v16-hemd');
    expect((shirt['formal'], shirt['delicate']), (4, 1));
    expect(got['cloth_matches']!.singleWhere((m) => m['id'] == outfits.first.id)['style'], 8);
    expect(got['settings']!.single['office'], 'smart');
  });

  test(
    'aus Fassung 17 kommen Nickerchen, Noten und Reisen an, Abfahrt und Haken überstehen die nächste Sicherung',
    () async {
      pick('sicherung-v17.db');
      await restore();
      readyFile(file).copySync(file.path);
      final db = await AppDb.open(file, key);
      expect(
        {for (final n in await db.select(db.naps).get()) (n.id, n.minutes, n.inPause, n.deletedAt != null)},
        {('v17-mittags', 40, false, false), ('v17-pause', 25, true, false), ('v17-weg', 30, false, true)},
      );
      final clothes = {for (final c in await db.liveClothes()) c.id: c};
      expect((clothes['v16-hemd']!.formal, clothes['v16-wollpulli']!.delicate), (4, true));
      expect({for (final m in await db.liveMatches()) m.style}, contains(8));
      final prefs = await db.prefs();
      expect((prefs.office, prefs.tvOn), (Office.smart, true));
      final journeys = {for (final j in await db.liveJourneys()) j.id: j};
      expect((journeys['v17-berge']!.leaveMin, journeys['v17-berge']!.tripId), (555, null));
      expect((journeys['v17-familie']!.leaveMin, journeys['v17-familie']!.tripId), (null, null));

      final trip = (await db.select(db.trips).get()).first.id;
      await db.changeJourney('v17-berge', JourneysCompanion(tripId: Value(trip)));
      await db.savePrefs(const SettingsCompanion(tvOn: Value(false)));
      final shop = (await db.liveShops()).first.id;
      final at = DateTime(2026, 12, 24, 12);
      await db
          .into(db.shopTicks)
          .insert(
            ShopTicksCompanion.insert(id: 'h', shopId: shop, visit: 'v', aisle: Aisle.frozen, at: at, updatedAt: at),
          );
      await db
          .into(db.watched)
          .insert(
            WatchedCompanion.insert(id: 'f', day: '2026-12-24', title: 'Der stille Hafen', itemId: 'x', updatedAt: at),
          );
      final again = await writeBackup(db, words, readKey: () async => key, dir: () async => dir);
      await db.close();
      picked.parent.createSync();
      again.renameSync(picked.path);
      await restore();
      final got = rows(readyFile(file));
      expect(got['journeys']!.singleWhere((j) => j['id'] == 'v17-berge')['trip_id'], trip);
      expect((got['shop_ticks']!.single['shop_id'], got['shop_ticks']!.single['aisle']), (shop, 'frozen'));
      expect((got['watched']!.single['title'], got['settings']!.single['tv_on']), ('Der stille Hafen', 0));
    },
  );

  test(
    'aus Fassung 18 kommen Ziele, Abfahrt und Gesehenes an, Autobahn und Wünsche überstehen die nächste Sicherung',
    () async {
      pick('sicherung-v18.db');
      await restore();
      readyFile(file).copySync(file.path);
      final db = await AppDb.open(file, key);
      final ways = {for (final w in await db.liveWays()) w.id: w};
      expect((ways['v18-amt']!.minutes, ways['v18-amt']!.items), (25, '["Ausweis","Termin-Zettel"]'));
      expect({for (final w in ways.values) (w.roads, w.place)}, {('[]', null)});
      final berge = (await db.liveJourneys()).singleWhere((j) => j.id == 'v17-berge');
      expect((berge.leaveMin, berge.tripId), (555, 'v18-abfahrt'));
      expect(
        {for (final w in await db.select(db.watched).get()) (w.id, w.series, w.deletedAt != null)},
        {('v18-film', null, false), ('v18-folge', 'Leuchtturm Nord', false), ('v18-weg', null, true)},
      );
      expect([for (final t in await db.select(db.shopTicks).get()) t.aisle], [Aisle.bread, Aisle.frozen]);
      expect((await db.prefs()).tvOn, isFalse);
      expect(await db.select(db.wishes).get(), isEmpty);

      const place = '{"name":"Testdorf","region":"Hessen","country":"Deutschland","lat":50.5,"lon":8.3}';
      await (db.update(
        db.ways,
      )..where((w) => w.id.equals('v18-amt'))).write(const WaysCompanion(roads: Value('["A7"]'), place: Value(place)));
      await db
          .into(db.wishes)
          .insert(
            WishesCompanion.insert(
              id: 'w',
              title: 'Leuchtturm Nord',
              year: const Value(2024),
              tmdbId: const Value(4711),
              kind: const Value('tv'),
              seasons: const Value('[1,2]'),
              updatedAt: DateTime(2026, 12, 25, 12),
            ),
          );
      final again = await writeBackup(db, words, readKey: () async => key, dir: () async => dir);
      await db.close();
      picked.parent.createSync();
      again.renameSync(picked.path);
      await restore();
      final got = rows(readyFile(file));
      final amt = got['ways']!.singleWhere((w) => w['id'] == 'v18-amt');
      expect((amt['roads'], amt['place']), ('["A7"]', place));
      final wish = got['wishes']!.single;
      expect(
        (wish['title'], wish['tmdb_id'], wish['seasons'], wish['sent_at']),
        ('Leuchtturm Nord', 4711, '[1,2]', null),
      );
    },
  );

  test('aus Fassung 19 kommen Wünsche und Orte an, alles aus Fassung 20 übersteht die nächste Sicherung', () async {
    pick('sicherung-v19.db');
    await restore();
    readyFile(file).copySync(file.path);
    final db = await AppDb.open(file, key);
    expect(await db.select(db.wishes).get(), isNotEmpty);
    expect(await db.liveWays(), isNotEmpty);
    expect(await db.liveDishes(), isNotEmpty);
    for (final table in [...syncedIn20, ...pulseTables, 'cook_runs']) {
      expect(await db.customSelect('SELECT 1 FROM $table').get(), isEmpty, reason: table);
    }
    await fill20(db);
    await db.refuseFilm('Kater Uwe', const FilmId(series: true, number: 900002));
    await db.customStatement(
      "INSERT INTO cook_runs (id, cook_day_id, started_at) VALUES (1, 'v20-kochen', '2026-12-25T18:00:00.000Z')",
    );
    const shots = [
      'photos/savings/v20-rad.jpg', 'photos/makeover/v20-raum.jpg', 'photos/makeover/v20-raum-danach.jpg', //
    ];
    for (final (i, path) in shots.indexed) {
      File('${file.parent.path}/$path')
        ..createSync(recursive: true)
        ..writeAsBytesSync([255, 216, i]);
    }
    final before = rows(file);
    final again = await writeBackup(db, words, readKey: () async => key, dir: () async => dir);
    // der Kochtag läuft hier weiter
    expect(await db.select(db.cookRuns).get(), hasLength(1));
    await db.close();
    picked.parent.createSync();
    again.renameSync(picked.path);
    for (final folder in ['savings', 'makeover']) {
      Directory('${file.parent.path}/photos/$folder').deleteSync(recursive: true);
    }
    await restore();
    final got = rows(readyFile(file));
    for (final table in [...syncedIn20, ...pulseTables, 'dishes', 'money_items', 'settings']) {
      expect(got[table], before[table], reason: table);
    }
    expect(got['cook_runs'], isEmpty);
    expect((await finishSwap(file)).swap, Swap.done);
    for (final (i, path) in shots.indexed) {
      expect(File('${file.parent.path}/$path').readAsBytesSync(), [255, 216, i], reason: path);
    }
    final back = await AppDb.open(file, key);
    addTearDown(back.close);
    expect([for (final film in await back.leftOutFilms()) film.title], ['Kater Uwe']);
  });

  test(
    'die Testsicherung aus Fassung 21 hat Verbindung, falschen Preis, Nie-Liste und die Fotos aus Fassung 20',
    () async {
      pick('sicherung-v21.db');
      await restore();
      final got = rows(readyFile(file));
      expect({for (final column in settings21.keys) column: got['settings']!.single[column]}, settings21);
      expect(got['pairs']!.single['label'], 'Kim');
      expect(got['receipt_lines']!.where((l) => l['wrong'] == 1), hasLength(1));
      expect((await finishSwap(file)).swap, Swap.done);
      expect(File('${file.parent.path}/photos/savings/v20-rad.jpg').existsSync(), isTrue);
    },
  );

  test('die Testsicherung aus Fassung 22 hat Mikas Antwort und die Fotos, aber keine Angebote', () async {
    pick('sicherung-v22.db');
    await restore();
    final got = rows(readyFile(file));
    expect((got['flyer_names']!.single['name_key'], got['flyer_names']!.single['fits']), ('GOUDA', 1));
    expect([...got['flyers']!, ...got['flyer_offers']!], isEmpty);
    expect(got['pairs']!.single['label'], 'Kim');
    expect((await finishSwap(file)).swap, Swap.done);
    expect(File('${file.parent.path}/photos/savings/v20-rad.jpg').existsSync(), isTrue);
  });

  test(
    'Nie-Liste und Verbindung überstehen die nächste Sicherung, Runde und gemeinsame Zeilen bleiben nur hier',
    () async {
      final db = await AppDb.open(file, key);
      await set21(db);
      await fillPair(db);
      await db.saveFridgeRound(const [FridgeThing(id: 'quark', name: 'Quark')]);
      final again = await writeBackup(db, words, readKey: () async => key, dir: () async => dir);
      expect((await db.fridgeRound())!.things.single.name, 'Quark');
      expect((await db.select(db.pairs).getSingle()).cursor, 42);
      expect(await db.select(db.pairItems).get(), hasLength(2));
      await db.close();
      picked.parent.createSync();
      again.renameSync(picked.path);
      // eine Sicherung, in der trotzdem etwas davon steht
      edit((raw) {
        expect(raw.select('SELECT cursor FROM pairs').single['cursor'], 0);
        expect(raw.select('SELECT 1 FROM pair_items'), isEmpty);
        raw
          ..execute('UPDATE pairs SET cursor = 9')
          ..execute("INSERT INTO pair_items (id, pair_id) VALUES ('alt', 'paar')");
      });
      await restore();
      final got = rows(readyFile(file));
      expect([...got['fridge_rounds']!, ...got['pair_items']!], isEmpty);
      final pair = got['pairs']!.single;
      expect((pair['label'], pair['cursor'], pair['state']), ('Kim', 0, 'open'));
      expect({for (final column in settings21.keys) column: got['settings']!.single[column]}, settings21);
    },
  );

  test('Mikas Antworten zu Angeboten kommen mit, die Angebote selbst nicht', () async {
    final db = await AppDb.open(file, key);
    await fillFlyers(db);
    final again = await writeBackup(db, words, readKey: () async => key, dir: () async => dir);
    expect(await db.select(db.flyers).get(), hasLength(1));
    await db.close();
    picked.parent.createSync();
    again.renameSync(picked.path);
    edit((raw) {
      expect([...raw.select('SELECT 1 FROM flyers'), ...raw.select('SELECT 1 FROM flyer_offers')], isEmpty);
      expect(raw.select('SELECT 1 FROM flyer_names'), hasLength(1));
      raw
        ..execute("INSERT INTO flyers (id, created_at, updated_at) VALUES ('alt', '2036-12-26', '2036-12-26')")
        ..execute(
          'INSERT INTO flyer_offers (id, flyer_id, raw, name, for_packs, min_packs, per, trust) '
          "VALUES ('alt', 'alt', 'Butter', 'Butter', 1, 1, 'pack', 'sure')",
        );
    });
    // ein wartender Prospekt ist kein Eintrag von Mika
    expect((await lookInto(file, words)).last!.year, isNot(2036));
    await restore();
    final got = rows(readyFile(file));
    expect([...got['flyers']!, ...got['flyer_offers']!], isEmpty);
    expect((got['flyer_names']!.single['name_key'], got['flyer_names']!.single['fits']), ('GOUDA', 1));
  });

  group('Bergtour, Hütte und Puls gehen zusammen', () {
    const seven = [...goalTables, ...pulseTables];

    void backup(List<String> goals, {String name = 'sicherung-v20.db'}) {
      picked.parent.createSync(recursive: true);
      pick(name);
      edit((raw) => goals.forEach(raw.execute));
    }

    Future<void> phone(List<String> goals) async {
      final db = await AppDb.open(file, key);
      for (final sql in [for (final table in pulseTables) 'DELETE FROM $table', ...goals]) {
        await db.customStatement(sql);
      }
      await db.close();
    }

    // bis „Heute“ wieder dasteht
    Future<TableRows> through({Swap ends = Swap.done, bool rescue = false}) async {
      await prepareBackup(file, password: words, key: key, rescue: rescue);
      await switchOver(file);
      expect((await finishSwap(file)).swap, ends);
      return rows(file);
    }

    TableRows only(TableRows all) => {for (final table in seven) table: all[table]!};

    String move(String id, String from, String to, {int? bpm, String? off}) =>
        'INSERT INTO workouts (id, day, start_at, end_at, kind, bpm, deleted_at) VALUES '
        "('$id', '2026-12-22', '2026-12-22T$from:00.000Z', '2026-12-22T$to:00.000Z', 'walk', $bpm, "
        "${off == null ? 'NULL' : "'$off'"})";

    test('Handy auf 1430 m, Sicherung auf 900 m und umgekehrt: es bleiben 1430 m', () async {
      for (final (here, there) in [(on1430m, on900m), (on900m, on1430m)]) {
        if (file.existsSync()) file.deleteSync();
        await phone(goalRows(steps: here, peaks: watzmann));
        backup(goalRows(steps: there, peaks: watzmann));
        final got = await through();
        expect(climbIn(got).now, const ClimbNow(peak: 'watzmann', height: 1430, top: false, waits: false));
        expect({for (final d in got['climb_days']!) d['day']: d['steps']}, on1430m);
        expect(got['climb_picks'], hasLength(1));
      }
    });

    test('80 m am Brocken hier, 80 m am Watzmann dort: beide Berge behalten ihren Stand', () async {
      await phone(goalRows(steps: {'2027-01-12': 2000}, peaks: [('brocken', 0, '2027-01-12')]));
      backup(goalRows(steps: {'2027-01-04': 2000}, peaks: watzmann));
      final got = await through();
      expect(climbIn(got).begun, const [
        PeakHeight(peak: 'brocken', height: 777),
        PeakHeight(peak: 'watzmann', height: 750),
      ]);
      final picks = got['climb_picks']!;
      expect([for (final p in picks) p['seq']], [for (var i = 1; i <= picks.length; i++) i]);
      // der Tag kommt aus dem Ergebnis, nicht vom Einspielen
      expect({for (final p in picks) p['day']}, {'2027-01-04'});
      expect({for (final p in picks) p['updated_at']}, {'2026-12-25T18:00:00.000Z'});
    });

    test('Tage von vor der ersten Wahl zählen nach dem Einspielen nicht, auch nicht beim zweiten Mal', () async {
      for (final (i, (here, there)) in [
        (storedIn34, olderIn34),
        (olderIn34, storedIn34),
        (sinceThePick, storedIn34),
        (storedIn34, sinceThePick),
      ].indexed) {
        if (file.existsSync()) file.deleteSync();
        await phone(here);
        backup(there);
        final once = await through();
        expect(climbIn(once).begun, heightsSinceThePick, reason: '$i');
        expect(climbIn(once).summits, isEmpty, reason: '$i');
        expect(
          {for (final d in once['climb_days']!) d['day']: d['steps']},
          {for (final day in daysBeforePick.keys) day: 0, '2027-01-04': 2000, '2027-01-05': 1000},
          reason: '$i',
        );
        backup(there);
        expect(only(await through()), only(once), reason: '$i');
      }
    });

    test('ein Berg aus einer neueren Fassung bleibt mit seinen Metern, auch wenn die Liste neu entsteht', () async {
      final fresh = Peak(id: 'neuer_berg', heights: Uint32List.fromList([500, 700]));
      for (final (here, there) in [('brocken', 'neuer_berg'), ('neuer_berg', 'brocken')]) {
        if (file.existsSync()) file.deleteSync();
        await phone(goalRows(steps: {'2027-01-12': 2000}, peaks: [(here, 0, '2027-01-12')]));
        backup(goalRows(steps: {'2027-01-04': 2000}, peaks: [(there, 0, '2027-01-04')]));
        final heights = {
          for (final p in climbIn(await through(), more: [fresh]).begun) p.peak: p.height,
        };
        // die Seite mit der neu geschriebenen Liste zählt ihre 80 m doppelt
        expect(heights, {here: here == 'brocken' ? 777 : 660, there: there == 'brocken' ? 697 : 580});
      }
      // oben gewesen, danach ging es am Watzmann weiter
      file.deleteSync();
      await phone(goalRows(steps: {'2027-01-12': 2000}, peaks: [('brocken', 0, '2027-01-12')]));
      backup(goalRows(steps: on1430m, peaks: [('neuer_berg', 0, '2027-01-04'), ('watzmann', 200, '2027-01-06')]));
      final got = climbIn(await through(), more: [fresh]);
      expect([for (final s in got.summits) s.goal], ['neuer_berg']);
      expect({for (final p in got.begun) p.peak: p.height}['watzmann'], greaterThanOrEqualTo(670 + 560));
    });

    test('die Hütte ist auf dem Handy weiter als in der Sicherung', () async {
      const built = {'2027-01-04': 3, '2027-01-05': 3, '2027-01-06': 2};
      await phone(goalRows(hands: built, parts: [('stove', 3, '2027-01-05')]));
      final before = hutIn(rows(file));
      backup(goalRows(hands: {'2027-01-04': 2}));
      final got = await through();
      expect({for (final d in got['hut_days']!) d['day']: d['hands']}, built);
      final now = hutIn(got);
      expect([now.building, now.done, now.begun], ['stove', before.done, before.begun]);
    });

    test('ein Hüttenteil aus einer neueren Fassung: kein Handgriff fehlt, keiner geht zurück', () async {
      const few = {'2027-01-04': 3, '2027-01-05': 2};
      const many = {'2027-01-04': 2, '2027-01-05': 3, '2027-01-06': 3};
      const sauna = [('sauna', 0, '2027-01-04')];
      const stove = [('stove', 0, '2027-01-04')];
      for (final (here, mine, there, saved) in [
        (few, stove, many, sauna),
        (many, stove, few, sauna),
        (few, sauna, many, stove),
        (many, sauna, few, stove),
        (many, sauna, few, sauna),
      ]) {
        final reason = '$here $mine, $there $saved';
        if (file.existsSync()) file.deleteSync();
        await phone(goalRows(hands: here, parts: mine));
        final before = hutIn(rows(file));
        backup(goalRows(hands: there, parts: saved));
        final got = await through();
        expect(
          {for (final d in got['hut_days']!) d['day']: d['hands']},
          {'2027-01-04': 3, '2027-01-05': 3, '2027-01-06': 3},
          reason: reason,
        );
        final now = hutIn(got);
        final stages = {for (final p in now.begun) p.part_: p.stage.index, for (final d in now.done) d.goal: 9};
        for (final p in before.begun) {
          expect(stages[p.part_], greaterThanOrEqualTo(p.stage.index), reason: '$reason ${p.part_}');
        }
        for (final d in before.done) {
          expect(stages[d.goal], 9, reason: '$reason ${d.goal}');
        }
      }
    });

    test('ein leeres Handy übernimmt die Sicherung ganz, samt Reihenfolge und Zeiten', () async {
      await phone(const []);
      backup(const []);
      late final TableRows there;
      edit((raw) => there = tables(raw));
      expect(only(there).values, everyElement(isNotEmpty));
      expect(only(await through()), only(there));
    });

    test('noch einmal dieselbe Sicherung ändert nichts mehr', () async {
      final here = [
        ...goalRows(
          steps: {'2027-01-12': 2000},
          peaks: [('brocken', 0, '2027-01-12')],
          hands: {'2027-01-12': 3},
          parts: [('shutters', 0, '2027-01-12')],
        ),
        'INSERT INTO pulse_hours VALUES (499146, 70), (499200, 64)',
        "INSERT INTO oxygen_nights VALUES ('2026-12-25', 97), ('2027-01-02', 94)",
        move('kurz', '10:00', '10:30', off: _off),
        move('allein', '17:00', '17:20'),
      ];
      final there = [
        ...goalRows(
          steps: {'2027-01-04': 2000},
          peaks: watzmann,
          hands: {'2027-01-04': 3, '2027-01-05': 1, '2027-01-06': 3},
          parts: [('stove', 4, '2027-01-05')],
        ),
        move('lang', '10:00', '10:40', bpm: 101),
      ];
      await phone(here);
      backup(there);
      final once = only(await through());
      backup(there);
      expect(only(await through()), once);
      expect(once['workouts'], hasLength(4));
    });

    test('aus Fassung 19 fehlen die Tabellen noch, alles vom Handy bleibt', () async {
      pick('sicherung-v19.db');
      await through();
      final db = await AppDb.open(file, key);
      await fill20(db);
      await db.close();
      final before = only(rows(file));
      picked.parent.createSync();
      pick('sicherung-v19.db');
      final got = only(await through());
      for (final side in [before, got]) {
        side['workouts']!.sort((a, b) => '${a['id']}'.compareTo('${b['id']}'));
      }
      expect(got, before);
    });

    test('ein Handy aus einer Fassung ohne diese Tabellen hält nichts auf', () async {
      File('test/assets/db/schritt-v1.db').copySync(file.path);
      backup(const []);
      late final TableRows there;
      edit((raw) => there = tables(raw));
      await restore();
      expect(only(rows(readyFile(file))), only(there));
    });

    test('Puls und Sauerstoff: fehlende Stunden kommen dazu, bei gleicher gilt das Handy', () async {
      await phone([
        'INSERT INTO pulse_hours VALUES (499147, 71), (499148, 73)',
        "INSERT INTO oxygen_nights VALUES ('2026-12-25', 97), ('2026-12-26', 94)",
      ]);
      backup(["INSERT INTO oxygen_nights VALUES ('2026-12-24', 93)"]);
      final got = await through();
      expect({for (final h in got['pulse_hours']!) h['hour']: h['bpm']}, {499146: 62, 499147: 71, 499148: 73});
      expect(
        {for (final n in got['oxygen_nights']!) n['day']: n['percent']},
        {
          '2026-12-24': 93, '2026-12-25': 97, '2026-12-26': 94, //
        },
      );
    });

    test('Trainings: nur auf einer Seite, auf beiden, „Zählt nicht“ bleibt', () async {
      await phone([
        move('nur-hier', '08:00', '08:20', bpm: 90),
        move('kurz-hier', '10:00', '10:30', bpm: 95, off: _off),
        move('lang-hier', '15:00', '16:00', bpm: 120),
        move('gleich', '18:00', '18:30', bpm: 111),
      ]);
      backup([
        'DELETE FROM workouts',
        move('nur-dort', '06:00', '06:20', bpm: 88),
        move('lang-dort', '10:00', '10:40', bpm: 99),
        move('kurz-dort', '15:00', '15:30', bpm: 130, off: _off),
        move('gleich', '18:00', '18:30', bpm: 112),
      ]);
      final got = await through();
      expect(
        {for (final w in got['workouts']!) (w['id'], w['bpm'], w['deleted_at'] != null)},
        {
          ('nur-dort', 88, false), ('nur-hier', 90, false), ('lang-dort', 99, true), ('lang-hier', 120, true), //
          ('gleich', 111, false),
        },
      );
      expect(got['workouts'], hasLength(5));
    });

    String pack(String id, String name, String at, {bool gone = false, int missing = 0, String? until}) =>
        'INSERT INTO cabinet_items (id, kind, name, missing, expires, updated_at, deleted_at) VALUES '
        "('$id', 'remedy', '$name', $missing, ${until == null ? 'NULL' : "'$until'"}, '2036-${at}T10:00:00.000Z', "
        "${gone ? "'2036-${at}T10:00:00.000Z'" : 'NULL'})";

    test('Hausapotheke: beide Hälften bleiben, je Packung gilt der neuere Stand, Weggeworfenes bleibt weg', () async {
      final there = await AppDb.open(file, key);
      for (final sql in [
        pack('nur-dort', 'Dortin', '01-05'),
        pack('hier-neuer', 'Alt dort', '01-03'),
        pack('dort-neuer', 'Neu dort', '01-07', missing: 1),
        pack('weg', 'Wegin', '01-03'),
        pack('gleich', 'Aus der Datei', '01-04'),
      ]) {
        await there.customStatement(sql);
      }
      final made = await writeBackup(there, words, readKey: () async => key, dir: () async => dir);
      await there.close();
      picked.parent.createSync();
      made.renameSync(picked.path);
      file.deleteSync();
      await phone([
        pack('nur-hier', 'Hierin', '01-05'),
        pack('hier-neuer', 'Neu hier', '01-09'),
        pack('dort-neuer', 'Alt hier', '01-02'),
        pack('weg', 'Wegin', '01-08', gone: true),
        pack('gleich', 'Vom Handy', '01-04'),
      ]);
      const kept = {
        ('nur-hier', 'Hierin', 0, false),
        ('nur-dort', 'Dortin', 0, false),
        ('hier-neuer', 'Neu hier', 0, false),
        ('dort-neuer', 'Neu dort', 1, false),
        ('weg', 'Wegin', 0, true),
        ('gleich', 'Vom Handy', 0, false),
      };
      final got = await through();
      expect({
        for (final c in got['cabinet_items']!) (c['id'], c['name'], c['missing'], c['deleted_at'] != null),
      }, kept);
    });

    test('Hausapotheke: ein unlesbarer Monat verdrängt keine heile Zeile und nimmt keine weg', () async {
      final there = await AppDb.open(file, key);
      for (final sql in [
        pack('heil-hier', 'Kaputt dort', '01-09', until: '2037-13'),
        pack('heil-dort', 'Aus der Datei', '01-02', until: '2037-06'),
        pack('nur-dort', 'Dortin', '01-02', until: 'bald'),
      ]) {
        await there.customStatement(sql);
      }
      final made = await writeBackup(there, words, readKey: () async => key, dir: () async => dir);
      await there.close();
      picked.parent.createSync();
      made.renameSync(picked.path);
      file.deleteSync();
      await phone([
        pack('heil-hier', 'Vom Handy', '01-02', until: '2037-05'),
        pack('heil-dort', 'Kaputt hier', '01-09', until: '2037-13'),
        pack('nur-hier', 'Hierin', '01-02', until: '2037-00'),
      ]);
      final got = await through();
      expect(
        {for (final c in got['cabinet_items']!) (c['id'], c['name'], c['expires'])},
        {
          ('heil-hier', 'Vom Handy', '2037-05'), ('heil-dort', 'Aus der Datei', '2037-06'), //
          ('nur-hier', 'Hierin', '2037-00'), ('nur-dort', 'Dortin', 'bald'),
        },
      );
    });

    test('Hausapotheke: eine ältere Datei ohne die Tabelle nimmt nichts weg', () async {
      await phone([pack('hier', 'Hierin', '01-05'), pack('weg', 'Wegin', '01-08', gone: true)]);
      backup(const []);
      final got = await through();
      expect(
        {for (final c in got['cabinet_items']!) (c['id'], c['deleted_at'] != null)},
        {('hier', false), ('weg', true)},
      );
    });

    test('ein Abbruch an jeder Stelle lässt den alten Stand ganz', () async {
      await phone([...goalRows(steps: on1430m, peaks: watzmann), move('hier', '08:00', '08:20')]);
      final bytes = file.readAsBytesSync();
      final before = only(rows(file));
      final old = goalRows(steps: on900m, peaks: [...watzmann, ('jenner', 230, '2027-01-08')]);
      for (final table in ['climb_days', 'climb_picks', 'workouts']) {
        // ein Überlauf ist kein Verstoß gegen eine Regel, sondern steht für jeden anderen Fehler
        final spoil = 'CREATE TRIGGER halt BEFORE INSERT ON $table BEGIN SELECT abs(-9223372036854775807 - 1); END';
        backup([...old, spoil]);
        await expectLater(
          prepareBackup(file, password: words, key: key),
          refused(BackupFault.failed),
          reason: spoil,
        );
        expect(file.readAsBytesSync(), bytes, reason: spoil);
        expect(names(file.parent), {'schritt.db'}, reason: spoil);
      }

      for (final step in ['T0', 'T1', 'T2', 'T3', 'T4', 'T5']) {
        for (final f in file.parent.listSync()) {
          f.deleteSync(recursive: true);
        }
        file.writeAsBytesSync(bytes);
        backup(old);
        await restore();
        await expectLater(
          finishSwap(file, after: (at) => at == step ? throw StateError(step) : null),
          throwsStateError,
        );
        await finishSwap(file);
        expect(climbIn(rows(file)).begun.last.height, 1430, reason: step);
        final aside = file.parent.listSync().whereType<File>().firstWhere((f) => f.path.contains('vor-einspielen'));
        expect(only(rows(aside)), before, reason: step);
      }
    });

    // Bereich, Tabelle und eine Zeile, die sich nicht deuten lässt
    const odd = [
      ('climb', 'climb_days', "UPDATE climb_days SET day = 'gestern' WHERE day = '2027-01-04'", 'gestern'),
      ('climb', 'climb_days', "UPDATE climb_days SET steps = -1 WHERE day = '2027-01-04'", '2027-01-04'),
      ('climb', 'climb_picks', 'UPDATE climb_picks SET at_m = -5 WHERE seq = 1', 1),
      ('hut', 'hut_days', "UPDATE hut_days SET day = '2026-13-01' WHERE day = '2027-01-04'", '2026-13-01'),
      ('hut', 'hut_picks', "UPDATE hut_picks SET at_hands = -5 WHERE seq = 1", 1),
      ('workouts', 'workouts', "UPDATE workouts SET kind = 'padel' WHERE id = 'v20-runde'", 'v20-runde'),
      ('workouts', 'workouts', "UPDATE workouts SET start_at = 'x' WHERE id = 'v20-runde'", 'v20-runde'),
    ];
    final many = goalRows(
      steps: {'2027-01-04': 2000, '2027-01-05': 2000},
      peaks: watzmann,
      hands: {'2027-01-04': 3, '2027-01-05': 2},
      parts: [('stove', 0, '2027-01-04')],
    );
    final few = [
      ...goalRows(
        steps: {'2027-01-12': 2000},
        peaks: [('brocken', 0, '2027-01-12')],
        hands: {'2027-01-12': 1},
        parts: [('bench', 0, '2027-01-12')],
      ),
      'INSERT INTO pulse_hours VALUES (499200, 64)',
      move('hier', '08:00', '08:20', bpm: 90),
    ];
    const training =
        'INSERT INTO workouts (id, day, start_at, end_at, kind) VALUES '
        "('v20-runde', '2026-12-25', '2026-12-25T14:00:00.000Z', '2026-12-25T14:35:00.000Z', 'walk')";

    // die eine Zeile, wie sie ist, und die anderen Bereiche wie ohne sie
    void stands(TableRows got, TableRows whole, (String, String, String, Object) spoiled, Map<String, Object?> line) {
      final (area, table, sql, id) = spoiled;
      expect(got[table]!.where((row) => row.values.first == id), [line], reason: sql);
      for (final other in seven.where((t) => !t.startsWith(area))) {
        expect(got[other], whole[other], reason: '$sql $other');
      }
    }

    test('eine Zeile, die niemand deuten kann, liegt in der Sicherung: alles kommt an, auch auf neuem Handy', () async {
      for (final here in [const <String>[], few]) {
        if (file.existsSync()) file.deleteSync();
        await phone(here);
        final empty = file.readAsBytesSync();
        backup(many);
        final whole = await through();
        for (final spoiled in odd) {
          for (final rescue in [false, true]) {
            file.writeAsBytesSync(empty);
            backup([...many, spoiled.$3]);
            late final Map<String, Object?> line;
            edit((raw) => line = tables(raw)[spoiled.$2]!.firstWhere((row) => row.values.first == spoiled.$4));
            final got = await through(rescue: rescue);
            stands(got, whole, spoiled, line);
            expect({for (final d in got['climb_days']!) d['day']}, containsAll(['2027-01-05']));
            if (here.isNotEmpty) {
              expect({for (final d in got['climb_days']!) d['day']}, contains('2027-01-12'), reason: spoiled.$3);
              expect({for (final w in got['workouts']!) w['id']}, containsAll(['hier', 'v20-runde']));
            }
          }
        }
      }
    });

    test('sie liegt auf dem Handy: jede Sicherung geht, auch im Rettungsweg, und die Zeile bleibt', () async {
      await phone([...many, training]);
      final bytes = file.readAsBytesSync();
      final there = [...few, "DELETE FROM workouts WHERE id LIKE 'v20%'"];
      backup(there);
      final whole = await through();
      for (final spoiled in odd) {
        for (final rescue in [false, true]) {
          file.writeAsBytesSync(bytes);
          final raw = sqlite3.open(file.path);
          unlock(raw, key);
          raw.execute(spoiled.$3);
          final line = tables(raw)[spoiled.$2]!.firstWhere((row) => row.values.first == spoiled.$4);
          raw.close();
          backup(there);
          store.entries.remove('join_left');
          final ends = spoiled.$1 == 'workouts' ? Swap.done : Swap.joinLeft;
          stands(await through(ends: ends, rescue: rescue), whole, spoiled, line);
        }
      }
    });

    test('eine Wahl mit kaputter Zeit auf dem Handy: es bleiben 1430 m', () async {
      await phone([...goalRows(steps: on1430m, peaks: watzmann), "UPDATE climb_picks SET updated_at = 'x'"]);
      backup(goalRows(steps: on900m, peaks: watzmann));
      expect(climbIn(await through()).now!.height, 1430);
    });

    test('eine Wahl vom Handy, die niemand deuten kann, senkt den Berg nicht still', () async {
      await phone([...goalRows(steps: on1430m, peaks: watzmann), "UPDATE climb_picks SET day = 'gestern'"]);
      backup(goalRows(steps: on900m, peaks: watzmann));
      await restore();
      final swap = (await finishSwap(file)).swap;
      final got = rows(file);
      got['climb_picks']!.removeWhere((p) => p['day'] == 'gestern');
      final height = climbIn(got).now?.height;
      expect(swap == Swap.joinLeft || height == 1430, isTrue, reason: '$swap $height');
    });

    test('ebenso an der Hütte: mit kaputter Zeit geht es am selben Teil weiter, sonst sagt es „Heute“', () async {
      const built = {'2027-01-04': 3, '2027-01-05': 3, '2027-01-06': 2};
      final rowsHere = goalRows(hands: built, parts: [('stove', 0, '2027-01-04')]);
      await phone([...rowsHere, "UPDATE hut_picks SET updated_at = 'x'"]);
      final before = hutIn(rows(file));
      backup(goalRows(hands: {'2027-01-04': 1}, parts: [('stove', 0, '2027-01-04')]));
      final now = hutIn(await through());
      expect([now.building, now.done, now.begun], ['stove', before.done, before.begun]);

      file.deleteSync();
      await phone([...rowsHere, "UPDATE hut_picks SET day = 'gestern'"]);
      backup(goalRows(hands: {'2027-01-04': 1}, parts: [('stove', 0, '2027-01-04')]));
      await through(ends: Swap.joinLeft);
      expect(names(file.parent), contains(startsWith('schritt-unlesbar-')));
    });

    test('auch das Ansehen scheitert an keiner solchen Zeile', () async {
      final times = [for (final table in goalTables) "UPDATE $table SET updated_at = 'x'"];
      for (final sql in [for (final (_, _, sql, _) in odd) sql, ...times]) {
        backup([...many, sql]);
        await expectLater(lookInto(file, words), completes, reason: sql);
      }
    });

    test('ein unlesbarer Puls vom Handy verdrängt keinen lesbaren', () async {
      await phone(['INSERT INTO pulse_hours VALUES (499146, -1)']);
      backup(const []);
      final got = await through();
      expect({for (final h in got['pulse_hours']!) h['hour']: h['bpm']}[499146], 62);
    });

    test('bei gleichem Schlüssel gilt der Tag, der sich lesen lässt, sonst der vom Handy', () async {
      await phone(goalRows(steps: {'2027-01-04': -1, '2027-01-05': 700, '2027-01-06': -2}, peaks: watzmann));
      backup(goalRows(steps: {'2027-01-04': 900, '2027-01-05': -1, '2027-01-06': -3}, peaks: watzmann));
      expect(
        {for (final d in (await through(ends: Swap.joinLeft))['climb_days']!) d['day']: d['steps']},
        {'2027-01-04': 900, '2027-01-05': 700, '2027-01-06': -2},
      );
    });

    test('eine Trainingsart aus einer neueren Fassung geht mit den anderen zusammen und behält ihren Namen', () async {
      await phone([move('kurz', '10:00', '10:30'), move('lang', '15:00', '16:00')]);
      backup([
        'DELETE FROM workouts',
        move('padel-lang', '10:00', '10:40', bpm: 99),
        move('padel-kurz', '15:00', '15:30'),
        "UPDATE workouts SET kind = 'padel'",
      ]);
      final got = await through();
      expect(
        {for (final w in got['workouts']!) (w['id'], w['kind'], w['bpm'])},
        {('padel-lang', 'padel', 99), ('lang', 'walk', null)},
      );
    });

    test('lässt sich ein Bereich nicht schreiben, gilt dort die Sicherung, der Rest kommt vom Handy dazu', () async {
      await phone(few);
      final bytes = file.readAsBytesSync();
      const stop = "BEGIN SELECT RAISE(ABORT, 'nein'); END";
      for (final (area, spoil) in [
        ('climb', 'CREATE TRIGGER halt BEFORE INSERT ON climb_days $stop'),
        ('climb', 'CREATE TRIGGER halt BEFORE INSERT ON climb_picks $stop'),
        ('pulse_hours', 'CREATE TRIGGER halt BEFORE INSERT ON pulse_hours $stop'),
        ('workouts', 'CREATE TRIGGER halt AFTER INSERT ON workouts BEGIN DELETE FROM workouts WHERE id = NEW.id; END'),
      ]) {
        for (final f in file.parent.listSync()) {
          f.deleteSync(recursive: true);
        }
        store.entries.remove('join_left');
        file.writeAsBytesSync(bytes);
        backup(many);
        late final TableRows there;
        edit((raw) {
          there = tables(raw);
          raw.execute(spoil);
        });
        final got = await through(ends: Swap.joinLeft);
        for (final table in seven.where((t) => t.startsWith(area))) {
          expect(got[table], there[table], reason: spoil);
        }
        if (area != 'climb') expect({for (final d in got['climb_days']!) d['day']}, contains('2027-01-12'));
        expect({for (final d in got['hut_days']!) d['day']}, contains('2027-01-12'), reason: spoil);
        // die alte Datei hat keine Frist
        expect(names(file.parent).where((n) => n.startsWith('schritt-unlesbar-')), hasLength(1), reason: spoil);
      }
    });

    test('eine defekte Seite nimmt nur ihren Bereich mit, die alte Datei bleibt ohne Frist', () async {
      await phone([
        ...goalRows(steps: on1430m, peaks: watzmann, hands: {'2027-01-12': 3}),
        'INSERT INTO pulse_hours VALUES (499200, 64)',
        "INSERT INTO oxygen_nights VALUES ('2027-01-02', 94)",
        move('hier', '08:00', '08:20'),
      ]);
      final bytes = file.readAsBytesSync();
      for (final (table, kept) in [('pulse_hours', 1430), ('climb_days', 900), ('workouts', 1430)]) {
        for (final f in file.parent.listSync()) {
          f.deleteSync(recursive: true);
        }
        store.entries.remove('join_left');
        file.writeAsBytesSync(bytes);
        final raw = open(file);
        final page = raw.select('SELECT rootpage FROM sqlite_master WHERE name = ?', [table]).single.columnAt(0) as int;
        final size = raw.select('PRAGMA page_size').single.columnAt(0) as int;
        raw.close();
        final torn = file.readAsBytesSync();
        torn[(page - 1) * size + 77] ^= 4;
        file.writeAsBytesSync(torn);

        backup(goalRows(steps: on900m, peaks: watzmann, hands: {'2027-01-04': 1}));
        final got = await through(ends: Swap.joinLeft);
        expect(climbIn(got).now!.height, kept, reason: table);
        expect({for (final d in got['hut_days']!) d['day']: d['hands']}, {'2027-01-04': 1, '2027-01-12': 3});
        expect({for (final h in got['pulse_hours']!) h['hour']}.contains(499200), table != 'pulse_hours');
        expect({for (final n in got['oxygen_nights']!) n['day']}, contains('2027-01-02'));
        expect({for (final w in got['workouts']!) w['id']}.contains('hier'), table != 'workouts');

        final aside = file.parent.listSync().whereType<File>().singleWhere((f) => f.path.contains('schritt-unlesbar-'));
        expect(aside.readAsBytesSync(), torn, reason: table);
        await clearReserves(file.parent, DateTime.now().add(const Duration(days: 400)));
        expect(aside.existsSync(), isTrue, reason: table);
        // bis „Schließen“ sagt es jeder Start
        expect((await finishSwap(file)).swap, Swap.joinLeft);
        await dropLeft(Left.join);
        expect((await finishSwap(file)).swap, isNull);
      }
    });

    test('ist die Datei gerade belegt, wird nichts eingespielt; aus der Sackgasse gilt die Sicherung allein', () async {
      await phone(goalRows(steps: on1430m, peaks: watzmann));
      final locked = sqlite3.open(file.path);
      unlock(locked, key);
      locked.execute('BEGIN EXCLUSIVE');
      backup(goalRows(steps: on900m, peaks: watzmann));
      await expectLater(prepareBackup(file, password: words, key: key), refused(BackupFault.failed));
      backup(goalRows(steps: on900m, peaks: watzmann));
      await prepareBackup(file, password: words, key: key, rescue: true);
      locked.close();
      expect(climbIn(rows(freshFile(file))).now!.height, 900);
    });
  });

  group('eine Zeile, an der später das Lesen scheitert, kommt nicht mit:', () {
    const at = '2026-12-20T21:00:00.000Z';
    // Tabelle, eine gute und eine zweite Zeile, wie die zweite kaputtgeht
    const kinds = {
      'Schlaf': (
        'sleep',
        "INSERT INTO sleep (id, day, minutes, bed_at, updated_at) VALUES ('gut', '2026-12-20', 420, NULL, '$at'), "
            "('zwei', '2026-12-21', 430, '$at', '$at')",
        "id = 'zwei'",
        [
          "bed_at = 'neulich'", "updated_at = 'neulich'", "source = 'ring'", "minutes = 'viel'", 'minutes = -1', //
          "day = '2026-11-31'", 'watch_min = -1',
        ],
      ),
      'Nickerchen': (
        'naps',
        'INSERT INTO naps (id, day, start_at, end_at, minutes, updated_at) VALUES '
            "('gut', '2026-12-20', '$at', '$at', 20, '$at'), ('zwei', '2026-12-21', '$at', '$at', 30, '$at')",
        "id = 'zwei'",
        ["start_at = 'neulich'", "end_at = 'neulich'", 'minutes = -1'],
      ),
      'Puls': (
        'pulse_hours',
        'INSERT INTO pulse_hours (hour, bpm) VALUES (500001, 61), (500002, 62)',
        'hour = 500002',
        ["bpm = 'viel'", 'bpm = -1'],
      ),
      'Sauerstoff': (
        'oxygen_nights',
        "INSERT INTO oxygen_nights (day, percent) VALUES ('2026-12-20', 96), ('2026-12-21', 95)",
        "day = '2026-12-21'",
        ["percent = 'viel'", 'percent = -1'],
      ),
      'Wege': (
        'walks',
        'INSERT INTO walks (id, day, started_at, zone, line, updated_at) VALUES '
            "('gut', '2026-12-20', '$at', 'Asia/Bangkok', '[]', '$at'), ('zwei', '2026-12-21', '$at', 'Europe/Berlin', '[]', '$at')",
        "id = 'zwei'",
        ["started_at = 'neulich'", "updated_at = 'neulich'"],
      ),
    };
    for (final MapEntry(key: kind, value: (table, two, second, spoils)) in kinds.entries) {
      test(kind, () async {
        for (final spoil in spoils) {
          for (final phoneHas in [false, true]) {
            for (final f in file.parent.listSync()) {
              f.deleteSync(recursive: true);
            }
            store.entries.remove('join_left');
            final db = await AppDb.open(file, key);
            if (phoneHas) await db.customStatement(two);
            await db.close();
            picked.parent.createSync();
            pick('sicherung-v20.db');
            late final Map<String, List<Map<String, Object?>>> whole;
            edit((raw) {
              raw
                ..execute('DELETE FROM $table')
                ..execute(two);
              whole = tables(raw);
              raw.execute('UPDATE $table SET $spoil WHERE $second');
            });
            await restore();
            final got = rows(readyFile(file));
            expect(got[table], phoneHas ? whole[table] : [whole[table]!.first], reason: '$spoil $phoneHas');
            for (final other in kinds.values.map((k) => k.$1).where((t) => t != table)) {
              expect(got[other], hasLength(greaterThanOrEqualTo(whole[other]!.length)), reason: '$spoil $other');
            }
            expect((await finishSwap(file)).swap, phoneHas ? Swap.done : Swap.joinLeft, reason: spoil);
          }
        }
      });
    }

    test('an einem Tag mit gelöschter und kaputter Nacht bleibt die gelöschte, und die vom Handy gilt', () async {
      const night = 'INSERT INTO sleep (id, day, minutes, updated_at, deleted_at) VALUES';
      final db = await AppDb.open(file, key);
      await db.customStatement(
        "$night ('hier weg', '2026-12-21', 300, '$at', '$at'), ('hier', '2026-12-21', 410, '$at', NULL)",
      );
      await db.close();
      pick('sicherung-v20.db');
      edit(
        (raw) => raw
          ..execute('DELETE FROM sleep')
          ..execute("$night ('dort weg', '2026-12-21', 200, '$at', '$at'), ('dort', '2026-12-21', -5, '$at', NULL)"),
      );
      await restore();
      expect({for (final n in rows(readyFile(file))['sleep']!) n['id']: n['minutes']}, {'dort weg': 200, 'hier': 410});
    });

    test('ist die kaputte Nacht auf dem Handy gelöscht, kommt auch die gültige daneben mit', () async {
      const night = 'INSERT INTO sleep (id, day, minutes, updated_at, deleted_at) VALUES';
      final db = await AppDb.open(file, key);
      await db.customStatement(
        "$night ('x', '2026-12-21', 300, '$at', '$at'), ('uhr', '2026-12-21', 433, '$at', NULL)",
      );
      await db.close();
      pick('sicherung-v20.db');
      edit(
        (raw) => raw
          ..execute('DELETE FROM sleep')
          ..execute("$night ('x', '2026-12-21', -5, '$at', NULL)"),
      );
      await restore();
      expect({for (final n in rows(readyFile(file))['sleep']!) n['id']: n['deleted_at']}, {'x': at, 'uhr': null});
      expect((await finishSwap(file)).swap, Swap.done);
    });

    test('fehlt schon eine Nacht, kommt das Nickerchen vom Handy trotzdem', () async {
      final db = await AppDb.open(file, key);
      await db.customStatement(
        "INSERT INTO naps (id, day, start_at, end_at, minutes, updated_at) VALUES ('n', '2026-12-21', '$at', '$at', 25, '$at')",
      );
      await db.close();
      pick('sicherung-v20.db');
      edit(
        (raw) => raw
          ..execute("UPDATE sleep SET source = 'ring'")
          ..execute('DELETE FROM naps')
          ..execute(
            "INSERT INTO naps (id, day, start_at, end_at, minutes, updated_at) VALUES ('n', '2026-12-21', '$at', '$at', -1, '$at')",
          ),
      );
      await restore();
      expect(rows(readyFile(file))['naps']!.single['minutes'], 25);
    });

    test('eine gelöschte kaputte Nacht holt keine andere vom selben Tag zurück', () async {
      const night = 'INSERT INTO sleep (id, day, minutes, updated_at, deleted_at) VALUES';
      final db = await AppDb.open(file, key);
      await db.customStatement("$night ('hier', '2026-12-21', 410, '$at', NULL)");
      await db.close();
      pick('sicherung-v20.db');
      edit(
        (raw) => raw
          ..execute('DELETE FROM sleep')
          ..execute("$night ('weg', '2026-12-21', -5, '$at', '$at')"),
      );
      await restore();
      expect(rows(readyFile(file))['sleep'], isEmpty);
    });

    test('ein Weg mit unbekannter Zone bleibt und bekommt die aus den Einstellungen', () async {
      pick('sicherung-v20.db');
      edit((raw) {
        raw
          ..execute("UPDATE settings SET time_zone = 'Asia/Bangkok'")
          ..execute('DELETE FROM walks');
        for (final (id, zone) in [('mond', "'Mond/Krater'"), ('leer', "''"), ('gut', "'Europe/Berlin'")]) {
          raw.execute(
            'INSERT INTO walks (id, day, started_at, zone, line, updated_at) '
            "VALUES ('$id', '2026-12-21', '$at', $zone, '[]', '$at')",
          );
        }
      });
      await restore();
      expect(
        {for (final w in rows(readyFile(file))['walks']!) w['id']: w['zone']},
        {'mond': 'Asia/Bangkok', 'leer': 'Asia/Bangkok', 'gut': 'Europe/Berlin'},
      );
      expect((await finishSwap(file)).swap, Swap.done);
    });

    test('ist das Handy gerade dann belegt, wird nichts eingespielt, aus der Sackgasse schon', () async {
      await (await AppDb.open(file, key)).close();
      for (final rescue in [false, true]) {
        picked.parent.createSync();
        pick('sicherung-v20.db');
        edit((raw) => raw.execute("UPDATE sleep SET source = 'ring'"));
        final locked = sqlite3.open(file.path);
        unlock(locked, key);
        final done = prepareBackup(
          file,
          password: words,
          key: key,
          rescue: rescue,
          // erst nach dem Lesen von Bergtour und Puls
          open: (f, key) {
            locked.execute('BEGIN EXCLUSIVE');
            return AppDb.open(f, key);
          },
        );
        await expectLater(done, rescue ? completes : refused(BackupFault.failed));
        locked.close();
      }
      expect(rows(freshFile(file))['sleep'], isEmpty);
    });

    test('ein Tag, den es nicht gibt, beim Sauerstoff', () async {
      pick('sicherung-v20.db');
      edit((raw) => raw.execute("INSERT INTO oxygen_nights (day, percent) VALUES ('2026-11-31', 95)"));
      await restore();
      expect({for (final n in rows(readyFile(file))['oxygen_nights']!) n['day']}, {'2026-12-25'});
    });

    test('auch ein kaputter Puls vom Handy geht nicht mit hinüber', () async {
      final db = await AppDb.open(file, key);
      await db.customStatement("INSERT INTO pulse_hours (hour, bpm) VALUES (500001, 'viel'), (500002, 62)");
      await db.close();
      pick('sicherung-v20.db');
      await restore();
      final hours = {for (final h in rows(readyFile(file))['pulse_hours']!) h['hour']};
      expect(hours, allOf(contains(500002), isNot(contains(500001))));
      expect((await finishSwap(file)).swap, Swap.joinLeft);
    });
  });

  test('Wege aus älteren Sicherungen bekommen die Zone aus deren Einstellungen', () async {
    for (final version in [11, 19]) {
      pick('sicherung-v$version.db');
      edit((raw) {
        raw
          ..execute("UPDATE settings SET time_zone = 'Asia/Bangkok'")
          ..execute('DELETE FROM walks')
          ..execute(
            'INSERT INTO walks (id, day, started_at, line, updated_at) '
            "VALUES ('weg', '2026-12-01', '2026-12-01T17:00:00.000Z', '[]', '2026-12-01T18:00:00.000Z')",
          );
      });
      await restore();
      final walk = rows(readyFile(file))['walks']!.single;
      expect((walk['zone'], walk['updated_at']), ('Asia/Bangkok', '2026-12-01T18:00:00.000Z'), reason: '$version');
    }
  });

  test('ein Weg aus Fassung 20 behält seine Zone, auch wenn die Einstellungen eine andere haben', () async {
    pick('sicherung-v20.db');
    await restore();
    final got = rows(readyFile(file));
    expect(got['settings']!.single['time_zone'], 'Europe/Berlin');
    expect({for (final w in got['walks']!) w['id']: w['zone']}, containsPair('v20-weg', 'Asia/Bangkok'));
  });

  test('Ausflug und Auto behalten ihre Zahlung, auch eine gelöschte oder eine, die es nicht mehr gibt', () async {
    pick('sicherung-v20.db');
    await restore();
    final got = rows(readyFile(file));
    expect({for (final e in got['expenses']!) e['id']: e['deleted_at'] != null}, containsPair('v20-eintritt', true));
    expect(
      {for (final o in got['outings']!) o['id']: (o['spend_id'], o['paid_cents'])},
      {'v20-see': ('v20-eintritt', 350)},
    );
    expect({for (final e in got['expenses']!) e['id']}, isNot(contains('aus')));
    expect({for (final l in got['car_log']!) l['id']: l['spend_id']}, {'v20-voll': null, 'v20-bremsen': 'aus'});
  });

  test('Kosten am Ausflug kommen mit der Sicherung zurück und zählen weiter einmal', () async {
    final now = DateTime(2026, 12, 23, 10);
    final from = File('${dir.path}/vorher/schritt.db')..parent.createSync();
    final old = await AppDb.open(from, other);
    await old.savePrefs(const SettingsCompanion(moneyOn: Value(true)));
    await old.addBalance(DateTime(2026, 12, 20, 12), 50000);
    for (final (id, cents) in [('eigene', 1250), ('von Hand', 800)]) {
      await old.planOuting(
        OutingsCompanion(
          id: Value(id),
          day: const Value('2026-12-22'),
          title: Value(id),
          stayMin: const Value(90),
          driveOwn: const Value(false),
        ),
      );
      final hand = id == 'eigene' ? null : await old.addExpense(DateTime(2026, 12, 22, 12), cents);
      await old.payOuting(
        id,
        cents,
        now: now,
        same: hand == null ? null : (spend: hand, item: null, day: '2026-12-22', cents: cents, what: ''),
      );
    }
    (await writeBackup(old, words, readKey: () async => other, dir: () async => dir)).renameSync(picked.path);
    await old.close();
    await restore();
    expect((await finishSwap(file)).swap, Swap.done);

    final db = await AppDb.open(file, key);
    addTearDown(db.close);
    expect((await db.outingPage('eigene'))!.cost, (cents: 1250, there: true));
    expect((await db.outingPage('von Hand'))!.cost, (cents: 800, there: true));
    expect((await db.moneyPage(now)).spent.map((s) => s.cents), unorderedEquals([1250, 800]));
    expect(await db.sameInMoney(800, '2026-12-22'), isNull);
    await db.unpayOuting('eigene');
    expect((await db.moneyPage(now)).spent.map((s) => s.cents), [800]);
  });

  test('fehlt die Ausgabe in der Sicherung ganz, steht der Betrag trotzdem am Ausflug', () async {
    final from = File('${dir.path}/vorher/schritt.db')..parent.createSync();
    final old = await AppDb.open(from, other);
    await old.planOuting(
      const OutingsCompanion(
        id: Value('burg'),
        day: Value('2026-12-22'),
        title: Value('Burg Hanstein'),
        stayMin: Value(90),
        driveOwn: Value(false),
      ),
    );
    await old.payOuting('burg', 1250, now: DateTime(2026, 12, 23, 10));
    (await writeBackup(old, words, readKey: () async => other, dir: () async => dir)).renameSync(picked.path);
    await old.close();
    edit((raw) => raw.execute('DELETE FROM expenses'));
    await restore();
    expect((await finishSwap(file)).swap, Swap.done);

    final db = await AppDb.open(file, key);
    addTearDown(db.close);
    expect((await db.outingPage('burg'))!.cost, (cents: 1250, there: false));
  });

  test('ein Extra-Wecker behält beim Sichern und Ansehen seinen Tag und seinen Weg', () async {
    pick('sicherung-v14.db');
    expect(
      {for (final a in (await lookInto(file, words)).alarms) (a.onlyDay, a.tripId, a.tripStart)},
      {(null, null, null)},
    );
    await restore();
    readyFile(file).copySync(file.path);
    final db = await AppDb.open(file, key);
    final up = DateTime.utc(2026, 12, 24, 7, 20);
    final id = await db.saveAlarm(
      AlarmsCompanion(
        timeMin: const Value(500),
        weekdays: const Value(8),
        targetId: const Value('t2'),
        onlyDay: const Value('2026-12-24'),
        tripId: const Value('z'),
        tripStart: Value(up),
      ),
    );
    final again = await writeBackup(db, words, readKey: () async => key, dir: () async => dir);
    await db.close();
    picked.parent.createSync();
    again.renameSync(picked.path);
    final own = (await lookInto(file, words)).alarms.singleWhere((a) => a.id == id);
    expect((own.onlyDay, own.tripId, own.tripStart!.isAtSameMomentAs(up)), ('2026-12-24', 'z', true));
  });

  test('aus Fassung 11 kommt jede Zeile an, Medikamente ohne eigene Zahlen', () async {
    pick('sicherung-v11.db');
    late final Map<String, List<Map<String, Object?>>> before;
    edit((raw) => before = tables(raw));
    await restore();
    final got = rows(readyFile(file));
    for (final table in ['purchases', 'journeys', 'visits', 'signs', 'morsels', 'money_items', 'week_items']) {
      expect(before[table], isNotEmpty, reason: table);
    }
    for (final MapEntry(key: table, value: lines) in before.entries) {
      if (['settings', 'cal_links', backupThumbs].contains(table)) continue;
      expect(got[table], hasLength(lines.length), reason: table);
      for (final (i, line) in lines.indexed) {
        expect({for (final column in line.keys) column: got[table]![i][column]}, line, reason: table);
      }
    }
    expect({for (final s in got['med_slots']!) s['pieces']}, {null});
    expect({for (final c in got['dose_changes']!) (c['from_plan'], c['to_plan'])}, {(null, null)});
    expect({for (final t in got['intakes']!) t['time_known']}, {1});
  });

  test('verschiedene Stückzahlen kommen aus der Sicherung zurück', () async {
    final from = File('${dir.path}/vorher/schritt.db')..parent.createSync();
    final old = await AppDb.open(from, other);
    const med = MedsCompanion(name: Value('Mittel A'), perIntake: Value(1), startDay: Value('2026-12-01'));
    final id = await old.saveMed(med, [480, 1200]);
    await old.saveMed(
      med.copyWith(id: Value(id)),
      [480, 1200],
      pieces: [1, 2],
      doseFrom: '2026-12-10',
    );
    await old.take(id, '2026-12-10', 1200, 2);
    (await writeBackup(old, words, readKey: () async => other, dir: () async => dir)).renameSync(picked.path);
    await old.close();
    final expected = rows(from, key: other);

    await restore();
    final got = rows(readyFile(file));
    for (final table in ['meds', 'med_slots', 'dose_changes', 'intakes']) {
      expect(got[table], expected[table], reason: table);
    }
    expect(got['med_slots']!.last['pieces'], '[1.0,2.0]');
    expect(got['dose_changes']!.single['to_plan'], '[[480,1.0],[1200,2.0]]');
  });

  test('ein Wecker aus einer alten Sicherung wechselt danach den Gegenstand', () async {
    for (final version in [1, 4, 7]) {
      picked.parent.createSync();
      pick('sicherung-v$version.db');
      edit((raw) {
        putTarget(raw);
        raw
          ..execute('UPDATE settings SET wake_on = 1')
          ..execute(
            'INSERT INTO alarms (id, time_min, weekdays, target_id, updated_at) '
            "VALUES ('a', 390, 31, 't', '2026-12-01T00:00:00.000Z')",
          );
      });
      final seen = (await lookInto(file, words)).alarms.single;
      expect((seen.shuffle, seen.targetId), (true, 't'), reason: '$version');
      await restore();
      final alarm = rows(readyFile(file))['alarms']!.single;
      expect((alarm['shuffle'], alarm['target_id'], alarm['on']), (1, 't', 1), reason: '$version');
    }
  });

  test('mit mehreren Gegenständen kommt der Hinweis zum Wechseln dazu, das Einspielen geht trotzdem', () async {
    pick('sicherung-v7.db');
    edit((raw) {
      putTarget(raw);
      raw
        ..execute("INSERT INTO wake_targets SELECT 'u', 'Kanne', threshold, updated_at, deleted_at FROM wake_targets")
        ..execute(
          'INSERT INTO alarms (id, time_min, weekdays, target_id, updated_at) '
          "VALUES ('a', 390, 31, 't', '2026-12-01T00:00:00.000Z')",
        );
    });
    await restore();
    expect(rows(readyFile(file))['hints_dismissed']!.map((h) => h['what']), contains('shuffle-news'));
  });

  test('ein fester Gegenstand bleibt nach dem Einspielen fest', () async {
    final from = File('test/assets/db/schritt-v1.db').copySync('${dir.path}/schritt.db');
    final old = await AppDb.open(from, key);
    final refs = [
      for (final id in ['a', 'b', 'c'])
        RefDraft(id: id, thumbPath: 'wake/thumbs/$id.jpg', embedding: Float32List(2), model: 'm'),
    ];
    final cup = await old.saveTarget(name: 'Tasse', threshold: 0.7, refs: refs);
    await old.saveAlarm(
      AlarmsCompanion(
        timeMin: const Value(390),
        weekdays: const Value(31),
        targetId: Value(cup),
        shuffle: const Value(false),
      ),
    );
    await old.setWakeOn(true);
    (await writeBackup(old, words, readKey: () async => key, dir: () async => dir)).renameSync(picked.path);
    await old.close();
    expect((await lookInto(file, words)).alarms.single.shuffle, isFalse);
    await restore();
    expect(rows(readyFile(file))['alarms']!.single['shuffle'], 0);
  });

  test('auch Fassung 2, die Kopie vor dem Umstellen bleibt im Arbeitsordner', () async {
    final from = File('test/assets/db/schritt-v1.db').copySync('${dir.path}/schritt.db');
    final old = await AppDb.openAs(from, key, (e, {dir}) => OlderDb(e, 2, dir: dir));
    (await writeBackup(old, words, readKey: () async => key, dir: () async => dir)).renameSync(picked.path);
    await old.close();
    await prepareBackup(file, password: words, key: key);
    expect(names(file.parent), {'einspielen'});
    expect(names(workDir(file)), contains('schritt-vor-v${AppDb.newest}.db'));
  });

  test('scheitert das Umstellen, bleibt schritt.db Byte für Byte gleich', () async {
    File('test/assets/db/schritt-v1.db').copySync(file.path);
    final bytes = file.readAsBytesSync();
    pick('sicherung-v4.db');
    await expectLater(
      prepareBackup(file, password: words, key: key, open: (f, k) => AppDb.openAs(f, k, BrokenDb.new)),
      refused(BackupFault.failed),
    );
    expect(file.readAsBytesSync(), bytes);
    expect(names(file.parent), {'schritt.db'});
  });

  group('Prüfung', () {
    Future<void> check(String why, BackupFault fault, {String password = words}) async {
      final bytes = picked.readAsBytesSync();
      await expectLater(lookInto(file, password), refused(fault), reason: why);
      expect(picked.readAsBytesSync(), bytes, reason: why);
    }

    test('jeder Fehler hat seinen Namen und ändert nichts', () async {
      pick('sicherung-v4.db');
      final whole = picked.readAsBytesSync();
      Uint8List flipped(int at) => Uint8List.fromList(whole)..[at] ^= 4;

      await check('falsches Passwort', BackupFault.password, password: 'anker-birke-dose-eule-fluss-gartem');
      await check('zu kurz', BackupFault.short, password: '  vierzehn14567  ');
      picked.writeAsBytesSync(whole.sublist(0, whole.length ~/ 2));
      await check('abgeschnitten', BackupFault.damaged);
      picked.writeAsBytesSync(flipped(2000));
      await check('ein Bit in Seite 1', BackupFault.password);
      picked.writeAsBytesSync(flipped(4096 * 20 + 77));
      await check('ein Bit in Seite 21', BackupFault.damaged);
      picked.writeAsBytesSync(List.generate(9000, (i) => i * 7 % 251));
      await check('Zufall', BackupFault.password);
      File('test/assets/db/schritt-v1.db').copySync(picked.path);
      await check('die Datenbank selbst', BackupFault.password);

      for (final (sql, fault) in [
        ('PRAGMA user_version = 99', BackupFault.newer),
        ('PRAGMA user_version = 0', BackupFault.notBackup),
        ('PRAGMA application_id = 0', BackupFault.notBackup),
        ('DELETE FROM settings', BackupFault.damaged),
      ]) {
        picked.writeAsBytesSync(whole);
        edit((raw) => raw.execute(sql));
        await check(sql, fault);
      }
    });

    test('Leerzeichen, Zeilenumbruch, Hochkomma und Umlaut im Passwort', () async {
      final from = File('test/assets/db/schritt-v1.db').copySync('${dir.path}/schritt.db');
      final db = await AppDb.open(from, key);
      for (final (written, typed) in [
        ("Mika's Müsli-Schüssel", " Mika's Müsli-Schüssel\n"),
        ('Mein Eigenes Passwort', 'Mein Eigenes Passwort'),
        (words, 'Anker Birke Dose  Eule Fluss Garten '),
      ]) {
        (await writeBackup(db, written, readKey: () async => key, dir: () async => dir)).renameSync(picked.path);
        expect((await lookInto(file, typed)).password, written);
      }
      // umgekehrt wird nichts geraten
      (await writeBackup(
        db,
        'Mein Eigenes Passwort',
        readKey: () async => key,
        dir: () async => dir,
      )).renameSync(picked.path);
      await check('klein getippt', BackupFault.password, password: 'mein eigenes passwort');
      await db.close();
    });

    test('was drin ist: Aufgaben, nur aktive Wecker, letzter Eintrag, Kalender', () async {
      pick('sicherung-v4.db');
      edit((raw) {
        raw.execute('UPDATE settings SET wake_on = 1, calendar_on = 0');
        raw.execute('DELETE FROM alarms');
        raw.execute("UPDATE tasks SET updated_at = '2030-01-02T03:04:05.000Z' WHERE rowid = 1");
        putTarget(raw);
        for (final (id, on, deleted) in [('an', 1, null), ('aus', 0, null), ('weg', 1, '2026-12-01T00:00:00.000Z')]) {
          raw.execute(
            'INSERT INTO alarms (id, time_min, weekdays, target_id, "on", count, gap_min, updated_at, deleted_at) '
            "VALUES (?, 390, 31, 't', ?, 4, 5, '2026-12-01T00:00:00.000Z', ?)",
            [id, on, deleted],
          );
        }
      });
      final look = await lookInto(file, words);
      expect([for (final a in look.alarms) (a.id, a.timeMin, a.weekdays, a.count, a.gapMin)], [('an', 390, 31, 4, 5)]);
      expect(look.last, DateTime.utc(2030, 1, 2, 3, 4, 5).toLocal());
      expect(look.calendar, isFalse);
      expect(look.tasks, greaterThan(0));

      edit((raw) => raw.execute('UPDATE settings SET wake_on = 0'));
      expect((await lookInto(file, words)).alarms, isEmpty);
    });

    test('Fassung 1 kennt noch keine Weckerreihe', () async {
      pick('sicherung-v1.db');
      edit((raw) {
        raw.execute('UPDATE settings SET wake_on = 1');
        putTarget(raw);
        raw.execute(
          'INSERT INTO alarms (id, time_min, weekdays, target_id, updated_at) '
          "VALUES ('a', 390, 31, 't', '2026-12-01T00:00:00.000Z')",
        );
      });
      final alarms = (await lookInto(file, words)).alarms;
      expect([for (final a in alarms) (a.id, a.count)], [('a', 1)]);
    });
  });

  test('kein Fehler nennt Passwort, Schlüssel oder SQL', () async {
    Future<void> quiet(Future<void> Function() run) async {
      try {
        await run();
        fail('kein Fehler');
      } catch (e, s) {
        expect(e, isA<BackupRefused>());
        for (final secret in [words, 'anker', key, 'PRAGMA', dir.path]) {
          expect('$e ${e is BackupRefused ? e.cause : ''} $s', isNot(contains(secret)));
        }
      }
    }

    pick('sicherung-v4.db');
    await quiet(() => lookInto(file, '$words-falsch'));
    await quiet(() => prepareBackup(file, password: '$words-falsch', key: key));
    await quiet(() => prepareBackup(file, password: words, key: key));
    picked.parent.createSync();
    pick('sicherung-v4.db');
    edit((raw) => raw.execute('DROP TABLE cal_links'));
    await quiet(() => prepareBackup(file, password: words, key: key));
    final bytes = latin1.decode(File('test/assets/db/sicherung-v4.db').readAsBytesSync());
    expect(bytes, isNot(contains('SQLite format 3')));
  });

  test('Vorschaubilder nur mit unseren Namen, sonst schriebe eine fremde Datei irgendwohin', () async {
    pick('sicherung-v4.db');
    edit((raw) {
      for (final path in ['wake/thumbs/gut-1.jpg', '../../boese.jpg', 'wake/thumbs/../../schritt.db', 'wake/x.jpg']) {
        raw.execute('INSERT INTO $backupThumbs VALUES (?, ?)', [
          path,
          Uint8List.fromList([1, 2]),
        ]);
      }
    });
    await restore();
    expect(names(Directory('${file.parent.path}/wake/thumbs')), {'gut-1.jpg'});
    expect(names(file.parent), {'einspielen', 'schritt-einspielen.db', 'wake'});
  });

  group('Fotos', () {
    const all = [
      'wake/thumbs/tasse.jpg',
      'photos/clothes/jeans.jpg',
      'photos/clothes/etikett.jpg',
      'photos/plants/alt.jpg',
      'photos/plants/neu.jpg',
      'photos/month/heft.jpg',
    ];
    late File from;

    Uint8List shot(String path) => Uint8List.fromList([255, 216, ...path.codeUnits]);

    File at(File db, String path) => File('${db.parent.path}/$path');

    // eine Datenbank mit einem Bild in jeder Spalte, gesichert nach picked
    Future<void> save({Iterable<String> files = all}) async {
      from = File('${dir.path}/vorher/schritt.db')..parent.createSync();
      final old = await AppDb.open(from, other);
      for (final path in files) {
        at(from, path)
          ..createSync(recursive: true)
          ..writeAsBytesSync(shot(path));
      }
      await old.saveTarget(
        name: 'Tasse',
        threshold: 0.7,
        refs: [
          for (final (id, path) in [('tasse', all[0]), ('b', 'wake/thumbs/b.jpg'), ('c', 'wake/thumbs/c.jpg')])
            RefDraft(id: id, thumbPath: path, embedding: Float32List(2), model: 'm'),
        ],
      );
      await old.addCloth(
        clothFrom(clothIdea('Jeans')!, today: '2026-12-01').copyWith(photo: Value(all[1]), labelPhoto: Value(all[2])),
      );
      final plant = await old.addPlant(
        PlantsCompanion(name: const Value('Monstera'), addedDay: const Value('2026-12-01'), photo: Value(all[3])),
      );
      await old.changePlant(plant, PlantsCompanion(photo: Value(all[4])), '2026-12-10');
      await old.addMonthPhoto('2026-12-05', all[5]);
      (await writeBackup(old, words, readKey: () async => other, dir: () async => dir)).renameSync(picked.path);
      await old.close();
    }

    test('aus allen Ordnern kommen sie an ihren alten Platz', () async {
      await save();
      await restore();
      expect((await finishSwap(file)).swap, Swap.done);
      for (final path in all) {
        expect(at(file, path).readAsBytesSync(), shot(path), reason: path);
      }
      expect(rows(file)['clothes']!.single['photo'], all[1]);
      expect(rows(file)['month_photos']!.single['path'], all[5]);
      expect(rows(file), isNot(contains(backupThumbs)));
      expect(names(file.parent), {'schritt.db', 'wake', 'photos'});
    });

    test('fehlt eine Datei, kommen die anderen und der Eintrag trotzdem', () async {
      await save(files: all.where((path) => path != all[1]));
      await restore();
      expect(at(file, all[1]).existsSync(), isFalse);
      expect(at(file, all[4]).readAsBytesSync(), shot(all[4]));
      expect(rows(readyFile(file))['clothes']!.single['photo'], all[1]);
    });

    test('was schon daliegt, wird nicht überschrieben', () async {
      await save();
      final mine = [1, 2, 3];
      for (final path in [all[0], all[1]]) {
        at(file, path)
          ..createSync(recursive: true)
          ..writeAsBytesSync(mine);
      }
      await restore();
      expect(at(file, all[0]).readAsBytesSync(), mine);
      expect(at(file, all[1]).readAsBytesSync(), mine);
      expect(at(file, all[2]).readAsBytesSync(), shot(all[2]));
    });

    test('scheitert das Einspielen, bleiben die Fotos wie sie sind', () async {
      await save();
      at(file, all[1])
        ..createSync(recursive: true)
        ..writeAsBytesSync([1]);
      await expectLater(
        prepareBackup(file, password: 'anker-birke-dose-eule-fluss-gartem', key: key),
        throwsA(anything),
      );
      expect(at(file, all[1]).readAsBytesSync(), [1]);
      expect(at(file, all[4]).existsSync(), isFalse);
    });

    test('eine Sicherung von vor den Fotos geht, mit Bildern vom Wecker', () async {
      pick('sicherung-v9.db');
      edit((raw) => raw.execute('INSERT INTO $backupThumbs VALUES (?, ?)', [all[0], shot(all[0])]));
      await restore();
      expect(at(file, all[0]).readAsBytesSync(), shot(all[0]));
      expect(names(file.parent), isNot(contains('photos')));
      expect(rows(readyFile(file))['clothes'], isEmpty);
    });

    test('fremde Pfade schreiben nirgendwohin, auch nicht über die neuen Ordner', () async {
      await save(files: const []);
      const foreign = [
        'photos/clothes/../../../boese.jpg',
        'photos/plants/../../schritt.db',
        'photos/andere/x.jpg',
        'photos/x.jpg',
        '/photos/clothes/x.jpg',
        'photos/clothes/x.jpg\n',
        'photos/clothes/x.png',
        'photos/clothes/.jpg',
        'x/photos/clothes/x.jpg',
      ];
      edit((raw) {
        for (final path in [...foreign, 'photos/clothes/gut.jpg']) {
          raw.execute('INSERT INTO $backupThumbs VALUES (?, ?)', [path, shot('x')]);
        }
      });
      await restore();
      final found = [
        for (final f in dir.listSync(recursive: true))
          if (f is File && f.lengthSync() == shot('x').length) f.path,
      ];
      expect(found, ['${file.parent.path}/photos/clothes/gut.jpg']);
    });

    test('ein fremder Pfad in einer Zeile kommt nicht in die Sicherung', () async {
      from = File('${dir.path}/vorher/schritt.db')..parent.createSync();
      File('${dir.path}/geheim.jpg').writeAsBytesSync([1]);
      final old = await AppDb.open(from, other);
      await old.addCloth(
        clothFrom(clothIdea('Jeans')!, today: '2026-12-01').copyWith(photo: const Value('../geheim.jpg')),
      );
      (await writeBackup(old, words, readKey: () async => other, dir: () async => dir)).renameSync(picked.path);
      await old.close();
      edit((raw) => expect(raw.select('SELECT path FROM $backupThumbs'), isEmpty));
    });
  });

  test('ein Verweis ins Leere kommt nicht durch', () async {
    pick('sicherung-v4.db');
    edit(
      (raw) => raw
        ..execute('PRAGMA foreign_keys = OFF')
        ..execute(
          "INSERT INTO alarms (id, time_min, weekdays, target_id, updated_at) VALUES ('a', 390, 31, 'weg', '2026')",
        ),
    );
    await expectLater(prepareBackup(file, password: words, key: key), refused(BackupFault.failed));
    expect(names(file.parent), isEmpty);
  });

  test('fehlt nach dem Umstellen etwas oder liegt ein Journal da, wird nichts daraus', () async {
    for (final (how, spoil) in <(String, Future<void> Function(AppDb, File))>[
      ('unvollständig', (db, _) => db.customStatement('DELETE FROM completions')),
      ('Journal', (_, f) => File('${f.path}-shm').writeAsString('')),
    ]) {
      picked.parent.createSync();
      pick('sicherung-v4.db');
      await expectLater(
        prepareBackup(
          file,
          password: words,
          key: key,
          open: (f, k) async {
            final db = await AppDb.open(f, k);
            await spoil(db, f);
            return db;
          },
        ),
        throwsA(isA<BackupRefused>().having((e) => e.cause, 'Grund', how)),
      );
    }
  });

  test('zu wenig Platz heißt auch so', () {
    for (final e in [
      const CopyFailed(),
      SqliteException(extendedResultCode: 13, message: 'voll'),
      const FileSystemException('', '', OSError('', 28)),
    ]) {
      expect(refusal(e).fault, BackupFault.noSpace, reason: '$e');
    }
  });

  test('eine alte vorbereitete Datei kommt mit Vermerk beiseite', () async {
    pick('sicherung-v4.db');
    readyFile(file).writeAsStringSync('von früher');
    await restore();
    final aside = names(file.parent).singleWhere((n) => n.startsWith('schritt-unlesbar-'));
    expect(File('${file.parent.path}/$aside').readAsStringSync(), 'von früher');
    expect(store.entries['db_key_of_${aside.replaceAll('.db', '')}'], 'db_key');
    expect(open(readyFile(file)).userVersion, AppDb.newest);
  });

  test('letzter Eintrag der eigenen Datenbank', () async {
    final db = await AppDb.open(file, key);
    expect(await lastEntry(db), isNull);
    final before = DateTime.now().subtract(const Duration(seconds: 1));
    await db.setGoal(2, '2026-12-08');
    await db.saveWeight('2026-12-08', 81400);
    expect((await lastEntry(db))!.isAfter(before), isTrue);
    await db.close();
  });

  test('ein gezeigtes Ausflugsziel ist kein Eintrag, ein gemerktes schon, auch in der Sicherung', () async {
    final db = await AppDb.open(file, key);
    Future<DateTime?> inBackup() async {
      final made = await writeBackup(db, words, readKey: () async => key, dir: () async => dir);
      made.renameSync(picked.path);
      return (await lookInto(file, words)).last;
    }

    const at = '2026-12-22T10:00:00.000Z';
    await db.customStatement(
      "INSERT INTO outing_marks (spot, title, shown_on, updated_at) VALUES ('Q1', 'Waldsee', '2026-12-22', '$at')",
    );
    expect((await lastEntry(db), await inBackup()), (null, null));
    await db.customStatement("UPDATE outing_marks SET mark = 'saved'");
    final marked = DateTime.parse(at).toLocal();
    expect((await lastEntry(db), await inBackup()), (marked, marked));
    await db.close();
  });

  test('auch Abhaken und Zurücknehmen zählt als letzter Eintrag', () async {
    final db = await AppDb.open(file, key);
    final id = await db.saveTask(
      const TasksCompanion(
        title: Value('Etwas essen'),
        repeatKind: Value(RepeatKind.daily),
        startDay: Value('2026-12-08'),
      ),
      const [],
    );
    const saved = '2026-12-08T08:00:00.000Z';
    await db.customStatement("UPDATE tasks SET updated_at = '$saved'");
    final before = DateTime.now().subtract(const Duration(seconds: 1));
    expect((await lastEntry(db))!.isBefore(before), isTrue);
    await db.complete(id, '2026-12-08', 'Europe/Berlin');
    expect((await lastEntry(db))!.isAfter(before), isTrue);
    await db.customStatement("UPDATE completions SET done_at = '$saved'");
    expect((await lastEntry(db))!.isBefore(before), isTrue);
    await db.undo(id, '2026-12-08');
    expect((await lastEntry(db))!.isAfter(before), isTrue);
    await db.close();
  });
}
