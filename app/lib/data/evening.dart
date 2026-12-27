import 'package:drift/drift.dart';

import 'db.dart';
import 'money.dart' show Undo;

extension EveningData on AppDb {
  // der zuletzt gemerkte Titel dieses Tages
  Future<WatchedRow?> runningOn(String day) =>
      (select(watched)
            ..where((w) => w.deletedAt.isNull() & w.day.equals(day))
            ..orderBy([(w) => OrderingTerm.desc(w.updatedAt), (w) => OrderingTerm.desc(w.rowId)])
            ..limit(1))
          .getSingleOrNull();

  Future<Undo> addWatched(String day, {required String itemId, required String title, String? series}) async {
    final old =
        await (select(watched)
              ..where((w) => w.deletedAt.isNull() & w.day.equals(day) & w.itemId.equals(itemId))
              ..limit(1))
            .getSingleOrNull();
    if (old != null) {
      await _touch(old.id, DateTime.now());
      return () => _touch(old.id, old.updatedAt);
    }
    final id = newId();
    await into(watched).insert(
      WatchedCompanion.insert(
        id: id,
        day: day,
        title: title,
        series: Value(series),
        itemId: itemId,
        updatedAt: DateTime.now(),
      ),
    );
    return () => _setGone(id, true);
  }

  Future<void> _touch(String id, DateTime at) =>
      (update(watched)..where((w) => w.id.equals(id))).write(WatchedCompanion(updatedAt: Value(at)));

  Future<Undo> dropWatched(String id) async {
    await _setGone(id, true);
    return () => _setGone(id, false);
  }

  Future<void> _setGone(String id, bool gone) {
    final now = DateTime.now();
    return (update(watched)..where((w) => w.id.equals(id))).write(
      WatchedCompanion(deletedAt: Value(gone ? now : null), updatedAt: Value(now)),
    );
  }
}
