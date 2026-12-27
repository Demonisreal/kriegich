import 'dart:io';

import 'package:drift/drift.dart';
import 'package:sqlite3/sqlite3.dart' show Database, OpenMode, sqlite3;

import 'cipher.dart';

// die Datei hat schon eine neuere App geschrieben
class NewerData implements Exception {
  const NewerData();
}

// ohne Kopie wird nicht migriert
class CopyFailed implements Exception {
  const CopyFailed();
}

// muss vor drift laufen, das schriebe seine Fassung auch in eine neuere Datei
void guardVersion(Database raw, String path, String key, int version) {
  final old = raw.userVersion;
  if (old > version) throw const NewerData();
  if (old == 0 || old == version) return;
  final copy = File('${File(path).parent.path}/schritt-vor-v$version.db');
  if (copy.existsSync()) return;
  final tmp = File('${copy.path}.tmp');
  try {
    if (tmp.existsSync()) tmp.deleteSync();
    raw.execute('VACUUM INTO ?', [tmp.path]);
    _check(tmp, key, old);
    // VACUUM INTO ruft selbst kein fsync auf
    tmp.openSync(mode: FileMode.append)
      ..flushSync()
      ..closeSync();
    tmp.renameSync(copy.path);
  } catch (_) {
    if (tmp.existsSync()) tmp.deleteSync();
    throw const CopyFailed();
  }
}

void _check(File copy, String key, int version) {
  final raw = sqlite3.open(copy.path, mode: OpenMode.readOnly);
  try {
    // Klartext ginge mit dem Schlüssel nicht auf
    unlock(raw, key);
    final ok = raw.select('PRAGMA integrity_check').single.columnAt(0) == 'ok';
    if (!ok || raw.userVersion != version) throw const CopyFailed();
  } finally {
    raw.close();
  }
}

// alles oder nichts: bricht change ab, bleibt die Datei samt Fassung, wie sie war
Future<void> inOneGo(GeneratedDatabase db, int version, Future<void> Function() change) async {
  // wirkt nur außerhalb einer Transaktion, beforeOpen schaltet es wieder ein
  await db.customStatement('PRAGMA foreign_keys = OFF');
  await db.transaction(() async {
    await change();
    if (version >= 13) {
      // das schrieb an den Triggern vorbei, erst ein neuer Vollvergleich findet es
      await db.customStatement('UPDATE sync_state SET check_due = 0, checking = 0 WHERE id = 1');
    }
    await db.customStatement('PRAGMA user_version = $version');
    final broken = await db.customSelect('PRAGMA foreign_key_check').get();
    if (broken.isNotEmpty) throw StateError('${broken.length} Verweise zeigen ins Leere');
  });
}
