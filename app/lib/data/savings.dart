import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';

import '../src/rust/api/money.dart';
import '../src/rust/api/savings.dart';
import 'db.dart';
import 'money.dart';
import 'same_payment.dart' show SamePaymentDb, SameSpend;
import 'savings_tables.dart';

// immer alle Schritte, auch die gelöschter Wünsche; paid sind die Zahlungen zu gekauften
typedef Jars = ({List<SaveStep> steps, List<MoneySpend> paid, List<String> bought});

// when fehlt nur, wenn die Regel gescheitert ist
typedef Wished = ({SaveGoalRow goal, int pot, SaveWhen? when});

// liegt in einem Topf, dessen Wunsch erfüllt oder gelöscht ist
typedef Leftover = ({String goalId, String title, int cents});

typedef SavingsPage = ({
  MoneyPage money,
  Jars jars,
  // leer, solange „Geld“ aus ist
  List<Balance> stands,
  List<Wished> open,
  List<SaveGoalRow> done,
  List<Leftover> left,
  // aus den Kontoständen, null bei zu wenigen
  int? measured,
  // Cent am Tag, die eigene Zahl geht vor
  int? daily,
});

// done heißt: steckt schon in diesem Kontostand
typedef StandAnswer = ({String stand, bool done});

typedef GoalStep = ({SaveStepRow step, String? other});

extension SavingsDb on AppDb {
  Stream<void> get savingsChanges => tableUpdates(
    TableUpdateQuery.onAllTables([
      settings, saveGoals, saveSteps, moneyItems, balances, expenses, receipts, gifts, //
    ]),
  );

  Future<Jars> jars() async {
    final goals = await select(saveGoals).get();
    final spendIds = {for (final g in goals) g.id: ?g.spendId};
    final own = {for (final g in goals) g.id: g.paidCents ?? g.cents};
    final prices = <String, int>{};
    for (final g in goals) {
      if (g.spendId case final id?) prices[id] = (prices[id] ?? 0) + own[g.id]!;
    }
    final paid = {
      for (final s in await _payments({...spendIds.values})) s.id: spendOf(s),
    };
    // ein Topf zahlt höchstens seinen Wunsch, nicht den Kaffee auf demselben Bon
    MoneySpend? payment(String goal) => switch (paid[spendIds[goal]]) {
      final s? => MoneySpend(id: s.id, at: s.at, cents: min(s.cents, own[goal]!)),
      null => null,
    };
    final rows =
        await (select(saveSteps)
              ..where((s) => s.deletedAt.isNull())
              ..orderBy([(s) => OrderingTerm.asc(s.id)]))
            .get();
    return (
      steps: [
        for (final s in rows)
          if (_whole(s))
            SaveStep(
              id: s.id,
              wish: s.goalId,
              at: localTime(s.day, s.at),
              cents: s.cents,
              way: SaveWay.values.byName(s.way.name),
              payment: s.way == PotWay.purchase ? payment(s.goalId) : null,
              to: s.toGoalId,
            ),
      ],
      // der Kaffee auf demselben Bon bleibt Alltag
      paid: [for (final s in paid.values) MoneySpend(id: s.id, at: s.at, cents: min(s.cents, prices[s.id]!))],
      bought: [...spendIds.values],
    );
  }

  // auch ältere, als „Geld“ sie noch zeigt
  Future<List<Spent>> _payments(Set<String> ids) async {
    final days = [
      for (final e in await (select(expenses)..where((e) => e.id.isIn(ids))).get()) e.day,
      for (final r in await (select(receipts)..where((r) => r.id.isIn(ids))).get()) r.day,
    ]..sort();
    if (days.isEmpty) return const [];
    return [
      for (final s in await spentFrom(days.first))
        if (ids.contains(s.id)) s,
    ];
  }

  // was heißt hier wie der Wunsch
  Future<List<Spent>> accountMoves(List<SaveStep> steps) async {
    final own = {
      for (final s in steps)
        if (s.way == SaveWay.account) s.id: s,
    };
    if (own.isEmpty) return const [];
    final titles = {for (final g in await select(saveGoals).get()) g.id: g.title};
    return [
      for (final move in triedRule(() => saveMoves(steps: steps)) ?? const <MoneySpend>[])
        if (own[move.id] case final step? when move.cents != 0)
          (
            id: move.id,
            at: step.at,
            day: step.at.substring(0, 10),
            cents: move.cents,
            what: titles[step.wish] ?? '',
            receipt: false,
          ),
    ];
  }

  Future<List<SaveGoalRow>> liveGoals() async {
    final rows = select(saveGoals)
      ..where((g) => g.deletedAt.isNull())
      ..orderBy([(g) => OrderingTerm.asc(g.position), (g) => OrderingTerm.asc(g.id)]);
    return [
      for (final g in await rows.get())
        if (realDay(g.priceDay) != null && (g.state == GoalState.open || realDay(g.doneDay) != null)) g,
    ];
  }

  Future<SavingsPage> savingsPage(DateTime now) => transaction(() async {
    final money = await moneyPage(now);
    final prefs = money.prefs;
    final jars = await this.jars();
    final stands = prefs.moneyOn
        ? await (select(balances)..where((b) => b.deletedAt.isNull())).get()
        : const <Balance>[];
    final goals = await liveGoals();
    final open = goals.where((g) => g.state == GoalState.open).toList();
    final full = {for (final p in savePots(steps: jars.steps)) p.wish: p.cents};
    final measured = triedRule(
      () => saveDaily(
        stands: [for (final b in stands) standOf(b)],
        items: [for (final m in money.items) factOf(m)],
        spends: jars.paid,
        bought: jars.bought,
        steps: jars.steps,
        today: money.day,
      ),
    );
    final daily = prefs.savingsMonthCents == null ? measured : savePerDay(monthCents: prefs.savingsMonthCents!);
    final wishes = [for (final g in open) SaveWish(id: g.id, cents: g.cents, pot: full[g.id] ?? 0)];
    final whens = triedRule(
      () => saveWhen(
        input: _input(money, jars, daily: daily ?? 0),
        wishes: wishes,
      ),
    );
    final titles = {for (final g in await select(saveGoals).get()) g.id: g.title};
    return (
      money: money,
      jars: jars,
      stands: stands,
      open: [for (final (i, goal) in open.indexed) (goal: goal, pot: wishes[i].pot, when: whens?[i])],
      done: goals.where((g) => g.state != GoalState.open).toList()
        ..sort((a, b) => (b.doneDay ?? '').compareTo(a.doneDay ?? '')),
      left: [
        for (final MapEntry(key: id, value: cents) in full.entries)
          if (!open.any((g) => g.id == id)) (goalId: id, title: titles[id] ?? '', cents: cents),
      ],
      measured: measured,
      daily: daily,
    );
  });

  Future<List<GoalStep>> goalSteps(String goalId) async {
    final titles = {for (final g in await select(saveGoals).get()) g.id: g.title};
    final rows =
        await (select(saveSteps)
              ..where((s) => s.deletedAt.isNull() & (s.goalId.equals(goalId) | s.toGoalId.equals(goalId)))
              ..orderBy([(s) => OrderingTerm.desc(s.day), (s) => OrderingTerm.desc(s.id)]))
            .get();
    return [
      for (final s in rows)
        if (_whole(s))
          (step: s, other: s.way == PotWay.transfer ? titles[s.goalId == goalId ? s.toGoalId : s.goalId] ?? '' : null),
    ];
  }

  Future<({String id, Undo undo})> addGoal(SaveGoalsCompanion goal) => transaction(() async {
    final id = newId();
    final last = (await liveGoals()).map((g) => g.position).fold(-1, max);
    await into(saveGoals)
        .insert(goal.copyWith(id: Value(id), position: Value(last + 1), updatedAt: Value(DateTime.now())));
    return (id: id, undo: () => _putGoal(id, SaveGoalsCompanion(deletedAt: Value(DateTime.now()))));
  });

  Future<void> _putGoal(String id, SaveGoalsCompanion change) =>
      (update(saveGoals)..where((g) => g.id.equals(id))).write(change.copyWith(updatedAt: Value(DateTime.now())));

  Future<Undo> changeGoal(String id, SaveGoalsCompanion change) => transaction(() async {
    final was = await (select(saveGoals)..where((g) => g.id.equals(id))).getSingle();
    if (was.copyWithCompanion(change) == was) return () async {};
    await _putGoal(id, change);
    return () => _putGoal(id, was.toCompanion(false));
  });

  Future<Undo> deleteGoal(String id) => changeGoal(id, SaveGoalsCompanion(deletedAt: Value(DateTime.now())));

  Future<void> shiftGoal(String id, int by) => transaction(() async {
    final open = (await liveGoals()).where((g) => g.state == GoalState.open).toList();
    final at = open.indexWhere((g) => g.id == id);
    if (at < 0 || at + by < 0 || at + by >= open.length) return;
    open.insert(at + by, open.removeAt(at));
    for (final (i, g) in open.indexed) {
      if (g.position != i) await _putGoal(g.id, SaveGoalsCompanion(position: Value(i)));
    }
  });

  Future<Undo> addStep(String goalId, DateTime at, int cents, PotWay way, {String? to, StandAnswer? answer}) =>
      transaction(() async {
        final id = newId();
        await into(saveSteps).insert(
          SaveStepsCompanion.insert(
            id: id,
            goalId: goalId,
            at: at,
            day: calendarDay(at),
            cents: cents,
            way: way,
            toGoalId: Value(to),
            updatedAt: DateTime.now(),
          ),
        );
        if (answer != null) await tellStand(answer, id);
        return () => deleteStep(id);
      });

  Future<void> deleteStep(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(saveSteps)..where((s) => s.id.equals(id))).write(
      SaveStepsCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  Future<void> tellStand(StandAnswer answer, String spend) async {
    final row = select(balances)..where((b) => b.id.equals(answer.stand));
    final open = jsonDecode((await row.getSingle()).openDues) as List;
    await (update(balances)..where((b) => b.id.equals(answer.stand))).write(
      BalancesCompanion(
        openDues: Value(
          jsonEncode([
            ...open,
            {'spend': spend, if (answer.done) 'done': true},
          ]),
        ),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  // same ist die Zahlung, die schon in „Geld“ steht; bei einem festen Posten kommt keine dazu
  Future<Undo> buyGoal(
    SaveGoalRow goal,
    DateTime at,
    int cents, {
    int fromPot = 0,
    SameSpend? same,
    StandAnswer? answer,
  }) => transaction(() async {
    if (same == null) await dropAnswers(goal.id);
    // eine selbst angelegte Ausgabe trägt die ID ihres Wunsches
    final made = same == null ? await addExpense(at, cents, what: goal.title, as: goal.id) : null;
    if (made != null && answer != null) await tellStand(answer, made);
    final paid = made ?? same?.spend;
    final unstep = paid == null || fromPot == 0 ? null : await addStep(goal.id, at, -fromPot, PotWay.purchase);
    final unbuy = await changeGoal(
      goal.id,
      SaveGoalsCompanion(
        state: const Value(GoalState.bought),
        doneDay: Value(calendarDay(at)),
        paidCents: Value(cents),
        spendId: Value(paid),
      ),
    );
    return () => transaction(() async {
      await unbuy();
      await unstep?.call();
      if (made != null) await deleteExpense(made);
    });
  });

  // beim zweiten Kauf gilt nicht mehr, was zum ersten gesagt war
  Future<void> dropAnswers(String spend) async {
    for (final b in await (select(balances)..where((b) => b.openDues.contains(spend))).get()) {
      final rows = (jsonDecode(b.openDues) as List).where((r) => (r as Map)['spend'] != spend).toList();
      await (update(balances)..where((o) => o.id.equals(b.id))).write(
        BalancesCompanion(openDues: Value(jsonEncode(rows)), updatedAt: Value(DateTime.now())),
      );
    }
  }

  // stays: ein Bon oder eine Ausgabe von Hand bleibt in „Geld“
  Future<({bool stays, Undo undo})> reopenGoal(SaveGoalRow goal) => transaction(() async {
    final spend = goal.spendId;
    final stays = spend != null && spend != goal.id && (await _payments({spend})).isNotEmpty;
    final shares = await (select(
      saveSteps,
    )..where((s) => s.deletedAt.isNull() & s.goalId.equals(goal.id) & s.way.equalsValue(PotWay.purchase))).get();
    final unpay = spend == goal.id ? await dropExpense(goal.id) : null;
    for (final s in shares) {
      await deleteStep(s.id);
    }
    final undo = await changeGoal(
      goal.id,
      const SaveGoalsCompanion(
        state: Value(GoalState.open),
        doneDay: Value(null),
        paidCents: Value(null),
        spendId: Value(null),
      ),
    );
    return (
      stays: stays,
      undo: () => transaction(() async {
        await undo();
        for (final s in shares) {
          await deleteStep(s.id, deleted: false);
        }
        await unpay?.call();
      }),
    );
  });

  // vor dem Löschen der Zahlung: steckt sie im Stand, ist das Geld weg und füllt den Topf nicht wieder
  Future<Undo> letPaymentGo(String spendId) async {
    final goals = [for (final g in await (select(saveGoals)..where((g) => g.spendId.equals(spendId))).get()) g.id];
    // die Reihenfolge der Schritte in jars, saveMoves behält sie bei
    final shares =
        await (select(saveSteps)
              ..where((s) => s.deletedAt.isNull() & s.goalId.isIn(goals) & s.way.equalsValue(PotWay.purchase))
              ..orderBy([(s) => OrderingTerm.asc(s.id)]))
            .get();
    shares.removeWhere((s) => realDay(s.day) == null);
    final stand = await lastBalance();
    if (shares.isEmpty || stand == null) return () async {};
    final moves = saveMoves(steps: (await jars()).steps).where((m) => m.id == spendId).toList();
    if (moves.isEmpty) return () async {};
    final seen = moneyOutlook(
      input: MoneyInput(today: stand.day, startDay: 1, stand: standOf(stand), items: const [], spends: [moves.first]),
    );
    if (seen.counted.isNotEmpty) return () async {};
    Future<void> put(String id, PotWay way, int cents) => (update(saveSteps)..where((s) => s.id.equals(id))).write(
      SaveStepsCompanion(way: Value(way), cents: Value(cents), updatedAt: Value(DateTime.now())),
    );
    // auf einem Bon können mehrere Wünsche stehen
    for (final (i, share) in shares.indexed) {
      await put(share.id, PotWay.other, moves[i].cents);
    }
    return () async {
      for (final share in shares) {
        await put(share.id, share.way, share.cents);
      }
    };
  }

  // eigene Wünsche aus „Geschenke“, auf die noch nicht gespart wird
  Future<List<Gift>> giftWishes() async {
    final had = {for (final g in await liveGoals()) ?g.giftId};
    return [
      for (final g in await (select(gifts)..where((g) => g.personId.isNull() & g.deletedAt.isNull())).get())
        if (!had.contains(g.id)) g,
    ];
  }
}

// ohne lesbaren Tag oder ohne Ziel lässt sich mit dem Schritt nichts rechnen
bool _whole(SaveStepRow s) => realDay(s.day) != null && (s.way != PotWay.transfer || s.toGoalId != null);

SaveInput _input(MoneyPage money, Jars jars, {required int daily}) => SaveInput(
  money: MoneyInput(
    today: money.day,
    startDay: money.prefs.moneyStartDay,
    stand: money.stand == null || !money.prefs.moneyOn ? null : standOf(money.stand!),
    items: [for (final m in money.items) factOf(m)],
    spends: [for (final s in money.spent) spendOf(s)],
  ),
  bought: jars.bought,
  steps: jars.steps,
  daily: daily,
  keep: money.prefs.savingsKeepCents,
);

// null auch ohne Kontostand oder Eingang
SaveBuy? buyToday(SavingsPage page, String wish) => triedRule(
  () => saveBuyToday(
    input: _input(page.money, page.jars, daily: page.daily ?? 0),
    wishes: [for (final w in page.open) SaveWish(id: w.goal.id, cents: w.goal.cents, pot: w.pot)],
    wish: wish,
  ),
);

// der Stand, bei dem offen ist, ob etwas von diesem Tag schon darin steckt
Balance? standToAsk(List<Balance> stands, String day) =>
    switch (triedRule(() => saveStandToAsk(stands: [for (final b in stands) standOf(b)], day: day))) {
      null => null,
      final at => stands[at],
    };

// wer gestern gekauft und erst heute umgelegt hat, zahlt vom Konto
int potOn(SavingsPage page, String wish, String day) => min(
  savePot(
    steps: [
      for (final s in page.jars.steps)
        if (s.at.substring(0, 10).compareTo(day) <= 0) s,
    ],
    wish: wish,
  ),
  savePot(steps: page.jars.steps, wish: wish),
);
