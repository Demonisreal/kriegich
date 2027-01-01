import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:drift/isolate.dart' show DriftRemoteException;
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:sqlite3/sqlite3.dart';

import '../src/rust/api/cabinet.dart';
import '../src/rust/api/climb.dart';
import '../src/rust/api/hut.dart';
import '../src/rust/api/pulse.dart';
import '../src/rust/api/tag.dart' show dayAt;
import 'backup.dart';
import 'cabinet.dart' show realMonth;
import 'cause.dart';
import 'cipher.dart';
import 'db.dart';
import 'health_tables.dart';
import 'key.dart';
import 'money.dart' show realDay;
import 'peaks.dart';
import 'photo_files.dart';
import 'swap.dart';

// health: zwei verschiedene Akten, und Mika hat noch nicht gewählt
enum BackupFault { password, short, notBackup, empty, damaged, newer, unreadable, noSpace, wakeSoon, health, failed }

class BackupRefused implements Exception {
  const BackupRefused(this.fault, [this.cause]);

  final BackupFault fault;
  // aus causeOf, nie die Meldung: SqliteException nennt das SQL samt Passwort
  final String? cause;
}

BackupRefused refusal(Object e) => switch (e) {
  BackupRefused() => e,
  DriftRemoteException(:final remoteCause) => refusal(remoteCause),
  WrongKey() => const BackupRefused(BackupFault.password),
  NewerData() => const BackupRefused(BackupFault.newer),
  CopyFailed() => const BackupRefused(BackupFault.noSpace),
  SqliteException(resultCode: SqlError.SQLITE_CORRUPT || SqlError.SQLITE_NOTADB) => const BackupRefused(
    BackupFault.damaged,
  ),
  SqliteException(resultCode: SqlError.SQLITE_FULL) => const BackupRefused(BackupFault.noSpace),
  // 28 ist ENOSPC
  FileSystemException(osError: OSError(errorCode: 28)) => const BackupRefused(BackupFault.noSpace),
  _ => BackupRefused(BackupFault.failed, causeOf(e)),
};

// belegt oder kein Platz geht vorbei, alles andere aus SQLite nicht
bool needsBackup(Object? e) => switch (e) {
  DriftRemoteException(:final remoteCause) => needsBackup(remoteCause),
  SqliteException(:final resultCode) => resultCode != SqlError.SQLITE_BUSY && resultCode != SqlError.SQLITE_FULL,
  _ => false,
};

// password ist das, was gepasst hat; alarms sind nur die, die danach klingeln
typedef BackupLook = ({
  String password,
  int tasks,
  List<AlarmRow> alarms,
  DateTime? last,
  bool calendar,
  HealthLook health,
});

enum HealthSide { phone, backup }

// own: eigene Einträge, last: letzte Änderung daran; marks null: die Zeilen lassen sich nicht vergleichen
typedef HealthLook = ({bool own, DateTime? last, Set<String>? marks});

const _noHealth = (own: false, last: null, marks: <String>{});

// es gilt immer eine Akte ganz; null: beide haben etwas, das der anderen fehlt, dann wählt Mika
HealthSide? sureSide({required HealthLook phone, required HealthLook backup}) {
  if (!backup.own) return HealthSide.phone;
  if (!phone.own) return HealthSide.backup;
  final (here, there) = (phone.marks, backup.marks);
  if (here == null || there == null) return null;
  if (here.containsAll(there)) return HealthSide.phone;
  return there.containsAll(here) ? HealthSide.backup : null;
}

HealthSide newerSide({required HealthLook phone, required HealthLook backup}) => switch ((phone.last, backup.last)) {
  (_, null) => HealthSide.phone,
  (null, _) => HealthSide.backup,
  (final here?, final there?) => there.isAfter(here) ? HealthSide.backup : HealthSide.phone,
};

File pickedFile(File file) => File('${workDir(file).path}/auswahl.db');

// was hier fertig wird, gilt nach switchOver
File freshFile(File file) => File('${workDir(file).path}/neu.db');

Future<BackupLook> lookInto(File file, String typed) {
  final password = typed.trim();
  if (!longEnough(password)) return Future.error(const BackupRefused(BackupFault.short));
  // im Passwortmanager stehen Striche, abgeschrieben werden oft Wörter
  final words = password.toLowerCase().replaceAll(RegExp(r'\s+'), '-');
  return _look(pickedFile(file).path, {password, words}.toList());
}

Future<BackupLook> _look(String path, List<String> passwords) => Isolate.run(() {
  try {
    for (final (i, password) in passwords.indexed) {
      final raw = sqlite3.open(path, mode: OpenMode.readOnly);
      try {
        unlockWith(raw, password);
        return _read(raw, password);
      } on WrongKey {
        if (i == passwords.length - 1) rethrow;
      } finally {
        raw.close();
      }
    }
    throw const WrongKey();
  } catch (e) {
    throw refusal(e);
  }
});

BackupLook _read(Database raw, String password) {
  if (raw.select('PRAGMA application_id').single.columnAt(0) != backupId || raw.userVersion == 0) {
    throw const BackupRefused(BackupFault.notBackup);
  }
  if (raw.userVersion > AppDb.newest) throw const NewerData();
  final intact = raw.select('PRAGMA integrity_check').first.columnAt(0) == 'ok';
  final prefs = intact ? raw.select('SELECT wake_on, calendar_on FROM settings WHERE id = 1').firstOrNull : null;
  if (prefs == null) throw const BackupRefused(BackupFault.damaged);

  final last = [
    for (final table in raw.select(_dated))
      if (raw.select(_newest(ownRows(table.columnAt(0) as String), table.columnAt(1) as String)).firstOrNull
          case final row?)
        ?DateTime.tryParse('${row.columnAt(0)}')?.toLocal(),
  ];
  return (
    password: password,
    tasks: raw.select('SELECT count(*) FROM tasks WHERE deleted_at IS NULL').single.columnAt(0) as int,
    alarms: [
      if (prefs['wake_on'] == 1)
        for (final a in raw.select('SELECT * FROM alarms WHERE "on" = 1 AND deleted_at IS NULL ORDER BY time_min, id'))
          AlarmRow(
            id: a['id'] as String,
            timeMin: a['time_min'] as int,
            weekdays: a['weekdays'] as int,
            targetId: a['target_id'] as String,
            escapeMin: a['escape_min'] as int,
            on: true,
            // Weckerreihen gibt es erst ab Fassung 4
            count: raw.userVersion < 4 ? 1 : a['count'] as int,
            gapMin: raw.userVersion < 4 ? 5 : a['gap_min'] as int,
            shuffle: raw.userVersion < 8 || a['shuffle'] == 1,
            onlyDay: raw.userVersion < 15 ? null : a['only_day'] as String?,
            tripId: raw.userVersion < 15 ? null : a['trip_id'] as String?,
            tripStart: switch (raw.userVersion < 15 ? null : a['trip_start']) {
              final String at => DateTime.parse(at),
              _ => null,
            },
            updatedAt: DateTime.parse(a['updated_at'] as String),
          ),
    ],
    last: _latest(last),
    calendar: prefs['calendar_on'] == 1,
    health: _lookAtHealth(raw),
  );
}

HealthLook _lookAtHealth(Database raw) {
  final own = [
    for (final MapEntry(key: table, value: rows) in ownHealth.entries)
      if (hasTable(raw, table)) '($rows)',
  ];
  Set<String>? marks;
  try {
    marks = healthMarks(raw);
  } on SqliteException {
    rethrow;
  } catch (_) {
    // auch Error, daran soll kein Einspielen scheitern
  }
  return (
    own: own.any((rows) => raw.select('SELECT EXISTS $rows').single.columnAt(0) == 1),
    last: _latest([
      for (final rows in own)
        if (raw.select(_newest(rows, 'updated_at')).firstOrNull case final row?)
          ?DateTime.tryParse('${row.columnAt(0)}')?.toLocal(),
    ]),
    marks: marks,
  );
}

// die vom Handy, zum Ansehen; wirft, wenn sie sich gerade nicht lesen lässt
Future<HealthLook> phoneHealth(File file, String key) =>
    Isolate.run(() => _readHealth(file.path, key)?.look ?? _noHealth);

// schreibt die App selbst; Kühlschrank-Runde und Prospekte gelten nur kurz und liegen in keiner Sicherung
const selfMade = {'area_switches', 'diary_fields', 'climb_days', 'hut_days', 'fridge_rounds', 'flyers', 'flyer_offers'};

// eine Zeile entsteht hier schon beim Zeigen, von Mika ist sie erst mit einem Wert in dieser Spalte
const ownWith = {'outing_marks': 'mark'};

String ownRows(String table) => switch (ownWith[table]) {
  final column? => '(SELECT * FROM "$table" WHERE "$column" IS NOT NULL)',
  null => '"$table"',
};

// ohne die Zeilen, die die App selbst anlegt, sonst hätte auch ein leeres Handy einen Eintrag; die Akte zählt eigens
final _dated =
    "SELECT m.name, c.name AS stamp FROM sqlite_master m JOIN pragma_table_info(m.name) c WHERE m.type = 'table' "
    "AND (c.name = 'updated_at' OR m.name = 'completions' AND c.name IN ('done_at', 'deleted_at')) "
    "AND m.name NOT IN (${{...selfMade, ...healthTables}.map((t) => "'$t'").join(', ')})";

// julianday, weil die Zeiten als Text mit verschiedenen Zeitzonen dastehen
String _newest(String from, String stamp) =>
    'SELECT $stamp AS at FROM $from WHERE $stamp IS NOT NULL ORDER BY julianday($stamp) DESC LIMIT 1';

DateTime? _latest(List<DateTime> times) => times.isEmpty ? null : times.reduce((a, b) => a.isAfter(b) ? a : b);

Future<DateTime?> lastEntry(AppDb db, {Set<String>? only}) async => _latest([
  for (final table in await db.customSelect(_dated).get())
    if (only?.contains(table.read<String>('name')) ?? true)
      for (final row
          in await db.customSelect(_newest(ownRows(table.read<String>('name')), table.read<String>('stamp'))).get())
        ?DateTime.tryParse(row.read<String>('at'))?.toLocal(),
]);

// alles an der Arbeitskopie, schritt.db bleibt unberührt; bei einem Fehler ist der Arbeitsordner weg
// rescue: schritt.db geht nicht auf, dann kommt die Sicherung auch ohne die Akte von dort
// health zählt nur, wenn sureSide keine Antwort hat
Future<void> prepareBackup(
  File file, {
  required String password,
  required String key,
  bool rescue = false,
  HealthSide? health,
  Future<AppDb> Function(File file, String key) open = AppDb.open,
}) async {
  try {
    final akte = await _weigh(file.path, pickedFile(file).path, password, key, rescue, health);
    final mine = await _mine(file.path, key, rescue);
    final fresh = await pickedFile(file).rename(freshFile(file).path);
    final photos = Directory('${workDir(file).path}/fotos')..createSync();
    final counts = await _adopt(fresh.path, password, key, photos.path, akte.photos, akte.chosen);
    // eine ältere Fassung stellt hier um, ihre Kopie landet im Arbeitsordner
    final db = await open(fresh, key);
    try {
      await db.prefs();
    } finally {
      await db.close();
    }
    final kept = akte.phone == null ? const <String, int>{} : await _putHealth(fresh.path, key, akte.phone!);
    // erst hier: vor dem Umstellen fehlen einer älteren Sicherung die Tabellen
    final (:sizes, :lost) = await _sift(fresh.path, file.path, key, rescue);
    final joined = await joinInto(fresh.path, key, (rows: mine.rows, left: mine.left || lost));
    // was aus schritt.db dazukam, zählt statt der Zeilen aus der Sicherung
    await _verify(fresh.path, key, {...counts, ...kept, ...sizes, ...joined});
    await _settle(photos, file.parent);
  } catch (e) {
    final refused = refusal(e);
    // dann fragt die Seite nach und braucht die Auswahl noch
    if (refused.fault != BackupFault.health) await dropWork(file);
    throw refused;
  }
}

// was schon daliegt, bleibt: noch gilt die alte Datenbank, und die kennt vielleicht dasselbe Foto
Future<void> _settle(Directory photos, Directory home) async {
  for (final jpeg in await photos.list(recursive: true).toList()) {
    if (jpeg is! File) continue;
    final to = File('${home.path}${jpeg.path.substring(photos.path.length)}');
    if (await to.exists()) continue;
    await to.parent.create(recursive: true);
    await jpeg.rename(to.path);
  }
}

// papers: die Fotos der Akte, die gilt
Future<Map<String, int>> _adopt(
  String path,
  String password,
  String key,
  String photos,
  Set<String> papers,
  bool chosen,
) => Isolate.run(() {
  try {
    final raw = sqlite3.open(path);
    try {
      unlockWith(raw, password);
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
      final counts = _counts(raw);
      // einzeln geholt, alle zusammen wären schnell über 100 MB im Speicher
      for (final row in raw.select('SELECT path FROM $backupThumbs')) {
        final path = row.columnAt(0) as String;
        if (!ownPhoto.hasMatch(path) || isHealthPhoto(path) && !papers.contains(path)) continue;
        final jpeg =
            raw.select('SELECT jpeg FROM $backupThumbs WHERE path = ?', [path]).single.columnAt(0) as List<int>;
        File('$photos/$path')
          ..createSync(recursive: true)
          ..writeAsBytesSync(jpeg, flush: true);
      }
      raw
        ..execute('BEGIN')
        ..execute('DROP TABLE $backupThumbs')
        ..execute('DELETE FROM cal_links')
        // die Kennungen der Kalender gelten nur auf dem alten Handy, nach Rechten fragt ein neues noch mal
        ..execute("UPDATE settings SET read_calendar_ids = '[]', target_calendar_id = NULL, notify_asked = 0")
        ..execute('PRAGMA application_id = ${chosen ? healthChosen : 0}')
        ..execute('COMMIT')
        ..execute('PRAGMA rekey = "x\'$key\'"');
      return counts;
    } finally {
      raw.close();
    }
  } catch (e) {
    throw refusal(e);
  }
});

// ein Lesefehler nicht: ist der Speicher dort defekt, käme er bei jedem Versuch wieder
const _passing = {SqlError.SQLITE_BUSY, SqlError.SQLITE_LOCKED, SqlError.SQLITE_NOMEM};

typedef _Health = ({HealthLook look, Object? on, Map<String, ResultSet> tables});

// phone null: die Zeilen in der Sicherung bleiben, wie sie sind; chosen: sie gelten statt der vom Handy
typedef _Weighed = ({_Health? phone, Set<String> photos, bool chosen});

Future<_Weighed> _weigh(String home, String picked, String password, String key, bool rescue, HealthSide? health) =>
    Isolate.run(() {
      try {
        final raw = sqlite3.open(picked, mode: OpenMode.readOnly);
        final HealthLook backup;
        final Set<String> photos;
        try {
          unlockWith(raw, password);
          backup = _lookAtHealth(raw);
          photos = {if (hasTable(raw, 'findings')) ..._photosIn(raw.select('SELECT photos FROM findings'))};
        } finally {
          raw.close();
        }
        final _Health? mine;
        try {
          mine = _readHealth(home, key);
        } catch (e) {
          // sonst käme nie wieder eine Sicherung zurück; belegt geht vorbei, und wer die vom Handy will, bekommt keine andere
          if (health != HealthSide.phone && (rescue || e is! SqliteException || !_passing.contains(e.resultCode))) {
            return (phone: null, photos: photos, chosen: false);
          }
          // nicht über refusal, sonst hieße es, die Sicherung sei beschädigt
          throw const BackupRefused(BackupFault.failed, 'Gesundheitsakte');
        }
        final sure = sureSide(phone: mine?.look ?? _noHealth, backup: backup);
        return switch (sure ?? health) {
          null => throw const BackupRefused(BackupFault.health),
          HealthSide.phone => (phone: mine, photos: {..._photosIn(mine?.tables['findings'])}, chosen: false),
          HealthSide.backup => (phone: null, photos: photos, chosen: sure == null),
        };
      } catch (e) {
        throw refusal(e);
      }
    });

Iterable<String> _photosIn(ResultSet? findings) => [
  for (final row in findings ?? const <Row>[]) ...healthPaths(row['photos']),
];

// ersetzt alle Tabellen der Akte, zurück kommt die Zahl der Zeilen je Tabelle
Future<Map<String, int>> _putHealth(String fresh, String key, _Health mine) => Isolate.run(() {
  try {
    final raw = sqlite3.open(fresh);
    try {
      unlock(raw, key);
      raw.execute('BEGIN');
      for (final table in healthTables) {
        raw.execute('DELETE FROM $table');
        _put(raw, table, mine.tables[table] ?? const []);
      }
      if (mine.on case final on?) raw.execute('UPDATE settings SET health_on = ?', [on]);
      raw.execute('COMMIT');
    } finally {
      raw.close();
    }
    return {for (final table in healthTables) table: mine.tables[table]?.length ?? 0};
  } catch (e) {
    throw refusal(e);
  }
});

void _put(Database raw, String table, List<Map<String, Object?>> rows) {
  if (rows.isEmpty) return;
  final columns = rows.first.keys;
  final put = raw.prepare(
    'INSERT INTO $table (${columns.join(', ')}) VALUES (${List.filled(columns.length, '?').join(', ')})',
  );
  for (final row in rows) {
    put.execute([...row.values]);
  }
  put.close();
}

typedef _Rows = List<Map<String, Object?>>;

typedef TableRows = Map<String, _Rows>;

typedef _Goals = ({
  String days,
  String count,
  String picks,
  String goal,
  String at,
  // als Ziel: es geht weiter wie ohne Wahl
  String open,
  GoalBook Function({required GoalBook phone, required GoalBook saved}) merge,
});

const _goals = <_Goals>[
  (days: 'climb_days', count: 'steps', picks: 'climb_picks', goal: 'peak', at: 'at_m', open: '', merge: _mergeClimb),
  (
    days: 'hut_days',
    count: 'hands',
    picks: 'hut_picks',
    goal: 'part',
    at: 'at_hands',
    open: 'next_open',
    merge: hutMerge,
  ),
];

const goalTables = ['climb_days', 'climb_picks', 'hut_days', 'hut_picks'];

// geht einer nicht, kommen die anderen trotzdem
const _areas = [
  ['climb_days', 'climb_picks'],
  ['hut_days', 'hut_picks'],
  ['pulse_hours'],
  ['oxygen_nights'],
  ['workouts'],
  ['cabinet_items'],
];

// Schlüssel und Wert, bei gleichem Schlüssel gilt das Handy
const _measured = {'pulse_hours': ('hour', 'bpm'), 'oxygen_nights': ('day', 'percent')};

GoalBook _mergeClimb({required GoalBook phone, required GoalBook saved}) => climbMerge(
  peaks: [
    for (final MapEntry(key: id, value: (valley, top)) in peakEnds.entries)
      Peak(id: id, heights: Uint32List.fromList([valley, top])),
  ],
  phone: phone,
  saved: saved,
);

TableRows _rowsOf(Database raw, Iterable<String> tables) => {
  for (final t in tables)
    if (hasTable(raw, t)) t: [for (final row in raw.select('SELECT * FROM $t')) Map.of(row)],
};

// left: davon ließ sich etwas nicht lesen
typedef Mine = ({TableRows rows, bool left});

// was vom Handy mit der Sicherung zusammengeht
Future<Mine> _mine(String home, String key, bool rescue) => Isolate.run(() {
  final rows = <String, _Rows>{};
  if (!File(home).existsSync()) return (rows: rows, left: false);
  var left = false;
  // dieselbe Regel wie bei der Akte in _weigh
  void skip(Object e) {
    if (!rescue && e is SqliteException && _passing.contains(e.resultCode)) {
      throw const BackupRefused(BackupFault.failed, 'Bergtour, Puls und Hausapotheke');
    }
    left = true;
  }

  try {
    final raw = sqlite3.open(home, mode: OpenMode.readOnly);
    try {
      raw.execute('PRAGMA busy_timeout = 5000');
      unlock(raw, key);
      for (final area in _areas) {
        try {
          rows.addAll(_rowsOf(raw, area));
        } on SqliteException catch (e) {
          skip(e);
        }
      }
    } finally {
      raw.close();
    }
  } on BackupRefused {
    rethrow;
  } catch (e) {
    skip(e);
  }
  return (rows: rows, left: left);
});

// line fehlt bei den Wegen, sonst lägen alle Linien im Speicher
const _sifted = {
  'sleep': '*',
  'naps': '*',
  'pulse_hours': '*',
  'oxygen_nights': '*',
  'walks': 'id, day, started_at, updated_at, deleted_at',
};

// an einer anderen Zeile scheitert später jede Seite, die sie liest
bool readable(String table, Map<String, Object?> row) {
  bool times(List<String> must, List<String> may) =>
      must.every((c) => _isTime(row[c])) && may.every((c) => row[c] == null || _isTime(row[c]));
  return switch (table) {
    'sleep' =>
      _isDay(row['day']) &&
          _isCount(row['minutes']) &&
          [
            'latency_min',
            'wakings',
            'awake_min',
            'rested',
            'watch_min',
          ].every((c) => row[c] == null || _isCount(row[c])) &&
          (row['source'] == null || SleepSource.values.asNameMap().containsKey(row['source'])) &&
          times(['updated_at'], ['bed_at', 'up_at', 'deleted_at']),
    'naps' =>
      _isDay(row['day']) && _isCount(row['minutes']) && times(['start_at', 'end_at', 'updated_at'], ['deleted_at']),
    'pulse_hours' => _isCount(row['bpm']),
    'oxygen_nights' => _isDay(row['day']) && _isCount(row['percent']),
    'walks' => _isDay(row['day']) && times(['started_at', 'updated_at'], ['deleted_at']),
    _ => true,
  };
}

String _keyOf(String table) => _measured[table]?.$1 ?? 'id';

// dieselbe Zeile auf dem Handy; je Tag gibt es nur eine Nacht, dort vielleicht mit anderer id, außer sie ist gelöscht
List<Map<String, Object?>> sameHere(Database raw, String table, Map<String, Object?> odd) {
  final key = _keyOf(table);
  final night = table == 'sleep' && odd['deleted_at'] == null && _isDay(odd['day']);
  return [
    for (final row in raw.select(
      'SELECT * FROM "$table" WHERE $key = ?1 ${night ? 'OR day = ?2 AND deleted_at IS NULL' : ''} ORDER BY $key = ?1 DESC',
      [odd[key], if (night) odd['day']],
    ))
      Map.of(row),
  ];
}

bool _isZone(String zone) {
  try {
    dayAt(atMs: 0, timeZone: zone, dayStartMin: 0);
    return true;
  } catch (_) {
    return false;
  }
}

// wirft Unlesbares hinaus, dafür kommt dieselbe Zeile vom Handy, wenn sie dort lesbar ist
Future<({Map<String, int> sizes, bool lost})> _sift(String fresh, String home, String key, bool rescue) async {
  final (:sizes, :lost, :zones) = await Isolate.run(() {
    final raw = sqlite3.open(fresh);
    try {
      unlock(raw, key);
      final sizes = <String, int>{};
      var lost = false;
      raw.execute('BEGIN');
      for (final MapEntry(key: table, value: columns) in _sifted.entries) {
        final odd = [
          for (final row in raw.select('SELECT $columns FROM $table'))
            if (!readable(table, row)) Map.of(row),
        ];
        if (odd.isEmpty) continue;
        for (final row in odd) {
          raw.execute('DELETE FROM $table WHERE ${_keyOf(table)} = ?', [row[_keyOf(table)]]);
        }
        final back = _onPhone(home, key, rescue, table, odd).where((own) => putBack(raw, table, own).isNotEmpty).length;
        lost = lost || back < odd.length;
        sizes[table] = raw.select('SELECT count(*) FROM $table').single.columnAt(0) as int;
      }
      raw.execute('COMMIT');
      final zones = [for (final row in raw.select('SELECT DISTINCT zone FROM walks')) row.columnAt(0)];
      return (sizes: sizes, lost: lost, zones: zones);
    } finally {
      raw.close();
    }
  });
  final unknown = [
    for (final zone in zones)
      if (zone is! String || !_isZone(zone)) zone,
  ];
  if (unknown.isNotEmpty) await Isolate.run(() => _homeZone(fresh, key, unknown));
  return (sizes: sizes, lost: lost);
}

// wie beim Umstellen auf Fassung 20: die Linie lässt sich nicht noch mal aufnehmen
void _homeZone(String fresh, String key, List<Object?> unknown) {
  final raw = sqlite3.open(fresh);
  try {
    unlock(raw, key);
    raw.execute(
      'UPDATE walks SET zone = (SELECT time_zone FROM settings) WHERE zone IN (${List.filled(unknown.length, '?').join(', ')})',
      unknown,
    );
  } finally {
    raw.close();
  }
}

// was davon hineinkam; neben einer gelöschten Nacht steht am selben Tag vielleicht noch die gültige
List<Map<String, Object?>> putBack(Database raw, String table, List<Map<String, Object?>> own) {
  final back = <Map<String, Object?>>[];
  for (final row in own.where((r) => readable(table, r))) {
    raw.execute(
      'INSERT OR IGNORE INTO "$table" (${row.keys.join(', ')}) VALUES (${List.filled(row.length, '?').join(', ')})',
      [...row.values],
    );
    if (raw.updatedRows == 0) continue;
    back.add(row);
    if (row['deleted_at'] == null) break;
  }
  return back;
}

// je Zeile aus odd, was auf dem Handy dazu steht; leer auch, wenn die Datei dort nicht aufgeht
List<_Rows> _onPhone(String home, String key, bool rescue, String table, _Rows odd) {
  if (!File(home).existsSync()) return const [];
  Database? raw;
  try {
    raw = sqlite3.open(home, mode: OpenMode.readOnly);
    raw.execute('PRAGMA busy_timeout = 5000');
    unlock(raw, key);
    return [for (final row in odd) sameHere(raw, table, row)];
  } catch (e) {
    // dieselbe Regel wie in _mine
    if (!rescue && e is SqliteException && _passing.contains(e.resultCode)) {
      throw const BackupRefused(BackupFault.failed, 'Schlaf und Puls');
    }
    return const [];
  } finally {
    raw?.close();
  }
}

// zurück kommt die Zahl der Zeilen je Tabelle; send: was vom Stand des Servers abweicht, wartet im Ausgang
Future<Map<String, int>> joinInto(String fresh, String key, Mine mine, {bool send = false}) async {
  final own = {
    for (final area in _areas)
      if (area.any((t) => mine.rows[t]?.isNotEmpty ?? false))
        for (final t in area) t: mine.rows[t]!,
  };
  // die Brücke gibt es nur im Haupt-Isolate, darum drei Schritte
  final there = await Isolate.run(() {
    final raw = sqlite3.open(fresh, mode: OpenMode.readOnly);
    try {
      unlock(raw, key);
      return _rowsOf(raw, own.keys.where((t) => !_measured.containsKey(t)).toList());
    } finally {
      raw.close();
    }
  });
  var left = mine.left;
  final joined = <TableRows>[];
  void join(TableRows Function() area) {
    try {
      joined.add(area());
    } catch (e) {
      logCause('Nicht zusammengeführt', e);
      left = true;
    }
  }

  for (final g in _goals) {
    if (!own.containsKey(g.days)) continue;
    join(() {
      final (:rows, :short) = _joinGoals(g, own, there, asLong: send);
      left = left || short;
      return rows;
    });
  }
  if (own['workouts'] case final moves?) join(() => {'workouts': _joinMoves(moves, there['workouts']!)});
  if (own['cabinet_items'] case final packs?) {
    join(() => {'cabinet_items': _joinCabinet(packs, there['cabinet_items']!)});
  }
  final measured = {for (final t in _measured.keys) t: ?own[t]};
  return _putJoined(fresh, key, joined, there, measured, send: send, left: left);
}

// odd lässt sich nicht deuten und bleibt, wie es ist; bei gleichem Schlüssel gilt die Zeile vom Handy
({_Rows mine, _Rows there, Map<Object?, Map<String, Object?>> odd}) _split(
  _Rows mine,
  _Rows there,
  bool Function(Map<String, Object?> row) clear,
) => (
  mine: mine.where(clear).toList(),
  there: there.where(clear).toList(),
  odd: {
    for (final row in there.followedBy(mine))
      if (!clear(row)) row.values.first: row,
  },
);

bool _isDay(Object? day) => day is String && realDay(day) != null;

// mehr passt nicht durch die Brücke
bool _isCount(Object? n) => n is int && n >= 0 && n <= 0xffffffff;

bool _isMonth(Object? month) => month == null || month is String && realMonth(month) != null;

bool _isTime(Object? at) => at is String && DateTime.tryParse(at) != null;

GoalBook _book(_Goals g, _Rows days, _Rows picks) => GoalBook(
  days: [for (final d in days) TallyDay(day: d['day'] as String, count: d[g.count] as int)],
  picks: [for (final p in picks) GoalPick(goal: p[g.goal] as String, at: p[g.at] as int, on_: p['day'] as String)],
);

// asLong: nie kürzer als dort, der Server behielte sonst das Ende der alten Liste
// short: eine Zeile vom Handy rechnet nicht mit, dann steht der Berg vielleicht tiefer als vorher
({TableRows rows, bool short}) _joinGoals(_Goals g, TableRows mine, TableRows there, {required bool asLong}) {
  final tally = _split(mine[g.days]!, there[g.days]!, (d) => _isDay(d['day']) && _isCount(d[g.count]));
  final chosen = _split(
    mine[g.picks]!,
    there[g.picks]!,
    (p) => _isDay(p['day']) && _isCount(p[g.at]) && p[g.goal] is String,
  );
  final GoalBook(:days, :picks) = g.merge(
    phone: _book(g, tally.mine, chosen.mine),
    saved: _book(g, tally.there, chosen.there),
  );
  final here = {for (final d in tally.mine) d['day']: d};
  final saved = {for (final d in tally.there) d['day']: d};
  final known = [...chosen.there, ...chosen.mine];
  // die Nummern der Zeilen, die niemand deuten kann, bleiben besetzt
  int after(int seq) => chosen.odd.containsKey(seq + 1) ? after(seq + 1) : seq + 1;
  if (asLong) {
    final last = there[g.picks]!.map((p) => p['seq'] as int).fold(0, max);
    final free = [for (var seq = after(0); seq <= last; seq = after(seq)) seq].length;
    // dieselbe Wahl noch einmal ab derselben Stelle ändert nichts
    while (picks.length < free) {
      picks.add(picks.lastOrNull ?? GoalPick(goal: g.open, at: 0, on_: days.first.day));
    }
  }
  // nicht jetzt: beim Anmelden hieße es sonst, Mika hätte hier gerade etwas eingetragen
  final stamp = _latest([for (final p in known) ?DateTime.tryParse('${p['updated_at']}')])?.toUtc().toIso8601String();
  Map<String, Object?> line(int seq, GoalPick pick) {
    final row = {'seq': seq, g.goal: pick.goal, g.at: pick.at, 'day': pick.on_};
    return known.where((p) => row.entries.every((c) => p[c.key] == c.value)).firstOrNull ??
        {...row, 'updated_at': stamp ?? '${pick.on_}T00:00:00.000Z'};
  }

  var seq = 0;
  final counted = {for (final d in days) d.day};
  final lost = mine[g.days]!.where((d) => !tally.mine.contains(d) && !counted.contains(d['day']));
  final rows = {
    g.days: [
      for (final TallyDay(:day, :count) in days)
        saved[day]?[g.count] == count ? saved[day]! : {...(here[day] ?? saved[day]!), g.count: count},
      for (final MapEntry(key: day, value: row) in tally.odd.entries)
        if (!counted.contains(day)) row,
    ],
    g.picks: [for (final pick in picks) line(seq = after(seq), pick), ...chosen.odd.values],
  };
  return (rows: rows, short: lost.isNotEmpty || chosen.mine.length < mine[g.picks]!.length);
}

_Rows _joinMoves(_Rows mine, _Rows there) {
  int ms(Object? at) => DateTime.parse(at as String).millisecondsSinceEpoch;
  final kinds = MoveKind.values.asNameMap();
  MoveFact fact(Map<String, Object?> w) => MoveFact(
    id: w['id'] as String,
    day: w['day'] as String,
    startMs: ms(w['start_at']),
    endMs: ms(w['end_at']),
    // eine Art aus einer neueren Fassung, in der Zeile bleibt ihr Name
    kind: kinds[w['kind']] ?? MoveKind.other,
    off: w['deleted_at'] != null,
  );
  final moves = _split(mine, there, (w) => _isDay(w['day']) && _isTime(w['start_at']) && _isTime(w['end_at']));
  final known = [for (final w in moves.mine.followedBy(moves.there)) (row: w, fact: fact(w))];
  final merged = mergeMoves(phone: [...moves.mine.map(fact)], saved: [...moves.there.map(fact)]);
  final ids = {for (final m in merged) m.id};
  return [
    for (final m in merged)
      if (known.firstWhere((w) => w.fact.id == m.id && w.fact.startMs == m.startMs && w.fact.endMs == m.endMs) case (
        :final row,
        fact: _,
      ))
        {...row, 'deleted_at': m.off ? row['deleted_at'] ?? DateTime.now().toUtc().toIso8601String() : null},
    for (final MapEntry(key: id, value: row) in moves.odd.entries)
      if (!ids.contains(id)) row,
  ];
}

// auch Weggeworfenes ist eine Zeile und kommt so nicht aus der Sicherung zurück
_Rows _joinCabinet(_Rows mine, _Rows there) {
  List<CabinetStamp> stamps(_Rows rows) => [
    for (final c in rows)
      CabinetStamp(id: c['id'] as String, changedMs: DateTime.parse(c['updated_at'] as String).millisecondsSinceEpoch),
  ];
  final packs = _split(mine, there, (c) => _isTime(c['updated_at']) && _isMonth(c['expires']));
  final here = {for (final c in packs.mine) c['id']: c};
  final saved = {for (final c in packs.there) c['id']: c};
  final merged = cabinetMerge(phone: stamps(packs.mine), saved: stamps(packs.there));
  return [
    for (final CabinetPick(:id, saved: fromFile) in merged) (fromFile ? saved : here)[id]!,
    for (final MapEntry(key: id, value: row) in packs.odd.entries)
      if (!here.containsKey(id) && !saved.containsKey(id)) row,
  ];
}

Future<Map<String, int>> _putJoined(
  String fresh,
  String key,
  List<TableRows> joined,
  TableRows there,
  TableRows measured, {
  required bool send,
  required bool left,
}) => Isolate.run(() {
  try {
    final counts = <String, int>{};
    var short = left;
    final raw = sqlite3.open(fresh);
    try {
      unlock(raw, key);
      raw.execute('BEGIN');
      // nimmt die neue Datei etwas nicht an, bleibt der Bereich dort, wie er war
      bool whole(Map<String, int> Function() put) {
        raw.execute('SAVEPOINT bereich');
        try {
          final sizes = put();
          final now = _counts(raw);
          if (sizes.entries.any((t) => now[t.key] != t.value)) {
            throw const BackupRefused(BackupFault.failed, 'unvollständig');
          }
          counts.addAll(sizes);
          return true;
        } catch (e) {
          if (e is! BackupRefused && !(e is SqliteException && e.resultCode == SqlError.SQLITE_CONSTRAINT)) rethrow;
          logCause('Nicht zusammengeführt', e);
          raw.execute('ROLLBACK TO bereich');
          short = true;
          return false;
        } finally {
          if (!raw.autocommit) raw.execute('RELEASE bereich');
        }
      }

      // die erste Spalte ist überall der Schlüssel
      _Rows unlike(String table, _Rows rows) {
        final old = {for (final row in there[table]!) row.values.first: row};
        return rows.where((row) => !mapEquals(old[row.values.first], row)).toList();
      }

      final waiting = <List<Object?>>[];
      for (final area in joined) {
        final changed = {for (final MapEntry(key: table, value: rows) in area.entries) table: unlike(table, rows)};
        final put = whole(() {
          for (final MapEntry(key: table, value: rows) in area.entries) {
            if (changed[table]!.isEmpty && rows.length == there[table]!.length) continue;
            raw.execute('DELETE FROM $table');
            _put(raw, table, rows);
          }
          return {for (final MapEntry(key: table, value: rows) in area.entries) table: rows.length};
        });
        if (!put) continue;
        for (final MapEntry(key: table, value: rows) in changed.entries) {
          waiting.addAll([
            for (final row in rows) [table, '${row.values.first}'],
          ]);
        }
      }
      for (final MapEntry(key: table, value: rows) in measured.entries) {
        final (id, value) = _measured[table]!;
        whole(() {
          final saved = {
            for (final row in raw.select('SELECT $id, $value FROM $table')) row.columnAt(0): row.columnAt(1),
          };
          final put = raw.prepare(
            'INSERT INTO $table ($id, $value) VALUES (?, ?) ON CONFLICT ($id) DO UPDATE SET $value = excluded.$value',
          );
          for (final row in rows) {
            if (!readable(table, row)) {
              short = short || !saved.containsKey(row[id]);
              continue;
            }
            put.execute([row[id], row[value]]);
            saved[row[id]] = row[value];
          }
          put.close();
          return {table: saved.length};
        });
      }
      if (send) {
        // gemischt wie in enqueueAll
        for (final entry in waiting..shuffle()) {
          raw.execute('INSERT INTO outbox (tbl, row_key) VALUES (?, ?)', entry);
        }
      }
      if (short) {
        final chosen = raw.select('PRAGMA application_id').single.columnAt(0) == healthChosen;
        raw.execute('PRAGMA application_id = ${chosen ? healthChosen ^ joinLeft : joinLeft}');
      }
      raw.execute('COMMIT');
    } finally {
      raw.close();
    }
    return counts;
  } catch (e) {
    throw refusal(e);
  }
});

// null: hier gibt es noch keine Datei oder eine aus einer Fassung ohne Akte
_Health? _readHealth(String home, String key) {
  if (!File(home).existsSync()) return null;
  final raw = sqlite3.open(home, mode: OpenMode.readOnly);
  try {
    // die App schreibt vielleicht gerade noch
    raw.execute('PRAGMA busy_timeout = 5000');
    unlock(raw, key);
    final there = healthTables.where((t) => hasTable(raw, t)).toList();
    if (there.isEmpty) return null;
    return (
      look: _lookAtHealth(raw),
      on: _healthOn(raw),
      tables: {for (final t in there) t: raw.select('SELECT * FROM $t')},
    );
  } finally {
    raw.close();
  }
}

// an den Einstellungen soll die Akte nicht scheitern
Object? _healthOn(Database raw) {
  try {
    return raw.select('SELECT health_on FROM settings').single.columnAt(0);
  } catch (_) {
    return null;
  }
}

Map<String, int> _counts(Database raw) => {
  for (final t in raw.select(
    "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT IN ('cal_links', '$backupThumbs')",
  ))
    t['name'] as String: raw.select('SELECT count(*) FROM "${t['name']}"').single.columnAt(0) as int,
};

const _grows = {'area_switches', 'diary_fields', 'hints_dismissed'};

Future<void> _verify(String path, String key, Map<String, int> counts) => Isolate.run(() {
  try {
    final raw = sqlite3.open(path, mode: OpenMode.readOnly);
    try {
      unlock(raw, key);
      final now = _counts(raw);
      final whole =
          raw.select('PRAGMA integrity_check').first.columnAt(0) == 'ok' &&
          raw.select('PRAGMA foreign_key_check').isEmpty &&
          raw.userVersion == AppDb.newest &&
          // Bereiche, Kartenfelder und Hinweise legt das Umstellen selbst an, alles andere bleibt genau gleich
          counts.entries.every((t) => _grows.contains(t.key) ? (now[t.key] ?? -1) >= t.value : now[t.key] == t.value);
      if (!whole) throw const BackupRefused(BackupFault.failed, 'unvollständig');
    } finally {
      raw.close();
    }
    if (['-journal', '-wal', '-shm'].any((end) => File('$path$end').existsSync())) {
      throw const BackupRefused(BackupFault.failed, 'Journal');
    }
    File(path).openSync(mode: FileMode.append)
      ..flushSync()
      ..closeSync();
  } catch (e) {
    throw refusal(e);
  }
});

// ab hier gilt die Sicherung, mit neuem Schlüssel erst nach switchKey: jeder Start bringt den Tausch zu Ende
Future<void> switchOver(File file, {String? newKey}) async {
  final ready = readyFile(file);
  if (await ready.exists()) await setReadyAside(file);
  // ein Vermerk aus einem gescheiterten Versuch gälte sonst für diese Datei
  await (newKey == null ? dropKeyNote(ready) : noteKey(ready, newKey));
  await freshFile(file).rename(ready.path);
}
