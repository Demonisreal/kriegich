import 'dart:convert';

import 'package:drift/drift.dart';

import '../features/today/today.dart' show daysBefore;
import '../src/rust/api/car.dart' show SamePayment, sameSpend;
import '../src/rust/api/money.dart';
import '../src/rust/api/receipt.dart' show LineKind;
import 'db.dart';
import 'money.dart';

// was in „Geld“ schon steht; ohne spend ist es ein Buchungstag des festen Postens item
typedef SameSpend = ({String? spend, String? item, String day, int cents, String what});

// eine Ausgabe vom Auto, einem Wunsch oder einem Ausflug (outing: sein Name); cents: was der Bon dafür nennt
typedef PaidThere = ({Expense spend, int cents, bool car, String? outing});

// bezahlt mit Rabatt; full ist der Preis davor, falls ihn jemand so eintippt
typedef LinePrice = ({int paid, int full});

// at ist der Platz auf dem Bon, auf den forLine zeigt
List<LinePrice> linePrices(Iterable<({int at, LineKind kind, int cents, int? forLine})> lines) {
  final off = <int, int>{};
  for (final l in lines) {
    if (l case (kind: LineKind.discount, :final cents, forLine: final at?, at: _)) off[at] = (off[at] ?? 0) + cents;
  }
  return [
    for (final l in lines)
      if (l.kind != LineKind.discount) (paid: l.cents + (off[l.at] ?? 0), full: l.cents),
  ];
}

// Rust sieht nur ein paar Tage weit, mehr muss niemand laden
const _around = 7;

Future<void> _nothing() async {}

extension SamePaymentDb on AppDb {
  // je Zahlung die Beträge, die beim Auto, bei Wünschen und Ausflügen schon dafür stehen
  Future<Map<String, List<int>>> _taken() async {
    final taken = <String, List<int>>{};
    for (final l in await (select(carLog)..where((l) => l.deletedAt.isNull() & l.spendId.isNotNull())).get()) {
      (taken[l.spendId!] ??= []).add(l.cents ?? 0);
    }
    // gelöschte Wünsche mit, ihre Ausgabe steht weiter in „Geld“
    for (final g in await (select(saveGoals)..where((g) => g.spendId.isNotNull())).get()) {
      (taken[g.spendId!] ??= []).add(g.paidCents ?? g.cents);
    }
    // abgesagte und gelöschte Ausflüge aus demselben Grund
    for (final o in await (select(outings)..where((o) => o.spendId.isNotNull())).get()) {
      (taken[o.spendId!] ??= []).add(o.paidCents ?? 0);
    }
    return taken;
  }

  // Bonzeilen, die noch zu nichts gehören
  Future<List<MoneySpend>> _freeLines(List<Spent> bons, Map<String, List<int>> taken) async {
    final rows = await (select(
      receiptLines,
    )..where((l) => l.receiptId.isIn([for (final b in bons) b.id]) & l.deletedAt.isNull())).get();
    final free = <MoneySpend>[];
    for (final bon in bons) {
      final mine = taken[bon.id] ?? const [];
      if (mine.contains(bon.cents)) continue;
      final lines = linePrices([
        for (final l in rows)
          if (l.receiptId == bon.id) (at: l.position, kind: l.kind, cents: l.cents, forLine: l.forLine),
      ]);
      for (final cents in mine) {
        final paid = lines.indexWhere((l) => l.paid == cents);
        final at = paid < 0 ? lines.indexWhere((l) => l.full == cents) : paid;
        if (at >= 0) lines.removeAt(at);
      }
      free.addAll([
        for (final l in lines)
          for (final cents in {l.paid, l.full}) MoneySpend(id: bon.id, at: bon.at, cents: cents),
      ]);
    }
    return free;
  }

  // für „Auto“, „Sparen“ und „Ausflug“: Ausgabe, Bon, Bonzeile oder Buchungstag, der noch zu nichts gehört
  Future<SameSpend?> sameInMoney(int cents, String day) async {
    final spent = await spentFrom(daysBefore(day, _around));
    final items = {
      for (final m in await liveMoneyItems())
        if (realDay(m.anchorDay) != null && (m.endDay == null || realDay(m.endDay) != null)) m.id: m,
    };
    final taken = await _taken();
    SamePayment? match(List<MoneySpend> spends, Iterable<MoneyItem> items) => triedRule(
      () =>
          sameSpend(cents: cents, day: day, spends: spends, items: [for (final m in items) factOf(m)], taken: const []),
    );
    final whole = [
      for (final s in spent)
        if (!taken.containsKey(s.id)) spendOf(s),
    ];
    final last = daysBefore(day, -_around);
    final bons = [
      for (final s in spent)
        if (s.receipt && s.day.compareTo(last) <= 0) s,
    ];
    final same = match(whole, items.values) ?? match(await _freeLines(bons, taken), const []);
    if (same?.due case final due?) {
      return (spend: null, item: due.item, day: due.day, cents: cents, what: items[due.item]!.title);
    }
    final found = spent.where((s) => s.id == same?.spend).firstOrNull;
    return found == null ? null : (spend: found.id, item: null, day: found.day, cents: found.cents, what: found.what);
  }

  // Ausgaben, die das Auto, ein Wunsch oder ein Ausflug mitgebracht hat
  Future<List<PaidThere>> _brought(String day) async {
    final logged = {for (final l in await (select(carLog)..where((l) => l.deletedAt.isNull())).get()) l.spendId};
    final trips = {
      for (final o in await (select(outings)..where((o) => o.spendId.isNotNull())).get()) o.spendId: o.title,
    };
    final taken = await _taken();
    return [
      for (final e in await expensesFrom(daysBefore(day, _around)))
        if (taken.containsKey(e.id) && realDay(e.day) != null)
          (spend: e, cents: e.cents, car: logged.contains(e.id), outing: trips[e.id]),
    ];
  }

  PaidThere? _match(int cents, String day, Iterable<PaidThere> near) {
    final same = triedRule(
      () => sameSpend(
        cents: cents,
        day: day,
        // verglichen wird nur der Tag
        spends: [for (final p in near) MoneySpend(id: p.spend.id, at: '${p.spend.day}T12:00:00', cents: p.spend.cents)],
        items: const [],
        taken: const [],
      ),
    );
    return near.where((p) => p.spend.id == same?.spend).firstOrNull;
  }

  Future<PaidThere?> paidThere(int cents, String day) async => _match(cents, day, await _brought(day));

  // was ein Bon ersetzt: eine Ausgabe über die ganze Summe, sonst zu jeder Zeile höchstens eine
  Future<List<PaidThere>> paidOnReceipt(int total, List<LinePrice> lines, String day) async {
    final near = await _brought(day);
    if (_match(total, day, near) case final whole?) return [whole];
    final found = <int, PaidThere>{};
    // erst alle mit Rabatt, sonst nähme ein Preis davor der nächsten Zeile ihre Ausgabe weg
    for (final price in [(LinePrice l) => l.paid, (LinePrice l) => l.full]) {
      for (final (i, line) in lines.indexed) {
        if (found.containsKey(i)) continue;
        if (_match(price(line), day, near) case final paid?) {
          found[i] = (spend: paid.spend, cents: line.paid, car: paid.car, outing: paid.outing);
          near.remove(paid);
        }
      }
    }
    return [for (final i in lines.indexed) ?found[i.$1]];
  }

  Future<Expense?> _liveExpense(String id) =>
      (select(expenses)..where((e) => e.id.equals(id) & e.deletedAt.isNull())).getSingleOrNull();

  // ein Bon und eine gelöschte Ausgabe bleiben, wie sie sind
  Future<Undo> changeExpense(String id, {required DateTime at, required int cents, String? what}) =>
      transaction(() async {
        final was = await _liveExpense(id);
        if (was == null) return _nothing;
        final day = calendarDay(at);
        final change = ExpensesCompanion(
          at: Value(day == was.day ? was.at : at),
          day: Value(day),
          cents: Value(cents),
          what: Value.absentIfNull(what),
        );
        if (was.copyWithCompanion(change) == was) return _nothing;
        Future<void> write(ExpensesCompanion spend) =>
            (update(expenses)..where((e) => e.id.equals(id))).write(spend.copyWith(updatedAt: Value(DateTime.now())));
        await write(change);
        return () => write(
          ExpensesCompanion(at: Value(was.at), day: Value(was.day), cents: Value(was.cents), what: Value(was.what)),
        );
      });

  // eine Ausgabe, die schon gelöscht war, holt das Rückgängig nicht zurück
  Future<Undo> dropExpense(String id) => transaction(() async {
    if (await _liveExpense(id) == null) return _nothing;
    await deleteExpense(id);
    return () => deleteExpense(id, deleted: false);
  });

  // `now` vertritt ab jetzt die Zahlung `was`: im letzten Stand, beim Auto, beim Wunsch und beim Ausflug
  Future<Undo> replaceSpend(String was, String now) => replaceSpends({was}, now);

  // paid: je Ausgabe, was der Bon dafür nennt, mit Rabatt weniger als eingetragen
  Future<Undo> replaceSpends(Set<String> was, String now, {Map<String, int> paid = const {}}) => transaction(() async {
    final back = [
      await _moveInStand(was, now),
      for (final id in was) ...[await _moveLinks(id, now, paid[id]), await dropExpense(id)],
    ];
    return () => transaction(() async {
      for (final undo in back.reversed) {
        await undo();
      }
    });
  });

  Future<Undo> _moveInStand(Set<String> was, String now) async {
    final stand = await lastBalance();
    final old = await (select(expenses)..where((e) => e.id.isIn(was) & e.deletedAt.isNull())).get();
    if (stand == null || old.isEmpty) return _nothing;
    final first = old.map((e) => e.day).reduce((a, b) => a.compareTo(b) < 0 ? a : b);
    final paid = [
      for (final s in await spentFrom(first))
        if (was.contains(s.id)) s,
    ];
    if (paid.isEmpty) return _nothing;
    bool? unbooked(List<Spent> spent) => triedRule(
      () =>
          moneyOutlook(
            input: MoneyInput(
              today: stand.day,
              startDay: 1,
              stand: standOf(stand),
              items: const [],
              spends: [for (final s in spent) spendOf(s)],
            ),
          ).counted.length ==
          spent.length,
    );
    // eine Zahlung ist ganz gebucht oder gar nicht; scheitert die Regel, zählt sie lieber noch einmal
    final open = unbooked(paid) ?? true;
    final next = (await spentFrom(daysBefore(first, _around))).where((s) => s.id == now).toList();
    Future<List<Map<String, dynamic>>> rows() async =>
        (jsonDecode((await (select(balances)..where((b) => b.id.equals(stand.id))).getSingle()).openDues) as List)
            .cast<Map<String, dynamic>>();
    Future<void> write(List<Map<String, dynamic>> rows) => (update(balances)..where((b) => b.id.equals(stand.id)))
        .write(BalancesCompanion(openDues: Value(jsonEncode(rows)), updatedAt: Value(DateTime.now())));
    final before = await rows();
    // nach beiden gefragt: die Antwort zur neuen gilt
    final asked = before.any((r) => r['spend'] == now);
    // zählt der Tag schon richtig, bleibt der Stand frei: Der Tag kann sich noch ändern
    if (!before.any((r) => was.contains(r['spend'])) && next.isNotEmpty && unbooked(next) == open) return _nothing;
    await write([
      for (final r in before)
        if (!was.contains(r['spend'])) r,
      if (!asked) {'spend': now, if (!open) 'done': true},
    ]);
    return () async => write([
      for (final r in await rows())
        if (asked || r['spend'] != now) r,
      for (final r in before)
        if (was.contains(r['spend'])) r,
    ]);
  }

  Future<Undo> _moveLinks(String was, String now, int? paid) async {
    final logged = await (select(carLog)..where((l) => l.spendId.equals(was))).get();
    final wished = await (select(saveGoals)..where((g) => g.spendId.equals(was))).get();
    final went = await (select(outings)..where((o) => o.spendId.equals(was))).get();
    Future<void> link(String spend, {required bool back}) async {
      final at = Value(DateTime.now());
      Value<int?> cents(int? before) => paid == null ? const Value.absent() : Value(back ? before : paid);
      for (final l in logged) {
        await (update(carLog)..where((o) => o.id.equals(l.id))).write(
          CarLogCompanion(spendId: Value(spend), cents: cents(l.cents), updatedAt: at),
        );
      }
      for (final g in wished) {
        await (update(saveGoals)..where((o) => o.id.equals(g.id))).write(
          SaveGoalsCompanion(spendId: Value(spend), paidCents: cents(g.paidCents), updatedAt: at),
        );
      }
      for (final o in went) {
        await (update(outings)..where((r) => r.id.equals(o.id))).write(
          OutingsCompanion(spendId: Value(spend), paidCents: cents(o.paidCents), updatedAt: at),
        );
      }
    }

    await link(now, back: false);
    return () => link(was, back: true);
  }
}
