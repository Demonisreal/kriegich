import 'dart:convert';

import 'package:drift/drift.dart';

import '../features/tasks/labels.dart' show daysFrom;
import '../features/today/today.dart' show daysBefore, ruleOf;
import '../src/rust/api/energy.dart';
import '../src/rust/api/money.dart';
import '../src/rust/api/tasks.dart' show Away, DueState, RepeatKind, dueInfo;
import 'db.dart';
import 'money.dart';

const readingTask = 'Zähler ablesen';
const _readingDays = 90;

typedef Advance = ({String from, int cents});

typedef MeterView = ({
  MeterRow meter,
  // neueste zuerst
  List<MeterReading> stands,
  List<MeterRate> rates,
  // Tage der Stände, die nicht zu den anderen passen
  Set<String> odd,
  // die drei fehlen nur, wenn die Regel gescheitert ist
  EnergyYear? year,
  EnergyMonth? month,
  EnergyChange? change,
});

typedef DealView = ({
  EnergyDeal deal,
  List<MeterView> meters,
  // der Abschlag aus „Geld“, solange es ihn dort gibt
  MoneyItem? item,
  CancelInfo? cancel,
  // letzter Tag der Abrechnung, fehlt nur ohne Beginn
  String? until,
  EnergyOutcome? outcome,
});

typedef TypedStand = ({String day, int high, int? low});

typedef EnergyPage = ({
  String day,
  Setting prefs,
  List<MeterView> meters,
  List<DealView> deals,
  List<MeterView> gone,
  // was in „Geld“ abgeht und ein Abschlag sein kann
  List<MoneyItem> costs,
  Balance? stand,
  // „Zähler ablesen“ liegt bei den Aufgaben
  bool planned,
});

// was auf der Rechnung steht; day ist der erste Tag danach, start der Stand am ersten Tag
typedef PaperBill = ({
  String day,
  int high,
  int? low,
  bool guessed,
  String? from,
  ({int high, int? low})? start,
  MeterRatesCompanion? rate,
});

MeterFact meterFact(MeterRow meter, Iterable<MeterReading> stands, Iterable<MeterRate> rates) => MeterFact(
  kind: meter.kind,
  purpose: meter.purpose,
  unit: meter.unit,
  // am selben Tag gilt der zuletzt eingetragene
  stands: [
    for (final s in [...stands]..sort((a, b) => a.updatedAt.compareTo(b.updatedAt)))
      MeterStand(day: s.day, high: s.high, low: s.low, mark: s.mark),
  ],
  prices: [
    for (final r in rates)
      MeterPrice(from: r.fromDay, high: r.high, low: r.low, base: r.base, heatValue: r.heatValue, state: r.state),
  ],
);

List<Advance> advancesOf(EnergyDeal deal) => [
  for (final row in (jsonDecode(deal.advances) as List).cast<Map<String, dynamic>>())
    (from: row['from'] as String, cents: row['cents'] as int),
];

String _advanceRows(List<Advance> list) => jsonEncode([
  for (final a in list) {'from': a.from, 'cents': a.cents},
]);

String yearBefore(String day) {
  final d = DateTime.parse(day);
  return calendarDay(DateTime(d.year - 1, d.month, d.day));
}

// was höher steht als jetzt, hat noch der alte Zähler gezeigt; stands neueste zuerst
MeterReading? lastOfOld(Iterable<MeterReading> stands, TypedStand now) {
  final real = [
    for (final s in stands)
      if (s.mark != ReadingMark.guessed && s.day.compareTo(now.day) <= 0) s,
  ];
  for (final s in real) {
    if ((s.low == null) != (now.low == null) || s.high > now.high || (s.low ?? 0) > (now.low ?? 0)) return s;
    if (s.mark == ReadingMark.fresh) break;
  }
  return real.firstOrNull;
}

// Stände vom neuen Zähler, eingetragen, bevor jemand vom Tausch wusste
List<MeterReading> standsOfNew(Iterable<MeterReading> stands, TypedStand now) {
  final old = lastOfOld(stands, now);
  return [
    if (old != null)
      for (final s in stands.takeWhile((s) => s.id != old.id))
        if (s.mark == ReadingMark.read && s.day.compareTo(now.day) <= 0) s,
  ];
}

bool _runs(MoneyItem m, String day) => m.endDay == null || m.endDay!.compareTo(day) >= 0;

// die letzten drei Buchungstage in der Abrechnung und der nächste
List<String> bookedDays(MoneyItem item, EnergyDeal deal, String today) {
  final d = DateTime.parse(item.anchorDay);
  final fact = factOf(item);
  // „Geld“ setzt den Anker oft auf das nächste Mal; vier Jahre lassen auch einen 29. Februar stehen
  final early = MoneyFact(
    id: fact.id,
    flow: fact.flow,
    cents: fact.cents,
    everyMonths: fact.everyMonths,
    anchor: calendarDay(DateTime(d.year - 4, d.month, d.day)),
  );
  final past = <String>[];
  for (var at = daysBefore(deal.startDay!, -1); ; at = daysBefore(past.last, -1)) {
    final next = triedRule(() => moneyNext(item: early, from: at));
    if (next == null) return past.reversed.take(3).toList().reversed.toList();
    if (next.compareTo(today) > 0) return [...past.reversed.take(3).toList().reversed, next];
    past.add(next);
  }
}

extension EnergyDb on AppDb {
  Stream<void> get energyChanges => tableUpdates(
    TableUpdateQuery.onAllTables([
      settings,
      energyDeals,
      meters,
      meterReadings,
      meterRates,
      moneyItems,
      balances,
      tasks,
    ]),
  );

  Future<EnergyPage> energyPage(DateTime now) => transaction(() async {
    final day = calendarDay(now);
    final prefs = await this.prefs();
    final views = [for (final m in await _liveMeters()) await _view(m, day)];
    final live = [
      for (final v in views)
        if (v.meter.goneDay == null) v,
    ];
    final costs = [
      for (final m in await liveMoneyItems())
        if (m.flow == MoneyFlow.cost) m,
    ];
    final deals = select(energyDeals)
      ..where((d) => d.deletedAt.isNull())
      ..orderBy([(d) => OrderingTerm.asc(d.id)]);
    return (
      day: day,
      prefs: prefs,
      meters: live,
      deals: [
        for (final d in await deals.get())
          if ([
                for (final v in live)
                  if (v.meter.dealId == d.id) v,
              ]
              case final mine when mine.isNotEmpty)
            _dealView(d, mine, costs.where((m) => m.id == d.itemId).firstOrNull, day),
      ],
      gone: [
        for (final v in views)
          if (v.meter.goneDay != null) v,
      ],
      costs: [
        for (final m in costs)
          if (_runs(m, day)) m,
      ],
      stand: await lastBalance(),
      planned: await _planned(prefs) != null,
    );
  });

  Future<List<MeterRow>> _liveMeters() =>
      (select(meters)
            ..where((m) => m.deletedAt.isNull())
            ..orderBy([(m) => OrderingTerm.asc(m.id)]))
          .get();

  Future<List<MeterReading>> _standsOf(String meterId) async {
    final rows = await (select(meterReadings)..where((r) => r.meterId.equals(meterId) & r.deletedAt.isNull())).get();
    // am Tag des Wechsels steht der neue Zähler über dem alten
    int rank(MeterReading r) => r.mark == ReadingMark.fresh ? 0 : 1;
    return [
      for (final r in rows)
        if (realDay(r.day) != null) r,
    ]..sort(
      (a, b) => switch (b.day.compareTo(a.day)) {
        0 when rank(a) != rank(b) => rank(a) - rank(b),
        0 => b.updatedAt.compareTo(a.updatedAt),
        final order => order,
      },
    );
  }

  Future<List<MeterRate>> _ratesOf(String meterId) async {
    final rows = select(meterRates)
      ..where((r) => r.meterId.equals(meterId) & r.deletedAt.isNull())
      ..orderBy([(r) => OrderingTerm.desc(r.fromDay), (r) => OrderingTerm.desc(r.id)]);
    return [
      for (final r in await rows.get())
        if (realDay(r.fromDay) != null) r,
    ];
  }

  Future<MeterView> _view(MeterRow meter, String day) async {
    final (stands, rates) = (await _standsOf(meter.id), await _ratesOf(meter.id));
    final fact = meterFact(meter, stands, rates);
    return (
      meter: meter,
      stands: stands,
      rates: rates,
      odd: {...?triedRule(() => meterStretches(stands: fact.stands))?.odd},
      year: triedRule(() => energyYear(meter: fact, today: day)),
      month: triedRule(() => energyMonth(meter: fact, today: day)),
      change: triedRule(() => energyChanged(meter: fact, fine: realDay(meter.fineDay), today: day)),
    );
  }

  Future<Task?> _planned(Setting prefs) async => switch (prefs.energyTask) {
    null => null,
    final id => (select(tasks)..where((t) => t.id.equals(id) & t.deletedAt.isNull())).getSingleOrNull(),
  };

  // Aufgaben aus „Strom und Heizung“, sie stehen nie in „Dein Monat“
  Future<Set<String>> energyTasks() async => {?(await prefs()).energyTask};

  // was vorher in den Feldern stand, kommt mit back zurück
  Future<void> _change<T extends Table, D extends DataClass>(
    TableInfo<T, D> table,
    String id,
    UpdateCompanion<D> change,
    List<Undo> back,
  ) async {
    final key = table.columnsByName['id']! as GeneratedColumn<String>;
    final was = await (select(table)..where((_) => key.equals(id))).getSingle();
    final old = (was as Insertable<D>).toColumns(false);
    final fields = change.toColumns(false);
    Future<void> write(Map<String, Expression> columns) => (update(
      table,
    )..where((_) => key.equals(id))).write(RawValuesInsertable({...columns, 'updated_at': Variable(DateTime.now())}));
    await write(fields);
    back.add(() => write({for (final name in fields.keys) name: old[name]!}));
  }

  Future<void> _drop<T extends Table, D extends DataClass>(TableInfo<T, D> table, String id, List<Undo> back) async {
    final key = table.columnsByName['id']! as GeneratedColumn<String>;
    Future<void> put(DateTime? gone) => (update(table)..where((_) => key.equals(id))).write(
      RawValuesInsertable({'deleted_at': Variable(gone), 'updated_at': Variable(DateTime.now())}),
    );
    await put(DateTime.now());
    back.add(() => put(null));
  }

  Undo _allBack(List<Undo> back) =>
      () => transaction(() async {
        for (final undo in back.reversed) {
          await undo();
        }
      });

  Future<Undo> _steps(Future<void> Function(List<Undo> back) work) => transaction(() async {
    final back = <Undo>[];
    await work(back);
    return _allBack(back);
  });

  // ohne dealId bekommt der Zähler eine eigene Abrechnung
  Future<Undo> addMeter(MetersCompanion meter, {TypedStand? stand}) => _steps((back) async {
    final id = newId();
    final deal = meter.dealId.present ? meter.dealId.value! : await _addDeal(back);
    await into(meters).insert(meter.copyWith(id: Value(id), dealId: Value(deal), updatedAt: Value(DateTime.now())));
    back.add(() => _drop(meters, id, []));
    if (stand != null) await _putStand(id, stand.day, stand.high, stand.low, ReadingMark.read, back);
  });

  Future<String> _addDeal(List<Undo> back) async {
    final id = newId();
    await into(energyDeals).insert(EnergyDealsCompanion.insert(id: id, updatedAt: DateTime.now()));
    back.add(() => _drop(energyDeals, id, []));
    return id;
  }

  // dealId null heißt wie beim Anlegen: eine eigene Abrechnung
  Future<Undo> changeMeter(MeterRow meter, MetersCompanion change) => _steps((back) async {
    final moves = change.dealId.present;
    final alone = moves && change.dealId.value == null;
    await _change(meters, meter.id, alone ? change.copyWith(dealId: Value(await _addDeal(back))) : change, back);
    if (moves) await _dropEmpty(meter.dealId, back);
  });

  // je Tag gibt es einen abgelesenen, einen geschätzten und einen vom neuen Zähler
  Future<void> _putStand(
    String meterId,
    String day,
    int high,
    int? low,
    ReadingMark mark,
    List<Undo> back, {
    MeterReading? before,
  }) async {
    final sameDay = [
      for (final s in await _standsOf(meterId))
        if (s.day == day && s.mark == mark && s.id != before?.id) s,
    ];
    final target = before ?? sameDay.firstOrNull;
    for (final s in sameDay) {
      if (s.id != target?.id) await _drop(meterReadings, s.id, back);
    }
    final row = MeterReadingsCompanion(day: Value(day), high: Value(high), low: Value(low), mark: Value(mark));
    if (target != null) return _change(meterReadings, target.id, row, back);
    final id = newId();
    await into(meterReadings)
        .insert(row.copyWith(id: Value(id), meterId: Value(meterId), updatedAt: Value(DateTime.now())));
    back.add(() => _drop(meterReadings, id, []));
  }

  Future<Undo> putReading(
    MeterRow meter, {
    required String day,
    required int high,
    int? low,
    MeterReading? before,
    required DateTime now,
  }) => _steps((back) async {
    // am Tag des Wechsels gälte ein weiterer Stand sonst noch für den alten Zähler
    final stands = await _standsOf(meter.id);
    final fresh = stands.any((s) => s.day == day && s.mark == ReadingMark.fresh);
    final mark = before?.mark ?? (fresh ? ReadingMark.fresh : ReadingMark.read);
    await _putStand(meter.id, day, high, low, mark, back, before: before);
    if (!stands.any((s) => s.id != before?.id && s.day.compareTo(day) > 0)) await _putTwo(meter, low != null, back);
    if (before == null) await _tickReading(day, now, back);
  });

  // das nächste Blatt zeigt so viele Felder, wie der Zähler zuletzt hatte
  Future<void> _putTwo(MeterRow meter, bool two, List<Undo> back) async {
    if (meter.two != two) await _change(meters, meter.id, MetersCompanion(two: Value(two)), back);
  }

  // ein nachgetragener alter Stand erledigt die Aufgabe nicht
  Future<void> _tickReading(String day, DateTime now, List<Undo> back) async {
    if (day.compareTo(daysBefore(calendarDay(now), 1)) < 0) return;
    final p = await prefs();
    final task = await _planned(p);
    if (task == null) return;
    final on = await today();
    final info = dueInfo(
      rule: ruleOf(task),
      start: task.startDay,
      day: on,
      done: [
        for (final c in await liveCompletions())
          if (c.taskId == task.id) c.localDay,
      ],
      aways: (await aways())[task.id] ?? const <Away>[],
    );
    if (info.due != DueState.open) return;
    await complete(task.id, on, p.timeZone);
    back.add(() => undo(task.id, on));
  }

  Future<Undo> deleteReading(MeterReading stand) => _steps((back) => _drop(meterReadings, stand.id, back));

  // swapped fehlt, wenn niemand den Tag mehr weiß, dann beginnt der neue Zähler mit seinem ersten Stand
  Future<Undo> swapMeter(
    MeterRow meter, {
    required String? swapped,
    ({int high, int? low})? end,
    required ({int high, int? low}) start,
    required TypedStand stand,
    MeterReading? before,
    required DateTime now,
  }) => _steps((back) async {
    final mine = standsOfNew([
      for (final s in await _standsOf(meter.id))
        if (s.id != before?.id) s,
    ], stand);
    final row = before ?? mine.where((s) => s.day == stand.day).firstOrNull;
    final first = mine.where((s) => s.id != row?.id).lastOrNull;
    final day = first?.day ?? stand.day;
    final known = swapped != null && swapped.compareTo(day) < 0;
    if (known) {
      await _putStand(meter.id, swapped, start.high, start.low, ReadingMark.fresh, back);
    } else if (first != null) {
      await _change(meterReadings, first.id, const MeterReadingsCompanion(mark: Value(ReadingMark.fresh)), back);
    }
    final mark = known || first != null ? ReadingMark.read : ReadingMark.fresh;
    await _putStand(meter.id, stand.day, stand.high, stand.low, mark, back, before: row);
    if (end != null) await _putStand(meter.id, known ? swapped : day, end.high, end.low, ReadingMark.read, back);
    await _putTwo(meter, stand.low != null, back);
    if (before == null) await _tickReading(stand.day, now, back);
  });

  Future<Undo> putRate(MeterRow meter, MeterRatesCompanion rate, {MeterRate? before}) =>
      _steps((back) => _putRate(meter.id, rate, back, before: before));

  Future<void> _putRate(String meterId, MeterRatesCompanion rate, List<Undo> back, {MeterRate? before}) async {
    final sameDay = [
      for (final r in await _ratesOf(meterId))
        if (r.fromDay == rate.fromDay.value && r.id != before?.id) r,
    ];
    final target = before ?? sameDay.firstOrNull;
    for (final r in sameDay) {
      if (r.id != target?.id) await _drop(meterRates, r.id, back);
    }
    if (target != null) return _change(meterRates, target.id, rate, back);
    final id = newId();
    await into(meterRates)
        .insert(rate.copyWith(id: Value(id), meterId: Value(meterId), updatedAt: Value(DateTime.now())));
    back.add(() => _drop(meterRates, id, []));
  }

  Future<Undo> deleteRate(MeterRate rate) => _steps((back) => _drop(meterRates, rate.id, back));

  Future<Undo> putBill(MeterRow meter, PaperBill bill) => _steps((back) async {
    final PaperBill(:day, :from, :start, :rate) = bill;
    final known = await _standsOf(meter.id);
    if (from != null && start != null && !known.any((s) => s.day == from && s.high == start.high)) {
      await _putStand(meter.id, from, start.high, start.low, ReadingMark.read, back);
    }
    await _putStand(meter.id, day, bill.high, bill.low, bill.guessed ? ReadingMark.guessed : ReadingMark.read, back);
    if (!bill.guessed) {
      for (final s in known) {
        if (s.day == day && s.mark == ReadingMark.guessed) await _drop(meterReadings, s.id, back);
      }
    }
    // am Tag des Wechsels gehört die Rechnung noch zum alten Zähler
    final newer = known.any((s) => s.day.compareTo(day) > 0 || (s.day == day && s.mark == ReadingMark.fresh));
    if (!newer) await _putTwo(meter, bill.low != null, back);
    if (rate != null) await _putRate(meter.id, rate.copyWith(fromDay: Value(from ?? yearBefore(day))), back);
    final deal = await _dealOf(meter, back);
    // eine nachgetragene alte Rechnung ändert die laufende Abrechnung nicht
    if ((realDay(deal.startDay) ?? '').compareTo(day) < 0) {
      await _change(energyDeals, deal.id, EnergyDealsCompanion(startDay: Value(day), endDay: const Value(null)), back);
    }
  });

  Future<EnergyDeal> _dealOf(MeterRow meter, List<Undo> back) async {
    final known = select(energyDeals)..where((d) => d.id.equals(meter.dealId ?? '') & d.deletedAt.isNull());
    if (await known.getSingleOrNull() case final deal?) return deal;
    final id = await _addDeal(back);
    await _change(meters, meter.id, MetersCompanion(dealId: Value(id)), back);
    return (select(energyDeals)..where((d) => d.id.equals(id))).getSingle();
  }

  Future<Undo> goneMeter(MeterRow meter, DateTime now) =>
      changeMeter(meter, MetersCompanion(goneDay: Value(calendarDay(now))));

  Future<Undo> deleteMeter(MeterRow meter) => _steps((back) async {
    for (final s in await _standsOf(meter.id)) {
      await _drop(meterReadings, s.id, back);
    }
    for (final r in await _ratesOf(meter.id)) {
      await _drop(meterRates, r.id, back);
    }
    await _drop(meters, meter.id, back);
    await _dropEmpty(meter.dealId, back);
  });

  Future<void> _dropEmpty(String? dealId, List<Undo> back) async {
    if (dealId == null || (await _liveMeters()).any((m) => m.dealId == dealId)) return;
    await _drop(energyDeals, dealId, back);
  }

  Future<Undo> changeDeal(EnergyDeal deal, EnergyDealsCompanion change) =>
      _steps((back) => _change(energyDeals, deal.id, change, back));

  // erst wenn der Beginn der Abrechnung dasteht, sonst wüsste niemand, ab wann der Betrag galt
  Future<Undo> linkDeal(EnergyDeal deal, MoneyItem item) => changeDeal(
    deal,
    EnergyDealsCompanion(
      itemId: Value(item.id),
      advances: Value(_advanceRows([(from: deal.startDay!, cents: item.cents)])),
    ),
  );

  // from fehlt bei „War schon immer so“
  Future<Undo> noteAdvance(EnergyDeal deal, int cents, {String? from}) => changeDeal(
    deal,
    EnergyDealsCompanion(
      advances: Value(
        _advanceRows([
          if (from != null)
            for (final a in advancesOf(deal))
              if (a.from.compareTo(from) < 0) a,
          (from: from ?? deal.startDay!, cents: cents),
        ]),
      ),
    ),
  );

  Future<Undo> joinDeal(MeterRow meter, EnergyDeal deal) => changeMeter(meter, MetersCompanion(dealId: Value(deal.id)));

  Future<Undo> planReading() => transaction(() async {
    final was = (await prefs()).energyTask;
    final day = await today();
    final last = [
      for (final m in await _liveMeters())
        if (m.goneDay == null)
          for (final s in await _standsOf(m.id))
            if (s.mark != ReadingMark.guessed) s.day,
    ].fold('', (a, b) => a.compareTo(b) > 0 ? a : b);
    // gerade erst abgelesen, dann drängt nichts
    final next = last.isEmpty ? day : daysBefore(last, -_readingDays);
    // mit neuer ID stünden die Haken der gelöschten Aufgabe in „Dein Monat“
    final gone = was == null
        ? null
        : await (select(tasks)..where((t) => t.id.equals(was) & t.deletedAt.isNotNull())).getSingleOrNull();
    Undo? aside;
    if (gone != null) {
      await restoreTask(gone.id);
      // weggelegt und dann gelöscht, sonst käme sie weggelegt zurück
      aside = await fetchBack(gone.id);
    }
    final task = await saveTask(
      TasksCompanion(
        id: gone == null ? const Value.absent() : Value(gone.id),
        title: const Value(readingTask),
        area: const Value(Area.sonstiges),
        repeatKind: const Value(RepeatKind.everyNDays),
        everyN: const Value(_readingDays),
        startDay: Value(daysFrom(day, next) > 0 ? next : day),
        reminderLevel: const Value(Reminder.gentle),
      ),
      const [],
    );
    await savePrefs(SettingsCompanion(energyTask: Value(task)));
    return () => transaction(() async {
      await aside?.call();
      await deleteTask(task);
      await savePrefs(SettingsCompanion(energyTask: Value(was)));
    });
  });
}

DealView _dealView(EnergyDeal deal, List<MeterView> mine, MoneyItem? item, String day) {
  final start = realDay(deal.startDay);
  return (
    deal: deal,
    meters: mine,
    item: item,
    until: start == null
        ? null
        : energyLastDay(start: start, end: realDay(deal.endDay), cancelled: realDay(item?.endDay)),
    cancel: item?.termEnd == null ? null : triedRule(() => moneyCancel(contract: contractOf(item!), today: day)),
    outcome: start == null || item == null
        ? null
        : triedRule(
            () => energySettle(
              bill: EnergyBill(
                start: start,
                end: realDay(deal.endDay),
                freeMonth: deal.freeMonth,
                advances: [for (final a in advancesOf(deal)) EnergyAdvance(from: a.from, cents: a.cents)],
              ),
              meters: [for (final v in mine) meterFact(v.meter, v.stands, v.rates)],
              paidBy: factOf(item),
              today: day,
            ),
          ),
  );
}
