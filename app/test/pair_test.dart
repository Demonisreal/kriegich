import 'dart:convert';

import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor, Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/purchases.dart';
import 'package:schritt/data/shops.dart';
import 'package:schritt/debug/sample_data.dart';
import 'package:schritt/features/settings/export.dart';
import 'package:schritt/features/pair/pair.dart';
import 'package:schritt/pair/ledger.dart';
import 'package:schritt/pair/pace.dart';
import 'package:schritt/pair/together.dart';
import 'package:schritt/pair/vault.dart';
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/api/pair.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart';
import 'package:schritt/sync/sealer.dart';
import 'package:schritt/theme.dart' show notSaved;
import 'package:timezone/data/latest.dart' as tzdata;

import 'fake_server.dart';
import 'fakes.dart';
import 'keystore.dart';

const sealer = RustSealer();

Future<DatedDb> pairDb() async {
  final db = await bareDb();
  await db.savePrefs(const SettingsCompanion(togetherOn: Value(true)));
  return db;
}

// zählt, wie oft alle Zeilen aus pair_items kommen
class _Reads extends QueryInterceptor {
  var items = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) {
    if (statement.contains('"pair_items"') && !statement.contains('WHERE')) items++;
    return executor.runSelect(statement, args);
  }
}

class Phone {
  Phone(this.db, this.server) {
    account = Account(server);
    together = Together(db, server, sealer, account: account, pause: Duration.zero);
  }

  final DatedDb db;
  final FakeServer server;
  PairLedger get ledger => together.ledger;
  final store = Keystore();
  late final Account account;
  late Together together;

  // beide Handys teilen sich im Test einen Kanal zum sicheren Speicher
  Future<T> use<T>(Future<T> Function(Together together) act) async {
    store.plugIn();
    final got = await act(together);
    await together.idle;
    return got;
  }

  Future<void> run() => use((t) => t.run());

  Future<String> write(
    String name, {
    double? amount,
    FoodUnit? unit,
    GroceryKind kind = GroceryKind.food,
    ShopOrigin origin = ShopOrigin.hand,
  }) async {
    final known = (await db.liveGroceries()).where((g) => g.name == name).firstOrNull;
    final food = known?.id ?? newId();
    final now = DateTime.now();
    if (known == null) {
      await db.into(db.groceries).insert(GroceriesCompanion.insert(id: food, name: name, kind: kind, updatedAt: now));
    }
    final id = newId();
    await db
        .into(db.shopping)
        .insert(
          ShoppingCompanion.insert(
            id: id,
            groceryId: food,
            amount: Value(amount),
            unit: Value(unit),
            origin: origin,
            updatedAt: now,
          ),
        );
    return id;
  }

  Future<void> amount(String id, double amount) => (db.update(
    db.shopping,
  )..where((s) => s.id.equals(id))).write(ShoppingCompanion(amount: Value(amount), updatedAt: Value(DateTime.now())));

  // „Milch 1000 ml“, Abgehaktes mit x davor
  Future<List<String>> get list async => [
    for (final (row, g) in await db.shoppingList())
      [
        if (row.doneAt != null) 'x',
        g.name,
        if (row.amount != null) '${row.amount!.round()}',
        if (row.unit != null) row.unit!.name,
      ].join(' '),
  ];

  Future<String> idOf(String name) async =>
      (await db.shoppingList()).firstWhere((own) => own.$2.name == name && own.$1.doneAt == null).$1.id;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeServer server;
  late Phone mika;
  late Phone kim;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    server = FakeServer();
    mika = Phone(await pairDb(), server);
    kim = Phone(await pairDb(), server);
    mika.store.plugIn();
    await mika.account.login('', '');
  });
  tearDown(() async {
    mika.store.unplug();
    await mika.db.close();
    await kim.db.close();
  });

  Future<void> connect({
    bool sameHome = false,
    Iterable<String> mikaShares = const [],
    Iterable<String> kimShares = const [],
  }) async {
    final code = (await mika.use((t) => t.invite(label: 'Zuhause', sameHome: sameHome, ids: mikaShares))).code;
    await kim.use((t) => t.join(code));
    await mika.run();
    expect(mika.together.joined, isTrue);
    await mika.use((t) => t.confirm());
    await kim.use((t) => t.settleIn(label: 'Familie', sameHome: sameHome, ids: kimShares));
    await mika.run();
  }

  Future<void> both() async {
    for (final phone in [mika, kim, mika]) {
      await phone.run();
    }
  }

  // was auf dem Server liegt, mit Mikas Schlüssel gelesen
  Future<List<String>> plain(Iterable<({String id, int version, bool deleted, String sealed})> sent) async {
    mika.store.plugIn();
    final key = (await readSecrets())!.key;
    final opened = await sealer.openMany(key, [
      for (final one in sent)
        SealItem(
          table: pairTable(),
          id: pairSealedId(id: one.id, version: one.version),
          deleted: one.deleted,
          body: one.sealed,
        ),
    ]);
    expect(opened.every((one) => one.ok), isTrue);
    return [for (final one in opened) one.body];
  }

  Future<List<String>> sentPlain() =>
      plain([for (final c in server.pairSent) (id: c.id, version: c.base + 1, deleted: c.deleted, sealed: c.sealed)]);

  group('Verbinden', () {
    test('erst nach „Ja“ geht das Angehakte hinaus, der Rest nie', () async {
      final milk = await mika.write('Milch', amount: 1000, unit: FoodUnit.ml);
      await mika.write('Tee');
      final code = (await mika.use((t) => t.invite(label: 'Zuhause', sameHome: false, ids: [milk]))).code;
      await mika.run();
      expect([server.pairSent, mika.together.joined], [isEmpty, false]);
      await kim.use((t) => t.join(code));
      await mika.run();
      expect([server.pairSent, mika.together.joined], [isEmpty, true]);
      await mika.use((t) => t.confirm());
      expect(server.pairSent, hasLength(1));
      await kim.use((t) => t.settleIn(label: 'Familie', sameHome: false, ids: []));
      expect(await kim.list, ['Milch 1000 ml']);
      expect((await sentPlain()).join(), isNot(contains('Tee')));
    });

    test('ein falscher, alter oder benutzter Code gilt nicht', () async {
      final code = (await mika.use((t) => t.invite(label: 'Zuhause', sameHome: false, ids: []))).code;
      for (final wrong in ['', 'https://example.org', code.replaceFirst(':1:', ':2:'), '$code ', code.substring(1)]) {
        await expectLater(kim.use((t) => t.join(wrong)), throwsA(isA<InviteInvalid>()), reason: wrong);
      }
      server.expireInvite();
      await expectLater(kim.use((t) => t.join(code)), throwsA(isA<InviteInvalid>()));
      final again = await mika.use((t) => t.inviteAgain());
      await kim.use((t) => t.join(again));
      final third = Phone(await pairDb(), server);
      await expectLater(third.use((t) => t.join(again)), throwsA(isA<InviteInvalid>()));
      expect(third.store.entries, isEmpty);
      await third.db.close();
    });

    test('kommt die Antwort aufs Beitreten nicht an, klappt es mit derselben Marke', () async {
      final code = (await mika.use((t) => t.invite(label: 'Zuhause', sameHome: false, ids: []))).code;
      server.loseJoins = 5;
      await expectLater(kim.use((t) => t.join(code)), throwsA(isA<Offline>()));
      expect(await kim.ledger.pair(), isNull);
      server.loseJoins = 0;
      await kim.use((t) => t.join(code));
      expect(server.pairHashes, hasLength(2));
      expect((await kim.ledger.pair())!.state, PairState.waiting);
    });

    test(
      'ohne Schlüssel im Speicher ist die Verbindung beendet, ohne Eintrag in der Datenbank wird abgemeldet',
      () async {
        await connect(mikaShares: [await mika.write('Brot')]);
        kim.store.entries.clear();
        await kim.run();
        expect((await kim.ledger.pair())!.state, PairState.ended);
        expect(await kim.list, ['Brot']);

        final id = (await mika.ledger.pair())!.id;
        await mika.ledger.drop(id);
        await mika.run();
        expect(mika.store.entries.keys.where((k) => k.startsWith('pair')), isEmpty);
        expect(server.pairThere, isFalse);
      },
    );
  });

  group('Beispiele', () {
    late String milk;
    late String theirs;

    Future<void> withMilk({bool sameHome = false}) async {
      milk = await mika.write('Milch', amount: 1000, unit: FoodUnit.ml);
      await connect(sameHome: sameHome, mikaShares: [milk]);
      theirs = await kim.idOf('Milch');
      server.pairSent.clear();
    }

    test('beide ändern ohne Netz die Menge, die größere gilt', () async {
      await withMilk();
      await mika.amount(milk, 2000);
      await kim.amount(theirs, 3000);
      await both();
      expect(
        [await mika.list, await kim.list],
        [
          ['Milch 3000 ml'],
          ['Milch 3000 ml'],
        ],
      );
    });

    test('einer hakt ab, einer ändert die Menge: abgehakt', () async {
      await withMilk();
      await mika.db.tickItem(milk);
      await kim.amount(theirs, 3000);
      await both();
      expect(
        [await mika.list, await kim.list],
        [
          ['x Milch 3000 ml'],
          ['x Milch 3000 ml'],
        ],
      );
    });

    test('einer löscht, einer ändert die Menge: die Zeile bleibt', () async {
      await withMilk();
      await mika.db.deleteItem(milk);
      await kim.amount(theirs, 3000);
      await both();
      expect(
        [await mika.list, await kim.list],
        [
          ['Milch 3000 ml'],
          ['Milch 3000 ml'],
        ],
      );
    });

    test('einer löscht, einer hakt ab: weg', () async {
      await withMilk();
      await mika.db.deleteItem(milk);
      await kim.db.tickItem(theirs);
      await both();
      expect([await mika.list, await kim.list], [isEmpty, isEmpty]);
    });

    test('beide schreiben Milch gemeinsam auf, es bleibt eine Zeile mit der größeren Menge', () async {
      await connect();
      final a = await mika.write('Milch', amount: 1000, unit: FoodUnit.ml);
      final b = await kim.write('milch ', amount: 2000, unit: FoodUnit.ml);
      await mika.use((t) => t.share([a]));
      await kim.use((t) => t.share([b]));
      await both();
      expect(server.pairRecords, hasLength(1));
      expect(
        [await mika.list, await kim.list],
        [
          ['Milch 2000 ml'],
          ['milch  2000 ml'],
        ],
      );
    });

    test('ein verlorenes „angekommen“ schickt nichts doppelt', () async {
      await withMilk();
      await mika.amount(milk, 2000);
      server.losePairPush = 1;
      await mika.run();
      expect(mika.together.trouble, PairTrouble.offline);
      await both();
      expect(mika.together.trouble, isNull);
      expect(server.pairRecords, hasLength(1));
      expect(await kim.list, ['Milch 2000 ml']);
    });

    test('ihr Haken: ohne denselben Haushalt kein Kauf, sonst einer, und beim Zurücknehmen geht er mit', () async {
      await withMilk();
      await kim.db.tickItem(theirs);
      await kim.run();
      await mika.run();
      expect(await mika.list, ['x Milch 1000 ml']);
      expect(await mika.db.buysOf(milk), isEmpty);

      await mika.use((t) => t.change(sameHome: true));
      await kim.db.tickItem(theirs, done: false);
      await both();
      expect(await mika.idOf('Milch'), milk);
      await kim.db.tickItem(theirs);
      await kim.run();
      await mika.run();
      expect(await mika.db.buysOf(milk), hasLength(1));
      await kim.db.tickItem(theirs, done: false);
      await kim.run();
      await mika.run();
      expect(await mika.list, ['Milch 1000 ml']);
      expect(await mika.db.buysOf(milk), isEmpty);
    });

    test('der eigene Kauf bleibt, wenn sie die Zeile wieder aufmacht', () async {
      await withMilk();
      await mika.db.tickItem(milk);
      await mika.run();
      await kim.run();
      await kim.db.tickItem(theirs, done: false);
      await kim.run();
      await mika.run();
      expect(await mika.list, ['Milch 1000 ml', 'x Milch 1000 ml']);
      expect(await mika.db.buysOf(milk), hasLength(1));
      expect((await mika.ledger.rows()).single.localId, isNot(milk));
      await mika.run();
      expect(server.pairSent.where((c) => c.deleted), isEmpty);
    });

    test('„Nur für mich“ nimmt sie drüben weg, hier bleibt sie, Rückgängig teilt sie wieder', () async {
      await withMilk();
      final undo = await mika.use((t) => t.unshare(milk));
      await both();
      expect(
        [await mika.list, await kim.list],
        [
          ['Milch 1000 ml'],
          isEmpty,
        ],
      );
      await mika.use((_) => undo());
      await both();
      expect(await kim.list, ['Milch 1000 ml']);
      expect(server.pairRecords, hasLength(1));
    });

    test('noch einmal gemeinsam aufgeschrieben wird die Zeile mehr statt doppelt', () async {
      await withMilk();
      final added = await mika.use((t) => t.add('Milch', amount: 500, unit: FoodUnit.ml, kind: GroceryKind.food));
      expect(await mika.list, ['Milch 1500 ml']);
      await mika.use((_) => added!.undo());
      expect(await mika.list, ['Milch 1000 ml']);
      expect(await mika.use((t) => t.add('Milch', kind: GroceryKind.food)), isNull);
    });
  });

  group('Nichts Privates', () {
    test('die größere eigene Menge bleibt daneben stehen, es geht nichts hinaus', () async {
      await connect();
      await mika.write('Milch', amount: 3000, unit: FoodUnit.ml);
      await kim.use((t) => t.add('Milch', amount: 1000, unit: FoodUnit.ml, kind: GroceryKind.food));
      await kim.run();
      server.pairSent.clear();
      await mika.run();
      await mika.run();
      expect(await mika.list, unorderedEquals(['Milch 3000 ml', 'Milch 1000 ml']));
      expect(server.pairSent, isEmpty);
    });

    test('kochen und „Leer“ erhöhen keine gemeinsame Zeile, auch nicht nach der größeren eigenen Menge', () async {
      await connect();
      await mika.write('Milch', amount: 3000, unit: FoodUnit.ml);
      await kim.use((t) => t.add('Milch', amount: 1000, unit: FoodUnit.ml, kind: GroceryKind.food));
      await kim.run();
      await mika.run();
      server.pairSent.clear();
      ShopWish wish(double amount) =>
          (name: 'Milch', amount: amount, unit: FoodUnit.ml, kind: GroceryKind.food, line: null);
      final undo = await mika.db.putOnList([wish(500)]);
      await mika.run();
      expect(await mika.list, unorderedEquals(['Milch 3500 ml', 'Milch 1000 ml']));
      await undo!();
      await mika.db.usedUp((await mika.db.shoppingList()).first.$2.id);
      await mika.run();
      expect(await mika.list, unorderedEquals(['Milch 3000 ml', 'Milch 1000 ml']));
      // steht nur die gemeinsame da, entsteht daneben eine eigene
      await kim.db.putOnList([wish(250)]);
      await kim.run();
      expect(await kim.list, unorderedEquals(['Milch 1000 ml', 'Milch 250 ml']));
      expect(server.pairSent, isEmpty);
    });

    test('verknüpfen und die eigene Einordnung schicken nichts', () async {
      await connect();
      await mika.write('Klopapier', kind: GroceryKind.household, origin: ShopOrigin.low);
      await kim.use((t) => t.add('Klopapier', amount: 1, unit: FoodUnit.pack, kind: GroceryKind.food));
      await kim.run();
      server.pairSent.clear();
      await mika.run();
      await mika.run();
      expect(await mika.list, ['Klopapier 1 pack']);
      expect((await mika.db.shoppingList()).single.$1.origin, ShopOrigin.hand);
      expect(server.pairSent, isEmpty);
    });

    test('mit Einträgen in allen Tabellen gehen nur geteilte Zeilen der Einkaufsliste hinaus', () async {
      await mika.db.close();
      mika = Phone(await pairDb(), server);
      mika.store.plugIn();
      await mika.account.login('', '');
      await fillSample(mika.db, today: await mika.db.today(), days: 20, boegen: testBoegen);
      final open = [
        for (final (row, _) in await mika.db.shoppingList())
          if (row.doneAt == null) row.id,
      ];
      final milk = await mika.write('Hafermilch', amount: 1000, unit: FoodUnit.ml);
      final names = {for (final g in await mika.db.liveGroceries()) g.name}..remove('Hafermilch');
      await connect(sameHome: true, mikaShares: [milk]);
      await mika.amount(milk, 2000);
      await both();
      await mika.db.tickItem(milk);
      await both();
      final sent = await sentPlain();
      expect(sent, hasLength(greaterThan(2)));
      for (final body in sent) {
        final fields = jsonDecode(body) as Map<String, Object?>;
        expect(fields['kind'], 'item');
        expect(fields['name'], 'Hafermilch');
        expect(fields.keys.toSet().difference({'v', 'kind', 'name', 'amount', 'unit', 'done', 'household'}), isEmpty);
      }
      expect(names, isNotEmpty);
      expect({for (final row in await mika.ledger.rows()) ?row.localId}.intersection(open.toSet()), isEmpty);
    });

    test('nie verbunden oder beendet geht nichts ans Netz', () async {
      await mika.write('Milch');
      server.pairWays.clear();
      await mika.run();
      expect(server.pairWays, isEmpty);
      await connect();
      expect(await mika.use((t) => t.leave()), Goodbye.told);
      server.pairWays.clear();
      await mika.write('Brot');
      await mika.run();
      expect(server.pairWays, isEmpty);
    });

    test('ist der Bereich aus, geht nichts ans Netz; wieder an kommt alles nach', () async {
      final milk = await mika.write('Milch', amount: 1000, unit: FoodUnit.ml);
      await connect(mikaShares: [milk]);
      await kim.run();
      await mika.db.savePrefs(const SettingsCompanion(togetherOn: Value(false)));
      server.pairWays.clear();
      server.pairSent.clear();
      await mika.amount(milk, 2000);
      await mika.run();
      expect(server.pairWays, isEmpty);
      await mika.db.savePrefs(const SettingsCompanion(togetherOn: Value(true)));
      await both();
      expect(await kim.list, ['Milch 2000 ml']);
    });

    test('das Löschen nach dem Beenden geht auch bei ausgeschaltetem Bereich hinaus, sonst nichts', () async {
      final milk = await mika.write('Milch', amount: 1000, unit: FoodUnit.ml);
      await connect(mikaShares: [milk]);
      server.pairFault = (_) => const Offline();
      expect(await mika.use((t) => t.leave()), Goodbye.later);
      await mika.db.savePrefs(const SettingsCompanion(togetherOn: Value(false)));
      server
        ..pairFault = null
        ..pairWays.clear()
        ..pairSent.clear();
      await mika.run();
      await mika.run();
      expect(server.pairWays, ['leave']);
      expect(server.pairSent, isEmpty);
      expect(await mika.use((_) => readLeaving()), isEmpty);
      await kim.run();
      expect((await kim.ledger.pair())!.state, PairState.ended);
    });

    test('mitten im Lauf ausgeschaltet geht nichts mehr hinaus', () async {
      final milk = await mika.write('Milch', amount: 1000, unit: FoodUnit.ml);
      await connect(mikaShares: [milk]);
      await mika.amount(milk, 2000);
      server.pairWays.clear();
      server.pairMeanwhile = (_) => mika.db.savePrefs(const SettingsCompanion(togetherOn: Value(false)));
      await mika.run();
      expect(server.pairWays, ['pull']);
    });

    test('Schlüssel und Marke stehen weder im Log noch in Datenbank oder Export', () async {
      final lines = <String>[];
      final printed = debugPrint;
      debugPrint = (line, {wrapWidth}) => lines.add('$line');
      addTearDown(() => debugPrint = printed);
      await connect(mikaShares: [await mika.write('Brot')]);
      server.pairFault = (way) => const ApiError('internal');
      await mika.run();
      expect(mika.together.trouble, PairTrouble.unreachable);
      server.pairFault = null;
      final now = (await mika.use((_) => readSecrets()))!;
      final secrets = [base64.encode(now.key), markOf(now.key), now.mark, hashOf(now.mark)];
      final tables = await mika.db.customSelect("SELECT name FROM sqlite_master WHERE type = 'table'").get();
      final stored = [
        for (final t in tables)
          for (final row in await mika.db.customSelect('SELECT * FROM "${t.read<String>('name')}"').get())
            row.data.values.join(' '),
      ].join('\n');
      final exported = [
        await exportJsonText(mika.db),
        ...(await exportCsvTexts(mika.db, await mika.db.today())).values,
      ].join();
      expect(exported, contains('Brot'));
      for (final secret in secrets) {
        expect(exported, isNot(contains(secret)));
        expect(lines.join('\n'), isNot(contains(secret)));
        expect(stored, isNot(contains(secret)));
      }
      expect('$now', isNot(contains(now.mark)));
      expect(lines, isNotEmpty);
    });
  });

  group('In der Datenbank', () {
    test('Holen und Weiterzählen schickt nichts in den eigenen Abgleich, nur die Verbindung selbst', () async {
      await mika.db.customStatement("UPDATE sync_state SET phase = 'active'");
      await connect();
      Future<Set<String>> outbox() async => {
        for (final row in await mika.db.customSelect('SELECT tbl FROM outbox').get()) row.read<String>('tbl'),
      };
      expect(await outbox(), {'pairs'});
      await mika.db.customStatement('DELETE FROM outbox');
      final id = await kim.write('Brot');
      await kim.use((t) => t.share([id]));
      await kim.run();
      await mika.run();
      expect((await mika.ledger.pair())!.cursor, greaterThan(0));
      expect(await outbox(), {'groceries', 'shopping'});
    });

    test('nach dem Einspielen kommt alles Gemeinsame neu, ohne doppelte Zeilen', () async {
      final bread = await mika.write('Brot');
      await mika.write('Reis');
      await connect(mikaShares: [bread]);
      await kim.use((t) => t.add('Milch', amount: 1000, unit: FoodUnit.ml, kind: GroceryKind.food));
      await both();
      final before = await mika.list;
      server.pairSent.clear();
      await mika.db.customStatement('DELETE FROM pair_items');
      await mika.db.customStatement('UPDATE pairs SET cursor = 0');
      await both();
      expect(await mika.list, before);
      expect({for (final row in await mika.ledger.rows()) ?row.localId}, hasLength(2));
      expect(server.pairSent, isEmpty);
    });

    test('ihr Haken heißt nicht, dass Mika im Laden ist', () async {
      final bread = await mika.write('Brot');
      final rice = await mika.write('Reis');
      await connect(mikaShares: [bread]);
      await mika.db.enterShop('Laden', DateTime.now().subtract(const Duration(minutes: 1)));
      await kim.db.tickItem(await kim.idOf('Brot'));
      await kim.run();
      await mika.run();
      expect(await mika.list, ['Reis', 'x Brot']);
      expect(await mika.db.shopStillOpen(DateTime.now()), isNull);
      await mika.db.tickItem(rice);
      expect(await mika.db.shopStillOpen(DateTime.now()), isNotNull);
    });
  });

  group('Zur selben Zeit', () {
    late String milk;
    late String theirs;

    Future<void> withMilk({bool sameHome = false}) async {
      milk = await mika.write('Milch', amount: 1000, unit: FoodUnit.ml);
      await connect(sameHome: sameHome, mikaShares: [milk]);
      theirs = await kim.idOf('Milch');
      server.pairSent.clear();
    }

    test('„Nur für mich“ bleibt es, auch wenn sie die Zeile dabei ändert', () async {
      await withMilk();
      await mika.use((t) => t.unshare(milk));
      await kim.amount(theirs, 2000);
      await kim.run();
      await both();
      expect(await mika.list, unorderedEquals(['Milch 1000 ml', 'Milch 2000 ml']));
      expect(await mika.db.sharedRows(), isNot(contains(milk)));
      await mika.amount(milk, 5000);
      await both();
      expect(await kim.list, ['Milch 2000 ml']);
    });

    test('ein alter Haken ohne Netz nimmt keinen neuen Wunsch weg', () async {
      await withMilk();
      await kim.db.tickItem(theirs);
      await mika.db.tickItem(milk);
      await mika.run();
      await mika.use((t) => t.add('Milch', amount: 1000, unit: FoodUnit.ml, kind: GroceryKind.food));
      await mika.run();
      await kim.run();
      await both();
      expect(await mika.list, ['Milch 1000 ml', 'x Milch 1000 ml']);
      expect(await kim.list, contains('Milch 1000 ml'));
    });

    for (final (who, amount) in [('Kim', 1000.0), ('Mika', 1000.0), ('Mika', 2000.0)]) {
      test('abgehakt und gleich neu aufgeschrieben: ihr Haken gilt nur dem alten, zuerst $who, $amount', () async {
        await withMilk();
        await kim.db.tickItem(theirs);
        await mika.db.tickItem(milk);
        await mika.use((t) => t.add('Milch', amount: amount, unit: FoodUnit.ml, kind: GroceryKind.food));
        await (who == 'Kim' ? kim : mika).run();
        await both();
        for (final phone in [mika, kim]) {
          expect(await phone.list, ['Milch ${amount.round()} ml', 'x Milch 1000 ml']);
        }
        await mika.use((t) => t.add('Milch', amount: 500, unit: FoodUnit.ml, kind: GroceryKind.food));
        await both();
        expect(await kim.list, ['Milch ${amount.round() + 500} ml', 'x Milch 1000 ml']);
      });
    }

    test('„Nur für mich“ zurückgenommen hängt wieder an ihrer Zeile, mit der größeren Menge', () async {
      await withMilk();
      await mika.db.customStatement("UPDATE groceries SET name = 'Nur hier' WHERE name = 'Milch'");
      final back = await mika.use((t) => t.unshare(milk));
      await kim.amount(theirs, 2000);
      await kim.run();
      await both();
      expect(await mika.list, hasLength(2));
      await mika.use((_) => back());
      await both();
      expect(await mika.list, ['Nur hier 2000 ml']);
      expect(await kim.list, ['Milch 2000 ml']);
      expect((await sentPlain()).join(), isNot(contains('Nur hier')));
    });

    test('hat sie inzwischen beendet, teilt das Rückgängig nichts mit der nächsten Verbindung', () async {
      await withMilk();
      final back = await mika.use((t) => t.unshare(milk));
      await mika.use((t) => t.leave());
      await mika.use((t) => t.invite(label: 'Neu', sameHome: false, ids: []));
      await expectLater(mika.use((_) => back()), throwsA(isA<PairOver>()));
      expect(await mika.db.sharedRows(), isEmpty);
    });

    test('kam ihre Sache zuerst abgehakt an, hängt sie später doch an der eigenen Zeile', () async {
      await connect();
      final id = await kim.write('Milch', amount: 1000, unit: FoodUnit.ml);
      await kim.use((t) => t.share([id]));
      await kim.run();
      await kim.db.tickItem(id);
      await kim.run();
      await mika.run();
      await mika.write('Milch', amount: 1000, unit: FoodUnit.ml);
      await kim.db.tickItem(id, done: false);
      await kim.run();
      await mika.run();
      expect(await mika.list, ['Milch 1000 ml']);
    });

    test('was erst keinen Platz fand, hängt sich danach an die eigene Zeile', () async {
      final ids = [for (var i = 0; i < 300; i++) await mika.write('Sache $i')];
      await mika.write('Milch');
      await connect(mikaShares: ids, kimShares: [await kim.write('Milch')]);
      expect(mika.together.full, isTrue);
      await mika.db.tickItem(ids.first);
      await mika.run();
      expect((await mika.list).where((line) => line == 'Milch'), hasLength(1));
      expect(await mika.db.sharedRows(), hasLength(301));
    });

    test('„Nur für mich“ hält auch, wenn sie dazwischen neu aufschreibt und abhakt', () async {
      await withMilk();
      await mika.use((t) => t.unshare(milk));
      await both();
      Future<void> wants() => kim.use((t) => t.add('Milch', amount: 1000, unit: FoodUnit.ml, kind: GroceryKind.food));
      await wants();
      await kim.run();
      await kim.db.tickItem(await kim.idOf('Milch'));
      await both();
      await wants();
      await kim.run();
      await both();
      expect(await mika.list, ['Milch 1000 ml', 'Milch 1000 ml']);
      expect(await mika.db.sharedRows(), isNot(contains(milk)));
    });

    test('kam nur die Antwort nicht an, bleibt es beim Rückgängig', () async {
      await withMilk(sameHome: true);
      Future<void> lost() async {
        server.losePairPush = 1;
        await mika.run();
        expect(mika.together.trouble, PairTrouble.offline);
      }

      await mika.db.tickItem(milk);
      await lost();
      await mika.db.tickItem(milk, done: false);
      await both();
      expect([await mika.list, await kim.list], everyElement(['Milch 1000 ml']));
      expect(await mika.db.buysOf(milk), isEmpty);

      await mika.amount(milk, 3000);
      await lost();
      await mika.amount(milk, 1000);
      await both();
      expect([await mika.list, await kim.list], everyElement(['Milch 1000 ml']));

      final row = (await mika.db.shoppingList()).single.$1;
      final back = await mika.db.takeOff(row);
      await lost();
      await back();
      await both();
      expect([await mika.list, await kim.list], everyElement(['Milch 1000 ml']));
    });

    test('ein alter Lauf räumt die neue Verbindung nicht ab', () async {
      await connect();
      server.pairMeanwhile = (_) async {
        server.pairMeanwhile = null;
        await mika.together.leave();
        await mika.together.invite(label: 'Neu', sameHome: false, ids: []);
        throw const ApiError('pair_gone');
      };
      await mika.run();
      final pair = (await mika.ledger.pair())!;
      expect((pair.label, pair.state), ('Neu', PairState.waiting));
      expect((await mika.use((_) => readSecrets()))!.id, pair.id);
    });

    test('ein alter Lauf meldet nicht, die neue Einladung sei angenommen', () async {
      final code = (await mika.use((t) => t.invite(label: 'Alt', sameHome: false, ids: []))).code;
      await kim.use((t) => t.join(code));
      server.pairMeanwhile = (_) async {
        server.pairMeanwhile = null;
        await mika.together.leave();
        await mika.together.invite(label: 'Neu', sameHome: false, ids: []);
      };
      await mika.run();
      expect(mika.together.joined, isFalse);
    });
  });

  group('Eigene Namen und Zeilen', () {
    Future<String> renamed() async {
      final id = await mika.write('Milch', amount: 1000, unit: FoodUnit.ml);
      await connect(mikaShares: [id]);
      await mika.db.customStatement("UPDATE groceries SET name = 'Nur hier' WHERE name = 'Milch'");
      return id;
    }

    test('Rückgängig nach dem Löschen schickt den eigenen Namen nicht', () async {
      final id = await renamed();
      final row = (await mika.db.shoppingList()).single.$1;
      final back = await mika.db.takeOff(row);
      await both();
      await back();
      await both();
      expect((await sentPlain()).join(), isNot(contains('Nur hier')));
      expect(await mika.list, ['Nur hier 1000 ml']);
      expect(await mika.db.sharedRows(), {id});
      expect(await kim.list, ['Milch 1000 ml']);
    });

    test('Rückgängig nach „Nur für mich“ teilt unter dem gemeinsamen Namen', () async {
      final id = await renamed();
      final back = await mika.use((t) => t.unshare(id));
      await both();
      await mika.amount(id, 1500);
      await mika.use((_) => back());
      await both();
      expect((await sentPlain()).join(), isNot(contains('Nur hier')));
      expect(await kim.list, ['Milch 1500 ml']);
    });

    test('eine Haushaltssache ohne Menge steht nur einmal gemeinsam da', () async {
      final roll = await mika.write('Klopapier', kind: GroceryKind.household);
      await connect(mikaShares: [roll]);
      final again = await mika.write('Klopapier', kind: GroceryKind.household);
      await mika.use((t) => t.share([again]));
      await both();
      expect(await kim.list, hasLength(1));
      expect(await mika.list, hasLength(1));
    });

    test('Rückgängig trennt wieder, was „Gemeinsam machen“ zusammengelegt hat', () async {
      final milk = await mika.write('Milch', amount: 1000, unit: FoodUnit.ml);
      await connect(mikaShares: [milk]);
      final more = await mika.write('Milch', amount: 500, unit: FoodUnit.ml);
      final shared = await mika.use((t) => t.share([more]));
      expect(await mika.list, ['Milch 1500 ml']);
      await both();
      await mika.use((_) => shared.undo());
      await both();
      expect(await mika.list, unorderedEquals(['Milch 1000 ml', 'Milch 500 ml']));
      expect(await kim.list, ['Milch 1000 ml']);
      expect(await mika.db.sharedRows(), {milk});
    });

    test('Rückgängig nach dem Zusammenlegen lässt ihre Änderung stehen', () async {
      final milk = await mika.write('Milch', amount: 1000, unit: FoodUnit.ml);
      await connect(mikaShares: [milk]);
      final more = await mika.write('Milch', amount: 500, unit: FoodUnit.ml);
      final shared = await mika.use((t) => t.share([more]));
      await both();
      await kim.amount(await kim.idOf('Milch'), 3000);
      await kim.run();
      await both();
      await mika.use((_) => shared.undo());
      await both();
      expect(await kim.list, ['Milch 2500 ml']);
    });

    test('kochen legt neben eine gemeinsame Zeile ohne Menge keine zweite', () async {
      final salt = await mika.write('Salz');
      final roll = await mika.write('Klopapier', kind: GroceryKind.household);
      await connect(mikaShares: [salt, roll]);
      for (final phone in [mika, kim]) {
        for (final (name, kind) in [('Salz', GroceryKind.food), ('Klopapier', GroceryKind.household)]) {
          expect(await phone.db.putOnList([(name: name, amount: null, unit: null, kind: kind, line: null)]), isNull);
        }
        expect(await phone.list, hasLength(2));
      }
    });
  });

  test('lässt sich der Schlüssel nicht lesen, endet es trotzdem', () async {
    await connect();
    mika.store.entries['pair_now'] = 'kaputt';
    expect(await mika.use((t) => t.leave()), Goodbye.lost);
    expect(await mika.ledger.pair(), isNull);
    expect(mika.store.entries.containsKey('pair_now'), isFalse);
    await mika.use((t) => t.invite(label: 'Neu', sameHome: false, ids: []));
    mika.store.entries['pair_now'] = 'kaputt';
    await mika.use((t) => t.invite(label: 'Noch neuer', sameHome: false, ids: []));
    expect((await mika.ledger.pair())!.label, 'Noch neuer');
  });

  test('ein neuer Code gehört zu einem neuen Schlüssel, das Angehakte bleibt', () async {
    final milk = await mika.write('Milch');
    final first = (await mika.use((t) => t.invite(label: 'Zuhause', sameHome: true, ids: [milk]))).code;
    final second = await mika.use((t) => t.inviteAgain());
    expect(readInvite(second)!.key, isNot(readInvite(first)!.key));
    await expectLater(kim.use((t) => t.join(first)), throwsA(isA<InviteInvalid>()));
    await kim.use((t) => t.join(second));
    await expectLater(mika.use((t) => t.inviteAgain()), throwsA(isA<ApiError>()));
    await mika.use((t) => t.confirm());
    await kim.use((t) => t.settleIn(label: 'Familie', sameHome: true, ids: []));
    await kim.run();
    expect(await kim.list, ['Milch']);
    expect((await mika.ledger.pair())!.sameHome, isTrue);
  });

  test('über 300 Zeilen bleibt der Rest privat, und die Einladung sagt, wie viel', () async {
    final ids = [for (var i = 0; i < 302; i++) await mika.write('Sache $i')];
    final made = await mika.use((t) => t.invite(label: 'Zuhause', sameHome: false, ids: ids));
    expect(made.over, 2);
    expect(await mika.db.sharedRows(), hasLength(300));
  });

  test('ein beendetes Paar nennt nicht den Server als Grund', () async {
    final milk = await mika.write('Milch');
    await connect();
    server.endPair();
    await mika.run();
    await expectLater(mika.use((t) => t.share([milk])), throwsA(isA<PairOver>()));
    expect(pairRefusal(const PairOver()), 'Die Verbindung wurde beendet.');
    expect(pairRefusal(StateError('Datenbank')), notSaved);
    for (final e in [const NoAnswer(), const Untrusted(), const ApiError('internal')]) {
      expect(pairRefusal(e), contains('Server ist gerade nicht erreichbar'));
    }
    expect(pairRefusal(const Offline()), startsWith('Kein Netz.'));
  });

  test('keine Antwort in der Zeit ist nicht „Kein Netz“, ein voller Server nicht die volle Liste', () async {
    await connect();
    server.pairFault = (_) => const NoAnswer();
    await mika.run();
    expect(mika.together.trouble, PairTrouble.unreachable);
    server
      ..pairFault = null
      ..pairFull = 0;
    await mika.use((t) => t.add('Milch', kind: GroceryKind.food));
    await mika.run();
    expect((mika.together.worn, mika.together.full), (true, false));
  });

  test('ohne Änderung schreibt und schickt ein Lauf nichts', () async {
    await connect(mikaShares: [await mika.write('Milch', amount: 1000, unit: FoodUnit.ml)]);
    await both();
    var writes = 0;
    final sub = mika.db.tableUpdates().listen((_) => writes++);
    addTearDown(sub.cancel);
    server.pairWays.clear();
    for (var i = 0; i < 3; i++) {
      await mika.run();
    }
    await pumpEventQueue();
    expect((server.pairWays.join(' '), writes), ('pull pull pull', 0));
  });

  test('nach einer Änderung kommt die Verbindung wieder zur Ruhe', () async {
    final milk = await mika.write('Milch', amount: 1000, unit: FoodUnit.ml);
    await connect(mikaShares: [milk]);
    await both();
    mika.store.plugIn();
    final pace = PairPace(mika.together);
    addTearDown(pace.dispose);
    server.pairWays.clear();
    await mika.amount(milk, 2000);
    await Future<void>.delayed(PairPace.afterChange * 5.5);
    // der zweite holt den eigenen Stand und zählt weiter, der dritte findet nichts mehr
    expect(server.pairWays, ['pull', 'push', 'pull', 'pull']);
  });

  test('ging die Antwort auf das neue Paar verloren, kommt der nächste Code trotzdem', () async {
    final milk = await mika.write('Milch');
    await mika.use((t) => t.invite(label: 'Zuhause', sameHome: true, ids: [milk]));
    server.loseNews = 1;
    await expectLater(mika.use((t) => t.inviteAgain()), throwsA(isA<Offline>()));
    await mika.run();
    final code = await mika.use((t) => t.inviteAgain());
    await kim.use((t) => t.join(code));
    await mika.use((t) => t.confirm());
    await kim.use((t) => t.settleIn(label: 'Familie', sameHome: true, ids: []));
    expect(await kim.list, ['Milch']);
    expect((await mika.ledger.pair())!.label, 'Zuhause');
    await mika.use((t) => t.leave());
    await expectLater(mika.use((t) => t.inviteAgain()), throwsA(isA<PairOver>()));
  });

  test('nach dem Beenden steht der Name nirgends mehr', () async {
    await connect();
    server.endPair();
    await kim.run();
    await mika.use((t) => t.leave());
    for (final phone in [mika, kim]) {
      expect([for (final p in await phone.db.select(phone.db.pairs).get()) p.label], ['']);
    }
  });

  test('eine Seite vom Server liest die Liste nicht für jeden Eintrag neu', () async {
    final reads = _Reads();
    await kim.db.close();
    kim = Phone(DatedDb(NativeDatabase.memory().interceptWith(reads)), server);
    await connect(mikaShares: [for (var i = 0; i < 60; i++) await mika.write('Sache $i')]);
    reads.items = 0;
    await kim.db.customStatement('UPDATE pairs SET cursor = 0');
    await kim.ledger.dropRows();
    await kim.run();
    expect(await kim.ledger.rows(), hasLength(60));
    expect(reads.items, lessThan(15));
  });

  group('Beenden', () {
    test('ohne Netz endet es hier sofort, der Server erfährt es beim nächsten Lauf', () async {
      await connect(mikaShares: [await mika.write('Brot')]);
      server.pairFault = (_) => const Offline();
      expect(await mika.use((t) => t.leave()), Goodbye.later);
      expect(await mika.ledger.pair(), isNull);
      expect(mika.store.entries.containsKey('pair_now'), isFalse);
      expect(server.pairThere, isTrue);
      server.pairFault = null;
      await mika.run();
      expect((server.pairThere, mika.store.entries.containsKey('pair_leaving')), (false, false));
      expect(await mika.list, ['Brot']);

      await kim.run();
      expect((await kim.ledger.pair())!.state, PairState.ended);
      expect(await kim.list, ['Brot']);
      await kim.use((t) => t.close());
      expect(await kim.ledger.pair(), isNull);
    });

    for (final way in ['pull', 'push']) {
      test('mitten im Lauf beendet ($way), danach ändert der Lauf nichts mehr', () async {
        final bread = await mika.write('Brot', amount: 1, unit: FoodUnit.pack);
        await connect(mikaShares: [bread]);
        await kim.use((t) => t.add('Reis', amount: 500, unit: FoodUnit.g, kind: GroceryKind.food));
        await kim.run();
        await mika.amount(bread, 2);
        server.pairMeanwhile = (at) async {
          if (at != way) return;
          server.pairMeanwhile = null;
          await mika.together.leave();
        };
        await mika.run();
        expect(await mika.ledger.pair(), isNull);
        expect(await mika.ledger.rows(), isEmpty);
        expect(await mika.list, way == 'pull' ? ['Brot 2 pack'] : unorderedEquals(['Brot 2 pack', 'Reis 500 g']));
        expect(server.pairThere, isFalse);
      });
    }
  });

  group('Grenzen', () {
    test('mehr als fünfzig gehen in mehreren Schüben, geholt wird seitenweise', () async {
      server.pairPage = 7;
      final ids = [for (var i = 0; i < 60; i++) await mika.write('Sache $i')];
      await connect(mikaShares: ids);
      expect(server.pairWays.where((way) => way == 'push'), hasLength(2));
      expect(await kim.list, hasLength(60));
    });

    test('ein voller Server lässt den Eintrag hier stehen', () async {
      server.pairFull = 1;
      await connect(mikaShares: [await mika.write('Brot'), await mika.write('Reis')]);
      expect(mika.together.worn, isTrue);
      expect(await mika.list, hasLength(2));
      expect(await kim.list, hasLength(1));
    });

    test('Neueres bleibt unberührt liegen und wird gemeldet', () async {
      await connect();
      final now = (await kim.use((_) => readSecrets()))!;
      final id = newId();
      final [sealed] = await sealer.sealMany(now.key, [
        SealItem(
          table: pairTable(),
          id: pairSealedId(id: id, version: 1),
          deleted: false,
          body: '{"v":2,"kind":"item"}',
        ),
      ]);
      await server.pairPush(
        now.mark,
        PairPushReq(
          changes: [PairChange(id: id, base: 0, deleted: false, sealed: sealed)],
        ),
      );
      server.pairSent.clear();
      await mika.run();
      expect([mika.together.newer, await mika.list], [true, isEmpty]);
      expect((await mika.ledger.row(id))!.base, '{"v":2,"kind":"item"}');
      expect(server.pairSent, isEmpty);
    });

    test('ein alter Umschlag unter neuer Fassung geht nicht auf und ändert nichts', () async {
      final bread = await mika.write('Brot', amount: 1, unit: FoodUnit.pack);
      await connect(mikaShares: [bread]);
      final old = server.pairRecords.values.single;
      server.pairRecords[old.id] = PairRecord(id: old.id, version: 9, seq: 99, deleted: false, sealed: old.sealed);
      await kim.run();
      expect(await kim.list, ['Brot 1 pack']);
      expect((await kim.ledger.row(old.id))!.version, 1);
    });
  });
}
