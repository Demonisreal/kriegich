import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:sqlite3/sqlite3.dart';

import '../data/cipher.dart';
import '../data/db.dart';
import '../data/restore.dart'
    show BackupFault, BackupRefused, goalTables, joinInto, putBack, readable, refusal, sameHere;
import 'sync.dart' show ServerRow;
import 'tables.dart';

// je Tabelle: left kam nicht mit, bei cleared fehlt nur ein Verweis auf etwas, das es dort nicht gibt
// broken lässt sich auf dem Server nicht öffnen und bleibt dort liegen
// unsent hatte das andere Handy noch nicht gesendet, null: unbekannt
typedef Gaps = ({Map<String, int> left, Map<String, int> cleared, Map<String, int> broken, int? unsent});

typedef Filled = ({Map<String, int> left, Map<String, int> cleared});

typedef Seat = ({
  int slot,
  String email,
  String userId,
  String epoch,
  int cursor,
  DateTime nextCheck,
  Map<String, List<String>> spared,
});

// eine Kopie von db mit dem Stand vom Server; join: Bergtour und Hütte von hier gehen darin mit ihm zusammen
Future<Filled> copyWith(AppDb db, File to, String key, List<ServerRow> rows, {bool join = false}) async {
  try {
    for (final old in [File('${to.path}-journal'), to]) {
      if (await old.exists()) await old.delete();
    }
    await to.parent.create(recursive: true);
    await db.customStatement('VACUUM INTO ?', [to.path]);
    final filled = await _fillAside(to.path, key, rows, join);
    if (join) {
      final here = {
        for (final t in goalTables) t: [for (final row in await db.customSelect('SELECT * FROM $t').get()) row.data],
      };
      await joinInto(to.path, key, (rows: here, left: false), send: true);
    }
    return filled;
  } catch (e) {
    throw refusal(e);
  }
}

// statisch, damit db nicht mit ins Isolate muss
Future<Filled> _fillAside(String path, String key, List<ServerRow> rows, bool join) => Isolate.run(() {
  try {
    return _open(path, key, (raw) {
      raw
        // healthChosen und joinLeft galten nur für das eine Einspielen
        ..execute('PRAGMA application_id = 0')
        ..execute('PRAGMA foreign_keys = OFF')
        ..execute('PRAGMA secure_delete = ON')
        ..execute('BEGIN');
      final (:left, :more) = _fill(raw, rows, join);
      final cleared = _mend(raw, left);
      raw.execute('COMMIT');
      _check(raw, rows, left, more);
      return (left: left, cleared: cleared);
    });
  } catch (e) {
    throw refusal(e);
  }
});

// ab hier schreibt dieses Handy, sobald die Kopie gilt
Future<void> takeSeat(File copy, String key, Seat seat) => _seatAside(copy.path, key, seat);

Future<void> _seatAside(String path, String key, Seat seat) => Isolate.run(() {
  try {
    _open(path, key, (raw) {
      raw.execute(
        "UPDATE sync_state SET phase = 'active', slot = ?, email = ?, user_id = ?, epoch = ?, check_cursor = ?, "
        'check_due = ?, broken = ?, spared = ? WHERE id = 1',
        [
          seat.slot,
          seat.email,
          seat.userId,
          seat.epoch,
          seat.cursor,
          seat.nextCheck.millisecondsSinceEpoch ~/ 1000,
          seat.spared.values.fold<int>(0, (sum, ids) => sum + ids.length),
          seat.spared.isEmpty ? null : jsonEncode(seat.spared),
        ],
      );
      if (raw.updatedRows != 1) throw const BackupRefused(BackupFault.failed, 'Stand');
    });
  } catch (e) {
    throw refusal(e);
  }
});

T _open<T>(String path, String key, T Function(Database raw) use) {
  final raw = sqlite3.open(path);
  final T made;
  try {
    unlock(raw, key);
    made = use(raw);
  } finally {
    raw.close();
  }
  if (['-journal', '-wal', '-shm'].any((end) => File('$path$end').existsSync())) {
    throw const BackupRefused(BackupFault.failed, 'Journal');
  }
  File(path).openSync(mode: FileMode.append)
    ..flushSync()
    ..closeSync();
  return made;
}

// join: eine Zeile, die sich nicht lesen lässt, kommt nicht mit, dafür die von hier, wenn sie heil ist
// more: dafür kamen von hier zwei, eine gelöschte und die gültige
({Map<String, int> left, Map<String, int> more}) _fill(Database raw, List<ServerRow> rows, bool join) {
  final byTable = <String, List<Map<String, Object?>>>{};
  for (final (:table, rowKey: _, gone: _, :body) in rows) {
    (byTable[table.name] ??= []).add(body);
  }
  final left = <String, int>{}, more = <String, int>{};
  final better = <(String, Object?)>[];
  for (final t in syncTables) {
    final columns = {for (final c in raw.select('PRAGMA table_info("${t.name}")')) c['name'] as String};
    final own = byTable[t.name] ?? const [];
    if (t.name == 'settings') {
      if (own.isEmpty) continue;
      final prefs = rowOf(t, own.single)..removeWhere((c, _) => !columns.contains(c));
      raw.execute('UPDATE settings SET ${prefs.keys.map((c) => '"$c" = ?').join(', ')}', [...prefs.values]);
      continue;
    }
    final odd = join ? own.where((body) => !readable(t.name, body)).toSet() : const <Map<String, Object?>>{};
    final here = [for (final body in odd) sameHere(raw, t.name, body)];
    raw.execute('DELETE FROM "${t.name}"');
    final puts = <String, PreparedStatement>{};
    // stoßen zwei an eine Eindeutig-Regel, bleibt mit REPLACE die später geänderte
    for (final body in _oldestFirst(t, own).where((body) => !odd.contains(body))) {
      final row = rowOf(t, body)..removeWhere((c, _) => !columns.contains(c));
      // vor Fassung 14 nicht gespeichert, dieselbe Regel wie beim Umstellen
      if (t.name == 'receipt_lines') row['unclear'] ??= (row['packs'] as int? ?? 1) > 1 ? 1 : 0;
      final names = row.keys.map((c) => '"$c"').join(', ');
      final put = puts[names] ??= raw.prepare(
        'INSERT OR REPLACE INTO "${t.name}" ($names) VALUES (${List.filled(row.length, '?').join(', ')})',
      );
      try {
        put.execute([...row.values]);
      } on SqliteException catch (e) {
        if (e.resultCode != SqlError.SQLITE_CONSTRAINT) rethrow;
      }
    }
    for (final put in puts.values) {
      put.close();
    }
    for (final own in here) {
      final back = putBack(raw, t.name, own);
      better.addAll([for (final row in back) (t.name, row['id'])]);
      if (back.length > 1) more[t.name] = (more[t.name] ?? 0) + back.length - 1;
    }
    final missing = own.length + (more[t.name] ?? 0) - _count(raw, t.name);
    if (missing > 0) left[t.name] = missing;
  }
  raw
    // die Termine im Kalender gehören zu den alten Einträgen
    ..execute('DELETE FROM cal_links')
    // ein laufender Timer gehört auch dazu
    ..execute('DELETE FROM focus_runs')
    ..execute('DELETE FROM cook_runs')
    ..execute('DELETE FROM fridge_rounds')
    ..execute('DELETE FROM flyer_offers')
    ..execute('DELETE FROM flyers')
    ..execute('DELETE FROM pair_items')
    ..execute('UPDATE pairs SET cursor = 0')
    ..execute('UPDATE settings SET onboarded = 1')
    ..execute('DELETE FROM outbox')
    ..execute('DELETE FROM sync_state')
    ..execute('INSERT INTO sync_state DEFAULT VALUES');
  for (final (table, id) in better) {
    raw.execute('INSERT INTO outbox (tbl, row_key) VALUES (?, ?)', [table, id]);
  }
  return (left: left, more: more);
}

List<Map<String, Object?>> _oldestFirst(SyncTable t, List<Map<String, Object?>> bodies) {
  final never = DateTime.utc(0);
  final dated = [for (final (i, body) in bodies.indexed) (at: changedOf(t, body) ?? never, i: i, body: body)]
    ..sort((a, b) => a.at.isAtSameMomentAs(b.at) ? a.i - b.i : a.at.compareTo(b.at));
  return [for (final d in dated) d.body];
}

// ein freiwilliger Verweis ins Leere wird geleert, ein Pflichtverweis nimmt seine Zeile mit, dann deren Kinder
Map<String, int> _mend(Database raw, Map<String, int> left) {
  final cleared = <String, int>{};
  for (;;) {
    final loose = raw.select('PRAGMA foreign_key_check');
    if (loose.isEmpty) return cleared;
    for (final row in loose) {
      final table = row['table'] as String, id = row['rowid'];
      final column = raw
          .select('SELECT "from" FROM pragma_foreign_key_list(?) WHERE id = ?', [table, row['fkid']])
          .single
          .columnAt(0);
      final must = raw.select('SELECT "notnull" FROM pragma_table_info(?) WHERE name = ?', [table, column]).single;
      final into = must.columnAt(0) == 1 ? left : cleared;
      raw.execute(
        identical(into, left)
            ? 'DELETE FROM "$table" WHERE rowid = ?'
            : 'UPDATE "$table" SET "$column" = NULL WHERE rowid = ? AND "$column" IS NOT NULL',
        [id],
      );
      if (raw.updatedRows > 0) into[table] = (into[table] ?? 0) + 1;
    }
  }
}

void _check(Database raw, List<ServerRow> rows, Map<String, int> left, Map<String, int> more) {
  final there = <String, int>{};
  for (final row in rows) {
    there[row.table.name] = (there[row.table.name] ?? 0) + 1;
  }
  final whole =
      raw.select('PRAGMA integrity_check').first.columnAt(0) == 'ok' &&
      raw.select('PRAGMA foreign_key_check').isEmpty &&
      raw.userVersion == AppDb.newest &&
      _count(raw, 'settings') == 1 &&
      syncTables.every(
        (t) =>
            t.name == 'settings' ||
            _count(raw, t.name) == (there[t.name] ?? 0) + (more[t.name] ?? 0) - (left[t.name] ?? 0),
      );
  if (!whole) throw const BackupRefused(BackupFault.failed, 'unvollständig');
}

int _count(Database raw, String table) => raw.select('SELECT count(*) FROM "$table"').single.columnAt(0) as int;
