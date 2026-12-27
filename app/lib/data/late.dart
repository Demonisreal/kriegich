import 'package:drift/drift.dart';

import '../features/today/today.dart' show daysBefore;
import '../src/rust/api/late.dart' show daySpan, plannedAt;
import '../src/rust/api/motivation.dart' show Intake;
import '../src/rust/api/tag.dart' show dayAt;
import 'db.dart';

// erst an einem späteren App-Tag abgehakt, doneAt sagt dann nicht, wann es war
bool enteredLater(Completion c, int dayStartMin) =>
    dayAt(atMs: c.doneAt.millisecondsSinceEpoch, timeZone: c.timeZone, dayStartMin: dayStartMin).compareTo(c.localDay) >
    0;

// spätestens dann war es getan
int doneByMs(Completion c, int dayStartMin) => enteredLater(c, dayStartMin)
    ? daySpan(day: c.localDay, timeZone: c.timeZone, dayStartMin: dayStartMin).$2.toInt()
    : c.doneAt.millisecondsSinceEpoch;

// there: stand schon da, dann darf „Rückgängig“ es nicht wegnehmen
enum LateEntry { written, there, newDay }

Intake intakeFact(IntakeRow t, Setting p) => Intake(
  day: t.localDay,
  slotMin: t.slotMin,
  amount: t.amount,
  takenAtMs: t.takenAt.millisecondsSinceEpoch,
  spanMs: t.timeKnown ? null : daySpan(day: t.localDay, timeZone: p.timeZone, dayStartMin: p.dayStartMin),
);

extension LateRows on AppDb {
  Future<LateEntry> completeYesterday(String taskId, String day) => transaction(() async {
    if (!await _isYesterday(day)) return LateEntry.newDay;
    final live = select(completions)
      ..where((c) => c.taskId.equals(taskId) & c.localDay.equals(day) & c.deletedAt.isNull());
    // sonst überschriebe es den Zeitpunkt eines Hakens, der gestern gesetzt wurde
    if ((await live.get()).isNotEmpty) return LateEntry.there;
    await complete(taskId, day, (await prefs()).timeZone);
    return LateEntry.written;
  });

  // die Seite kann über die Tagesgrenze offen bleiben
  Future<bool> _isYesterday(String day) async => daysBefore(await today(), 1) == day;

  // die letzte Zählung, wenn sie an diesem App-Tag war; dann ist offen, ob die Einnahme davor lag
  Future<MedCount?> countOn(String medId, String day) async {
    final p = await prefs();
    final last =
        await (select(medCounts)
              ..where((c) => c.medId.equals(medId) & c.deletedAt.isNull())
              ..orderBy([(c) => OrderingTerm.desc(c.countedAt)])
              ..limit(1))
            .getSingleOrNull();
    if (last == null) return null;
    final (from, to) = daySpan(day: day, timeZone: p.timeZone, dayStartMin: p.dayStartMin);
    final at = last.countedAt.millisecondsSinceEpoch;
    return from.toInt() <= at && at < to.toInt() ? last : null;
  }

  // ohne Zählung an dem Tag gilt für den Bestand die geplante Zeit, sonst die Antwort auf „Vor oder nach dem Zählen“
  Future<(LateEntry, String?)> takeLate(
    String medId,
    String day,
    int slotMin,
    double amount, {
    MedCount? count,
    bool afterCount = false,
  }) => transaction(() async {
    if (!await _isYesterday(day)) return (LateEntry.newDay, null);
    final there = select(intakes)
      ..where((t) => t.medId.equals(medId) & t.localDay.equals(day) & t.slotMin.equals(slotMin) & t.deletedAt.isNull());
    if ((await there.get()).isNotEmpty) return (LateEntry.there, null);
    final p = await prefs();
    final at = switch (count) {
      null => DateTime.fromMillisecondsSinceEpoch(
        plannedAt(
          day: day,
          slotMin: slotMin,
          quietToMin: p.quietToMin,
          timeZone: p.timeZone,
          dayStartMin: p.dayStartMin,
        ).toInt(),
      ),
      MedCount(:final countedAt) => countedAt.add(Duration(seconds: afterCount ? 1 : -1)),
    };
    final id = newId();
    await into(intakes).insert(
      IntakesCompanion.insert(
        id: id,
        medId: medId,
        localDay: day,
        slotMin: slotMin,
        amount: amount,
        takenAt: at,
        timeKnown: const Value(false),
        updatedAt: DateTime.now(),
      ),
    );
    return (LateEntry.written, id);
  });
}
