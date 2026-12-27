import 'dart:convert';

import 'package:drift/drift.dart';

import '../src/rust/api/food.dart' show nameKey;
import '../src/rust/api/health.dart';
import 'db.dart';
import 'photo_files.dart' show PhotoRows, healthPaths;

typedef Undo = Future<void> Function();

typedef LabLine = ({String name, String raw, String unit, String refLow, String refHigh});

typedef LabRow = ({LabReport report, LabValue value});

// preset wie in checkupKinds, ohne zählt der Titel
typedef Booster = ({String title, String? preset, String day});

typedef MedMark = ({String day, Med med, DoseChange? change, bool stopped});

CheckupFact checkupFact(Checkup c) =>
    CheckupFact(id: c.id, last: c.lastDay, months: c.months, next: c.nextDay, quietUntil: c.quietUntil);

extension HealthRows on AppDb {
  Stream<void> get healthChanges => tableUpdates(
    TableUpdateQuery.onAllTables([checkups, labReports, labValues, shots, findings, settings, meds, doseChanges]),
  );

  Future<List<Checkup>> liveCheckups() => (select(checkups)..orderBy([(c) => OrderingTerm.asc(c.id)])).get();

  Future<Checkup?> checkupLike(String preset) =>
      (select(checkups)
            ..where((c) => c.preset.equals(preset))
            ..limit(1))
          .getSingleOrNull();

  Future<Undo> addCheckup(CheckupsCompanion fields) async {
    final id = newId();
    await into(checkups).insert(fields.copyWith(id: Value(id), updatedAt: Value(DateTime.now())));
    return () => (delete(checkups)..where((c) => c.id.equals(id))).go();
  }

  // zurück kommt die ganze Zeile, samt Ruhe und nächstem Datum
  Future<Undo> changeCheckup(String id, CheckupsCompanion fields) => transaction(() async {
    final before = await (select(checkups)..where((c) => c.id.equals(id))).getSingle();
    await (update(checkups)..where((c) => c.id.equals(id))).write(fields.copyWith(updatedAt: Value(DateTime.now())));
    return () => update(checkups).replace(before.copyWith(updatedAt: DateTime.now()));
  });

  Future<Undo> wasThere(String id, String day) => changeCheckup(
    id,
    CheckupsCompanion(lastDay: Value(day), nextDay: const Value(null), quietUntil: const Value(null)),
  );

  Future<Undo> quietCheckup(String id, String until) => changeCheckup(id, CheckupsCompanion(quietUntil: Value(until)));

  // gleich wirklich weg, für „Rückgängig“ bleibt die Zeile nur im Speicher
  Future<Undo> dropCheckup(String id) => transaction(() async {
    final row = checkups.id.equals(id);
    final before = await (select(checkups)..where((_) => row)).getSingle();
    await (delete(checkups)..where((_) => row)).go();
    return () => into(checkups).insert(before.copyWith(updatedAt: DateTime.now()));
  });

  // ob außer der Vorsorge etwas in der Akte steht
  Future<bool> healthNoted() async => (await customSelect(
    'SELECT EXISTS (SELECT 1 FROM lab_reports) OR EXISTS (SELECT 1 FROM shots) OR EXISTS (SELECT 1 FROM findings) AS n',
    readsFrom: {labReports, shots, findings},
  ).getSingle()).read<bool>('n');

  // neueste zuerst, an einem Tag in der Reihenfolge der Befunde
  Future<List<LabRow>> labRows() async {
    final rows = select(labValues).join([innerJoin(labReports, labReports.id.equalsExp(labValues.reportId))])
      ..orderBy([
        OrderingTerm.desc(labReports.day),
        OrderingTerm.asc(labReports.id),
        OrderingTerm.asc(labValues.position),
      ]);
    return [for (final r in await rows.get()) (report: r.readTable(labReports), value: r.readTable(labValues))];
  }

  Future<List<LabValue>> _valuesOf(String reportId) =>
      (select(labValues)
            ..where((v) => v.reportId.equals(reportId))
            ..orderBy([(v) => OrderingTerm.asc(v.position)]))
          .get();

  Future<void> _putLab(LabReport report, List<LabValue> values) async {
    await _wipeLab(report.id);
    await into(labReports).insert(report);
    await batch((b) => b.insertAll(labValues, values));
  }

  Future<void> _wipeLab(String id) async {
    await (delete(labValues)..where((v) => v.reportId.equals(id))).go();
    await (delete(labReports)..where((r) => r.id.equals(id))).go();
  }

  Future<Undo> _undoLab(String id) async {
    final before = await (select(labReports)..where((r) => r.id.equals(id))).getSingleOrNull();
    final values = await _valuesOf(id);
    return () => transaction(() => before == null ? _wipeLab(id) : _putLab(before, values));
  }

  Future<Undo> saveLab({
    String? id,
    required String day,
    required String lab,
    required String note,
    required List<LabLine> lines,
  }) => transaction(() async {
    final reportId = id ?? newId();
    final undo = await _undoLab(reportId);
    final now = DateTime.now();
    await _putLab(LabReport(id: reportId, day: day, lab: lab, note: note, updatedAt: now), [
      for (final (i, l) in lines.indexed)
        if (reading(raw: l.raw) case final read)
          LabValue(
            id: newId(),
            reportId: reportId,
            position: i,
            name: l.name,
            raw: l.raw,
            value: read.value,
            sign: read.sign,
            unit: l.unit,
            refLow: l.refLow,
            refHigh: l.refHigh,
            updatedAt: now,
          ),
    ]);
    return undo;
  });

  Future<Undo> dropLab(String id) => transaction(() async {
    final undo = await _undoLab(id);
    await _wipeLab(id);
    return undo;
  });

  Future<List<Shot>> liveShots() =>
      (select(shots)..orderBy([(s) => OrderingTerm.desc(s.day), (s) => OrderingTerm.desc(s.id)])).get();

  Future<Undo> saveShot({String? id, required String name, required String day, Booster? booster}) =>
      transaction(() async {
        final shotId = id ?? newId();
        final before = await (select(shots)..where((s) => s.id.equals(shotId))).getSingleOrNull();
        await into(shots).insertOnConflictUpdate(Shot(id: shotId, name: name, day: day, updatedAt: DateTime.now()));
        final back = booster == null ? null : await _boost(booster, day);
        return () => transaction(() async {
          await back?.call();
          before == null ? await _wipeShot(shotId) : await update(shots).replace(before);
        });
      });

  // was schon in der Vorsorge steht, wird geändert, sonst stünde dieselbe Impfung zweimal da
  Future<Checkup?> boosterOf(String title, String? preset) async => sameBooster(await liveCheckups(), title, preset);

  Future<Undo> _boost(Booster booster, String shotDay) async {
    final there = await boosterOf(booster.title, booster.preset);
    if (there == null) {
      return addCheckup(
        CheckupsCompanion(
          title: Value(booster.title),
          preset: Value(booster.preset),
          lastDay: Value(shotDay),
          nextDay: Value(booster.day),
        ),
      );
    }
    final last = there.lastDay;
    return changeCheckup(
      there.id,
      CheckupsCompanion(
        lastDay: Value(last != null && last.compareTo(shotDay) > 0 ? last : shotDay),
        nextDay: Value(booster.day),
        quietUntil: const Value(null),
      ),
    );
  }

  Future<void> _wipeShot(String id) => (delete(shots)..where((s) => s.id.equals(id))).go();

  Future<Undo> dropShot(String id) => transaction(() async {
    final before = await (select(shots)..where((s) => s.id.equals(id))).getSingle();
    await _wipeShot(id);
    return () => into(shots).insert(before);
  });

  Future<List<Finding>> liveFindings() =>
      (select(findings)..orderBy([(f) => OrderingTerm.desc(f.day), (f) => OrderingTerm.desc(f.id)])).get();

  Future<Undo> saveFinding({
    String? id,
    required String day,
    required String title,
    required String place,
    required String note,
    required List<String> photos,
  }) => transaction(() async {
    final findingId = id ?? newId();
    final before = await (select(findings)..where((f) => f.id.equals(findingId))).getSingleOrNull();
    await into(findings).insertOnConflictUpdate(
      Finding(
        id: findingId,
        day: day,
        title: title,
        place: place,
        note: note,
        photos: jsonEncode(photos),
        updatedAt: DateTime.now(),
      ),
    );
    return () async {
      before == null ? await _wipeFinding(findingId) : await update(findings).replace(before);
      await dropLoose(photos);
    };
  });

  Future<void> _wipeFinding(String id) => (delete(findings)..where((f) => f.id.equals(id))).go();

  // die Fotos bleiben für „Rückgängig“ liegen, bis dropLoose sie holt
  Future<Undo> dropFinding(String id) => transaction(() async {
    final before = await (select(findings)..where((f) => f.id.equals(id))).getSingle();
    await _wipeFinding(id);
    return () => into(findings).insert(before);
  });

  Future<void> dropLoose(Iterable<String> paths) async {
    final used = {for (final f in await liveFindings()) ...findingPhotos(f)};
    await dropPhotos(paths.toSet().difference(used));
  }

  // nur gelesen; ein Umstellen ohne Pause ist weder Ende noch Anfang
  Future<List<MedMark>> medMarks() async {
    final all = {for (final m in await select(meds).get()) m.id: m};
    final goesOn = {
      for (final m in all.values)
        if (all[m.restartOf]?.deletedDay == m.startDay) m.restartOf,
    };
    final changes = await (select(doseChanges)..where((c) => c.deletedAt.isNull())).get();
    return [
      for (final m in all.values) ...[
        if (all[m.restartOf]?.deletedDay != m.startDay) (day: m.startDay, med: m, change: null, stopped: false),
        if (m.deletedDay case final day? when !goesOn.contains(m.id)) (day: day, med: m, change: null, stopped: true),
      ],
      for (final c in changes) (day: c.day, med: all[c.medId]!, change: c, stopped: false),
    ]..sort((a, b) => a.day.compareTo(b.day));
  }
}

Checkup? sameBooster(List<Checkup> all, String title, String? preset) {
  if (preset != null) return all.where((c) => c.preset == preset).firstOrNull;
  final key = nameKey(name: title);
  return all.where((c) => c.preset == null && nameKey(name: c.title) == key).firstOrNull;
}

List<String> findingPhotos(Finding f) => healthPaths(f.photos);
