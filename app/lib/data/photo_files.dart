import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';

import 'cause.dart';
import 'db.dart';
import 'flyer_photos.dart';
import 'health.dart';
import 'month.dart';
import 'plate.dart';
import 'proofs.dart';
import 'receipt_photos.dart';

const clothPhotos = 'photos/clothes';
const plantPhotos = 'photos/plants';
const savingPhotos = 'photos/savings';
const makeoverPhotos = 'photos/makeover';
const wakeThumbs = 'wake/thumbs';
// nicht in photoColumns, ein Befund hat eine Liste von Pfaden
const healthPhotos = 'photos/health';
// steht mit Absicht nicht in ownPhoto, sie wachsen am schnellsten und kommen in keine Sicherung
const proofPhotos = 'photos/proofs';

// eine Sicherung kann von irgendwoher kommen, nur diese Pfade darf sie anlegen, lesen und löschen
final ownPhoto = RegExp(r'^(wake/thumbs|photos/(clothes|plants|month|health|savings|makeover))/[A-Za-z0-9-]+\.jpg$');

final _unsaved = RegExp('^$proofPhotos/[A-Za-z0-9-]+\\.jpg\$');

// freigestellt aus dem Foto daneben, lässt sich jederzeit neu machen und steht deshalb in keiner Sicherung
final _cutPath = RegExp('^$clothPhotos/[A-Za-z0-9-]+-(cut|lay|lay-s)\\.png\$');

String _beside(String photo, String ending) => photo.replaceFirst(RegExp(r'\.jpg$'), ending);

// eine Größe und ohne Saum, steht nur noch da, bis das neue Paar fertig ist
String cutPath(String photo) => _beside(photo, '-cut.png');

String layPath(String photo) => _beside(photo, '-lay.png');

String smallLayPath(String photo) => _beside(photo, '-lay-s.png');

Set<String> cutPaths(String photo) => {cutPath(photo), smallLayPath(photo), layPath(photo)};

bool isProofPhoto(String path) => _unsaved.hasMatch(path);

bool isHealthPhoto(String path) => path.startsWith('$healthPhotos/') && ownPhoto.hasMatch(path);

// aus findings.photos; eine kaputte Liste kostet nur ihre Fotos
List<String> healthPaths(Object? list) {
  try {
    return (jsonDecode(list as String) as List).whereType<String>().where(isHealthPhoto).toList();
  } catch (_) {
    return const [];
  }
}

bool _erasable(String path) => ownPhoto.hasMatch(path) || _unsaved.hasMatch(path) || _cutPath.hasMatch(path);

// alle Spalten mit einem solchen Pfad, die Sicherung nimmt daraus mit
const photoColumns = [
  ('wake_refs', 'thumb_path'),
  ('clothes', 'photo'),
  ('clothes', 'label_photo'),
  ('plants', 'photo'),
  ('plant_log', 'photo'),
  ('month_photos', 'path'),
  ('save_goals', 'photo'),
  ('makeovers', 'photo'),
  ('makeovers', 'after_photo'),
];

class PhotoFiles {
  const PhotoFiles(this.base);

  // der App-Speicher
  final Directory base;

  // gibt den Pfad zurück, der in die Tabelle kommt
  Future<String> save(String folder, Uint8List jpeg) async {
    final path = '$folder/${newId()}.jpg';
    final file = File('${base.path}/$path');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(jpeg, flush: true);
    return path;
  }

  // erst nach der Transaktion, sonst wäre das Bild weg, obwohl die Zeile bleibt
  Future<void> drop(Iterable<String> paths) async {
    for (final path in paths.where(_erasable)) {
      for (final name in {path, if (path.startsWith('$clothPhotos/')) ...cutPaths(path)}) {
        final file = File('${base.path}/$name');
        if (await file.exists()) await file.delete();
      }
    }
  }

  // rows: jeder Pfad mit dem Zeitpunkt, zu dem seine Zeile gelöscht wurde; before: Start der App
  Future<void> sweep(Iterable<(String, DateTime?)> rows, DateTime before) async {
    // die wartende Sicherung bringt ihre eigenen Zeilen mit, erst nach dem Tausch stimmen beide überein
    if (await File('${base.path}/schritt-einspielen.db').exists()) return;
    // so lange gehen „Rückgängig“ und eine alte Datenbank
    final old = before.subtract(const Duration(days: 30));
    final known = <String>{};
    final keep = <String>{};
    for (final (path, gone) in rows) {
      known.add(path);
      if (gone == null || !gone.isBefore(old)) keep.add(path);
    }
    final planned = await _planned();
    keep.addAll(planned ?? const []);
    final aside = await _aside('vor-einspielen|vor-v|nicht-eingespielt|unlesbar');
    // darin steht vielleicht die einzige Akte, darum für ihre Fotos ohne Frist
    final lostHealth = await _aside('unlesbar');
    final newest = await newestAside(base, before);
    final folders = [
      clothPhotos, plantPhotos, monthFolder, savingPhotos, makeoverPhotos, healthPhotos, proofPhotos, //
      if (planned != null) wakeThumbs,
    ];
    for (final folder in folders) {
      final dir = Directory('${base.path}/$folder');
      if (!await dir.exists()) continue;
      await for (final file in dir.list()) {
        final path = '$folder/${file.uri.pathSegments.last}';
        if (file is! File || !_erasable(path) || keep.contains(path)) continue;
        // ohne Zeile: vielleicht kennt es eine beiseitegelegte Datenbank oder ein offener Editor
        final made = await file.lastModified();
        final replaced = newest != null && !made.isAfter(newest);
        final held = switch (folder) {
          healthPhotos => lostHealth || replaced,
          proofPhotos => replaced,
          _ => aside,
        };
        if (!known.contains(path) && (held || !made.isBefore(before))) continue;
        await file.delete();
      }
    }
  }

  // Fotos, die beim nächsten Klingeln drankommen; null: nicht zu lesen, dann bleiben alle Weckerbilder
  Future<List<String>?> _planned() async {
    final file = File('${base.path}/wake/targets.json');
    if (!await file.exists()) return const [];
    try {
      final plan = jsonDecode(await file.readAsString()) as Map<String, Object?>;
      return [
        for (final t in (plan['targets'] as List).cast<Map<String, Object?>>())
          ...(t['thumbs'] as List? ?? const []).cast<String>(),
      ];
    } catch (e) {
      logCause('Klingelplan nicht gelesen', e);
      return null;
    }
  }

  Future<bool> _aside(String kinds) =>
      base.list().any((f) => RegExp('^schritt-($kinds)').hasMatch(f.uri.pathSegments.last));
}

extension PhotoRows on AppDb {
  // ohne Ordner (Tests) gibt es keine Dateien
  Future<void> dropPhotos(Iterable<String> paths) async {
    if (dir case final base?) {
      try {
        await PhotoFiles(base).drop(paths);
      } catch (e) {
        // der Eintrag ist gespeichert, ein liegen gebliebenes Bild macht daraus keinen Fehler
        logCause('Foto nicht gelöscht', e);
      }
    }
  }

  Future<List<(String, DateTime?)>> photoRows() async => [
    for (final c in await select(clothes).get())
      for (final path in [?c.photo, if (c.photo case final photo?) ...cutPaths(photo), ?c.labelPhoto])
        (path, c.deletedAt),
    for (final p in await select(plants).get())
      if (p.photo case final path?) (path, p.deletedAt),
    // geht die Pflanze, gehen auch ihre älteren Fotos
    for (final row in await (select(
      plantLog,
    ).join([innerJoin(plants, plants.id.equalsExp(plantLog.plantId))])..where(plantLog.photo.isNotNull())).get())
      if ((row.readTable(plantLog), row.readTable(plants)) case (final log, final plant))
        (log.photo!, plant.deletedAt ?? log.deletedAt),
    for (final f in await select(monthPhotos).get()) (f.path, f.deletedAt),
    for (final g in await select(saveGoals).get())
      if (g.photo case final path?) (path, g.deletedAt),
    for (final m in await select(makeovers).get())
      for (final path in [?m.photo, ?m.afterPhoto]) (path, m.deletedAt),
    for (final f in await liveFindings())
      for (final path in findingPhotos(f)) (path, null),
    for (final row in await (select(
      proofs,
    ).join([innerJoin(tasks, tasks.id.equalsExp(proofs.taskId))])..where(proofs.photo.isNotNull())).get())
      if ((row.readTable(proofs), row.readTable(tasks)) case (final proof, final task))
        (proof.photo!, task.deletedAt ?? proof.deletedAt),
    for (final r in await select(wakeRefs).get()) (r.thumbPath, null),
  ];
}

final _halfCut = RegExp(r'-(cut|lay|lay-s)\.png\.part$');

// hier wurde die App mitten im Freistellen beendet; was seit dem Start läuft, bleibt
Future<void> _clearHalfCuts(Directory base, DateTime before) async {
  final dir = Directory('${base.path}/$clothPhotos');
  if (!await dir.exists()) return;
  await for (final file in dir.list()) {
    if (file is! File || !_halfCut.hasMatch(file.path)) continue;
    if ((await file.lastModified()).isBefore(before)) await file.delete();
  }
}

Future<void> sweepPhotos(AppDb db, DateTime before) async {
  try {
    await db.clearOldPlaces(before);
  } catch (e) {
    logCause('Vergessene Orte nicht geleert', e);
  }
  await clearHalfPhotos(db.dir!);
  await clearPlate(db.dir!);
  await clearFlyer(db.dir!, before: before);
  await db.tidyShots(before);
  await _clearHalfCuts(db.dir!, before);
  await PhotoFiles(db.dir!).sweep(await db.photoRows(), before);
  await db.clearOldCaptions(before);
}
