import 'package:drift/drift.dart';

import '../features/tasks/task_sym.dart' show medical;
import '../src/rust/api/climb.dart';
import '../src/rust/api/hut.dart';
import '../src/rust/api/plants.dart' show PlantAct;
import 'climb.dart';
import 'db.dart';
import 'money.dart' show realDay;

const _deeds = {
  HutArea.cooking: 'SELECT day AS d FROM pots WHERE deleted_at IS NULL',
  HutArea.bath: 'SELECT day AS d FROM bath_rounds WHERE deleted_at IS NULL',
  HutArea.plants: 'SELECT day AS d FROM plant_log WHERE deleted_at IS NULL AND what IN (?3, ?4)',
  HutArea.activity:
      'SELECT day AS d FROM idea_log WHERE deleted_at IS NULL '
      'UNION SELECT day FROM activity_log WHERE deleted_at IS NULL',
  HutArea.outdoors: 'SELECT day AS d FROM walks WHERE deleted_at IS NULL',
  HutArea.learning: 'SELECT read_day AS d FROM morsels WHERE deleted_at IS NULL',
  HutArea.shopping: 'SELECT day AS d FROM purchases WHERE deleted_at IS NULL',
  HutArea.movie: 'SELECT day AS d FROM watched WHERE deleted_at IS NULL',
};

final _bodily = RegExp(
  r'(?<!\p{L})(insulin\p{L}*|spritzen|\p{L}*spritze|'
  r'blut(druck|zucker|sauerstoff)\p{L}*|(zucker|temperatur) messen|zuckerwerte?|(ruhe)?puls|fieber|körpertemperatur|'
  r'stimmung(s(tagebuch|protokoll|kurve|eintrag))?|symptom\p{L}*|\p{L}*schmerz\p{L}*|migräne\p{L}*|'
  r'(körper)?gewicht|wiegen|auf die waage|bmi|bauchumfang)(?!\p{L})',
  caseSensitive: false,
  unicode: true,
);

extension HutData on AppDb {
  Stream<void> get hutChanges => tableUpdates(
    TableUpdateQuery.onAllTables([
      settings,
      tasks,
      completions,
      pots,
      bathRounds,
      plantLog,
      ideaLog,
      activityLog,
      walks,
      morsels,
      purchases,
      watched,
      climbDays,
      hutDays,
      hutPicks,
    ]),
  );

  Future<GoalBook> hutBook() async {
    // mehr als drei zählt kein Tag
    final days = await realDays('SELECT day, hands FROM hut_days WHERE hands BETWEEN 0 AND 3 ORDER BY day');
    final picks = await realDays(
      'SELECT day, part, at_hands FROM hut_picks WHERE at_hands BETWEEN 0 AND $maxCount ORDER BY seq',
    );
    return GoalBook(
      days: [for (final d in days) TallyDay(day: d.read('day'), count: d.read('hands'))],
      picks: [for (final p in picks) GoalPick(goal: p.read('part'), at: p.read('at_hands'), on_: p.read('day'))],
    );
  }

  Future<int> countHands(String today) => transaction(() async {
    final counted = (await hutBook()).days;
    final saved = {for (final d in counted) d.day: d.count};
    final TallySpan(:from, :to) = hutSpan(today: today, days: counted);
    final areas = await _areasBetween(from, to);
    final steps = {
      for (final d in (await climbBook()).days)
        if (d.day.compareTo(from) >= 0 && d.day.compareTo(to) <= 0) d.day: d.count,
    };
    int hands(String day) => hutHands(areas: [...?areas[day]], steps: steps[day] ?? 0);
    final now = DateTime.now();
    for (final day in {today, ...areas.keys.where((d) => realDay(d) != null), ...steps.keys}) {
      final fresh = hands(day);
      final old = saved[day];
      if (old == null ? fresh == 0 && day != today : fresh <= old) continue;
      await into(hutDays).insertOnConflictUpdate(HutDaysCompanion.insert(day: day, hands: fresh, updatedAt: now));
    }
    return hands(today);
  });

  Future<Map<String, Set<HutArea>>> _areasBetween(String from, String to) async {
    final deeds = await customSelect(
      [
        for (final MapEntry(key: area, value: days) in _deeds.entries)
          "SELECT '${area.name}' AS area, d FROM ($days) WHERE d BETWEEN ?1 AND ?2",
      ].join(' UNION '),
      variables: [
        for (final bound in [from, to, PlantAct.watered.name, PlantAct.moist.name]) Variable.withString(bound),
      ],
    ).get();
    final ticks =
        await (select(completions).join([innerJoin(tasks, tasks.id.equalsExp(completions.taskId))])..where(
              completions.deletedAt.isNull() &
                  completions.localDay.isBetweenValues(from, to) &
                  tasks.homework.equals(false),
            ))
            .get();
    final areas = <String, Set<HutArea>>{};
    for (final row in deeds) {
      (areas[row.read<String>('d')] ??= {}).add(HutArea.values.byName(row.read<String>('area')));
    }
    for (final row in ticks) {
      final title = row.readTable(tasks).title;
      if (medical(title) || _bodily.hasMatch(title)) continue;
      (areas[row.readTable(completions).localDay] ??= {}).add(HutArea.tasks);
    }
    return areas;
  }

  Future<void> chooseHutPart(String part, String today) => transaction(() async {
    final book = await hutBook();
    if (hutNow(book: book).building == part) return;
    final pick = hutChoose(book: book, part_: part, today: today);
    if (pick == null) return;
    final last = hutPicks.seq.max();
    final seq = await (selectOnly(hutPicks)..addColumns([last])).map((row) => row.read(last)).getSingle();
    await into(hutPicks).insert(
      HutPicksCompanion.insert(
        seq: Value((seq ?? 0) + 1),
        part: pick.goal,
        atHands: pick.at,
        day: pick.on_,
        updatedAt: DateTime.now(),
      ),
    );
  });
}
