import 'dart:io';

import 'package:drift/drift.dart';

import '../walk/walk.dart' show Fix;
import 'db.dart';
import 'health.dart' show Undo;
import 'photo_files.dart';

// was beim Abhaken dazukommt; none hakt ohne Nachweis ab
class ProofDraft {
  const ProofDraft._(this.kind, {this.note, this.photo, this.minutes, this.placeId});

  factory ProofDraft.note(String typed) {
    final note = typed.trim();
    return note.isEmpty ? none : ProofDraft._(Proof.note, note: note);
  }

  const ProofDraft.photo(String path) : this._(Proof.photo, photo: path);

  const ProofDraft.timer(int minutes) : this._(Proof.timer, minutes: minutes);

  const ProofDraft.place(String id) : this._(Proof.place, placeId: id);

  static const none = ProofDraft._(Proof.none);

  final Proof kind;
  final String? note;
  final String? photo;
  final int? minutes;
  final String? placeId;
}

extension ProofsDb on AppDb {
  // nur lebende, sonst ginge eine gelöschte Zeile noch einmal in den Abgleich
  Future<void> dropProof(String taskId, String day, DateTime now) =>
      (update(proofs)..where((p) => p.taskId.equals(taskId) & p.localDay.equals(day) & p.deletedAt.isNull())).write(
        ProofsCompanion(deletedAt: Value(now), updatedAt: Value(now)),
      );

  // nach undo; ein Nachweis, der nicht zum Abschluss passt, bleibt weg
  Future<void> restoreDone(String taskId, String day) => transaction(() async {
    final tick = select(completions)..where((c) => c.taskId.equals(taskId) & c.localDay.equals(day));
    final row = await tick.getSingle();
    if (row.deletedAt == null) return;
    await (update(
      completions,
    )..where((c) => c.id.equals(row.id))).write(const CompletionsCompanion(deletedAt: Value(null)));
    await (update(proofs)
          ..where((p) => p.taskId.equals(taskId) & p.localDay.equals(day) & p.kind.equalsValue(row.proofType)))
        .write(ProofsCompanion(deletedAt: const Value(null), updatedAt: Value(DateTime.now())));
  });

  Future<List<ProofRow>> proofsOf(String taskId) async {
    final rows =
        select(proofs).join([
            innerJoin(
              completions,
              completions.taskId.equalsExp(proofs.taskId) &
                  completions.localDay.equalsExp(proofs.localDay) &
                  completions.proofType.equalsExp(proofs.kind),
            ),
          ])
          ..where(proofs.taskId.equals(taskId) & proofs.deletedAt.isNull() & completions.deletedAt.isNull())
          ..orderBy([OrderingTerm.desc(proofs.localDay)]);
    return [for (final row in await rows.get()) row.readTable(proofs)];
  }

  Future<Undo> dropProofPhoto(String taskId, String day) async {
    final row = select(proofs)..where((p) => p.taskId.equals(taskId) & p.localDay.equals(day));
    final path = (await row.getSingle()).photo!;
    final photo = File('${dir!.path}/$path');
    final own = [path].where(isProofPhoto);
    final jpeg = own.isNotEmpty && await photo.exists() ? await photo.readAsBytes() : null;
    await _setPhoto(taskId, day, from: path, to: null);
    await PhotoFiles(dir!).drop(own);
    return () async {
      if (jpeg != null) await photo.writeAsBytes(jpeg, flush: true);
      if (!await _setPhoto(taskId, day, from: null, to: path)) await PhotoFiles(dir!).drop(own);
    };
  }

  Future<bool> _setPhoto(String taskId, String day, {required String? from, required String? to}) async {
    final changed =
        await (update(proofs)..where(
              (p) =>
                  p.taskId.equals(taskId) &
                  p.localDay.equals(day) &
                  p.kind.equalsValue(Proof.photo) &
                  p.photo.equalsNullable(from),
            ))
            .write(ProofsCompanion(photo: Value(to), updatedAt: Value(DateTime.now())));
    return changed > 0;
  }

  Future<PlaceRow?> place(String id) =>
      (select(places)..where((p) => p.id.equals(id) & p.deletedAt.isNull())).getSingleOrNull();

  Future<String> savePlace(String taskId, String name, Fix at) => transaction(() async {
    final id = newId();
    await into(places)
        .insert(PlacesCompanion.insert(id: id, name: name, lat: at.lat, lon: at.lon, updatedAt: DateTime.now()));
    await _swapPlace(taskId, id);
    return id;
  });

  Future<Undo> forgetPlace(String taskId) => transaction(() async {
    final old = await _swapPlace(taskId, null);
    return () => transaction(() async {
      if (old == null || (await task(taskId)).placeId != null) return;
      await _swapPlace(taskId, old);
    });
  });

  Future<void> clearOldPlaces(DateTime now) =>
      (update(places)..where(
            (p) =>
                p.deletedAt.isSmallerThanValue(now.subtract(const Duration(days: 30))) &
                (p.name.equals('') & p.lat.equals(0) & p.lon.equals(0)).not(),
          ))
          .write(const PlacesCompanion(name: Value(''), lat: Value(0), lon: Value(0)));

  Future<String?> _swapPlace(String taskId, String? id) async {
    final now = DateTime.now();
    final old = await task(taskId);
    await (update(tasks)..where((t) => t.id.equals(taskId))).write(
      TasksCompanion(placeId: Value(id), version: Value(old.version + 1), updatedAt: Value(now)),
    );
    for (final (place, gone) in [(old.placeId, now), (id, null)]) {
      if (place == null) continue;
      await (update(
        places,
      )..where((p) => p.id.equals(place))).write(PlacesCompanion(deletedAt: Value(gone), updatedAt: Value(now)));
    }
    return old.placeId;
  }
}
