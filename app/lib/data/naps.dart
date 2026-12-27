import 'package:drift/drift.dart';

import '../features/today/today.dart' show daysBefore, nextDay;
import '../src/rust/api/watch.dart' show WatchNap, WatchNight, WatchSleep, dayNap, eveningOnly;
import 'db.dart';

// Nächte und Nickerchen aus der Datei von Samsung Health
typedef OldSleep = ({List<WatchNight> nights, List<WatchNap> naps});

// ein Tag mit Schlaf; ohne night hat die Uhr nur Nickerchen gemeldet
class SleptDay {
  const SleptDay(this.day, this.night, this.naps);

  final String day;
  final SleepRow? night;
  final List<NapRow> naps;

  int get napped => naps.fold(0, (sum, n) => sum + n.minutes);

  int get minutes => (night?.minutes ?? 0) + napped;
}

// steht nur der frühe Abend da, vertritt er die Nacht bloß
bool eveningNight(SleepRow s, String zone) =>
    s.source == SleepSource.watch &&
    eveningOnly(bedAtMs: s.bedAt!.millisecondsSinceEpoch, upAtMs: s.upAt!.millisecondsSinceEpoch, timeZone: zone);

// wo sie den Schnitt ändern; Tage ohne Nacht zählen nicht mit
List<String> nappedDays(Iterable<SleptDay> slept) => [
  for (final s in slept)
    if (s.night != null && s.naps.isNotEmpty) s.day,
];

bool _meets(NapRow n, DateTime? from, DateTime? to) =>
    from != null && to != null && n.startAt.isBefore(to) && n.endAt.isAfter(from);

bool _during(WatchNap n, DateTime? from, DateTime? to) =>
    from != null &&
    to != null &&
    n.startMs.toInt() < to.millisecondsSinceEpoch &&
    n.endMs.toInt() > from.millisecondsSinceEpoch;

// die Pause steht in der Nacht als wach; hat Mika dort weniger eingetragen, stecken ihre Nickerchen schon in ihr
bool _besides(SleepRow s, Iterable<int> paused) =>
    s.source == SleepSource.watch || (s.awakeMin ?? 0) >= paused.fold(0, (sum, minutes) => sum + minutes);

// steht eine Schätzung da, steckt alles, was nachts lag, schon in Mikas Zahl
bool _guessed(List<SleepRow>? rows, int fromMs, int toMs, String zone) =>
    (rows?.any((s) => s.deletedAt == null && s.source == SleepSource.manual) ?? false) &&
    !dayNap(startMs: fromMs, endMs: toMs, timeZone: zone) &&
    !eveningOnly(bedAtMs: fromMs, upAtMs: toMs, timeZone: zone);

NapsCompanion _reported(WatchNap n, DateTime now) => NapsCompanion(
  startAt: Value(DateTime.fromMillisecondsSinceEpoch(n.startMs.toInt())),
  endAt: Value(DateTime.fromMillisecondsSinceEpoch(n.endMs.toInt())),
  minutes: Value(n.minutes),
  inPause: Value(n.inPause),
  updatedAt: Value(now),
);

// Nächte neben der, die schon dasteht, zählen als Nickerchen, samt denen in ihrer Pause
List<WatchNap> _withBeside(List<WatchNap> naps, List<WatchNight> beside) {
  bool within(WatchNap p, WatchNight n) => p.inPause && p.startMs >= n.bedAtMs && p.startMs < n.upAtMs;
  return [
    for (final p in naps)
      beside.any((n) => within(p, n))
          ? WatchNap(day: p.day, startMs: p.startMs, endMs: p.endMs, minutes: p.minutes, inPause: false)
          : p,
    for (final n in beside)
      if (n.parts.isEmpty)
        WatchNap(day: n.day, startMs: n.bedAtMs, endMs: n.upAtMs, minutes: n.minutes, inPause: false)
      else
        ...n.parts,
  ]..sort((a, b) => a.startMs.compareTo(b.startMs));
}

extension NapsDb on AppDb {
  // die einzige Stelle, an der Nickerchen zur Nacht kommen; älteste zuerst
  Future<List<SleptDay>> sleptBetween(String from, String to) => transaction(() async {
    final nights = {for (final s in await sleepBetween(from, to)) s.day: s};
    final naps = <String, List<NapRow>>{};
    for (final n in await napsBetween(from, to)) {
      (naps[n.day] ??= []).add(n);
    }
    return [
      for (final day in {...nights.keys, ...naps.keys}.toList()..sort())
        SleptDay(day, nights[day], naps[day] ?? const []),
    ];
  });

  // ohne die, die in einer Nacht oder in einem längeren Nickerchen liegen
  Future<List<NapRow>> napsBetween(String from, String to) async {
    final rows =
        await (select(naps)
              ..where((n) => n.deletedAt.isNull() & n.day.isBetweenValues(from, to))
              ..orderBy([(n) => OrderingTerm.asc(n.day)]))
            .get();
    if (rows.isEmpty) return rows;
    final slept = <String, List<SleepRow>>{};
    // eine Nacht der Uhr, die Mika gelöscht hat, soll nicht als Nickerchen wiederkommen
    final nights = select(sleep)
      ..where(
        (s) =>
            s.day.isBetweenValues(daysBefore(rows.first.day, 1), nextDay(rows.last.day)) &
            (s.bedAt.isNotNull() & s.watchMin.isNotNull() | s.deletedAt.isNull()),
      );
    for (final s in await nights.get()) {
      (slept[s.day] ??= []).add(s);
    }
    final zone = (await prefs()).timeZone;
    bool guessed(NapRow n) =>
        _guessed(slept[n.day], n.startAt.millisecondsSinceEpoch, n.endAt.millisecondsSinceEpoch, zone);
    Iterable<int> paused(SleepRow s) => [
      for (final n in rows)
        if (n.inPause && _meets(n, s.bedAt, s.upAt)) n.minutes,
    ];
    bool inNight(NapRow n) => [
      daysBefore(n.day, 1),
      n.day,
      nextDay(n.day),
    ].any((d) => slept[d]?.any((s) => _meets(n, s.bedAt, s.upAt) && !(n.inPause && _besides(s, paused(s)))) ?? false);
    final kept = <NapRow>[];
    for (final n
        in rows.where((n) => !inNight(n) && !guessed(n)).toList()..sort((a, b) => b.minutes.compareTo(a.minutes))) {
      if (!kept.any((k) => _meets(n, k.startAt, k.endAt))) kept.add(n);
    }
    return kept..sort((a, b) => a.startAt.compareTo(b.startAt));
  }

  // eine Nacht der Uhr, die einer anderen weicht
  Future<void> keepAsNap(SleepRow s) {
    final nap = WatchNap(
      day: s.day,
      startMs: s.bedAt!.millisecondsSinceEpoch,
      endMs: s.upAt!.millisecondsSinceEpoch,
      minutes: s.minutes,
      inPause: false,
    );
    return saveWatchSleep(WatchSleep(nights: const [], naps: [nap]));
  }

  Future<bool> napDropped(DateTime from, DateTime to) async =>
      (await (select(naps)..where((n) => n.deletedAt.isNotNull())).get()).any((n) => _meets(n, from, to));

  Future<void> saveWatchSleep(WatchSleep slept) => transaction(() async {
    final beside = await saveWatchNights(slept.nights);
    await _saveWatchNaps(slept.nights, _withBeside(slept.naps, beside));
  });

  Future<void> _saveWatchNaps(List<WatchNight> nights, List<WatchNap> reported) async {
    final now = DateTime.now();
    final days = [for (final n in nights) n.day, for (final n in reported) n.day]..sort();
    if (days.isEmpty) return;
    // nach einer Reise steht dasselbe Nickerchen am Nachbartag
    final known = await (select(
      naps,
    )..where((n) => n.day.isBetweenValues(daysBefore(days.first, 1), nextDay(days.last)))).get();
    // inzwischen hat die Uhr die Pause als Schlaf gemeldet
    for (final (i, k) in known.indexed) {
      if (!k.inPause ||
          reported.any((n) => _during(n, k.startAt, k.endAt)) ||
          !nights.any(
            (n) => n.bedAtMs < k.endAt.millisecondsSinceEpoch && n.upAtMs > k.startAt.millisecondsSinceEpoch,
          )) {
        continue;
      }
      final filled = NapsCompanion(inPause: const Value(false), updatedAt: Value(now));
      await (update(naps)..where((n) => n.id.equals(k.id))).write(filled);
      known[i] = k.copyWithCompanion(filled);
    }
    for (final n in reported) {
      final met = [
        for (final k in known)
          if (_during(n, k.startAt, k.endAt)) k,
      ];
      if (met.any((k) => k.deletedAt != null)) continue;
      final fresh = _reported(n, now);
      if (met.isEmpty) {
        known.add(await into(naps).insertReturning(fresh.copyWith(id: Value(newId()), day: Value(n.day))));
        continue;
      }
      final row = met.reduce((a, b) => b.minutes > a.minutes ? b : a);
      if (row.minutes == n.minutes &&
          row.inPause == n.inPause &&
          row.startAt.isAtSameMomentAs(fresh.startAt.value) &&
          row.endAt.isAtSameMomentAs(fresh.endAt.value)) {
        continue;
      }
      await (update(naps)..where((k) => k.id.equals(row.id))).write(fresh);
      known[known.indexOf(row)] = row.copyWithCompanion(fresh);
    }
  }

  // was aus der Datei noch fehlt
  Future<OldSleep> missingSleep(OldSleep found) async {
    final nights = await missingNights(found.nights);
    final free = {for (final n in nights) n.day};
    final slept = {
      for (final s in await select(sleep).get())
        if (s.deletedAt == null) s.day: s,
    };
    final zone = (await prefs()).timeZone;
    // zu einer Schätzung ohne Uhrzeiten passt nur der frühe Abend sicher nicht
    bool apart(SleepRow s, WatchNight n) => s.bedAt == null
        ? eveningOnly(bedAtMs: n.bedAtMs, upAtMs: n.upAtMs, timeZone: zone)
        : s.bedAt!.millisecondsSinceEpoch >= n.upAtMs || s.upAt!.millisecondsSinceEpoch <= n.bedAtMs;
    final beside = [
      for (final n in found.nights)
        if (slept[n.day] case final s? when !free.contains(n.day) && apart(s, n)) n,
    ];
    return (nights: nights, naps: await _missingNaps(_withBeside(found.naps, beside)));
  }

  // nur, was sich mit nichts überschneidet, auch nicht mit Gelöschtem
  Future<List<WatchNap>> _missingNaps(List<WatchNap> found) async {
    final nights = <String, List<SleepRow>>{};
    for (final s in await select(sleep).get()) {
      (nights[s.day] ??= []).add(s);
    }
    final zone = (await prefs()).timeZone;
    final known = <String, List<NapRow>>{};
    for (final k in await select(naps).get()) {
      (known[k.day] ??= []).add(k);
    }
    Iterable<int> paused(SleepRow s) => [
      for (final n in found)
        if (n.inPause && _during(n, s.bedAt, s.upAt)) n.minutes,
    ];
    bool there(WatchNap n) => [daysBefore(n.day, 1), n.day, nextDay(n.day)].any(
      (d) =>
          (nights[d]?.any((s) => _during(n, s.bedAt, s.upAt) && !(n.inPause && _besides(s, paused(s)))) ?? false) ||
          (known[d]?.any((k) => _during(n, k.startAt, k.endAt)) ?? false),
    );
    return [
      for (final n in found)
        if (!there(n) && !_guessed(nights[n.day], n.startMs.toInt(), n.endMs.toInt(), zone)) n,
    ];
  }

  // alter Schlaf aus der Datei; gibt zurück, was dazugekommen ist
  Future<OldSleep> saveOldSleep(OldSleep found) => transaction(() async {
    // seit dem Einlesen kann die Uhr etwas gebracht haben
    final missing = await missingSleep(found);
    await saveOldNights(missing.nights);
    final now = DateTime.now();
    await batch(
      (b) => b.insertAll(naps, [
        for (final n in missing.naps) _reported(n, now).copyWith(id: Value(newId()), day: Value(n.day)),
      ]),
    );
    return missing;
  });

  // samt dem, was darin liegt, sonst käme es statt seiner zum Vorschein; gibt zurück, was „Rückgängig“ braucht
  Future<List<String>> dropNap(NapRow nap) => transaction(() async {
    final near = await (select(
      naps,
    )..where((n) => n.deletedAt.isNull() & n.day.isBetweenValues(daysBefore(nap.day, 1), nextDay(nap.day)))).get();
    final ids = [
      for (final n in near)
        if (_meets(n, nap.startAt, nap.endAt)) n.id,
    ];
    await _markNaps(ids, gone: true);
    return ids;
  });

  Future<void> restoreNaps(List<String> ids) => _markNaps(ids, gone: false);

  Future<void> _markNaps(List<String> ids, {required bool gone}) {
    final now = DateTime.now();
    return (update(
      naps,
    )..where((n) => n.id.isIn(ids))).write(NapsCompanion(deletedAt: Value(gone ? now : null), updatedAt: Value(now)));
  }
}
