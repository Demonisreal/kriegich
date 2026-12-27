import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';

import '../calendar/calendar.dart' show appDayOf;
import '../features/stash/stash.dart' show isCooked;
import '../src/rust/api/batch.dart';
import '../src/rust/api/food.dart' show CookStep, ReadyDish;
import 'cook_tables.dart';
import 'db.dart';
import 'health.dart' show Undo;
import 'plan_apply.dart';
import 'stash.dart';
import 'visits.dart';
import 'week_plan.dart' show reread;

const mostCookDays = 7;

// steht in HintsDismissed, mit der Zeit aus listedAt und den Portionen
const _less = 'einkauf-kleiner:';

// days sind die Tage im Essensplan, die der Kochtag selbst eingetragen hat; pot erst nach dem Abfüllen
class CookPick {
  const CookPick({
    required this.dish,
    required this.portions,
    this.kinds,
    this.listed,
    this.listedFor = 0,
    this.took = const [],
    this.days = const [],
    this.pot,
  });

  CookPick.fromJson(Map<String, dynamic> json)
    : dish = json['dish'] as String,
      portions = json['portions'] as int,
      kinds = switch (json['kinds']) {
        final List<dynamic> names => [for (final name in names) KeepKind.values.byName(name as String)],
        _ => null,
      },
      listed = _at(json['listed']),
      listedFor = json['listedFor'] as int? ?? 0,
      took = [...(json['took'] as List? ?? const []).cast<String>()],
      days = [...(json['days'] as List? ?? const []).cast<String>()],
      pot = json['pot'] as String?;

  final String dish;
  final int portions;
  // null heißt wie aus den Zutaten gelesen
  final List<KeepKind>? kinds;
  final DateTime? listed;
  // für so viele Portionen steht der Einkauf schon auf der Liste
  final int listedFor;
  // von Hand geplante Zeilen, deren Einkauf darin schon steckt
  final List<String> took;
  final List<String> days;
  final String? pot;

  CookPick copyWith({
    int? portions,
    List<KeepKind>? kinds,
    DateTime? listed,
    int? listedFor,
    List<String>? took,
    List<String>? days,
    String? pot,
  }) => CookPick(
    dish: dish,
    portions: portions ?? this.portions,
    kinds: kinds ?? this.kinds,
    listed: listed ?? this.listed,
    listedFor: listedFor ?? this.listedFor,
    took: took ?? this.took,
    days: days ?? this.days,
    pot: pot ?? this.pot,
  );

  // copyWith kann listed nicht leeren
  CookPick boughtLike(CookPick? other) => CookPick(
    dish: dish,
    portions: portions,
    kinds: kinds,
    listed: other?.listed,
    listedFor: other?.listedFor ?? 0,
    took: other?.took ?? const [],
    days: days,
    pot: pot,
  );

  Map<String, Object> toJson() => {
    'dish': dish,
    'portions': portions,
    if (kinds case final kinds?) 'kinds': [for (final kind in kinds) kind.name],
    if (listed case final listed?) ...{'listed': listed.millisecondsSinceEpoch, 'listedFor': listedFor},
    if (took.isNotEmpty) 'took': took,
    if (days.isNotEmpty) 'days': days,
    'pot': ?pot,
  };
}

DateTime? _at(Object? ms) => ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms as int);

List<CookPick> picksOf(CookDayRow row) => [
  for (final pick in _written(row))
    if (pick.portions > 0) pick,
];

// mit denen ohne Portionen: abgewählt, die Zutaten stehen aber schon auf der Liste
List<CookPick> _written(CookDayRow row) => [
  for (final pick in jsonDecode(row.picks) as List) CookPick.fromJson(pick as Map<String, dynamic>),
];

CookPick? pickedBefore(CookDayRow row, String dish) => _written(row).where((pick) => pick.dish == dish).firstOrNull;

String _write(List<CookPick> picks, CookDayRow row) {
  final chosen = {for (final pick in picks) pick.dish};
  return jsonEncode([
    ...picks,
    for (final pick in _written(row))
      if (pick.listedFor > 0 && !chosen.contains(pick.dish)) pick.copyWith(portions: 0, days: const []),
  ]);
}

String _later(String day, int days) =>
    DateTime.parse('${day}T00:00:00Z').add(Duration(days: days)).toIso8601String().substring(0, 10);

// ohne step ist das Gericht abgefüllt oder weggelassen, ohne dish war es eine Pause
class CookMark {
  const CookMark({this.dish, this.step, this.key, this.out = false, required this.at});

  CookMark.fromJson(Map<String, dynamic> json)
    : dish = json['dish'] as int?,
      step = json['step'] as int?,
      key = json['key'] as String?,
      out = json['out'] as bool? ?? false,
      at = _at(json['at'])!;

  final int? dish;
  final int? step;
  // stepKey des Schritts, die Nummer stimmt nach einer Änderung am Rezept nicht mehr; fehlt in alten Abläufen
  final String? key;
  final bool out;
  final DateTime at;

  CookMark withStep(int step) => CookMark(dish: dish, step: step, key: key, out: out, at: at);

  Map<String, Object> toJson() => {
    'dish': ?dish,
    'step': ?step,
    'key': ?key,
    if (out) 'out': true,
    'at': at.millisecondsSinceEpoch,
  };
}

class CookWait {
  const CookWait({required this.dish, required this.step, this.key, required this.end, this.off = false, this._id});

  CookWait.fromJson(Map<String, dynamic> json)
    : dish = json['dish'] as int,
      step = json['step'] as int,
      key = json['key'] as String?,
      end = _at(json['end'])!,
      off = json['off'] as bool? ?? false,
      _id = null;

  final int dish;
  final int step;
  final String? key;
  final DateTime end;
  // beim Klingeln kommt die Platte aus
  final bool off;
  final String? _id;

  // so heißt der Timer auch in Kotlin, er behält den Namen auch mit neuer Nummer
  String get id => _id ?? [dish, step, ?key].join(':');

  CookWait withStep(int step) => CookWait(dish: dish, step: step, key: key, end: end, off: off, id: id);

  CookWait until(DateTime end) => CookWait(dish: dish, step: step, key: key, end: end, off: off);

  // aufgerundet, sonst gälte ein Timer mit 40 Sekunden Rest als abgelaufen
  int leftMin(DateTime now) {
    final ms = end.difference(now).inMilliseconds;
    return ms <= 0 ? 0 : (ms + 59999) ~/ 60000;
  }

  Map<String, Object> toJson() => {
    'dish': dish,
    'step': step,
    'key': ?key,
    'end': end.millisecondsSinceEpoch,
    if (off) 'off': true,
  };
}

List<CookMark> marksOf(CookRunRow run) => [
  for (final mark in jsonDecode(run.done) as List) CookMark.fromJson(mark as Map<String, dynamic>),
];

List<CookWait> waitsOf(CookRunRow run) => [
  for (final wait in jsonDecode(run.waits) as List) CookWait.fromJson(wait as Map<String, dynamic>),
];

// dieselbe Schreibweise wie in assets/food/zeiten.json; Überschriften stehen mit drin, needs zählt sie mit
KnownStep knownStep(Map<String, dynamic> json) => KnownStep(
  key: json['key'] as String,
  time: StepTime(
    handsMin: json['hands'] as int,
    waitMin: json['wait'] as int,
    place: CookPlace.values.byName(json['place'] as String),
    heat: json['grad'] as int?,
    needs: Uint8List.fromList((json['needs'] as List).cast<int>()),
    aheadMin: json['ahead'] as int? ?? 0,
    rice: false,
    guessed: false,
    missing: json['missing'] as bool? ?? false,
  ),
);

List<KnownStep> readTiming(String timing) => [
  for (final step in jsonDecode(timing) as List) knownStep(step as Map<String, dynamic>),
];

// hand sind die Schritte, die Mika selbst geändert hat, der Rest ist nur bestätigt
String timingJson(List<CookStep> steps, List<StepTime> times, {Set<int> hand = const {}}) => jsonEncode([
  for (final (i, time) in times.indexed)
    {
      'key': stepKey(step: steps[i].text),
      'hands': time.handsMin,
      'wait': time.waitMin,
      'place': time.place.name,
      'grad': ?time.heat,
      'needs': [...time.needs],
      if (time.aheadMin > 0) 'ahead': time.aheadMin,
      if (time.missing) 'missing': true,
      'by': hand.contains(i) ? 'hand' : 'read',
    },
]);

// wie sich die Portionen verteilen, wenn der Kochtag so bleibt
BatchShare shareOf(List<CookPick> picks, {required int days, required int perDay}) => batchShare(
  cooked: [
    for (final pick in picks)
      CookedDish(
        portions: pick.portions,
        keep: keepFor(kinds: pick.kinds ?? const []),
      ),
  ],
  days: days,
  perDay: perDay,
);

typedef EatDay = ({String day, String dish});

extension CookDb on AppDb {
  Future<CookDayRow?> cookDay(String id) => (select(cookDays)..where((c) => c.id.equals(id))).getSingleOrNull();

  // ein verstrichener Kochtag ist still vorbei
  Future<CookDayRow?> nextCook(String day) =>
      (select(cookDays)
            ..where((c) => c.deletedAt.isNull() & c.state.equalsValue(CookState.planned))
            ..where((c) => c.day.isBiggerOrEqualValue(day))
            ..orderBy([(c) => OrderingTerm.asc(c.day), (c) => OrderingTerm.asc(c.id)])
            ..limit(1))
          .getSingleOrNull();

  Future<CookDayRow?> lastCooked(String from, String day) =>
      (select(cookDays)
            ..where((c) => c.deletedAt.isNull() & c.state.equalsValue(CookState.cooked))
            ..where((c) => c.day.isBetweenValues(from, day))
            ..orderBy([(c) => OrderingTerm.desc(c.day), (c) => OrderingTerm.desc(c.updatedAt)])
            ..limit(1))
          .getSingleOrNull();

  Future<CookRunRow?> cookRun() => (select(cookRuns)..where((r) => r.id.equals(1))).getSingleOrNull();

  Future<void> _setCook(CookDayRow row) => (update(
    cookDays,
  )..where((c) => c.id.equals(row.id))).write(row.copyWith(updatedAt: DateTime.now()).toCompanion(false));

  // replanned: im Essensplan hat sich dadurch etwas verschoben
  Future<({CookDayRow row, Undo undo, bool replanned})> saveCook(
    CookDayRow? shown, {
    required String day,
    required int days,
    required int perDay,
    required List<CookPick> picks,
  }) => transaction(() async {
    if (shown == null) {
      final row = await into(cookDays).insertReturning(
        CookDaysCompanion.insert(
          id: newId(),
          day: day,
          days: days,
          perDay: Value(perDay),
          picks: jsonEncode(picks),
          updatedAt: DateTime.now(),
        ),
      );
      return (row: row, undo: () => _setCook(row.copyWith(deletedAt: Value(DateTime.now()))), replanned: false);
    }
    // inzwischen kann der Essensplan etwas davon eingekauft haben
    final was = (await cookDay(shown.id))!;
    CookPick stored(CookPick pick) {
      final old = pickedBefore(was, pick.dish);
      return pick.boughtLike(old).copyWith(days: old?.days ?? const []);
    }

    final row = was.copyWith(day: day, days: days, perDay: perDay, picks: _write([...picks.map(stored)], was));
    // ohne Änderung bliebe der Server sonst nie ruhig
    if (row == was) return (row: was, undo: () async {}, replanned: false);
    final kept = {for (final pick in picks) pick.dish};
    final gone = await _plannedFor(picksOf(was).where((pick) => !kept.contains(pick.dish)));
    for (final id in gone) {
      await unplan(id);
    }
    await _setCook(row);
    final own = day == was.day ? const <(EatDay, PlanDay)>[] : await _ownDays(picksOf(row));
    final shift = DateTime.parse('${day}T00:00:00Z').difference(DateTime.parse('${was.day}T00:00:00Z')).inDays;
    final moved = own.isEmpty
        ? null
        : await putCookInPlan(row, [for (final (e, _) in own) (day: _later(e.day, shift), dish: e.dish)]);
    final relisted = <(String, DateTime?)>[];
    final guests = await _forGuests();
    for (final (e, old) in own) {
      final left = (await planBetween(e.day, e.day)).every((row) => row.$1.id != old.id);
      // sein Einkauf ist mitgezogen, sonst hielte ein Besuch an dem Tag alles für gekauft
      if (left && old.listedAt != null && !guests(old)) {
        relisted.add((old.id, old.listedAt));
        await _setPlanListed([old.id], null);
      }
      final to = _later(e.day, shift);
      if (!pickedBefore(moved!.row, e.dish)!.days.contains(to)) continue;
      final (plan, _) = (await planBetween(to, to)).firstWhere((row) => row.$2.id == e.dish);
      if (plan.listedAt == old.listedAt || guests(old) || guests(plan)) continue;
      relisted.add((plan.id, plan.listedAt));
      await _setPlanListed([plan.id], old.listedAt);
    }
    final (saved, freed) = await _freeDays(moved?.row ?? row);
    relisted.addAll(freed);
    return (
      row: saved,
      replanned: moved != null || gone.isNotEmpty,
      undo: () => transaction(() async {
        for (final (id, at) in relisted.reversed) {
          await _setPlanListed([id], at);
        }
        await moved?.undo();
        for (final id in gone) {
          await unplan(id, deleted: false);
        }
        await _setCook(was);
      }),
    );
  });

  // mitgezählte Tage, die der Kochtag nicht mehr abdeckt, nehmen ihre Portion aus dem Einkauf wieder mit
  Future<(CookDayRow, List<(String, DateTime?)>)> _freeDays(CookDayRow row) async {
    final before = <(String, DateTime?)>[];
    final eaten = await _eaten(row);
    final guests = await _forGuests();
    final picks = <CookPick>[];
    for (final pick in _written(row)) {
      final away = [
        for (final plan in await (select(mealPlan)..where((p) => p.id.isIn(pick.took) & p.deletedAt.isNull())).get())
          if (!eaten.contains((plan.day, plan.dishId))) plan,
      ];
      for (final plan in away) {
        // eine eigene Zeit, sonst teilte die Zeile sich weiter den ganzen Einkauf
        final at = DateTime.now();
        before.add((plan.id, plan.listedAt));
        await _setPlanListed([plan.id], at);
        await noteLess(at, plan.day, 1);
      }
      final left = pick.copyWith(
        listedFor: max(0, pick.listedFor - away.length),
        took: [...pick.took]..removeWhere((id) => away.any((plan) => plan.id == id)),
      );
      picks.add(left);
      final own = [
        for (final (_, plan) in await _ownDays([left]))
          if (!guests(plan)) plan,
      ];
      if (left.listed == null || left.portions <= left.listedFor || own.any((plan) => plan.listedAt == null)) continue;
      // ohne offene Zeile fragte der Wochenplan nicht nach dem, was jetzt fehlt
      if (own.lastOrNull case final last?) {
        before.add((last.id, last.listedAt));
        await _setPlanListed([last.id], null);
      }
    }
    if (before.isEmpty) return (row, before);
    final saved = row.copyWith(picks: jsonEncode(picks));
    await _setCook(saved);
    return (saved, before);
  }

  // Zeilen im Essensplan, die der Kochtag selbst eingetragen hat
  Future<List<String>> _plannedFor(Iterable<CookPick> picks, {Set<(String, String)> but = const {}}) async => [
    for (final pick in picks)
      for (final day in pick.days)
        if (!but.contains((day, pick.dish)))
          for (final (plan, dish) in await planBetween(day, day))
            if (dish.id == pick.dish) plan.id,
  ];

  // was Mika selbst aus dem Plan genommen hat, fehlt hier
  Future<List<(EatDay, PlanDay)>> _ownDays(Iterable<CookPick> picks) async => [
    for (final pick in picks)
      for (final day in pick.days)
        for (final (plan, dish) in await planBetween(day, day))
          if (dish.id == pick.dish) ((day: day, dish: pick.dish), plan),
  ];

  // Zeilen, auf denen ein Besuch steht: was für ihn gekauft ist, fehlt sonst beim Kochen
  Future<bool Function(PlanDay plan)> _forGuests() async {
    final start = (await prefs()).dayStartMin;
    final all = await liveVisits();
    return (plan) => all.any(
      (visit) =>
          visit.planId == plan.id ||
          visit.listedFor != null && visit.dishId == plan.dishId && appDayOf(visit.at, start) == plan.day,
    );
  }

  Future<List<CookDayRow>> _cooks() =>
      (select(cookDays)
            ..where((c) => c.deletedAt.isNull())
            ..orderBy([(c) => OrderingTerm.asc(c.day), (c) => OrderingTerm.asc(c.id)]))
          .get();

  Future<bool> inCook(PlanDay plan) async =>
      [for (final cook in await _cooks()) ..._written(cook)]
          .any((pick) => pick.dish == plan.dishId && (pick.days.contains(plan.day) || pick.took.contains(plan.id)));

  Future<Set<(String, String)>> _eaten(CookDayRow row) async {
    final picks = await _withKinds(picksOf(row));
    return {
      for (final serving in shareOf(picks, days: row.days, perDay: row.perDay).servings)
        (_later(row.day, serving.day), picks[serving.dish].dish),
    };
  }

  // von Hand Geplantes, das dieser Kochtag mit abdeckt und das noch keiner mitgezählt hat
  Future<List<(PlanDay, Dish)>> _covered(CookDayRow row) async {
    final cooks = [for (final cook in await _cooks()) ..._written(cook)];
    final own = {
      for (final pick in cooks)
        for (final day in pick.days) (day, pick.dish),
    };
    final took = {for (final pick in cooks) ...pick.took};
    final guests = await _forGuests();
    final eaten = await _eaten(row);
    return [
      for (final (plan, dish) in await planBetween(row.day, _later(row.day, row.days - 1)))
        if ((plan.day, dish.id) case final at when eaten.contains(at) && !own.contains(at))
          if (!took.contains(plan.id) && !guests(plan)) (plan, dish),
    ];
  }

  // Portionen für den Kochtag aus schon eingekauften Zeilen; ein Einkauf trägt überall dieselbe Zeit
  Future<int> _boughtFor(CookDayRow row, Dish dish, Iterable<PlanDay> rows) async {
    final here = {for (final plan in rows) plan.id};
    final times = {for (final plan in rows) ?plan.listedAt};
    final elsewhere = [
      for (final (plan, _) in await planBetween(_later(row.day, -7), _later(row.day, row.days + 6)))
        if (plan.dishId == dish.id && times.contains(plan.listedAt) && !here.contains(plan.id)) plan,
    ];
    final portions = await _portionsAt(times, dish);
    return max(0, portions.values.fold<int>(0, (sum, bought) => sum + bought) - elsewhere.length);
  }

  // für weniger Portionen eingekauft, als das Rezept hat; nach zwei Wochen fragt keiner mehr danach
  Future<void> noteLess(DateTime at, String day, int portions) => into(hintsDismissed).insertOnConflictUpdate(
    HintsDismissedCompanion.insert(day: _later(day, 14), what: '$_less${at.millisecondsSinceEpoch}:$portions'),
  );

  Future<Map<DateTime, int>> _portionsAt(Iterable<DateTime> times, Dish dish) async {
    final less = {
      for (final note in await (select(hintsDismissed)..where((h) => h.what.like('$_less%'))).get())
        if (note.what.split(':') case [_, final at, final portions]) int.parse(at): int.parse(portions),
    };
    return {for (final at in times) at: less[at.millisecondsSinceEpoch] ?? dish.servings};
  }

  // der Kochtag, der diese Zeile eingetragen oder mitgezählt hat oder sie in seinen Tagen mit abdeckt
  Future<CookDayRow?> cookFor(PlanDay plan) async {
    if ((await _forGuests())(plan)) return null;
    // ältere reichen nicht bis hierher und kosteten nur Zeit
    final from = _later(plan.day, -14);
    final cooks = [
      for (final cook in await _cooks())
        if (cook.day.compareTo(from) >= 0 && cook.day.compareTo(plan.day) <= 0) cook,
    ];
    CookDayRow? by(bool Function(CookPick pick) has) =>
        cooks.where((cook) => _written(cook).any((pick) => pick.dish == plan.dishId && has(pick))).firstOrNull;
    final known = by((pick) => pick.days.contains(plan.day)) ?? by((pick) => pick.took.contains(plan.id));
    if (known != null) return known;
    for (final state in [CookState.planned, CookState.cooked]) {
      for (final cook in cooks.where((cook) => cook.state == state)) {
        if ((await _covered(cook)).any((e) => e.$1.id == plan.id)) return cook;
      }
    }
    return null;
  }

  // im Essensplan Eingekauftes zählt für den Kochtag mit, sonst käme es dort noch einmal dazu
  Future<Undo?> countForCook(PlanDay plan, double servings) async {
    final row = await cookFor(plan);
    if (row == null || row.state != CookState.planned) return null;
    final id = row.id;
    final was = pickedBefore(row, plan.dishId)!;
    final fresh = [
      if (!was.days.contains(plan.day) && !was.took.contains(plan.id))
        for (final (other, _) in await _covered(row))
          if (other.id == plan.id ||
              other.dishId == plan.dishId && other.listedAt != null && other.listedAt == plan.listedAt)
            other,
    ];
    final before = await _boughtFor(row, await dish(plan.dishId), fresh);
    await _setPick(
      row,
      was.copyWith(
        listed: DateTime.now(),
        listedFor: was.listedFor + before + servings.round(),
        took: [...was.took, for (final other in fresh) other.id],
      ),
    );
    return () async => _setPick((await cookDay(id))!, was);
  }

  // hat ein Einkauf noch eine Portion frei und hält der Topf so lange, gehört die Zeile dazu
  Future<Undo?> joinPot(PlanDay plan, Dish dish) async {
    final guests = await _forGuests();
    if (guests(plan)) return null;
    final pots = <DateTime, List<String>>{};
    final taken = <DateTime>{};
    for (final (row, _) in await planBetween(_later(plan.day, -7), _later(plan.day, 7))) {
      final at = row.listedAt;
      if (row.dishId != dish.id || at == null) continue;
      (pots[at] ??= [plan.day]).add(row.day);
      // da isst der Besuch oder ein Kochtag mit, im Zweifel ist nichts übrig
      if (guests(row) || await cookFor(row) != null) taken.add(at);
    }
    final keep = keepFor(kinds: await _kindsOf(dish.id, dish.name)).fridgeDays;
    final portions = await _portionsAt(pots.keys, dish);
    final at = pots.keys.where((at) {
      final days = pots[at]!..sort();
      return !taken.contains(at) && days.length <= portions[at]! && days.last.compareTo(_later(days.first, keep)) <= 0;
    }).firstOrNull;
    if (at == null) return null;
    await _setPlanListed([plan.id], at);
    return () => _setPlanListed([plan.id], null);
  }

  // nur was zum Einkauf gehört, der Rest kann sich geändert haben
  Future<void> _setPick(CookDayRow row, CookPick bought) => _setCook(
    row.copyWith(
      picks: jsonEncode([for (final pick in _written(row)) pick.dish == bought.dish ? pick.boughtLike(bought) : pick]),
    ),
  );

  Future<void> _setPlanListed(Iterable<String> ids, DateTime? at) => (update(
    mealPlan,
  )..where((p) => p.id.isIn(ids))).write(MealPlanCompanion(listedAt: Value(at), updatedAt: Value(DateTime.now())));

  // undo fehlt, wenn schon alles auf der Liste steht; only kauft nur dieses Gericht
  Future<({CookDayRow row, Undo? undo})> shopForCook(
    String id,
    GroceryKind Function(String name) kindOf, {
    String? only,
  }) => transaction(() async {
    // frisch gelesen, sonst käme beim zweiten Tipp alles doppelt
    final row = (await cookDay(id))!;
    final now = DateTime.now();
    final undos = <Undo>[];
    final covered = [
      for (final e in await _covered(row))
        if (only == null || e.$2.id == only) e,
    ];
    // die Menge steht an der Planzeile nicht dran, dann gilt die aus dem Rezept
    final picks = [
      for (final pick in picksOf(row))
        pick.copyWith(
          listedFor:
              pick.listedFor +
              await _boughtFor(row, await dish(pick.dish), [
                for (final (plan, dish) in covered)
                  if (dish.id == pick.dish) plan,
              ]),
          took: [
            ...pick.took,
            for (final (plan, dish) in covered)
              if (dish.id == pick.dish) plan.id,
          ],
        ),
    ];
    final wanted = [
      for (final pick in picks)
        if (only == null || pick.dish == only) pick,
    ];
    for (final pick in wanted) {
      if (pick.portions <= pick.listedFor) continue;
      final dish = await this.dish(pick.dish);
      final undo = await putOnList(
        [
          for (final i in (await dishLines(dish.id)).map(reread))
            (name: i.name, amount: i.amount, unit: i.unit, kind: kindOf(i.name), line: i.id),
        ],
        dishServings: dish.servings,
        servings: (pick.portions - pick.listedFor).toDouble(),
      );
      if (undo != null) undos.add(undo);
    }
    final settled = wanted.every((pick) => pick.listed != null && pick.portions <= pick.listedFor);
    if (undos.isEmpty && settled && covered.isEmpty) return (row: row, undo: null);
    final open = [
      for (final plan in [for (final (_, plan) in await _ownDays(wanted)) plan, for (final (plan, _) in covered) plan])
        if (plan.listedAt == null) plan.id,
    ];
    await _setPlanListed(open, now);
    final listed = row.copyWith(
      picks: _write([
        for (final pick in picks)
          wanted.contains(pick) ? pick.copyWith(listed: now, listedFor: max(pick.portions, pick.listedFor)) : pick,
      ], row),
    );
    await _setCook(listed);
    if (undos.isEmpty) return (row: listed, undo: null);
    return (
      row: listed,
      undo: () => transaction(() async {
        for (final undo in undos.reversed) {
          await undo();
        }
        await _setPlanListed(open, null);
        await _setCook(row);
      }),
    );
  });

  // beside sind andere Gerichte, die an diesen Tagen schon stehen und stehen bleiben
  Future<({CookDayRow row, Undo undo, List<EatDay> beside})> putCookInPlan(CookDayRow row, List<EatDay> eat) =>
      transaction(() async {
        final picks = picksOf(row);
        final wanted = {for (final e in eat) (e.day, e.dish)};
        final gone = await _plannedFor(picks, but: wanted);
        for (final id in gone) {
          await unplan(id);
        }
        final days = {for (final e in eat) e.day};
        final there = <(String, String)>{};
        final beside = <EatDay>[];
        final ours = {for (final pick in picks) pick.dish};
        for (final day in days) {
          for (final (_, dish) in await planBetween(day, day)) {
            there.add((day, dish.id));
            if (!ours.contains(dish.id)) beside.add((day: day, dish: dish.name));
          }
        }
        final listed = {for (final pick in picks) pick.dish: pick.listedFor < pick.portions ? null : pick.listed};
        final undo = await applyPlan(
          dishes: [for (final (day, dish) in wanted) (day: day, dishId: dish, listedAt: listed[dish])],
        );
        final planned = row.copyWith(
          picks: _write([
            for (final pick in picks)
              pick.copyWith(
                days: [
                  for (final (day, dish) in wanted)
                    if (dish == pick.dish && (pick.days.contains(day) || !there.contains((day, dish)))) day,
                ],
              ),
          ], row),
        );
        await _setCook(planned);
        return (
          row: planned,
          undo: () => transaction(() async {
            await undo();
            for (final id in gone) {
              await unplan(id, deleted: false);
            }
            await _setCook(row);
          }),
          beside: beside,
        );
      });

  // was auf der Einkaufsliste steht, bleibt
  Future<Undo> dropCook(CookDayRow row) => transaction(() async {
    final emptied = await putCookInPlan(row, const []);
    await _setCook(emptied.row.copyWith(deletedAt: Value(DateTime.now())));
    return () => transaction(() async {
      await emptied.undo();
      await _setCook(row);
    });
  });

  // ein zweiter Tipp lässt den laufenden Ablauf in Ruhe
  Future<void> startCook(CookDayRow row, DateTime now) => transaction(() async {
    if (await cookRun() != null) return;
    await _putRun(CookRunRow(id: 1, cookDayId: row.id, startedAt: now, done: '[]', waits: '[]'));
  });

  Future<void> _putRun(CookRunRow run) =>
      into(cookRuns).insert(run.toCompanion(false), mode: InsertMode.insertOrReplace);

  Future<void> endCookRun() => delete(cookRuns).go();

  // null, wenn der Haken schon da ist oder nichts mehr läuft; drop sind Timer, die damit erledigt sind
  Future<Undo?> markCook(CookMark mark, {CookWait? wait, Set<String> drop = const {}}) => transaction(() async {
    final run = await cookRun();
    if (run == null) return null;
    final marks = marksOf(run);
    bool same(CookMark m) => m.step == mark.step && (m.key == null || mark.key == null || m.key == mark.key);
    if (mark.dish != null && marks.any((m) => m.dish == mark.dish && (m.step == null || same(m)))) {
      return null;
    }
    await _putRun(
      run.copyWith(
        done: jsonEncode([...marks, mark]),
        waits: jsonEncode([
          for (final w in waitsOf(run))
            if (!drop.contains(w.id)) w,
          ?wait,
        ]),
      ),
    );
    // nur der eigene Haken: was seitdem länger gestellt oder abgehakt wurde, bleibt
    return () => transaction(() async {
      final now = await cookRun();
      if (now == null || now.cookDayId != run.cookDayId) return;
      final here = marksOf(now);
      final own = here.lastIndexWhere(
        (m) =>
            m.dish == mark.dish && m.step == mark.step && m.at.millisecondsSinceEpoch == mark.at.millisecondsSinceEpoch,
      );
      if (own < 0) return;
      here.removeAt(own);
      final left = [
        for (final w in waitsOf(now))
          if (w.id != wait?.id) w,
      ];
      final ids = {for (final w in left) w.id};
      await _putRun(
        now.copyWith(
          done: jsonEncode(here),
          waits: jsonEncode([
            ...left,
            for (final w in waitsOf(run))
              if (drop.contains(w.id) && !ids.contains(w.id)) w,
          ]),
        ),
      );
    });
  });

  // Kotlin kennt das Ende besser: „5 Minuten länger“ in der Meldung, verstellte Uhr
  Future<void> moveWaits(Map<String, DateTime> ends) => transaction(() async {
    final run = await cookRun();
    if (run == null) return;
    final waits = jsonEncode([for (final w in waitsOf(run)) w.until(ends[w.id] ?? w.end)]);
    if (waits != run.waits) await _putRun(run.copyWith(waits: waits));
  });

  Future<Undo> stopCook(CookDayRow row) => transaction(() async {
    final run = await cookRun();
    final emptied = await putCookInPlan(row, const []);
    await _setCook(emptied.row.copyWith(state: CookState.stopped));
    await endCookRun();
    return () => transaction(() async {
      await emptied.undo();
      await _reopen(row, run);
    });
  });

  // zurück zum Aussuchen, der Kochtag bleibt geplant
  Future<Undo> resetCook() => transaction(() async {
    final run = await cookRun();
    await endCookRun();
    return () async {
      if (run != null && await cookRun() == null) await _putRun(run);
    };
  });

  Future<void> _reopen(CookDayRow row, CookRunRow? run) => transaction(() async {
    await _setCook(row);
    if (run != null && await cookRun() == null) await _putRun(run);
  });

  // Töpfe, Gefrierfach und Kochtag zusammen; null, wenn es schon eingetragen ist
  Future<Undo?> shareCook(CookDayRow row, List<({CookPick pick, int freeze})> split) => transaction(() async {
    if ((await cookDay(row.id))?.state != CookState.planned) return null;
    final run = await cookRun();
    final undos = <Undo>[];
    final cooked = <CookPick>[];
    for (final (:pick, :freeze) in split) {
      if (pick.portions < 1) continue;
      final pot = await cook(await dish(pick.dish), row.day, servings: pick.portions);
      if (freeze > 0) undos.add(await freezePot(pot, portions: freeze));
      undos.add(() => deletePot(pot.id));
      cooked.add(pick.copyWith(pot: pot.id));
    }
    // was es nicht gibt, steht auch nicht mehr im Essensplan
    final made = {for (final pick in cooked) pick.dish};
    final gone = await _plannedFor(picksOf(row).where((pick) => !made.contains(pick.dish)));
    for (final id in gone) {
      await unplan(id);
    }
    await _setCook(
      cooked.isEmpty
          ? row.copyWith(state: CookState.stopped)
          : row.copyWith(state: CookState.cooked, picks: jsonEncode(cooked)),
    );
    await endCookRun();
    return () => transaction(() async {
      for (final undo in undos) {
        await undo();
      }
      for (final id in gone) {
        await unplan(id, deleted: false);
      }
      await _reopen(row, run);
    });
  });

  Future<List<KeepKind>> _kindsOf(String? dish, String name) async => keepKinds(
    name: name,
    ingredients: [
      if (dish != null)
        for (final line in await dishLines(dish)) line.raw,
    ],
  );

  Future<List<CookPick>> _withKinds(List<CookPick> picks) async => [
    for (final pick in picks)
      pick.copyWith(kinds: pick.kinds ?? await _kindsOf(pick.dish, (await dish(pick.dish)).name)),
  ];

  Future<CookDayRow?> _cookedIn(Pot pot) async =>
      (await (select(
            cookDays,
          )..where((c) => c.deletedAt.isNull() & c.state.equalsValue(CookState.cooked) & c.day.equals(pot.day))).get())
          .where((row) => picksOf(row).any((pick) => pick.pot == pot.id))
          .firstOrNull;

  // bis wann der Topf hält und wie viele Portionen bis dahin noch frisch gegessen werden; until fehlt ohne Zutaten
  Future<({String? until, int planned})> freshPlan(Pot pot, String day) async {
    final row = await _cookedIn(pot);
    final picks = row == null ? const <CookPick>[] : picksOf(row);
    final nth = picks.indexWhere((pick) => pick.pot == pot.id);
    final kinds = (nth < 0 ? null : picks[nth].kinds) ?? await _kindsOf(pot.dishId, pot.name);
    final until = nth < 0 && kinds.isEmpty ? null : _later(pot.day, keepFor(kinds: kinds).fridgeDays);
    final last = until ?? _later(pot.day, 2);
    if (last.compareTo(day) < 0) return (until: until, planned: 0);
    final inPlan = [
      for (final (plan, dish) in await planBetween(day, last))
        if (dish.id == pot.dishId) plan.day,
    ];
    final List<String> eating;
    if (row == null) {
      eating = inPlan;
    } else {
      final whole = await _withKinds(picks);
      final put = picks.any((pick) => pick.days.isNotEmpty);
      eating = [
        for (final serving in shareOf(whole, days: row.days, perDay: row.perDay).servings)
          if (serving.dish == nth && !serving.frozen)
            if (_later(row.day, serving.day) case final on
                when on.compareTo(day) >= 0 && on.compareTo(last) <= 0 && (!put || inPlan.contains(on)))
              on,
      ];
    }
    final had = (await liveMeals()).where((meal) => meal.day == day && meal.potId == pot.id).length;
    final now = eating.where((on) => on == day).length;
    return (until: until, planned: eating.length - min<int>(had, now));
  }

  // was von diesen Gerichten schon gekocht ist und nur noch warm werden muss
  Future<List<ReadyDish>> readyDishes(Set<String> planned, String day) => transaction(() async {
    final cooking = await nextCook(day);
    // am Kochtag gibt es das Frische, nicht den Rest vom letzten Mal
    final dishes = planned.difference({
      if (cooking != null && cooking.day == day) ...picksOf(cooking).map((pick) => pick.dish),
    });
    final pots = [
      for (final pot in await potsLeft(_later(day, -2), _later(day, -1)))
        if (dishes.contains(pot.dishId)) pot,
    ];
    final gone = await potsGone(pots);
    return [
      for (final s in await stashedFood())
        if (s.item.place == StashPlace.freezer && isCooked(s.item) && dishes.contains(s.item.dishId))
          ReadyDish(dishId: s.item.dishId!, fridgeDays: 0),
      for (final pot in pots)
        if (pot.servings * (1 - (gone[pot.id] ?? 0)) > 1 - 1e-6)
          ReadyDish(dishId: pot.dishId!, cooked: pot.day, fridgeDays: await _fridgeDays(pot)),
    ];
  });

  Future<int> _fridgeDays(Pot pot) async {
    final pick = switch (await _cookedIn(pot)) {
      final row? => picksOf(row).firstWhere((pick) => pick.pot == pot.id),
      null => null,
    };
    return keepFor(kinds: pick?.kinds ?? await _kindsOf(pot.dishId, pot.name)).fridgeDays;
  }

  // schreibt nur, wenn sich etwas geändert hat
  Future<void> saveTiming(Dish dish, String timing) async {
    if (dish.timing == timing) return;
    await (update(dishes)..where((d) => d.id.equals(dish.id))).write(
      DishesCompanion(timing: Value(timing), updatedAt: Value(DateTime.now())),
    );
  }
}
