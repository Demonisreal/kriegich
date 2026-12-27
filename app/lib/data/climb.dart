import 'package:drift/drift.dart';

import '../features/today/today.dart' show daysBefore;
import '../src/rust/api/climb.dart';
import '../src/rust/api/tag.dart' show dayAt;
import 'db.dart';
import 'key.dart';
import 'money.dart' show realDay;
import 'walks.dart';

// länger als jede Verschiebung zwischen zwei Zeitzonen und ein ganzer Kalendertag dazu
const wholeDay = Duration(hours: 50);

// mehr passt nicht durch die Brücke, und aus -1 macht sie genau das
const maxCount = 0xffffffff;

// stand die Uhr bei der Wahl vor, zählt es trotzdem ab heute
String climbFirst(String firstPick, String today) => firstPick.compareTo(today) > 0 ? today : firstPick;

List<ClimbWalk> climbWalks(List<Walk> walks) => [
  for (final w in walks) ClimbWalk(startedMs: w.startedAt.millisecondsSinceEpoch, timeZone: w.zone, line: w.line),
];

extension ClimbDb on AppDb {
  Stream<void> get climbChanges => tableUpdates(TableUpdateQuery.onAllTables([climbDays, climbPicks, walks, settings]));

  Future<GoalBook> climbBook() => transaction(() async {
    final days = await realDays('SELECT day, steps FROM climb_days WHERE steps BETWEEN 0 AND $maxCount ORDER BY day');
    final picks = await realDays(
      'SELECT day, peak, at_m FROM climb_picks WHERE at_m BETWEEN 0 AND $maxCount ORDER BY seq',
    );
    return GoalBook(
      days: [for (final d in days) TallyDay(day: d.read('day'), count: d.read('steps'))],
      picks: [for (final p in picks) GoalPick(goal: p.read('peak'), at: p.read('at_m'), on_: p.read('day'))],
    );
  });

  // eine kaputte Sicherung bringt auch Tage mit, die es nicht gibt
  Future<List<QueryRow>> realDays(String sql) async => [
    for (final row in await customSelect(sql).get())
      if (realDay(row.read('day')) != null) row,
  ];

  // Gleiches und Kleineres bleibt ungeschrieben, sonst gliche der Server jeden Tag neu ab
  Future<void> saveClimbDays(List<TallyDay> counted) => transaction(() async {
    final saved = (await climbBook()).days;
    final before = saved.toSet();
    final now = DateTime.now();
    for (final d in climbLarger(a: saved, b: counted)) {
      if (before.contains(d)) continue;
      await into(climbDays)
          .insertOnConflictUpdate(ClimbDaysCompanion.insert(day: d.day, steps: d.count, updatedAt: now));
    }
  });

  Future<String?> climbStart(String today) async {
    final first = (await climbBook()).picks.firstOrNull?.on_;
    if (first == null) return null;
    final seen = await readPickAhead();
    if (first.compareTo(today) <= 0) {
      if (seen != null) await writePickAhead(null);
      return first;
    }
    if (seen == null || seen.compareTo(today) > 0) {
      await writePickAhead(today);
      return null;
    }
    if (seen.compareTo(daysBefore(today, 2)) > 0) return null;
    await (update(climbPicks)..where((p) => p.day.isBiggerThanValue(today))).write(
      ClimbPicksCompanion(day: Value(seen), updatedAt: Value(DateTime.now())),
    );
    await writePickAhead(null);
    return seen;
  }

  // beim ersten Mal alle seit der ersten Wahl, danach ab dem ältesten, der dazukam oder zurückgeholt wurde
  Future<void> countWalks({required String firstPick, required String today}) async {
    final span = climbSpan(today: today, lastRead: daysBefore(firstPick, 30), firstPick: firstPick)!;
    final known = await readCounted();
    final (:fresh, :stand) = await _uncounted(known);
    if (fresh == null) return;
    final walks = await liveWalks(since: fresh.subtract(wholeDay));
    if (walks.isEmpty) return;
    final counted = climbWalks(walks);
    await saveClimbDays(await climbDaySteps(counted: const [], walks: counted, span: span));
    // einer von morgen ist noch nicht gezählt, bis dahin bleibt der alte Stand
    final ahead = counted.any(
      (w) => dayAt(atMs: w.startedMs, timeZone: w.timeZone, dayStartMin: 0).compareTo(today) > 0,
    );
    if (stand != known && !ahead) writeCounted(stand).ignore();
  }

  // nach Zeile und nach Zeit: bei verstellter Uhr stimmt nur das eine, nach dem Zurückholen nur das andere
  Future<({DateTime? fresh, String stand})> _uncounted(String? known) async {
    final [row, at] = switch (known?.split(' ')) {
      [final row, final at] => [int.parse(row), int.parse(at)],
      _ => [0, 0],
    };
    final (oldest, lastRow, lastAt) = (walks.startedAt.min(), walks.rowId.max(), walks.updatedAt.max());
    final since = DateTime.fromMillisecondsSinceEpoch(at);
    final fresh = selectOnly(walks)
      ..addColumns([oldest])
      ..where(
        walks.deletedAt.isNull() & (walks.rowId.isBiggerThanValue(row) | walks.updatedAt.isBiggerOrEqualValue(since)),
      );
    return transaction(() async {
      final all = await (selectOnly(walks)..addColumns([lastRow, lastAt])).getSingle();
      return (
        fresh: (await fresh.getSingle()).read(oldest),
        stand: '${all.read(lastRow) ?? 0} ${all.read(lastAt)?.millisecondsSinceEpoch ?? 0}',
      );
    });
  }

  // false: schon oben gewesen, und andere warten noch
  Future<bool> choosePeak(List<Peak> peaks, String peak, {required String today}) => transaction(() async {
    final book = await climbBook();
    if (climbNow(peaks: peaks, book: book).now case final now? when now.peak == peak && !now.top) return true;
    final pick = climbChoose(peaks: peaks, book: book, peak: peak, today: today);
    if (pick == null) return false;
    await into(climbPicks).insert(
      ClimbPicksCompanion.insert(
        seq: Value(await _lastSeq() + 1),
        peak: pick.goal,
        atM: pick.at,
        day: pick.on_,
        updatedAt: DateTime.now(),
      ),
    );
    return true;
  });

  Future<int> _lastSeq() async {
    final last = climbPicks.seq.max();
    return (await (selectOnly(climbPicks)..addColumns([last])).getSingle()).read(last) ?? 0;
  }
}
