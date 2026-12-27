import 'dart:convert';

import 'package:drift/drift.dart';

import '../features/tasks/labels.dart' show clock, daysFrom;
import '../features/today/today.dart' show daysBefore;
import '../src/rust/api/money.dart';
import '../src/rust/api/savings.dart' show saveMoves;
import '../src/rust/api/tasks.dart' show RepeatKind;
import 'cause.dart';
import 'db.dart';
import 'receipts.dart';
import 'savings.dart';

String calendarDay(DateTime at) => at.toIso8601String().substring(0, 10);

const cancelSteps = ['Kündigung schreiben', 'Abschicken', 'Bestätigung aufheben'];
// die neue zuerst, sonst steht das Auto ohne Schutz da
const carCancelSteps = ['Angebote ansehen', 'Neue Versicherung abschließen', 'Alte kündigen', 'Bestätigung aufheben'];
// so lange stehen Ausgaben da, wenn es keinen Stand gibt
const _spentDays = 31;

typedef Undo = Future<void> Function();

typedef Moved = ({String today, String next});

typedef _Dues = ({List<String> open, List<String> early});

// von Hand eingetragen oder die Summe eines Bons; at ist Ortszeit ohne Zone
typedef Spent = ({String id, String at, String day, int cents, String what, bool receipt});

// outlook fehlt nur, wenn die Regel gescheitert ist; ohne Stand oder mit einem zu alten fehlen darin die Euro
typedef MoneyPage = ({
  String day,
  Setting prefs,
  Balance? stand,
  List<MoneyItem> items,
  MoneyOutlook? outlook,
  List<Spent> spent,
  // vom Konto in die Töpfe seit dem Stand, Zurückgeholtes ist negativ
  List<Spent> saved,
  List<(MoneyItem, CancelInfo?)> contracts,
});

typedef Deadline = ({MoneyItem item, CancelInfo cancel});

extension MoneyDb on AppDb {
  Stream<void> get moneyChanges => tableUpdates(
    TableUpdateQuery.onAllTables([settings, moneyItems, balances, expenses, receipts, saveGoals, saveSteps]),
  );

  Future<List<MoneyItem>> liveMoneyItems() =>
      (select(moneyItems)
            ..where((m) => m.deletedAt.isNull())
            ..orderBy([(m) => OrderingTerm.asc(m.id)]))
          .get();

  Future<MoneyItem> moneyItem(String id) => (select(moneyItems)..where((m) => m.id.equals(id))).getSingle();

  Future<String> saveMoneyItem(MoneyItemsCompanion item) async {
    final id = item.id.present ? item.id.value : newId();
    final row = item.copyWith(id: Value(id), updatedAt: Value(DateTime.now()));
    if (item.id.present) {
      await _writeItem(id, row);
    } else {
      await into(moneyItems).insert(row);
    }
    return id;
  }

  // open: am Tag dieses Stands fällig, aber darin noch nicht enthalten; null rührt den Stand nicht an
  Future<Undo> putMoneyItem(MoneyItemsCompanion item, {MoneyItem? before, Balance? stand, bool? open, Moved? moved}) =>
      transaction(() async {
        final id = await saveMoneyItem(item);
        final was = stand == null || (open == null && moved == null)
            ? null
            : await _setDues(stand.id, id, (dues) {
                final left = before == null || moved == null
                    ? dues
                    : _movedDues(dues, before, item.flow.value, stand.day, moved);
                if (open == null) return left;
                return (
                  open: [
                    for (final day in left.open)
                      if (day != stand.day) day,
                    if (open) stand.day,
                  ],
                  early: left.early,
                );
              });
        return () => transaction(() async {
          await (before == null ? deleteMoneyItem(id) : restoreMoneyItem(before));
          if (was != null) await _setDues(stand!.id, id, (_) => was);
        });
      });

  // zurück kommt, was vorher galt
  Future<_Dues> _setDues(String stand, String item, _Dues Function(_Dues was) change) async {
    final row = await (select(balances)..where((b) => b.id.equals(stand))).getSingle();
    List<Map<String, dynamic>> rows(String json) => (jsonDecode(json) as List).cast();
    List<String> days(String json) => [
      for (final d in rows(json))
        if (d['item'] == item) d['day'] as String,
    ];
    String put(String json, List<String> days) => jsonEncode([
      for (final d in rows(json))
        if (d['item'] != item) d,
      for (final day in days) {'item': item, 'day': day},
    ]);
    final was = (open: days(row.openDues), early: days(row.earlyDues));
    final (:open, :early) = change(was);
    await (update(balances)..where((b) => b.id.equals(stand))).write(
      BalancesCompanion(
        openDues: Value(put(row.openDues, open)),
        earlyDues: Value(put(row.earlyDues, early)),
        updatedAt: Value(DateTime.now()),
      ),
    );
    return was;
  }

  Future<void> _writeItem(String id, MoneyItemsCompanion change) =>
      (update(moneyItems)..where((m) => m.id.equals(id))).write(change.copyWith(updatedAt: Value(DateTime.now())));

  Future<void> deleteMoneyItem(String id, {bool deleted = true}) =>
      _writeItem(id, MoneyItemsCompanion(deletedAt: Value(deleted ? DateTime.now() : null)));

  // eine inzwischen angelegte Kündigung bleibt gemerkt
  Future<void> restoreMoneyItem(MoneyItem before) =>
      _writeItem(before.id, before.toCompanion(false).copyWith(cancelTasks: const Value.absent()));

  // null heißt: doch nicht gekündigt
  Future<Undo> endMoneyItem(MoneyItem item, String? day) async {
    await _writeItem(item.id, MoneyItemsCompanion(endDay: Value(day)));
    return () => _writeItem(item.id, MoneyItemsCompanion(endDay: Value(item.endDay)));
  }

  // zu der Frist, die an `by` endet, kommt danach nichts mehr
  Future<Undo> keepContract(String id, String by) => transaction(() async {
    final before = (await moneyItem(id)).keepUntil;
    await _writeItem(id, MoneyItemsCompanion(keepUntil: Value(by)));
    return () => _writeItem(id, MoneyItemsCompanion(keepUntil: Value(before)));
  });

  Future<Undo> planCancel(MoneyItem item, String by) => transaction(() async {
    final unkeep = await keepContract(item.id, by);
    final task = await saveTask(
      TasksCompanion(
        title: Value(cancelTitle(item)),
        area: const Value(Area.sonstiges),
        repeatKind: const Value(RepeatKind.once),
        startDay: Value(await today()),
        reminderLevel: const Value(Reminder.gentle),
      ),
      [for (final step in item.carId == null ? cancelSteps : carCancelSteps) StepDraft(step)],
    );
    final known = (jsonDecode((await moneyItem(item.id)).cancelTasks) as List).cast<String>();
    await _writeItem(item.id, MoneyItemsCompanion(cancelTasks: Value(jsonEncode([...known, task]))));
    return () => transaction(() async {
      await deleteTask(task);
      await unkeep();
    });
  });

  // auch aus gelöschten Verträgen, die Aufgabe bleibt ja stehen
  Future<Set<String>> cancelTasks() async => {
    for (final m in await select(moneyItems).get()) ...(jsonDecode(m.cancelTasks) as List).cast<String>(),
  };

  // nach der ID, als Text sortierten sich Zeiten mit verschiedenem Abstand zu UTC falsch
  Future<Balance?> lastBalance() =>
      (select(balances)
            ..where((b) => b.deletedAt.isNull())
            ..orderBy([(b) => OrderingTerm.desc(b.id)])
            ..limit(1))
          .getSingleOrNull();

  Future<String> addBalance(
    DateTime at,
    int cents, {
    List<MoneyDue> open = const [],
    List<MoneyDue> early = const [],
    List<String> openSpends = const [],
    List<String> doneSpends = const [],
  }) async {
    final id = newId();
    await into(balances).insert(
      BalancesCompanion.insert(
        id: id,
        at: at,
        day: calendarDay(at),
        cents: cents,
        openDues: Value(
          jsonEncode([
            ..._dueRows(open),
            for (final id in openSpends) {'spend': id},
            for (final id in doneSpends) {'spend': id, 'done': true},
          ]),
        ),
        earlyDues: Value(jsonEncode(_dueRows(early))),
        updatedAt: DateTime.now(),
      ),
    );
    return id;
  }

  Future<void> deleteBalance(String id) {
    final now = DateTime.now();
    return (update(
      balances,
    )..where((b) => b.id.equals(id))).write(BalancesCompanion(deletedAt: Value(now), updatedAt: Value(now)));
  }

  Future<List<Expense>> expensesFrom(String day) =>
      (select(expenses)
            ..where((e) => e.deletedAt.isNull() & e.day.isBiggerOrEqualValue(day))
            ..orderBy([(e) => OrderingTerm.desc(e.day), (e) => OrderingTerm.desc(e.id)]))
          .get();

  Future<String> addExpense(DateTime at, int cents, {String what = '', String? as}) async {
    final id = as ?? newId();
    await into(expenses).insertOnConflictUpdate(
      ExpensesCompanion.insert(
        id: id,
        at: at,
        day: calendarDay(at),
        cents: cents,
        what: Value(what),
        updatedAt: DateTime.now(),
        deletedAt: const Value(null),
      ),
    );
    return id;
  }

  Future<void> deleteExpense(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(expenses)..where((e) => e.id.equals(id))).write(
      ExpensesCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  // Bons werden nur gelesen, eine zweite Buchung gibt es nicht
  Future<List<Spent>> spentFrom(String day) async => [
    for (final e in await expensesFrom(day))
      if (realDay(e.day) != null)
        (id: e.id, at: localTime(e.day, e.at), day: e.day, cents: e.cents, what: e.what, receipt: false),
    for (final r in await liveReceipts(from: day))
      if (realDay(r.day) != null)
        (
          id: r.id,
          // ohne Uhrzeit ans Ende des Tages, sonst wäre „Übrig“ womöglich zu hoch
          at: '${r.day}T${clock(r.timeMin ?? 23 * 60 + 59)}:00',
          day: r.day,
          cents: r.totalCents,
          what: r.shop,
          receipt: true,
        ),
  ]..sort((a, b) => b.at.compareTo(a.at));

  Future<MoneyPage> moneyPage(DateTime now) => transaction(() async {
    final day = calendarDay(now);
    final prefs = await this.prefs();
    final items = await liveMoneyItems();
    final stand = await lastBalance();
    final spent = await spentFrom(daysBefore(stand?.day ?? day, _spentDays));
    final (:steps, paid: _, bought: _) = await jars();
    final outlook = triedRule(
      () => moneyOutlook(
        input: MoneyInput(
          today: day,
          startDay: prefs.moneyStartDay,
          stand: stand == null ? null : standOf(stand),
          items: [for (final m in items) factOf(m)],
          spends: [
            for (final s in spent) spendOf(s),
            ...saveMoves(steps: steps),
          ],
        ),
      ),
    );
    List<Spent> since(List<Spent> all) => stand == null || outlook == null
        ? all
        : [
            for (final s in all)
              if (outlook.counted.contains(s.id)) s,
          ];
    return (
      day: day,
      prefs: prefs,
      stand: stand,
      items: items,
      outlook: outlook,
      spent: since(spent),
      saved: since(await accountMoves(steps)),
      contracts: [
        for (final m in items)
          if (m.termEnd != null) (m, triedRule(() => moneyCancel(contract: contractOf(m), today: day))),
      ],
    );
  });

  // die früheste Frist, zu der noch keine Antwort da ist
  Future<Deadline?> nextDeadline(DateTime now) async {
    if (!(await prefs()).moneyOn) return null;
    final due = [
      for (final m in await liveMoneyItems())
        if (triedRule(() => moneyCancel(contract: contractOf(m), today: calendarDay(now))) case final cancel?
            when cancel.hint)
          (item: m, cancel: cancel),
    ]..sort((a, b) => a.cancel.by!.compareTo(b.cancel.by!));
    return due.firstOrNull;
  }
}

// der neue Anker kennt die alten Tage nicht mehr; was davon noch zählt, steht danach im Stand
_Dues _movedDues(_Dues was, MoneyItem before, MoneyFlow flow, String stand, Moved moved) {
  final fact = factOf(before);
  String? after(String day) => triedRule(() => moneyNext(item: fact, from: daysBefore(day, -1)));
  // meint next diesen Tag oder schon den danach; im mittleren Drittel zählt, womit weniger übrig bleibt
  bool same(String day) {
    final turn = after(day);
    if (turn == null) return true;
    final (gap, period) = (daysFrom(day, moved.next), daysFrom(day, turn));
    return flow == MoneyFlow.income ? gap * 3 <= period * 2 : gap * 3 < period;
  }

  final passed = <String>[];
  for (var day = after(stand); day != null && day.compareTo(moved.today) <= 0; day = after(day)) {
    if (!was.early.contains(day)) passed.add(day);
  }
  return (
    open: [
      for (final day in {...was.open, ...passed})
        if (!same(day)) day,
    ],
    early: [for (final day in was.early) same(day) ? moved.next : day],
  );
}

MoneySpend spendOf(Spent s) => MoneySpend(id: s.id, at: s.at, cents: s.cents);

String cancelTitle(MoneyItem item) => '${item.title} kündigen';

// ein kaputter Tag lässt nur diese eine Rechnung ausfallen
T? triedRule<T>(T? Function() rule) {
  try {
    return rule();
  } catch (e) {
    logCause('Geld nicht ausgerechnet', e);
    return null;
  }
}

// der Tag bleibt der eingetragene, auch wenn das Handy inzwischen in einer anderen Zone ist
String localTime(String day, DateTime at) => '${day}T${at.toLocal().toIso8601String().substring(11)}';

// null auch bei einem Tag, den es im Kalender nicht gibt
String? realDay(String? day) => switch (DateTime.tryParse(day ?? '')) {
  final at? when calendarDay(at) == day => day,
  _ => null,
};

MoneyFact factOf(MoneyItem m) =>
    MoneyFact(id: m.id, flow: m.flow, cents: m.cents, everyMonths: m.everyMonths, anchor: m.anchorDay, end: m.endDay);

ContractFact contractOf(MoneyItem m) => ContractFact(
  termEnd: m.termEnd,
  noticeCount: m.noticeCount,
  noticeUnit: m.noticeUnit,
  renewMonths: m.renewMonths,
  end: m.endDay,
  keepUntil: m.keepUntil,
);

MoneyStand standOf(Balance b) {
  final open = (jsonDecode(b.openDues) as List).cast<Map<String, dynamic>>();
  return MoneyStand(
    at: localTime(b.day, b.at),
    cents: b.cents,
    open: _dues(open),
    openSpends: [
      for (final row in open)
        if (row case {'spend': final String id} when row['done'] != true) id,
    ],
    doneSpends: [
      for (final row in open)
        if (row case {'spend': final String id, 'done': true}) id,
    ],
    early: earlyOf(b),
  );
}

List<MoneyDue> earlyOf(Balance b) => _dues((jsonDecode(b.earlyDues) as List).cast());

List<MoneyDue> _dues(List<Map<String, dynamic>> rows) => [
  for (final row in rows)
    if (row case {'item': final String item, 'day': final String day}) MoneyDue(item: item, day: day),
];

List<Map<String, Object>> _dueRows(List<MoneyDue> dues) => [
  for (final due in dues) {'item': due.item, 'day': due.day},
];
