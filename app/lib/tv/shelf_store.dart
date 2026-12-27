import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import '../data/cause.dart';
import 'jellyfin.dart' show TvAccess;
import 'shelf.dart';
import 'tv_net.dart' show must;

// TMDB erlaubt höchstens sechs Monate
const tvKept = Duration(days: 180);

// Regal, Vorschläge und Plakate
Future<void> dropShelf(Directory? base, Future<Directory> Function() cache) async {
  try {
    for (final above in [?base, await cache()]) {
      final own = Directory('${above.path}/tv');
      if (await own.exists()) await own.delete(recursive: true);
    }
  } on FileSystemException catch (e) {
    logCause('Filmregal nicht gelöscht', e);
  }
}

// null heißt: gibt es nicht oder kaputt
Future<T?> readTvFile<T>(String path, T Function(Map<String, Object?> json) parse) => Isolate.run(() {
  try {
    return parse(must(jsonDecode(File(path).readAsStringSync())));
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
});

Future<void> writeTvFile(String path, Object kept) async {
  try {
    await Isolate.run(() {
      // bricht das Schreiben ab, bleibt der alte Stand ganz
      final aside = File('$path.neu')..createSync(recursive: true);
      aside
        ..writeAsStringSync(jsonEncode(kept), flush: true)
        ..renameSync(path);
    });
  } on FileSystemException catch (e) {
    logCause('Filmregal nicht gespeichert', e);
  }
}

// lässt sich jederzeit neu holen und steht darum in keiner Sicherung
class ShelfStore {
  ShelfStore(this._base, this._cache);

  final Directory _base;
  final Future<Directory> Function() _cache;

  String get _path => '${_base.path}/tv/regal.json';

  // null heißt: noch nie geladen, für ein anderes Konto, zu alt oder kaputt
  Future<TvShelf?> read(TvAccess access, DateTime now) async {
    final shelf = await readTvFile(_path, TvShelf.fromJson);
    if (shelf == null) return null;
    if (!shelf.belongsTo(access)) {
      await dropShelf(_base, _cache);
      return null;
    }
    return now.difference(shelf.whole) <= tvKept ? shelf : null;
  }

  Future<void> write(TvShelf shelf) => writeTvFile(_path, shelf);
}
