import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import 'cipher.dart';
import 'db.dart';
import 'health_tables.dart' show hasTable;
import 'key.dart';
import 'photo_files.dart';

// ohne Ursache: SqliteException nennt das SQL samt Passwort
class BackupFailed implements Exception {
  const BackupFailed();
}

// „schr“, daran erkennt das Einspielen eine Sicherung
const backupId = 0x73636872;
const backupThumbs = 'backup_thumbs';
const minPassword = 15;

bool longEnough(String password) => password.trim().runes.length >= minPassword;

Future<List<String>> loadWords() async =>
    (await rootBundle.loadString('assets/words/de.txt')).split('\n').where((w) => w.isNotEmpty).toList();

String newPassword(List<String> words) {
  final rnd = Random.secure();
  return List.generate(6, (_) => words[rnd.nextInt(words.length)]).join('-');
}

// Leerzeichen am Rand zählen nicht, die sieht beim Abschreiben niemand
Future<File> writeBackup(
  AppDb db,
  String password, {
  Future<String?> Function() readKey = readDbKey,
  Future<Directory> Function() dir = getTemporaryDirectory,
}) async {
  // PRAGMA rekey = '' entschlüsselt die Datei
  if (!longEnough(password)) throw ArgumentError('Passwort zu kurz');
  try {
    final key = (await readKey())!;
    final day = DateTime.now().toIso8601String().substring(0, 10);
    final done = '${(await dir()).path}/Kriegich-sicherung-$day.db';
    final part = File('$done.part');
    await _drop(part);
    try {
      await db.customStatement('VACUUM INTO ?', [part.path]);
      await _seal(part.path, key, password.trim(), db.dir?.path);
      return await part.rename(done);
    } catch (_) {
      await _drop(part);
      rethrow;
    }
  } catch (_) {
    throw const BackupFailed();
  }
}

// samt Journal, ein altes würde sonst in die neue Kopie zurückgespielt
Future<void> _drop(File part) async {
  for (final f in [File('${part.path}-journal'), part]) {
    if (await f.exists()) await f.delete();
  }
}

// statisch und nur mit Strings, damit nichts Fremdes mit ins Isolate muss
Future<void> _seal(String path, String key, String password, String? photos) => Isolate.run(() {
  try {
    final before = _open(path, (raw) => unlock(raw, key), (raw) {
      _dropSync(raw);
      // gelöschte Zeilen stehen sonst weiter in den freien Seiten
      raw.execute('VACUUM');
      _addThumbs(raw, photos);
      raw.execute('PRAGMA application_id = $backupId');
      final counts = _counts(raw);
      raw.execute('PRAGMA rekey = ${quoted(password)}');
      return counts;
    });
    final after = _open(path, (raw) => unlockWith(raw, password), (raw) {
      final ok = raw.select('PRAGMA integrity_check').single.columnAt(0) == 'ok';
      return ok ? _counts(raw) : null;
    });
    if (after != before) throw const BackupFailed();
  } catch (_) {
    throw const BackupFailed();
  }
});

T _open<T>(String path, void Function(Database raw) unlock, T Function(Database raw) use) {
  final raw = sqlite3.open(path);
  try {
    unlock(raw);
    return use(raw);
  } finally {
    raw.close();
  }
}

// Konto und Stand gelten nur hier, nach dem Einspielen meldet man sich neu an
void _dropSync(Database raw) {
  // eine alte Sitzung hakte nach dem Einspielen eine Aufgabe von damals ab
  if (hasTable(raw, 'focus_runs')) raw.execute('DELETE FROM focus_runs');
  if (hasTable(raw, 'cook_runs')) raw.execute('DELETE FROM cook_runs');
  if (hasTable(raw, 'fridge_rounds')) raw.execute('DELETE FROM fridge_rounds');
  if (hasTable(raw, 'flyers')) {
    raw
      ..execute('DELETE FROM flyer_offers')
      ..execute('DELETE FROM flyers');
  }
  if (hasTable(raw, 'pair_items')) raw.execute('DELETE FROM pair_items');
  // ein anderes Handy holt alles Gemeinsame neu
  if (hasTable(raw, 'pairs')) raw.execute('UPDATE pairs SET cursor = 0');
  if (!hasTable(raw, 'sync_state')) return;
  raw
    ..execute('DELETE FROM outbox')
    ..execute('DELETE FROM sync_state')
    ..execute('INSERT INTO sync_state DEFAULT VALUES');
}

// ein fehlendes oder unlesbares Bild betrifft nur diesen Eintrag, die Sicherung geht trotzdem
void _addThumbs(Database raw, String? photos) {
  raw.execute('CREATE TABLE $backupThumbs (path TEXT NOT NULL PRIMARY KEY, jpeg BLOB NOT NULL)');
  if (photos == null) return;
  final paths = {
    for (final (table, column) in photoColumns)
      // in einer Datenbank vor Fassung 11 fehlen Kleidung und Pflanzen
      if (raw.select('SELECT 1 FROM pragma_table_info(?) WHERE name = ?', [table, column]).isNotEmpty)
        for (final row in raw.select('SELECT $column FROM $table WHERE $column IS NOT NULL')) row.columnAt(0) as String,
    if (hasTable(raw, 'findings'))
      for (final row in raw.select('SELECT photos FROM findings')) ...healthPaths(row.columnAt(0)),
  };
  for (final path in paths.where(ownPhoto.hasMatch)) {
    final List<int> jpeg;
    try {
      jpeg = File('$photos/$path').readAsBytesSync();
    } on FileSystemException {
      continue;
    }
    raw.execute('INSERT INTO $backupThumbs VALUES (?, ?)', [path, jpeg]);
  }
}

String _counts(Database raw) => [
  for (final t in raw.select("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name"))
    '${t['name']} ${raw.select('SELECT count(*) FROM "${t['name']}"').single.columnAt(0)}',
].join('\n');

// so hieß die App früher
final _ours = RegExp('^(Kriegich|schritt)-sicherung-');

// erst nach einem Tag, die Ziel-App lädt vielleicht noch hoch; rekursiv wegen cache/share_plus
Future<void> clearBackups({Future<Directory> Function() dir = getTemporaryDirectory}) async {
  final old = DateTime.now().subtract(const Duration(days: 1));
  await for (final f in (await dir()).list(recursive: true)) {
    if (f is! File || !_ours.hasMatch(f.uri.pathSegments.last)) continue;
    if ((await f.lastModified()).isBefore(old)) await f.delete();
  }
}
