import 'dart:io';

import 'package:flutter/services.dart';

import '../../data/db.dart';
import '../../data/month.dart';
import '../../data/photo_files.dart' show savingPhotos;
import '../../data/plate.dart';

const photoChannel = MethodChannel('schritt/photopick');

// Fotoauswahl von Android; das Foto liegt danach fertig verkleinert und ohne Metadaten im App-Ordner
Future<PickedPhoto?> pickMonthPhoto(AppDb db) async {
  final base = db.dir!;
  await clearHalfPhotos(base, age: stillWriting);
  final path = '$monthFolder/${newId()}.jpg';
  final taken = await photoChannel.invokeMethod<String>('pick', {'path': '${base.path}/$path', 'side': 1600});
  // leer heißt: das Foto nennt keinen brauchbaren Tag
  return taken == null ? null : (path: path, taken: taken.isEmpty ? null : taken);
}

// null: nichts ausgewählt
Future<String?> pickSavingPhoto(AppDb db) async {
  final path = '$savingPhotos/${newId()}.jpg';
  final taken = await photoChannel.invokeMethod<String>('pick', {'path': '${db.dir!.path}/$path', 'side': 1024});
  return taken == null ? null : path;
}

// anders als oben kommt das Foto selbst zurück, im App-Ordner bleibt nichts davon
Future<Uint8List?> pickPlatePhoto(AppDb db, {int side = 1024}) async {
  final base = db.dir!;
  final path = '${base.path}/$plateFolder/${newId()}.jpg';
  try {
    final taken = await photoChannel.invokeMethod<String>('pick', {'path': path, 'side': side});
    return taken == null ? null : await File(path).readAsBytes();
  } finally {
    await clearPlate(base);
  }
}
