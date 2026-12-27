import 'package:sqlite3/sqlite3.dart';

// ohne Eintrag in PRAGMA cipher läuft das System-SQLite und die Datei bliebe Klartext
bool cipherActive(String? cipher) => cipher != null && cipher.isNotEmpty;

class CipherMissing implements Exception {
  const CipherMissing();
}

class WrongKey implements Exception {
  const WrongKey();
}

// das Verfahren oder das Setzen des Schlüssels scheitert, über den Schlüssel selbst sagt das nichts
class CipherBroken implements Exception {
  const CipherBroken(this.code);

  final int code;
}

// x'…' nimmt die 32 Bytes direkt, ohne Schlüsselableitung
void unlock(Database raw, String key) => _unlock(raw, "\"x'$key'\"");

void unlockWith(Database raw, String password) => _unlock(raw, quoted(password));

String quoted(String password) => "'${password.replaceAll("'", "''")}'";

void _unlock(Database raw, String key) {
  final String? cipher;
  try {
    // festgeschrieben, ein Paket-Update mit anderem Standard sperrte sonst jede vorhandene Datei
    raw.execute("PRAGMA cipher = 'chacha20'");
    raw.execute('PRAGMA key = $key');
    cipher = raw.select('PRAGMA cipher').firstOrNull?.columnAt(0) as String?;
  } on SqliteException catch (e) {
    throw CipherBroken(e.extendedResultCode);
  }
  if (!cipherActive(cipher)) throw const CipherMissing();
  try {
    raw.select('SELECT count(*) FROM sqlite_master');
  } on SqliteException catch (e) {
    if (e.resultCode == SqlError.SQLITE_NOTADB) throw const WrongKey();
    rethrow;
  }
}
