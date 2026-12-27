import 'package:drift/drift.dart';

import '../src/rust/api/tag.dart' show dayAt;
import '../src/rust/api/walks.dart' show NewWalk;
import 'db.dart';

extension WalkStore on AppDb {
  Stream<void> get walkChanges => tableUpdates(TableUpdateQuery.onAllTables([walks, settings]));

  // der letzte zuletzt
  Future<List<Walk>> liveWalks({DateTime? since}) =>
      (select(walks)
            ..where((w) => w.deletedAt.isNull())
            ..where((w) => since == null ? const Constant(true) : w.startedAt.isBiggerOrEqualValue(since))
            ..orderBy([(w) => OrderingTerm.asc(w.startedAt), (w) => OrderingTerm.asc(w.id)]))
          .get();

  Future<bool> anyWalk() async =>
      await (select(walks)
            ..where((w) => w.deletedAt.isNull())
            ..limit(1))
          .getSingleOrNull() !=
      null;

  // auch gelöschte, deren Linie noch dasteht
  Future<bool> anyLine() async =>
      await (select(walks)
            ..where((w) => w.line.equals('[]').not())
            ..limit(1))
          .getSingleOrNull() !=
      null;

  // eine vorhandene Zeile bleibt, wie sie ist, auch eine gelöschte
  Future<void> addWalk(String id, NewWalk walk, {bool partial = false}) => transaction(() async {
    final Setting(:timeZone, :dayStartMin) = await prefs();
    await into(walks).insert(
      WalksCompanion.insert(
        id: id,
        day: dayAt(atMs: walk.startedMs, timeZone: timeZone, dayStartMin: dayStartMin),
        startedAt: DateTime.fromMillisecondsSinceEpoch(walk.startedMs),
        zone: Value(timeZone),
        line: walk.line,
        partial: Value(partial),
        updatedAt: DateTime.now(),
      ),
      mode: InsertMode.insertOrIgnore,
    );
  });

  Future<void> deleteWalk(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(walks)..where((w) => w.id.equals(id))).write(
      WalksCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  // nach einem Tag ist nur noch die Marke da, sie hält eine liegen gebliebene Rohdatei ab
  Future<void> emptyOld(DateTime now) =>
      (update(walks)..where(
            (w) => w.deletedAt.isSmallerThanValue(now.subtract(const Duration(days: 1))) & w.line.equals('[]').not(),
          ))
          .write(const WalksCompanion(line: Value('[]')));

  // wirklich weg, auch weich gelöschte
  Future<void> wipeWalks() => delete(walks).go();
}
