import 'package:drift/drift.dart';

import '../src/rust/api/plants.dart';
import 'db.dart';

PlantFact plantFact(Plant p) =>
    PlantFact(id: p.id, summerDays: p.summerDays, winterDays: p.winterDays, added: p.addedDay);

PlantMark plantMark(PlantEvent e) => PlantMark(plantId: e.plantId, day: e.day, what: e.what);

extension PlantRows on AppDb {
  Stream<void> get plantChanges => tableUpdates(TableUpdateQuery.onAllTables([plants, plantLog, settings]));

  Future<List<Plant>> livePlants() =>
      (select(plants)
            ..where((p) => p.deletedAt.isNull())
            ..orderBy([(p) => OrderingTerm.asc(p.id)]))
          .get();

  Future<List<PlantEvent>> plantEvents() =>
      (select(plantLog)
            ..where((e) => e.deletedAt.isNull())
            ..orderBy([(e) => OrderingTerm.asc(e.day), (e) => OrderingTerm.asc(e.id)]))
          .get();

  Future<String> addPlant(PlantsCompanion plant, {String? watered}) {
    final id = newId();
    return transaction(() async {
      await into(plants).insert(plant.copyWith(id: Value(id), updatedAt: Value(DateTime.now())));
      if (watered != null) await _note(id, watered, PlantAct.watered);
      if (plant.photo.value case final photo?) await _note(id, plant.addedDay.value, PlantAct.photo, photo: photo);
      return id;
    });
  }

  // ein neues Foto kommt dazu, die älteren bleiben zum Vergleichen
  Future<Future<void> Function()> changePlant(String id, PlantsCompanion fields, String day) => transaction(() async {
    final before = await _plant(id);
    await (update(plants)..where((p) => p.id.equals(id))).write(fields.copyWith(updatedAt: Value(DateTime.now())));
    final shot = switch (fields.photo.value) {
      final photo? when photo != before.photo => await _note(id, day, PlantAct.photo, photo: photo),
      _ => null,
    };
    return () => transaction(() async {
      await update(plants).replace(before.copyWith(updatedAt: DateTime.now()));
      if (shot != null) await _strike([shot]);
    });
  });

  Future<Plant> _plant(String id) => (select(plants)..where((p) => p.id.equals(id))).getSingle();

  Future<void> dropPlant(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(plants)..where((p) => p.id.equals(id))).write(
      PlantsCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  // je Pflanze und Tag ein Eintrag
  Future<Future<void> Function()> markPlants(List<String> ids, String day, PlantAct what) => transaction(() async {
    final there = {for (final e in await _onDay(day, what)) e.plantId};
    final fresh = [
      for (final id in ids)
        if (!there.contains(id)) await _note(id, day, what),
    ];
    return () => _strike(fresh);
  });

  // note null nimmt den Eintrag von heute zurück
  Future<void> noteTrouble(String id, String day, String? note) => transaction(() async {
    await _strike([
      for (final e in await _onDay(day, PlantAct.trouble))
        if (e.plantId == id) e.id,
    ]);
    if (note != null) await _note(id, day, PlantAct.trouble, note: note);
  });

  Future<List<PlantEvent>> _onDay(String day, PlantAct what) =>
      (select(plantLog)..where((e) => e.day.equals(day) & e.what.equalsValue(what) & e.deletedAt.isNull())).get();

  Future<String> _note(String plantId, String day, PlantAct what, {String note = '', String? photo}) async {
    final now = DateTime.now();
    final id = newId();
    await into(plantLog).insert(
      PlantLogCompanion.insert(
        id: id,
        plantId: plantId,
        day: day,
        at: now,
        what: what,
        note: Value(note),
        photo: Value(photo),
        updatedAt: now,
      ),
    );
    return id;
  }

  static const _told = 'plant-photo-told';

  // ob Mika schon gelesen hat, was mit dem Foto verschickt wird
  Future<bool> plantTold() async =>
      (await (select(hintsDismissed)..where((h) => h.what.equals(_told))).get()).isNotEmpty;

  Future<void> notePlantTold() =>
      into(hintsDismissed).insertOnConflictUpdate(HintsDismissedCompanion.insert(day: '9999-12-31', what: _told));

  Future<void> _strike(List<String> events) {
    final now = DateTime.now();
    return (update(
      plantLog,
    )..where((e) => e.id.isIn(events))).write(PlantLogCompanion(deletedAt: Value(now), updatedAt: Value(now)));
  }
}
