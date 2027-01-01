import 'package:drift/drift.dart';

import '../src/rust/api/cabinet.dart';
import 'cabinet_tables.dart';
import 'db.dart';
import 'health.dart' show Undo;
import 'money.dart' show realDay;

export '../src/rust/api/cabinet.dart' show CabinetBasic, CabinetKind, CabinetShelf;
export 'cabinet_tables.dart' show CabinetPlace;

typedef CabinetEntry = ({CabinetKind kind, String name, CabinetPlace? place, String placeName, String? expires});

const _quiet = 'cabinet-row';

// eine beschädigte Sicherung kann „2027-13“ bringen
String? realMonth(String? month) => realDay('$month-01') == null ? null : month;

List<CabinetItem> cabinetFacts(List<CabinetRow> rows) => [
  for (final r in rows) CabinetItem(id: r.id, name: r.name, kind: r.kind, expires: r.expires, missing: r.missing),
];

extension CabinetDb on AppDb {
  Stream<void> get cabinetChanges => tableUpdates(TableUpdateQuery.onAllTables([cabinetItems, settings]));

  Future<List<CabinetRow>> liveCabinet() => (select(cabinetItems)..where((c) => c.deletedAt.isNull())).get();

  // auch Weggeworfenes und auch bei ausgeschaltetem Bereich
  Future<List<String>> hiddenCabinet() async =>
      cabinetHidden(names: [for (final c in await select(cabinetItems).get()) c.name]);

  Future<Undo> saveCabinet(CabinetEntry entry, {CabinetRow? before}) => transaction(() async {
    final id = before?.id ?? newId();
    await into(cabinetItems).insertOnConflictUpdate(
      CabinetItemsCompanion.insert(
        id: id,
        kind: entry.kind,
        name: entry.name,
        place: Value(entry.place),
        placeName: Value(entry.placeName),
        expires: Value(entry.expires),
        missing: const Value(false),
        updatedAt: DateTime.now(),
      ),
    );
    final day = await today();
    final keeps = cabinetKeeps(expires: entry.expires, today: day);
    if (keeps.over) await quietCabinet(day);
    if (before != null) return () => _putBack([before]);
    // ganz weg, sonst bliebe ein Tippfehler für immer gesperrt
    return () => (delete(cabinetItems)..where((c) => c.id.equals(id))).go();
  });

  Future<Undo> dropCabinet(List<CabinetRow> rows) async {
    final now = DateTime.now();
    await (update(cabinetItems)..where((c) => c.id.isIn([for (final r in rows) r.id]))).write(
      CabinetItemsCompanion(deletedAt: Value(now), updatedAt: Value(now)),
    );
    return () => _putBack(rows);
  }

  Future<Undo> missCabinet(CabinetRow row) async {
    await (update(cabinetItems)..where((c) => c.id.equals(row.id))).write(
      CabinetItemsCompanion(missing: const Value(true), expires: const Value(null), updatedAt: Value(DateTime.now())),
    );
    return () => _putBack([row]);
  }

  // mit neuer Zeit, sonst gälte beim Einspielen wieder der Stand dazwischen
  Future<void> _putBack(List<CabinetRow> rows) => transaction(() async {
    final now = DateTime.now();
    for (final r in rows) {
      // false schreibt auch die leeren Spalten zurück
      await into(cabinetItems).insertOnConflictUpdate(r.copyWith(updatedAt: now).toCompanion(false));
    }
  });

  Future<bool> cabinetSpeaks(String day) async {
    if (!(await prefs()).cabinetOn) return false;
    final quiet = await (select(hintsDismissed)..where((h) => h.what.equals(_quiet))).getSingleOrNull();
    return cabinetSpeaksUp(items: cabinetFacts(await liveCabinet()), today: day, quietUntil: quiet?.day);
  }

  Future<({String until, Undo undo})> quietCabinet(String day) => transaction(() async {
    final until = cabinetQuietUntil(today: day);
    Future<void> speak() => (delete(hintsDismissed)..where((h) => h.what.equals(_quiet))).go();
    await speak();
    await into(hintsDismissed).insert(HintsDismissedCompanion.insert(day: until, what: _quiet));
    return (until: until, undo: speak);
  });

  // nimmt mit Absicht keinen Text, so kommt kein Mittel auf die Einkaufsliste
  Future<Undo?> listBasic(CabinetBasic basic) =>
      putOnList([(name: cabinetWord(basic: basic), amount: null, unit: null, kind: GroceryKind.household, line: null)]);
}
