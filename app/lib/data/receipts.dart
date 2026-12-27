import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show Int64List;

import '../features/today/today.dart' show daysBefore;
import '../src/rust/api/food.dart' show nameKey;
import '../src/rust/api/receipt.dart';
import 'db.dart';
import 'fridge.dart' show FridgeDb;
import 'money.dart' show MoneyDb, Undo, calendarDay;
import 'purchases.dart';
import 'receipt_photos.dart';
import 'same_payment.dart';
import 'savings.dart';

// was Mika zu einem Bon-Namen gewählt hat: ein Lebensmittel, ein neuer Name oder „Nicht merken“
typedef Pick = ({String? id, String? name, bool household, bool skip});

const Pick skipLine = (id: null, name: null, household: false, skip: true);

Pick pickKnown(Grocery g) => (id: g.id, name: null, household: g.kind == GroceryKind.household, skip: false);

Pick pickNew(String name, {required bool household}) => (id: null, name: name, household: household, skip: false);

// name ist, was eingetragen wird; ohne Namen ist die Zeile offen oder übergangen
// key verbindet die Zeile mit ihrer Wahl
typedef CheckLine = ({String key, SettledLine line, MatchKind match, List<Grocery> ideas, Pick? pick, String? name});

// sure heißt: das ist derselbe Bon, nicht nur ein ähnlicher
typedef Twin = ({Receipt receipt, bool sure});

typedef CheckPage = ({
  String draft,
  // Fotos, die noch da sind
  List<ReceiptShot> shots,
  String shop,
  ReceiptDay day,
  // Kalendertag des Fotos
  String taken,
  int? timeMin,
  int? totalCents,
  int dropped,
  List<CheckLine> lines,
  List<Grocery> groceries,
  Twin? twin,
  // von Hand eingetragene Ausgabe über denselben Betrag
  Expense? paid,
  // dieselbe Zahlung, mitgebracht vom Auto oder von Wünschen, je Zeile höchstens eine
  List<PaidThere> there,
});

// kept sind die aufgehobenen Fotos, die auf diesem Handy liegen
typedef ReceiptPage = ({Receipt receipt, List<ReceiptLine> lines, List<Grocery> groceries, List<String> kept});

typedef ReceiptFix = ({String shop, String day, int totalCents});

typedef _Scan = ({
  String shop,
  String? date,
  int? timeMin,
  String? number,
  int? totalCents,
  int dropped,
  List<ScanLine> lines,
});

const _kinds = {
  'goods': LineKind.goods,
  'deposit': LineKind.deposit,
  'deposit_return': LineKind.depositReturn,
  'discount': LineKind.discount,
};

const _medicine = 'medicine';
const _fromStash = 'Aus dem Vorrat';

int? _whole(Object? n) => switch (n) {
  null => null,
  final int n => n,
  final double n when n == n.truncateToDouble() => n.toInt(),
  _ => throw const FormatException('keine ganze Zahl'),
};

typedef _Json = Map<String, dynamic>;

List<_Json> _jsonLines(_Json json) => (json['lines'] as List? ?? const []).cast<_Json>();

int? _minutes(Object? time) => switch (RegExp(r'^(\d{1,2}):(\d\d)').firstMatch('${time ?? ''}')) {
  null => null,
  final m => switch (int.parse(m[1]!) * 60 + int.parse(m[2]!)) {
    final min when min < 24 * 60 => min,
    _ => null,
  },
};

_Scan _read(String answer) {
  final json = jsonDecode(answer) as _Json;
  return (
    shop: (json['shop'] as String? ?? '').trim(),
    date: json['date'] as String?,
    timeMin: _minutes(json['time']),
    number: json['number'] as String?,
    totalCents: _whole(json['total_cents']),
    dropped: _whole(json['dropped']) ?? 0,
    lines: [
      for (final l in _jsonLines(json))
        // leer statt weg, sonst zeigte for_line auf die falsche Zeile
        l.isEmpty
            ? const ScanLine(raw: '', kind: LineKind.other, cents: 0, household: false)
            : ScanLine(
                raw: l['raw'] as String? ?? '',
                kind: _kinds[l['kind']] ?? LineKind.other,
                qty: _whole(l['qty']),
                unitCents: _whole(l['unit_cents']),
                weightG: _whole(l['weight_g']),
                cents: _whole(l['cents']) ?? 0,
                forLine: _whole(l['for_line']),
                guess: l['guess'] as String?,
                household: l['household'] as bool? ?? false,
              ),
    ],
  );
}

// null bei einer leeren Zeile, '' ohne lesbaren Namen
String? _keyOf(ScanLine line) => receiptSettle(lines: [line]).firstOrNull?.key;

Set<int> _placesOf(String answer, String key) => key.startsWith('#')
    ? {int.parse(key.substring(1))}
    : {
        for (final (i, l) in _read(answer).lines.indexed)
          if (_keyOf(l) == key) i,
      };

// Pfand und Rabatt gehören wie in receipt.rs zu for_line, sonst zur Ware darüber
Set<int> _withExtras(List<_Json> lines, Set<int> gone) {
  final owner = {for (final i in gone) i: i};
  for (final (i, l) in lines.indexed) {
    if (owner.containsKey(i) || !const {'deposit', 'discount'}.contains(l['kind'])) continue;
    final named = _whole(l['for_line']);
    final goods = named != null && const {'goods', _medicine}.contains(lines.elementAtOrNull(named)?['kind']);
    final at = goods ? named : owner[i - 1];
    if (!gone.contains(at)) continue;
    // größer als der Preis gilt er für den ganzen Einkauf
    if (!goods && l['kind'] == 'discount' && -(_whole(l['cents']) ?? 0) > (_whole(lines[at!]['cents']) ?? 0)) continue;
    owner[i] = at!;
  }
  return owner.keys.toSet();
}

_Json _without(_Json json, Set<int> gone, Set<int> blank) => {
  ...json,
  'dropped': (_whole(json['dropped']) ?? 0) + gone.length,
  'lines': [for (final (i, l) in _jsonLines(json).indexed) blank.contains(i) ? const <String, dynamic>{} : l],
};

Map<String, Pick> _picksOf(ReceiptDraft draft) => {
  for (final MapEntry(:key, :value) in (jsonDecode(draft.picks) as Map<String, dynamic>).entries)
    if (value case final Map<String, dynamic> p)
      key: (
        id: p['id'] as String?,
        name: p['name'] as String?,
        household: p['household'] == true,
        skip: p['skip'] == true,
      ),
};

String _picksJson(Map<String, Pick> picks) => jsonEncode({
  for (final MapEntry(:key, value: p) in picks.entries)
    key: {'id': ?p.id, 'name': ?p.name, if (p.household) 'household': true, if (p.skip) 'skip': true},
});

int missingCents(Iterable<int> cents, int total) => receiptDiff(cents: Int64List.fromList([...cents]), total: total);

extension ReceiptsDb on AppDb {
  Stream<void> get receiptChanges =>
      tableUpdates(TableUpdateQuery.onAllTables([receipts, receiptLines, receiptNames, receiptDrafts, groceries]));

  Undo _backwards(List<Undo> steps) =>
      () => transaction(() async {
        for (final undo in steps.reversed) {
          await undo();
        }
      });

  Future<int> receiptCount() async {
    final n = receipts.id.count();
    final row = selectOnly(receipts)
      ..addColumns([n])
      ..where(receipts.deletedAt.isNull());
    return (await row.getSingle()).read(n)!;
  }

  Future<List<Receipt>> liveReceipts({String from = ''}) =>
      (select(receipts)
            ..where((r) => r.deletedAt.isNull() & r.day.isBiggerOrEqualValue(from))
            ..orderBy([
              (r) => OrderingTerm.desc(r.day),
              (r) => OrderingTerm.desc(r.timeMin),
              (r) => OrderingTerm.desc(r.id),
            ]))
          .get();

  // gelesen, aber noch nicht eingetragen
  Future<List<ReceiptDraft>> openDrafts() =>
      (select(receiptDrafts)
            ..where((d) => d.deletedAt.isNull() & d.answer.isNotNull())
            ..orderBy([(d) => OrderingTerm.asc(d.id)]))
          .get();

  // ein Medikament kommt gar nicht erst in die Datenbank, auch wenn der Server es durchlässt
  String _clean(String answer) {
    final json = jsonDecode(answer) as _Json;
    final lines = _jsonLines(json);
    final gone = {
      for (final (i, l) in lines.indexed)
        if (l['kind'] == _medicine) i,
    };
    final clean = jsonEncode(_without(json, gone, _withExtras(lines, gone)));
    // Unbrauchbares scheitert hier und nicht bei jedem Öffnen von „Alte Bons“
    _read(clean);
    return clean;
  }

  Future<String> addDraft(String answer, {DateTime? at}) async {
    final clean = _clean(answer);
    final now = DateTime.now();
    final id = newId();
    await into(receiptDrafts)
        .insert(ReceiptDraftsCompanion.insert(id: id, createdAt: at ?? now, answer: Value(clean), updatedAt: now));
    return id;
  }

  // die Antwort zu einem fotografierten Bon
  Future<void> answerDraft(String id, String answer) =>
      _setDraft(id, ReceiptDraftsCompanion(answer: Value(_clean(answer))));

  Future<ReceiptDraft> _draft(String id) => (select(receiptDrafts)..where((d) => d.id.equals(id))).getSingle();

  Future<void> _setDraft(String id, ReceiptDraftsCompanion change) =>
      (update(receiptDrafts)..where((d) => d.id.equals(id))).write(change.copyWith(updatedAt: Value(DateTime.now())));

  // vom Entwurf bleiben weder Text noch Fotos liegen, zurück geht es nur aus dem Speicher
  Future<Undo> deleteDraft(String id) => _closing(id, () => _closeDraft(id));

  Future<Undo> _closing(String id, Future<Undo> Function() write) async =>
      letGo([for (final s in await shotsOf(id)) s.id], write);

  Future<Undo> _closeDraft(String id) async {
    final was = await _draft(id);
    await _setDraft(
      id,
      ReceiptDraftsCompanion(
        answer: const Value(null),
        picks: const Value('{}'),
        photos: const Value(0),
        cuts: const Value('[]'),
        deletedAt: Value(DateTime.now()),
      ),
    );
    return () => _setDraft(
      id,
      ReceiptDraftsCompanion(
        answer: Value(was.answer),
        picks: Value(was.picks),
        photos: Value(was.photos),
        cuts: Value(was.cuts),
        deletedAt: const Value(null),
      ),
    );
  }

  Future<CheckPage> checkPage(String draftId) => transaction(() async {
    final draft = await _draft(draftId);
    final scan = _read(draft.answer!);
    final picks = _picksOf(draft);
    final live = await liveGroceries();
    final byId = {for (final g in live) g.id: g};
    final names = await (select(receiptNames)..where((n) => n.deletedAt.isNull())).get();
    final lines = receiptSettle(lines: scan.lines);
    // ohne lesbaren Namen zählt der Platz, sonst teilten sich alle solchen Zeilen eine Wahl
    final unread = [
      for (final (i, l) in scan.lines.indexed)
        if (_keyOf(l) == '') '#$i',
    ].iterator;
    final keys = [for (final l in lines) l.key.isEmpty ? (unread..moveNext()).current : l.key];
    final matches = receiptMatch(
      keys: [for (final l in lines) l.key],
      shopKey: shopKey(shop: scan.shop),
      names: [
        for (final n in names) LearnedName(shopKey: n.shopKey, rawKey: n.rawKey, groceryId: n.groceryId, skip: n.skip),
      ],
      groceries: [for (final g in live) KnownGrocery(id: g.id, name: g.name)],
    );
    final taken = calendarDay(draft.createdAt.toLocal());
    final day = receiptDay(printed: scan.date, taken: taken);
    final there = scan.totalCents == null
        ? const <PaidThere>[]
        : await paidOnReceipt(
            scan.totalCents!,
            linePrices([for (final (i, l) in lines.indexed) (at: i, kind: l.kind, cents: l.cents, forLine: l.forLine)]),
            day.day,
          );
    return (
      draft: draftId,
      shots: await shotsOf(draftId),
      shop: scan.shop,
      day: day,
      taken: taken,
      timeMin: scan.timeMin,
      totalCents: scan.totalCents,
      dropped: scan.dropped,
      lines: [
        for (final (i, l) in lines.indexed)
          if (picks[keys[i]] case final pick)
            (
              key: keys[i],
              line: l,
              match: matches[i].kind,
              ideas: [for (final id in matches[i].ids) byId[id]!],
              pick: pick,
              name: pick == null
                  ? (matches[i].kind == MatchKind.known ? byId[matches[i].ids.single]!.name : null)
                  : byId[pick.id]?.name ?? pick.name,
            ),
      ],
      groceries: live,
      twin: scan.totalCents == null
          ? null
          : await _twin(
              ReceiptHead(
                shopKey: shopKey(shop: scan.shop),
                day: day.day,
                timeMin: scan.timeMin,
                number: scan.number,
                totalCents: scan.totalCents!,
              ),
            ),
      paid: scan.totalCents == null || there.isNotEmpty ? null : await _paid(day.day, scan.totalCents!),
      there: there,
    );
  });

  Future<Expense?> _paid(String day, int cents) async {
    if (!(await prefs()).moneyOn) return null;
    final near = await expensesFrom(daysBefore(day, 1));
    return near.where((e) => e.cents == cents && e.day.compareTo(daysBefore(day, -1)) <= 0).firstOrNull;
  }

  Future<Twin?> _twin(ReceiptHead head) async {
    final had = await (select(receipts)..where((r) => r.deletedAt.isNull() & r.day.equals(head.day))).get();
    final seen = receiptSeen(
      head: head,
      saved: [
        for (final r in had)
          SavedReceipt(
            id: r.id,
            head: ReceiptHead(
              shopKey: r.shopKey,
              day: r.day,
              timeMin: r.timeMin,
              number: r.number,
              totalCents: r.totalCents,
            ),
          ),
      ],
    );
    final twin = had.where((r) => r.id == seen.id).firstOrNull;
    if (twin == null) return null;
    // ein langer Bon in zwei Teilen hat zweimal dieselbe Nummer, aber zwei Summen
    return (receipt: twin, sure: seen.kind == SeenKind.same && twin.totalCents == head.totalCents);
  }

  // null nimmt die Wahl zurück; gleich bedruckte Zeilen bekommen dieselbe
  Future<Undo> pickLine(String draftId, String key, Pick? pick) => transaction(() async {
    final draft = await _draft(draftId);
    final was = _picksOf(draft)[key];
    await _setPick(draft, key, pick);
    return () => transaction(() async {
      final now = await _draft(draftId);
      if (now.answer != null && _picksOf(now)[key] == pick) await _setPick(now, key, was);
    });
  });

  Future<void> _setPick(ReceiptDraft draft, String key, Pick? pick) => _setDraft(
    draft.id,
    ReceiptDraftsCompanion(picks: Value(_picksJson({..._picksOf(draft)..remove(key), key: ?pick}))),
  );

  Future<Undo> fixDraft(String draftId, ReceiptFix fix) => transaction(() async {
    Future<_Json?> head(_Json change) async {
      final answer = (await _draft(draftId)).answer;
      if (answer == null) return null;
      final json = jsonDecode(answer) as _Json;
      await _setDraft(draftId, ReceiptDraftsCompanion(answer: Value(jsonEncode({...json, ...change}))));
      return {for (final field in change.keys) field: json[field]};
    }

    final was = await head({'shop': fix.shop, 'date': fix.day, 'total_cents': fix.totalCents});
    return () => transaction(() => head(was!));
  });

  // ein Medikament: die Zeile verschwindet samt Text, nur dass etwas fehlt, bleibt stehen
  Future<Undo> dropDraftLine(String draftId, CheckLine l) =>
      transaction(() async => l.line.key.isEmpty ? _dropFromDraft(await _draft(draftId), l.key) : _wipe(l.key));

  Future<Undo> _dropFromDraft(ReceiptDraft draft, String key) async {
    final json = jsonDecode(draft.answer!) as _Json;
    final gone = _placesOf(draft.answer!, key);
    if (gone.isEmpty) return () async {};
    final blank = _withExtras(_jsonLines(json), gone);
    await _setDraft(
      draft.id,
      ReceiptDraftsCompanion(
        answer: Value(jsonEncode(_without(json, gone, blank))),
        picks: Value(_picksJson(_picksOf(draft)..remove(key))),
      ),
    );
    return () async {
      final now = await _draft(draft.id);
      if (now.answer == null) return;
      final later = jsonDecode(now.answer!) as _Json;
      await _setDraft(
        draft.id,
        ReceiptDraftsCompanion(
          answer: Value(
            jsonEncode({
              ...later,
              'dropped': _whole(later['dropped'])! - gone.length,
              'lines': [for (final (i, l) in _jsonLines(later).indexed) blank.contains(i) ? _jsonLines(json)[i] : l],
            }),
          ),
          picks: Value(_picksJson({key: ?_picksOf(draft)[key], ..._picksOf(now)})),
        ),
      );
    };
  }

  // der Text geht aus allen Bons, Entwürfen und gelernten Namen, nur das Rückgängig kennt ihn noch
  Future<Undo> _wipe(String key) async {
    final rows = select(receiptLines)..where((l) => l.deletedAt.isNull());
    final same = [
      for (final l in await rows.get())
        if (_keyOf(_scanned(l)) == key) l,
    ];
    final learned = await (select(receiptNames)..where((n) => n.rawKey.equals(key))).get();
    final drafts = await (select(receiptDrafts)..where((d) => d.answer.isNotNull())).get();
    return _backwards([
      await _dropLines(same),
      for (final d in drafts) await _dropFromDraft(d, key),
      for (final n in learned) await _forgetName(n),
      for (final id in {for (final l in same) ?l.groceryId, for (final n in learned) ?n.groceryId})
        await _forgetFood(id),
    ]);
  }

  // replaces: Ausgaben, die denselben Einkauf schon vertreten
  Future<({String id, Undo undo})> enterReceipt(
    String draftId, {
    bool keep = false,
    Set<String> replaces = const {},
  }) async {
    final id = newId();
    try {
      final kept = keep ? await keepShots(draftId, id) : const <String>[];
      final undo = await _closing(draftId, () => _enter(draftId, id, kept.length, replaces));
      return (
        id: id,
        undo: () async {
          await undo();
          await eraseShots(await keptShots(id));
        },
      );
    } catch (_) {
      await eraseShots(await keptShots(id));
      rethrow;
    }
  }

  Future<Undo> _enter(String draftId, String id, int photos, Set<String> replaces) => transaction(() async {
    final page = await checkPage(draftId);
    final scan = _read((await _draft(draftId)).answer!);
    final now = DateTime.now();
    final back = <Undo>[await _closeDraft(draftId)];
    final receipt = await into(receipts).insertReturning(
      ReceiptsCompanion.insert(
        id: id,
        shop: page.shop,
        shopKey: shopKey(shop: page.shop),
        day: page.day.day,
        timeMin: Value(page.timeMin),
        number: Value(scan.number),
        totalCents: page.totalCents!,
        photos: Value(photos),
        updatedAt: now,
      ),
    );
    final rows = <ReceiptLine>[];
    for (final (i, l) in page.lines.indexed) {
      final food = l.pick == null
          ? (l.match == MatchKind.known ? l.ideas.single.id : null)
          : await _foodFor(l.pick!, back);
      rows.add(
        await into(receiptLines).insertReturning(
          ReceiptLinesCompanion.insert(
            id: newId(),
            receiptId: id,
            position: i,
            raw: l.line.raw,
            kind: l.line.kind,
            groceryId: Value(l.line.kind == LineKind.goods ? food : null),
            packs: Value(l.line.packs),
            weightG: Value(l.line.weightG),
            cents: l.line.cents,
            unclear: Value(l.line.check),
            forLine: Value(l.line.forLine),
            updatedAt: now,
          ),
        ),
      );
      if (l.pick case final pick? when l.line.kind == LineKind.goods) {
        back.add(await _learn(receipt.shopKey, l.line.key, food, skip: pick.skip));
      }
    }
    back.add(() => _eraseReceipt(id));
    back.add(await _buy(receipt, rows));
    if (replaces.isNotEmpty) {
      back.add(await replaceSpends(replaces, id, paid: {for (final p in page.there) p.spend.id: p.cents}));
    }
    return _backwards(back);
  });

  // null bei „Nicht merken“; ein neuer Name legt das Lebensmittel an
  Future<String?> _foodFor(Pick pick, List<Undo> back) async {
    if (pick.skip) return null;
    final live = await liveGroceries();
    if (live.any((g) => g.id == pick.id)) return pick.id;
    final name = pick.name?.trim() ?? '';
    if (name.isEmpty) return null;
    final known = live.where((g) => nameKey(name: g.name) == nameKey(name: name)).lastOrNull;
    if (known != null) return known.id;
    final id = newId();
    await into(groceries).insert(
      GroceriesCompanion.insert(
        id: id,
        name: name,
        kind: pick.household ? GroceryKind.household : GroceryKind.food,
        keep: Value(pick.household),
        updatedAt: DateTime.now(),
      ),
    );
    back.add(() => _forgetFood(id));
    return id;
  }

  Future<Undo> _buy(Receipt receipt, List<ReceiptLine> lines) async {
    final goods = {
      for (final l in lines)
        if (l.kind == LineKind.goods && l.groceryId != null) l.position: l,
    };
    final near =
        await (select(purchases)..where(
              (p) =>
                  p.deletedAt.isNull() & p.day.isBetweenValues(daysBefore(receipt.day, 2), daysBefore(receipt.day, -1)),
            ))
            .get();
    final booked = receiptBookings(
      lines: [for (final l in goods.values) BoughtLine(position: l.position, groceryId: l.groceryId!)],
      ticked: [for (final p in near) Ticked(id: p.id, groceryId: p.groceryId, day: p.day, linked: p.lineId != null)],
      day: receipt.day,
      timeMin: receipt.timeMin,
      dayStartMin: (await prefs()).dayStartMin,
    );
    return _backwards([
      await dropLow({for (final l in goods.values) l.groceryId!}),
      for (final b in booked) await buyLine(goods[b.position]!, purchaseId: b.purchaseId, day: b.day),
    ]);
  }

  // ohne Laden oder lesbaren Namen träfe das Gelernte später das Falsche
  Future<Undo> _learn(String shop, String raw, String? groceryId, {required bool skip}) async {
    if (shop.isEmpty || raw.isEmpty || (groceryId == null && !skip)) return () async {};
    final was = await _name(shop, raw);
    final id = was?.id ?? newId();
    final name = ReceiptNamesCompanion(
      groceryId: Value(groceryId),
      skip: Value(skip),
      updatedAt: Value(DateTime.now()),
      deletedAt: const Value(null),
    );
    if (was == null) {
      await into(receiptNames).insert(name.copyWith(id: Value(id), shopKey: Value(shop), rawKey: Value(raw)));
    } else {
      await _setName(id, name);
    }
    return () async {
      final now = await (select(receiptNames)..where((n) => n.id.equals(id))).getSingle();
      if ((now.rawKey, now.groceryId, now.skip) != (raw, groceryId, skip)) return;
      if (was == null) {
        await _forgetName(now);
        return;
      }
      await _setName(
        id,
        ReceiptNamesCompanion(groceryId: Value(was.groceryId), skip: Value(was.skip), deletedAt: Value(was.deletedAt)),
      );
    };
  }

  Future<ReceiptName?> _name(String shop, String raw) =>
      (select(receiptNames)..where((n) => n.shopKey.equals(shop) & n.rawKey.equals(raw))).getSingleOrNull();

  Future<void> _setName(String id, ReceiptNamesCompanion name) =>
      (update(receiptNames)..where((n) => n.id.equals(id))).write(name.copyWith(updatedAt: Value(DateTime.now())));

  // auch der gelernte Text eines Medikaments bleibt nicht stehen
  Future<Undo> _forgetName(ReceiptName was) async {
    await _setName(
      was.id,
      ReceiptNamesCompanion(
        rawKey: Value(was.id),
        groceryId: const Value(null),
        skip: const Value(false),
        deletedAt: Value(DateTime.now()),
      ),
    );
    return () async {
      // inzwischen neu gelernt
      if (await _name(was.shopKey, was.rawKey) != null) return;
      await _setName(was.id, was.toCompanion(false));
    };
  }

  // was sonst nirgends steht, hat erst der Bon angelegt
  Future<Undo> _forgetFood(String id) async {
    final row = select(groceries)..where((g) => g.id.equals(id));
    final was = await row.getSingle();
    final cooked = select(ingredients)..where((i) => i.groceryId.equals(id) & i.deletedAt.isNull());
    final round = await dropFromRound(was);
    if ((await cooked.get()).isNotEmpty) return round;
    final back = [round, await _unshelve(id), await _unlist(id)];
    await dropUnused([id]);
    if ((await row.getSingle()).deletedAt == null) return _backwards(back);
    Future<void> write(GroceriesCompanion food) =>
        (update(groceries)..where((g) => g.id.equals(id))).write(food.copyWith(updatedAt: Value(DateTime.now())));
    await write(GroceriesCompanion(name: Value(id)));
    back.add(() => write(GroceriesCompanion(name: Value(was.name), deletedAt: Value(was.deletedAt))));
    return _backwards(back);
  }

  // was „Leer“ oder die Vermutung aufgeschrieben hat; was Mika selbst schrieb, bleibt
  Future<Undo> _unlist(String groceryId) async {
    final open = select(shopping)
      ..where(
        (s) =>
            s.groceryId.equals(groceryId) &
            s.deletedAt.isNull() &
            s.doneAt.isNull() &
            s.origin.isInValues([ShopOrigin.low, ShopOrigin.empty]),
      );
    final listed = [for (final s in await open.get()) s.id];
    for (final s in listed) {
      await deleteItem(s);
    }
    return () async {
      for (final s in listed) {
        await deleteItem(s, deleted: false);
      }
    };
  }

  // der Vorrat und die Mahlzeiten daraus haben den Namen abgeschrieben
  Future<Undo> _unshelve(String groceryId) async {
    final shelved = await (select(stashItems)..where((s) => s.groceryId.equals(groceryId))).get();
    final names = {for (final s in shelved) s.name};
    final eaten = await (select(meals)..where((m) => m.dishId.isNull() & m.name.isIn(names))).get();
    Future<void> shelve(String id, StashItemsCompanion item) =>
        (update(stashItems)..where((s) => s.id.equals(id))).write(item.copyWith(updatedAt: Value(DateTime.now())));
    Future<void> serve(String id, MealsCompanion meal) =>
        (update(meals)..where((m) => m.id.equals(id))).write(meal.copyWith(updatedAt: Value(DateTime.now())));
    for (final s in shelved) {
      await shelve(s.id, StashItemsCompanion(name: Value(s.id), deletedAt: Value(s.deletedAt ?? DateTime.now())));
    }
    for (final m in eaten) {
      // ohne stashId, sonst holte ein Löschen der Mahlzeit die leere Zeile zurück
      await serve(m.id, const MealsCompanion(name: Value(_fromStash), stashId: Value(null), stashTook: Value(0)));
    }
    return () async {
      for (final s in shelved) {
        await shelve(s.id, StashItemsCompanion(name: Value(s.name), deletedAt: Value(s.deletedAt)));
      }
      for (final m in eaten) {
        await serve(
          m.id,
          MealsCompanion(name: Value(m.name), stashId: Value(m.stashId), stashTook: Value(m.stashTook)),
        );
      }
    };
  }

  Future<ReceiptPage?> receiptPage(String id) async {
    final kept = await keptShots(id);
    return transaction(() async {
      final receipt = await (select(receipts)..where((r) => r.id.equals(id) & r.deletedAt.isNull())).getSingleOrNull();
      if (receipt == null) return null;
      return (receipt: receipt, lines: await _linesOf(id), groceries: await liveGroceries(), kept: kept);
    });
  }

  Future<List<ReceiptLine>> _linesOf(String receiptId) =>
      (select(receiptLines)
            ..where((l) => l.receiptId.equals(receiptId) & l.deletedAt.isNull())
            ..orderBy([(l) => OrderingTerm.asc(l.position)]))
          .get();

  Future<Receipt> _receipt(String id) => (select(receipts)..where((r) => r.id.equals(id))).getSingle();

  Future<void> _setLine(String id, ReceiptLinesCompanion change) =>
      (update(receiptLines)..where((l) => l.id.equals(id))).write(change.copyWith(updatedAt: Value(DateTime.now())));

  // auch was gelöscht ist, stünde sonst mit allen Zeilen im Export
  Future<Undo> _eraseReceipt(String id) async {
    final was = await _receipt(id);
    final lines = await _linesOf(id);
    Future<void> write(ReceiptsCompanion change) =>
        (update(receipts)..where((r) => r.id.equals(id))).write(change.copyWith(updatedAt: Value(DateTime.now())));
    final now = Value(DateTime.now());
    for (final l in lines) {
      await _setLine(l.id, ReceiptLinesCompanion(raw: const Value(''), deletedAt: now));
    }
    await write(
      ReceiptsCompanion(shop: const Value(''), shopKey: const Value(''), number: const Value(null), deletedAt: now),
    );
    return () async {
      for (final l in lines) {
        await _setLine(l.id, ReceiptLinesCompanion(raw: Value(l.raw), deletedAt: const Value(null)));
      }
      await write(
        ReceiptsCompanion(
          shop: Value(was.shop),
          shopKey: Value(was.shopKey),
          number: Value(was.number),
          deletedAt: const Value(null),
        ),
      );
    };
  }

  Future<Undo> deleteReceipt(String id) async => letKeptGo(
    await keptShots(id),
    () => transaction(() async {
      final release = await releaseLines([for (final l in await _linesOf(id)) l.id]);
      return _backwards([release, await letPaymentGo(id), await _eraseReceipt(id)]);
    }),
  );

  Future<Undo> dropKept(String receiptId, String shot) => letKeptGo([shot], () async {
    Future<void> count(int by) => (update(receipts)..where((r) => r.id.equals(receiptId))).write(
      ReceiptsCompanion.custom(photos: receipts.photos + Constant(by), updatedAt: Variable(DateTime.now())),
    );
    await count(-1);
    return () => count(1);
  });

  // der Kauf wandert mit, und der Bon-Name heißt ab jetzt so
  Future<Undo> assignLine(ReceiptLine line, Pick pick) => transaction(() async {
    final receipt = await _receipt(line.receiptId);
    final back = <Undo>[];
    final food = await _foodFor(pick, back);
    back.add(await releaseLines([line.id]));
    await _setLine(line.id, ReceiptLinesCompanion(groceryId: Value(food), wrong: const Value(false)));
    back.add(
      () => _setLine(line.id, ReceiptLinesCompanion(groceryId: Value(line.groceryId), wrong: Value(line.wrong))),
    );
    final key = _keyOf(_scanned(line)) ?? '';
    back.add(await _learn(receipt.shopKey, key, food, skip: pick.skip));
    back.add(await _buy(receipt, [line.copyWith(groceryId: Value(food))]));
    return _backwards(back);
  });

  ScanLine _scanned(ReceiptLine l) => ScanLine(raw: l.raw, kind: l.kind, cents: l.cents, household: false);

  Future<Undo> dropLine(ReceiptLine line) => transaction(() async {
    final key = _keyOf(_scanned(line)) ?? '';
    if (key.isNotEmpty) return _wipe(key);
    final drop = await _dropLines([line]);
    return _backwards([drop, if (line.groceryId case final id?) await _forgetFood(id)]);
  });

  Future<Undo> _dropLines(List<ReceiptLine> lines) async {
    final gone = <String, ReceiptLine>{for (final l in lines) l.id: l};
    for (final id in {for (final l in lines) l.receiptId}) {
      final places = {
        for (final l in lines)
          if (l.receiptId == id) l.position,
      };
      for (final l in await _linesOf(id)) {
        if (places.contains(l.forLine)) gone[l.id] = l;
      }
    }
    final release = await releaseLines([...gone.keys]);
    for (final id in gone.keys) {
      await _setLine(
        id,
        ReceiptLinesCompanion(raw: const Value(''), groceryId: const Value(null), deletedAt: Value(DateTime.now())),
      );
    }
    return _backwards([
      release,
      () async {
        for (final l in gone.values) {
          await _setLine(
            l.id,
            ReceiptLinesCompanion(raw: Value(l.raw), groceryId: Value(l.groceryId), deletedAt: const Value(null)),
          );
        }
      },
    ]);
  }

  Future<Undo> fixReceipt(Receipt receipt, ReceiptFix fix) => transaction(() async {
    Future<void> write(ReceiptsCompanion change) => (update(
      receipts,
    )..where((r) => r.id.equals(receipt.id))).write(change.copyWith(updatedAt: Value(DateTime.now())));
    await write(
      ReceiptsCompanion(
        shop: Value(fix.shop),
        shopKey: Value(shopKey(shop: fix.shop)),
        day: Value(fix.day),
        totalCents: Value(fix.totalCents),
      ),
    );
    final back = <Undo>[
      () => write(
        ReceiptsCompanion(
          shop: Value(receipt.shop),
          shopKey: Value(receipt.shopKey),
          day: Value(receipt.day),
          totalCents: Value(receipt.totalCents),
        ),
      ),
    ];
    if (fix.day != receipt.day) {
      final lines = await _linesOf(receipt.id);
      back.add(await releaseLines([for (final l in lines) l.id]));
      back.add(await _buy(await _receipt(receipt.id), lines));
    }
    return _backwards(back);
  });
}
