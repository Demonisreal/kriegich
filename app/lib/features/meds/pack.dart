import '../../src/rust/api/motivation.dart';

// size ist null, solange die Packungsgröße nicht bekannt ist
typedef Rest = ({double left, double? size});

// null, wenn die Zählung nichts mehr über die neue Packung sagt
Future<Rest?> restOf(MedFacts med, DateTime now) async {
  final since = med.strengthSinceMs;
  final counts = [
    for (final c in med.counts)
      if (since == null || c.countedAtMs > since) c,
  ]..sort((a, b) => a.countedAtMs.compareTo(b.countedAtMs));
  if (counts.isEmpty) return null;
  final left = await piecesLeft(med: med, nowMs: now.millisecondsSinceEpoch);
  // unter null stimmt die Zählung nicht mehr
  if (left == null || left < 0) return null;

  // null steht für eine Zählung, die nicht sicher eine neue Packung war
  final added = <double?>[counts.first.amount];
  for (final (i, count) in counts.indexed.skip(1)) {
    final before = await piecesLeft(med: _countedTo(med, counts.take(i)), nowMs: count.countedAtMs);
    final sure = before != null && before >= 0 && count.amount - before > before;
    added.add(sure ? count.amount - before : null);
  }
  // die Größe kann gewechselt haben, darum müssen die letzten beiden gleich sein
  final known = added.length > 1 && added.last == added[added.length - 2];
  return (left: left, size: known ? added.last : null);
}

MedFacts _countedTo(MedFacts med, Iterable<Count> counts) => MedFacts(
  id: med.id,
  startDay: med.startDay,
  deletedDay: med.deletedDay,
  slots: med.slots,
  intakes: med.intakes,
  counts: [...counts],
  doseChanges: med.doseChanges,
  strengthSinceMs: med.strengthSinceMs,
  perIntake: med.perIntake,
  warnDays: med.warnDays,
  restartOf: med.restartOf,
  asNeeded: med.asNeeded,
  maxIn24H: med.maxIn24H,
);
