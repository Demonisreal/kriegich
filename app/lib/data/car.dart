import 'dart:convert';

import 'package:drift/drift.dart';

import '../features/today/today.dart' show daysBefore;
import '../src/rust/api/car.dart';
import '../src/rust/api/money.dart';
import '../src/rust/api/tasks.dart' show RepeatKind;
import 'car_tables.dart';
import 'db.dart';
import 'money.dart';
import 'same_payment.dart';

const inspectionTask = 'TÜV-Termin machen';
const _inspectionSteps = ['Werkstatt aussuchen', 'Anrufen oder online buchen', 'Termin eintragen'];
const _laterDays = 7;

// so heißt der TÜV in Cars.quiet
const _plaqueRest = 'inspection';

// „Heute“ fragt nur nach dem TÜV; day ist der letzte Tag der Plakette
typedef CarAsk = ({CarRow car, String day, bool over});

typedef GoneCar = ({CarRow car, List<CarLogRow> log});

// usage und month fehlen nur, wenn die Regel gescheitert ist
typedef CarPage = ({
  // Kalendertag wie in „Geld“
  String day,
  Setting prefs,
  CarRow? car,
  List<CarLogRow> log,
  CarUsage? usage,
  CarMonth? month,
  CarInspection? inspection,
  CarService? service,
  // welche Reifen jetzt drauf gehören
  CarTires? tires,
  // was in „Geld“ zu diesem Auto gehört
  List<MoneyItem> items,
  List<(MoneyItem, CancelInfo?)> contracts,
  Balance? stand,
  List<GoneCar> gone,
});

List<CarFill> fillsOf(Iterable<CarLogRow> log) => [
  for (final l in log)
    if (l.kind == CarEntry.fuel)
      CarFill(id: l.id, day: l.day, km: l.km, ml: l.ml, full: l.full, gapBefore: l.gap, cents: l.cents),
];

List<CarKm> kmsOf(Iterable<CarLogRow> log) => [
  for (final l in log)
    if (l.km case final km?) CarKm(day: l.day, km: km),
];

CarWork workOf(CarEntry kind) => CarWork.values.byName(kind.name);

// die Felder aus change, wie sie vorher waren
Insertable<T> _before<T>(UpdateCompanion<T> change, Insertable<T> was) {
  final old = was.toColumns(false);
  return RawValuesInsertable({
    for (final field in change.toColumns(false).keys) field: old[field]!,
    'updated_at': Variable(DateTime.now()),
  });
}

Map<String, String> _quietOf(CarRow car) => (jsonDecode(car.quiet) as Map).cast();

Undo _all(List<Undo> steps, AppDb db) =>
    () => db.transaction(() async {
      for (final undo in steps.reversed) {
        await undo();
      }
    });

extension CarDb on AppDb {
  Stream<void> get carChanges =>
      tableUpdates(TableUpdateQuery.onAllTables([settings, cars, carLog, moneyItems, balances, expenses, receipts]));

  Future<CarRow?> currentCar() =>
      (select(cars)
            ..where((c) => c.deletedAt.isNull() & c.goneDay.isNull())
            ..orderBy([(c) => OrderingTerm.desc(c.id)])
            ..limit(1))
          .getSingleOrNull();

  // ohne Angaben ist die Zeile noch kein eingetragenes Auto
  Future<CarRow> carNow() async =>
      await currentCar() ??
      await into(cars).insertReturning(CarsCompanion.insert(id: newId(), updatedAt: DateTime.now()));

  Future<List<CarLogRow>> carLogOf(String carId) async {
    final rows = select(carLog)
      ..where((l) => l.carId.equals(carId) & l.deletedAt.isNull())
      ..orderBy([(l) => OrderingTerm.desc(l.day), (l) => OrderingTerm.desc(l.id)]);
    return [
      for (final l in await rows.get())
        if (realDay(l.day) != null) l,
    ];
  }

  Future<CarPage> carPage(DateTime now) => transaction(() async {
    final day = calendarDay(now);
    final car = await currentCar();
    final log = car == null ? const <CarLogRow>[] : await carLogOf(car.id);
    final items = [
      for (final m in await liveMoneyItems())
        if (car != null && m.carId == car.id) m,
    ];
    final (fills, kms) = (fillsOf(log), kmsOf(log));
    // was als fester Posten schon zählt
    final fixed = {
      for (final m in items)
        if (m.endDay == null || m.endDay!.compareTo(day) >= 0) m.id,
    };
    final paid = [
      for (final l in log)
        if (!fixed.contains(l.spendId)) l,
    ];
    final away = select(cars)
      ..where((c) => c.deletedAt.isNull() & c.goneDay.isNotNull())
      ..orderBy([(c) => OrderingTerm.desc(c.goneDay)]);
    return (
      day: day,
      prefs: await prefs(),
      car: car,
      log: log,
      usage: triedRule(() => carUsage(fills: fills, today: day)),
      month: triedRule(
        () => carMonth(
          items: [for (final m in items) factOf(m)],
          fills: fillsOf(paid),
          jobs: [
            for (final l in paid)
              if (l.cents case final cents? when l.kind != CarEntry.fuel)
                CarJob(work: workOf(l.kind), day: l.day, cents: cents, lastsMonths: l.lastsMonths),
          ],
          readings: kms,
          today: day,
        ),
      ),
      inspection: _inspectionOf(car, day),
      service: _serviceOf(car, kms, day),
      tires: car?.seasonTires == true ? triedRule(() => carTires(winterOn: car!.winterOn, today: day)) : null,
      items: items,
      contracts: [
        for (final m in items)
          if (m.termEnd != null) (m, triedRule(() => moneyCancel(contract: contractOf(m), today: day))),
      ],
      stand: await lastBalance(),
      gone: [for (final c in await away.get()) (car: c, log: await carLogOf(c.id))],
    );
  });

  // zurück kommt, was die geänderten Felder vorher sagten
  Future<Undo> changeCar(CarsCompanion change) => transaction(() async {
    final was = await carNow();
    if (was.copyWithCompanion(change) == was) return () async {};
    Future<void> write(Insertable<CarRow> car) => (update(cars)..where((c) => c.id.equals(was.id))).write(car);
    await write(change.copyWith(updatedAt: Value(DateTime.now())));
    return () => write(_before(change, was));
  });

  Future<void> _writeLog(String id, CarLogCompanion change) =>
      (update(carLog)..where((l) => l.id.equals(id))).write(change.copyWith(updatedAt: Value(DateTime.now())));

  // same: dieselbe Zahlung steht schon in „Geld“; wrongKm: Einträge, deren Kilometerstand nicht stimmt
  Future<Undo> putCarEntry(
    CarLogCompanion entry, {
    CarLogRow? before,
    required DateTime at,
    required String spendName,
    SameSpend? same,
    Set<String> wrongKm = const {},
    CarsCompanion? car,
  }) => transaction(() async {
    final id = before?.id ?? newId();
    final back = <Undo>[];
    final spend = await _payFor(id, entry.cents.value, back, before: before, at: at, name: spendName, same: same);
    if (before == null) {
      await into(carLog).insert(
        entry.copyWith(
          id: Value(id),
          carId: Value((await carNow()).id),
          day: Value(calendarDay(at)),
          spendId: Value(spend),
          updatedAt: Value(DateTime.now()),
        ),
      );
      back.add(() => _writeLog(id, CarLogCompanion(deletedAt: Value(DateTime.now()))));
    } else {
      final row = entry.copyWith(day: Value(calendarDay(at)), spendId: Value(spend));
      if (before.copyWithCompanion(row) != before) {
        await _writeLog(id, row);
        back.add(() => (update(carLog)..where((l) => l.id.equals(id))).write(_before(row, before)));
      }
    }
    final wrong = select(carLog)..where((l) => l.id.isIn(wrongKm) & l.km.isNotNull());
    for (final l in await wrong.get()) {
      await _writeLog(l.id, const CarLogCompanion(km: Value(null)));
      back.add(() => _writeLog(l.id, CarLogCompanion(km: Value(l.km))));
    }
    if (car != null) back.add(await changeCar(car));
    return _all(back, this);
  });

  // die selbst angelegte Ausgabe trägt die ID ihres Eintrags, so geht beim Löschen keine andere mit
  Future<String?> _payFor(
    String id,
    int? cents,
    List<Undo> back, {
    required CarLogRow? before,
    required DateTime at,
    required String name,
    required SameSpend? same,
  }) async {
    final paid = before?.spendId;
    if (cents == null || same != null) {
      final other = cents == null ? null : same!.spend;
      if (paid == id) back.add(await (other == null ? dropExpense(id) : replaceSpend(id, other)));
      return other ?? (cents == null ? null : same!.item);
    }
    if (paid != null) {
      back.add(await changeExpense(paid, at: at, cents: cents, what: paid == id ? name : null));
      return paid;
    }
    // Betrag da, Zahlung nicht: in „Geld“ gelöscht oder ein fester Posten
    if (before?.cents != null) return null;
    await addExpense(at, cents, what: name, as: id);
    back.add(() => deleteExpense(id));
    return id;
  }

  Future<Undo> deleteCarEntry(CarLogRow entry) => transaction(() async {
    await _writeLog(entry.id, CarLogCompanion(deletedAt: Value(DateTime.now())));
    return _all([
      () => _writeLog(entry.id, const CarLogCompanion(deletedAt: Value(null))),
      if (entry.spendId == entry.id) await dropExpense(entry.id),
    ], this);
  });

  Future<Undo> linkItem(MoneyItem item, String? carId) async {
    await saveMoneyItem(MoneyItemsCompanion(id: Value(item.id), carId: Value(carId)));
    return () => saveMoneyItem(MoneyItemsCompanion(id: Value(item.id), carId: Value(item.carId)));
  }

  Future<CarAsk?> nextCarAsk(DateTime now) async {
    if (!(await prefs()).carOn) return null;
    final car = await currentCar();
    final day = calendarDay(now);
    final plaque = _inspectionOf(car, day);
    if (car == null || plaque == null || !plaque.hint) return null;
    if (day.compareTo(_quietOf(car)[_plaqueRest] ?? '') < 0 || await _booking(car)) return null;
    return (car: car, day: plaque.last, over: plaque.over);
  }

  // ist die Aufgabe schon da und noch offen, fragt niemand noch einmal
  Future<bool> _booking(CarRow car) async {
    final ids = (jsonDecode(car.tasks) as List).cast<String>();
    if (ids.isEmpty) return false;
    final open = select(tasks)..where((t) => t.id.isIn(ids) & t.deletedAt.isNull());
    final left = {for (final t in await open.get()) t.id};
    final done = select(completions)..where((c) => c.taskId.isIn(left) & c.deletedAt.isNull());
    return left.difference({for (final c in await done.get()) c.taskId}).isNotEmpty;
  }

  // bis zu diesem Tag ist Ruhe, an ihm fragt die App wieder
  Future<Undo> quietCar(CarAsk ask, DateTime now) => _quiet(ask.car, daysBefore(calendarDay(now), -_laterDays));

  Future<Undo> _quiet(CarRow car, String until) =>
      changeCar(CarsCompanion(quiet: Value(jsonEncode({..._quietOf(car), _plaqueRest: until}))));

  // danach meldet sich die Plakette erst wieder, wenn sie abgelaufen ist
  Future<Undo> planInspection(CarAsk ask) => transaction(() async {
    final task = await saveTask(
      TasksCompanion(
        title: const Value(inspectionTask),
        area: const Value(Area.sonstiges),
        repeatKind: const Value(RepeatKind.once),
        startDay: Value(await today()),
        reminderLevel: const Value(Reminder.gentle),
      ),
      [for (final step in _inspectionSteps) StepDraft(step)],
    );
    final known = (jsonDecode(ask.car.tasks) as List).cast<String>();
    final noted = await changeCar(CarsCompanion(tasks: Value(jsonEncode([...known, task]))));
    final still = ask.over ? null : await _quiet(await carNow(), daysBefore(ask.day, -1));
    return _all([() => deleteTask(task), noted, ?still], this);
  });

  // an welchen Tagen die Plakette sich noch melden darf
  Future<({String last, String quiet})?> plaqueToPing(DateTime now) async {
    final car = await currentCar();
    final plaque = _inspectionOf(car, calendarDay(now));
    if (plaque == null || plaque.over || await _booking(car!)) return null;
    return (last: plaque.last, quiet: _quietOf(car)[_plaqueRest] ?? '');
  }
}

CarInspection? _inspectionOf(CarRow? car, String day) => switch (car?.inspection) {
  null => null,
  final plaque => triedRule(() => carInspection(plaque: plaque, today: day)),
};

CarService? _serviceOf(CarRow? car, List<CarKm> kms, String day) => switch (car) {
  null || CarRow(serviceDay: null, serviceKm: null) => null,
  final car => triedRule(() => carService(day: car.serviceDay, km: car.serviceKm, readings: kms, today: day)),
};
