import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/photo_files.dart';

// eine leere Datei heißt: auf dem Foto war nichts zu erkennen
File? cutFile(Directory? dir, String? photo) {
  if (dir == null || photo == null) return null;
  final file = File('${dir.path}/${cutPath(photo)}');
  return file.existsSync() && file.lengthSync() > 0 ? file : null;
}

// stellt die Fotos eins nach dem anderen frei, solange die Seite offen ist
class CutOuts extends ChangeNotifier {
  CutOuts(this.db);

  final AppDb db;

  static const _channel = MethodChannel('schritt/cutout');

  var _photos = const <String>[];
  final _tried = <String>{};
  var _running = false;
  // geschlossen, oder Android hat das Modell noch nicht
  var _off = false;

  @override
  void dispose() {
    _off = true;
    super.dispose();
  }

  Future<void> offer(List<String> photos) async {
    _photos = photos;
    if (_running || db.dir == null) return;
    _running = true;
    try {
      while (!_off) {
        final open = _photos;
        final photo = await _next(open);
        if (photo != null) {
          _tried.add(photo);
          await _cut(photo);
        } else if (identical(open, _photos)) {
          return;
        }
      }
    } catch (e) {
      logCause('Fotos nicht freigestellt', e);
    } finally {
      _running = false;
    }
  }

  Future<String?> _next(List<String> photos) async {
    for (final photo in photos) {
      if (_tried.contains(photo) || await _file(cutPath(photo)).exists()) continue;
      if (await _file(photo).exists()) return photo;
    }
    return null;
  }

  File _file(String path) => File('${db.dir!.path}/$path');

  Future<void> _cut(String photo) async {
    final String? told;
    try {
      told = await _channel.invokeMethod<String>('cut', [_file(photo).path, _file(cutPath(photo)).path]);
    } on MissingPluginException {
      _off = true;
      return;
    } on PlatformException catch (e) {
      logCause('Foto nicht freigestellt', e);
      return;
    }
    if (told == 'later') {
      _off = true;
      return;
    }
    // inzwischen durch ein neues Foto ersetzt
    final rows = await (db.select(db.clothes)..where((c) => c.photo.equals(photo))).get();
    if (rows.isEmpty) return db.dropPhotos([cutPath(photo)]);
    if (told == 'done' && !_off) notifyListeners();
  }
}
