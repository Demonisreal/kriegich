import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/photo_files.dart';

const clothShotNote = 'Flach, von oben, auf einfarbigem Untergrund. Helles auf Dunkles.';
const wholeText =
    'Hier steht das ganze Foto. Freistellen klappt am besten flach, von oben und auf einfarbigem Untergrund.';

// freigestellt in zwei Größen: small fürs Raster und die Figur, big fürs Blatt
class Cut {
  const Cut({required this.small, required this.big, required this.size});

  final File small;
  final File big;
  final Size size;
}

// Breite und Höhe stehen im PNG immer an derselben Stelle, null bei einer leeren oder kaputten Datei
Future<Size?> _pngSize(File file) async {
  final bytes = [await for (final part in file.openRead(0, 24)) ...part];
  if (bytes.length < 24 || bytes[1] != 0x50) return null;
  final head = ByteData.sublistView(Uint8List.fromList(bytes));
  return Size(head.getUint32(16).toDouble(), head.getUint32(20).toDouble());
}

// stellt die Fotos eins nach dem anderen frei, solange die Seite offen ist
class CutOuts extends ChangeNotifier {
  CutOuts(this.db);

  final AppDb db;

  static const _channel = MethodChannel('schritt/cutout');

  var _photos = const <String>[];
  final _tried = <String>{};
  // was die Seite schon gezeigt hat, kommt zuerst dran
  final _shown = <String>{};
  // im offenen Formular, noch ohne Zeile im Schrank
  final _held = <String>{};
  // null heißt: nichts erkannt oder das ganze Foto gewählt
  final _cuts = <String, Cut?>{};
  // noch von vor dem Saum, bis das neue Paar da ist
  final _old = <String, Cut>{};
  Future<void>? _listing;
  var _listed = false;
  var _busy = false;
  String? _now;
  Future<void>? _cutting;
  // Android hat das Modell noch nicht
  var _off = false;
  var _closed = false;

  @override
  void dispose() {
    _closed = true;
    super.dispose();
  }

  bool get running => _now != null;

  // gerade dran oder in der Schlange
  bool waits(String photo) =>
      photo == _now || running && !_tried.contains(photo) && (_photos.contains(photo) || _held.contains(photo));

  // false, bis die Dateien einmal gelesen sind, sonst blitzte erst das ganze Foto auf
  bool get listed => _listed || db.dir == null;

  Cut? of(String? photo) {
    if (photo == null || db.dir == null) return null;
    _shown.add(photo);
    _list().ignore();
    return _cuts[photo] ?? (whole(photo) ? null : _old[photo]);
  }

  // erst freigestellt, seit die Seite offen ist
  bool fresh(String photo) => _tried.contains(photo);

  bool whole(String photo) => _cuts.containsKey(photo) && _cuts[photo] == null;

  // null, solange der Ausschnitt dasteht
  String? line(String photo) {
    if (!listed || of(photo) != null) return null;
    if (whole(photo)) return wholeText;
    return waits(photo) ? 'Das Foto wird noch freigestellt.' : 'Noch nicht freigestellt.';
  }

  Future<void> offer(List<String> photos) {
    _photos = photos;
    return _run();
  }

  // für ein Foto im Formular; nach release ohne Zeile ist sein Ausschnitt wieder weg
  Future<void> hold(String photo) {
    _held.add(photo);
    return _run();
  }

  void release(Iterable<String> photos) => _held.removeAll(photos);

  // läuft das Freistellen gerade, schriebe es sonst danach über die leere Datei
  Future<void> takeWhole(String photo) async {
    _tried.add(photo);
    if (_now == photo) await _cutting;
    try {
      await _file(layPath(photo)).writeAsBytes(const [], flush: true);
    } catch (e) {
      return logCause('Ganzes Foto nicht vermerkt', e);
    }
    await db.dropPhotos([smallLayPath(photo), cutPath(photo)]);
    _old.remove(photo);
    _cuts[photo] = null;
    _tell();
  }

  Future<void> cutAgain(String photo) async {
    await db.dropPhotos([layPath(photo)]);
    _cuts.remove(photo);
    _tried.remove(photo);
    _tell();
    _run().ignore();
  }

  void _tell() {
    if (!_closed) notifyListeners();
  }

  Future<void> _list() => _listing ??= _readFolder();

  Future<void> _readFolder() async {
    final folder = Directory('${db.dir!.path}/$clothPhotos');
    try {
      if (!await folder.exists()) return;
      await for (final file in folder.list()) {
        if (file is! File) continue;
        final path = '$clothPhotos/${file.uri.pathSegments.last}';
        final photo = path.replaceFirst(RegExp(r'-(cut|lay)\.png$'), '.jpg');
        if (path == layPath(photo) && !_cuts.containsKey(photo)) {
          await _note(photo);
        } else if (path == cutPath(photo)) {
          if (await _pngSize(file) case final size?) _old[photo] = Cut(small: file, big: file, size: size);
        }
      }
    } catch (e) {
      logCause('Ausschnitte nicht gelesen', e);
    } finally {
      _listed = true;
      _tell();
    }
  }

  Future<void> _note(String photo) async {
    final big = _file(layPath(photo));
    if (await big.length() == 0) {
      _cuts[photo] = null;
    } else if (await _pngSize(big) case final size?) {
      _cuts[photo] = Cut(small: _file(smallLayPath(photo)), big: big, size: size);
    }
  }

  Future<void> _run() async {
    if (_busy || db.dir == null) return;
    _busy = true;
    try {
      await _list();
      while (!_off && !_closed) {
        final open = _photos;
        final held = _held.length;
        final photo = await _next([
          ..._held,
          for (final photo in _shown)
            if (open.contains(photo)) photo,
          ...open,
        ]);
        if (photo != null) {
          if (!_tried.add(photo)) continue;
          final started = _now == null;
          _now = photo;
          if (started) _tell();
          await (_cutting = _cut(photo));
        } else if (identical(open, _photos) && held == _held.length) {
          return;
        }
      }
    } catch (e) {
      logCause('Fotos nicht freigestellt', e);
    } finally {
      _busy = false;
      if (_now != null) {
        _now = null;
        _tell();
      }
    }
  }

  Future<String?> _next(List<String> photos) async {
    for (final photo in photos) {
      if (_tried.contains(photo) || _cuts.containsKey(photo)) continue;
      if (await _file(photo).exists()) return photo;
    }
    return null;
  }

  File _file(String path) => File('${db.dir!.path}/$path');

  Future<void> _cut(String photo) async {
    final String? told;
    try {
      told = await _channel.invokeMethod<String>('cut', [_file(photo).path, _file(layPath(photo)).path]);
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
    // inzwischen durch ein neues Foto ersetzt oder im Formular verworfen
    final rows = await (db.select(db.clothes)..where((c) => c.photo.equals(photo))).get();
    if (rows.isEmpty && !_held.contains(photo)) return db.dropPhotos(cutPaths(photo));
    await _note(photo);
    await db.dropPhotos([cutPath(photo)]);
    _old.remove(photo);
    _tell();
  }
}
