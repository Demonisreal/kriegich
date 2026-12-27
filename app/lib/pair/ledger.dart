import 'package:drift/drift.dart';

import '../data/db.dart';
import '../data/pair_tables.dart' show PairState;

export '../data/pair_tables.dart' show PairState;

// sind base und mine verschieden, muss der Datensatz hinaus; leer heißt drüben oder hier gelöscht
extension PairItemState on PairItemRow {
  bool get due => base != mine;

  PairItemRow at({required int version, required String? base, required String? mine}) =>
      copyWith(version: version, base: Value(base), mine: Value(mine));

  PairItemRow own(String? mine) => copyWith(mine: Value(mine));

  PairItemRow on(String? localId) => copyWith(localId: Value(localId), theirTick: localId == null);

  // theirTick ohne eigene Zeile heißt: hier stand schon eine, etwa die für „Nur für mich“
  bool get apart => localId == null && theirTick;

  PairItemRow ticked({required bool byThem, String? buy}) =>
      copyWith(theirTick: byThem, theirBuy: Value(buy ?? theirBuy));
}

// cursor zählt nur bei offenen; so steht er, wenn hier Schlüssel oder Marke fehlten
const _keyless = -1;

extension PairRowState on PairRow {
  bool get keyless => state == PairState.ended && cursor == _keyless;

  PairRow ended({required bool keyless}) => copyWith(state: PairState.ended, label: '', cursor: keyless ? _keyless : 0);
}

// was die App über die Verbindung weiß, ohne Schlüssel und Marke
class PairLedger {
  PairLedger(this._db);

  final AppDb _db;

  Stream<void> get changes => _db.tableUpdates(TableUpdateQuery.onAllTables([_db.pairs, _db.pairItems]));

  // null: nie verbunden oder geschlossen
  Future<PairRow?> pair() =>
      (_db.select(_db.pairs)
            ..where((p) => p.deletedAt.isNull())
            ..orderBy([(p) => OrderingTerm.desc(p.updatedAt)])
            ..limit(1))
          .getSingleOrNull();

  Future<void> save(PairRow pair) =>
      _db.into(_db.pairs).insertOnConflictUpdate(pair.copyWith(updatedAt: DateTime.now()).toCompanion(false));

  // ohne updatedAt, sonst ginge jedes Holen auch in den eigenen Abgleich
  Future<void> moveTo(String id, int cursor) =>
      (_db.update(_db.pairs)..where((p) => p.id.equals(id))).write(PairsCompanion(cursor: Value(cursor)));

  Future<void> drop(String id) async {
    await dropRows();
    final now = DateTime.now();
    await (_db.update(_db.pairs)..where((p) => p.id.equals(id))).write(
      PairsCompanion(label: const Value(''), deletedAt: Value(now), updatedAt: Value(now)),
    );
  }

  Future<void> dropRows() => _db.delete(_db.pairItems).go();

  Future<List<PairItemRow>> rows() => _db.select(_db.pairItems).get();

  Future<PairItemRow?> row(String id) => (_db.select(_db.pairItems)..where((r) => r.id.equals(id))).getSingleOrNull();

  Future<PairItemRow?> linkedTo(String localId) =>
      (_db.select(_db.pairItems)..where((r) => r.localId.equals(localId))).getSingleOrNull();

  // als Companion, sonst blieben auf null gesetzte Spalten stehen
  Future<void> put(PairItemRow row) => _db.into(_db.pairItems).insertOnConflictUpdate(row.toCompanion(false));

  Future<PairItemRow> fresh(String id) async =>
      PairItemRow(id: id, pairId: (await pair())!.id, version: 0, theirTick: false);
}
