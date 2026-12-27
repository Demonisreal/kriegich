import 'dart:io';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/month.dart' show clearHalfPhotos, monthFolder, stillWriting;
import '../../data/outing_pages.dart' show outingPhotosMost;
import '../month/photo_pick.dart' show photoChannel;

// lost: so viele ließen sich nicht öffnen
typedef PickedPhotos = ({List<String> paths, int lost});

typedef PickPhotos = Future<PickedPhotos?> Function(AppDb db);

// Fotoauswahl von Android, mehrere auf einmal; die Fotos liegen danach verkleinert und ohne Metadaten bei denen vom Heft
Future<PickedPhotos?> pickOutingPhotos(AppDb db) async {
  final base = db.dir!;
  await clearHalfPhotos(base, age: stillWriting);
  final paths = [for (var i = 0; i < outingPhotosMost; i++) '$monthFolder/${newId()}.jpg'];
  final read = await photoChannel.invokeListMethod<bool>('pickMany', {
    'paths': [for (final path in paths) '${base.path}/$path'],
    'side': 1600,
  });
  if (read == null || read.isEmpty) return null;
  return (
    paths: [
      for (final (i, ok) in read.indexed)
        if (ok) paths[i],
    ],
    lost: read.where((ok) => !ok).length,
  );
}

// ohne Eintrag räumt die Dateien sonst niemand weg
Future<void> forgetPhotos(AppDb db, Iterable<String> paths) async {
  for (final path in paths) {
    try {
      await File('${db.dir!.path}/$path').delete();
    } catch (e) {
      logCause('Ausflugsfoto nicht weggeräumt', e);
    }
  }
}
