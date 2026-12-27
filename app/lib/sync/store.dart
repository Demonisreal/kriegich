import 'dart:convert';

import 'package:drift/drift.dart';

import '../calendar/calendar.dart' show appDayOf;
import '../data/db.dart';
import 'tables.dart';

enum SyncPhase {
  none('none'),
  active('active'),
  signedOut('signed_out'),
  moved('moved');

  const SyncPhase(this.text);

  // so steht es in sync_state
  final String text;
}

// in last_error: selbst abgemeldet, daran muss niemand erinnern
const leftByHand = 'left';

typedef LinkState = ({
  SyncPhase phase,
  int? slot,
  String? email,
  String? userId,
  String? epoch,
  DateTime checkDue,
  bool checking,
  int checkCursor,
  DateTime? recheckAt,
  bool clearing,
  String? askedEpoch,
  int? askedCursor,
  int surplus,
  int broken,
  // je Tabelle die Datensätze, ohne die dieses Handy geholt hat
  Map<String, List<String>> spared,
  int? announced,
  DateTime? lastOkAt,
  String? lastError,
});

// bis der erste ganze Vergleich durch ist, kann auf dem Server mehr fehlen, als im Ausgang steht
bool notCompared(LinkState link) => link.checking || link.clearing || link.checkDue == _at(0);

typedef Pending = ({int n, String table, String rowKey});

// day ist der App-Tag der letzten Änderung, null, wenn die Tabelle keinen Zeitpunkt kennt
typedef Waiting = ({SyncPart part, String? day, bool stuck, int count});

DateTime _at(int seconds) => DateTime.fromMillisecondsSinceEpoch(seconds * 1000);

int _seconds(DateTime at) => at.millisecondsSinceEpoch ~/ 1000;

final _everyRow = [for (final t in syncTables) "SELECT '${t.name}' AS tbl, ${keySql(t, 't')} AS k FROM \"${t.name}\" t"]
    .join(' UNION ALL ');

const _pairs = r"SELECT value ->> '$[0]', value ->> '$[1]' FROM json_each(?)";

String _json(Map<SyncTable, List<String>> keys) => jsonEncode([
  for (final MapEntry(key: t, value: rowKeys) in keys.entries)
    for (final rowKey in rowKeys) [t.name, rowKey],
]);

class SyncStore {
  SyncStore(this.db);

  final AppDb db;

  // gelten für die eine Verbindung der App, in der Datei stehen sie nicht
  Future<void> installTriggers() async {
    final script = StringBuffer();
    for (final t in syncTables) {
      final synced = t.local.isEmpty
          ? ''
          : ' OF ${[for (final c in await db.customSelect('PRAGMA table_info("${t.name}")').get())
              if (!t.local.contains(c.read<String>('name'))) '"${c.read<String>('name')}"'].join(', ')}';
      final key = keySql(t, 'NEW');
      for (final (short, event) in [('ins', 'INSERT'), ('upd', 'UPDATE$synced')]) {
        // löschen und einfügen: die Konfliktregel des auslösenden Befehls gälte auch hier
        script.writeln(
          'CREATE TEMP TRIGGER IF NOT EXISTS sync_${short}_${t.name} AFTER $event ON main."${t.name}" '
          "WHEN (SELECT phase FROM main.sync_state WHERE id = 1) != 'none' BEGIN "
          "DELETE FROM outbox WHERE tbl = '${t.name}' AND row_key = $key; "
          "INSERT INTO outbox (tbl, row_key) VALUES ('${t.name}', $key); END;",
        );
      }
    }
    await db.customStatement('$script');
  }

  Future<LinkState> state() async {
    final row = await db.customSelect('SELECT * FROM sync_state WHERE id = 1').getSingle();
    final phase = row.read<String>('phase');
    return (
      phase: SyncPhase.values.firstWhere((p) => p.text == phase),
      slot: row.read<int?>('slot'),
      email: row.read<String?>('email'),
      userId: row.read<String?>('user_id'),
      epoch: row.read<String?>('epoch'),
      checkDue: _at(row.read<int>('check_due')),
      checking: row.read<bool>('checking'),
      checkCursor: row.read<int>('check_cursor'),
      recheckAt: switch (row.read<int?>('recheck_at')) {
        null => null,
        final seconds => _at(seconds),
      },
      clearing: row.read<bool>('clearing'),
      askedEpoch: row.read<String?>('asked_epoch'),
      askedCursor: row.read<int?>('asked_cursor'),
      surplus: row.read<int>('surplus'),
      broken: row.read<int>('broken'),
      spared: {
        for (final MapEntry(key: table, value: ids)
            in (jsonDecode(row.read<String?>('spared') ?? '{}') as Map<String, Object?>).entries)
          table: [...(ids! as List).cast<String>()],
      },
      announced: row.read<int?>('announced'),
      lastOkAt: row.read<DateTime?>('last_ok_at'),
      lastError: row.read<String?>('last_error'),
    );
  }

  // die Epoche schützt eine Anmeldung, die inzwischen gelaufen ist
  Future<void> leave(SyncPhase to, {required String epoch, String? why}) => db.customStatement(
    "UPDATE sync_state SET phase = ?, last_error = COALESCE(?, last_error) "
    "WHERE id = 1 AND phase = 'active' AND epoch = ?",
    [to.text, why, epoch],
  );

  // vor dem ersten Hochladen, damit ein zweiter Anlauf denselben Schlüssel zeigt
  Future<void> firstKey(int slot) => db.customStatement('UPDATE sync_state SET slot = ? WHERE id = 1', [slot]);

  // vor jeder Übernahme; ohne Cursor gilt keine frühere Wahl mehr
  Future<void> asking({String? epoch, int? cursor, bool clearing = false}) => db.customStatement(
    'UPDATE sync_state SET asked_epoch = ?, asked_cursor = ?, clearing = ? WHERE id = 1',
    [epoch, cursor, clearing ? 1 : 0],
  );

  // sonst fehlte, was während eines Vergleichs vor der Anmeldung dazukommt
  Future<void> countOn() =>
      db.customStatement("UPDATE sync_state SET phase = 'signed_out' WHERE id = 1 AND phase = 'none'");

  Future<void> forgetCheck() =>
      db.customStatement('UPDATE sync_state SET checking = 0, check_cursor = 0, check_due = 0 WHERE id = 1');

  // ab jetzt schreibt dieses Handy; first: der Server ist leer, alles muss hinaus
  Future<void> activate({
    required int slot,
    required String email,
    required String userId,
    required String epoch,
    DateTime? first,
  }) => db.transaction(() async {
    await db.customStatement(
      "UPDATE sync_state SET phase = 'active', slot = ?, email = ?, user_id = ?, epoch = ?, asked_epoch = NULL, "
      'asked_cursor = NULL, announced = NULL, last_error = NULL WHERE id = 1',
      [slot, email, userId, epoch],
    );
    if (first == null) return;
    await enqueueAll();
    await checked(next: first, cleared: true);
  });

  // ein Lauf kann nach dem Abmelden enden, dann bleibt leftByHand stehen
  Future<void> succeeded(DateTime at) => db.customUpdate(
    "UPDATE sync_state SET last_ok_at = ?, last_error = CASE phase WHEN 'active' THEN NULL ELSE last_error END "
    'WHERE id = 1',
    variables: [Variable(at)],
  );

  Future<void> note(String error) =>
      db.customStatement("UPDATE sync_state SET last_error = ? WHERE id = 1 AND phase = 'active'", [error]);

  Future<void> announced(int? open) => db.customStatement('UPDATE sync_state SET announced = ? WHERE id = 1', [open]);

  Future<({int waiting, int stuck})> open() async {
    final row = await db
        .customSelect('SELECT count(*) AS n, COALESCE(sum(stuck), 0) AS stuck FROM outbox WHERE doubt = 0')
        .getSingle();
    final stuck = row.read<int>('stuck');
    return (waiting: row.read<int>('n') - stuck, stuck: stuck);
  }

  // ab dann nachsehen, ob ein Aufruf ohne Antwort noch ankam; null: alles ist beantwortet
  Future<void> recheck(DateTime? from) =>
      db.customStatement('UPDATE sync_state SET recheck_at = ? WHERE id = 1', [from == null ? null : _seconds(from)]);

  // jede Zeile steht im Zweifel, bis der Vergleich sie gesehen hat; so geht er nach einem Abbruch weiter
  Future<void> startCheck() => db.transaction(() async {
    await db.customStatement(
      'INSERT OR IGNORE INTO outbox (tbl, row_key, doubt) SELECT tbl, k, 1 FROM ($_everyRow) ORDER BY random()',
    );
    await db.customStatement('UPDATE outbox SET stuck = 0, doubt = 1 WHERE stuck = 1');
    await db.customStatement(
      'UPDATE sync_state SET checking = 1, check_cursor = 0, surplus = 0, broken = 0 WHERE id = 1',
    );
  });

  // was seit dem Lesen geändert wurde, steht nicht mehr im Zweifel und bleibt im Ausgang
  Future<void> sawPage({
    required Map<SyncTable, List<String>> same,
    required Map<SyncTable, List<String>> differs,
    required int cursor,
    int surplus = 0,
    int broken = 0,
  }) => db.transaction(() async {
    if (same.isNotEmpty) {
      await db.customStatement('DELETE FROM outbox WHERE doubt = 1 AND (tbl, row_key) IN ($_pairs)', [_json(same)]);
    }
    if (differs.isNotEmpty) {
      await db.customStatement(
        'INSERT INTO outbox (tbl, row_key) $_pairs WHERE true ORDER BY random() '
        'ON CONFLICT (tbl, row_key) DO UPDATE SET stuck = 0, doubt = 0',
        [_json(differs)],
      );
    }
    await db.customStatement(
      'UPDATE sync_state SET check_cursor = ?, surplus = surplus + ?, broken = broken + ? WHERE id = 1',
      [cursor, surplus, broken],
    );
  });

  // was jetzt noch im Zweifel steht, fehlt auf dem Server; zurück kommt, wie viel das ist
  Future<int> checked({required DateTime next, required bool cleared}) => db.transaction(() async {
    await db.customStatement(
      'UPDATE sync_state SET checking = 0, check_due = ?${cleared ? ', clearing = 0, spared = NULL' : ''} WHERE id = 1',
      [_seconds(next)],
    );
    return db.customUpdate('UPDATE outbox SET doubt = 0 WHERE doubt = 1');
  });

  // gemischt, sonst verriete die Reihenfolge des ersten Hochladens, welche Tabelle welche ist
  Future<void> enqueueAll() => db.transaction(() async {
    // neue Nummern, damit eine alte Bestätigung nichts mehr löscht
    await db.customStatement('DELETE FROM outbox');
    await db.customStatement('INSERT INTO outbox (tbl, row_key) SELECT tbl, k FROM ($_everyRow) ORDER BY random()');
  });

  Future<List<Pending>> pending({required int after, required int limit}) async => [
    for (final row
        in await db
            .customSelect(
              'SELECT n, tbl, row_key FROM outbox WHERE stuck = 0 AND doubt = 0 AND n > ? ORDER BY n LIMIT ?',
              variables: [Variable(after), Variable(limit)],
            )
            .get())
      (n: row.read<int>('n'), table: row.read<String>('tbl'), rowKey: row.read<String>('row_key')),
  ];

  // nur genau diese Nummern, eine Änderung von unterwegs hat schon eine neue
  Future<void> settle(Iterable<int> ns) => _onEach('DELETE FROM outbox', ns);

  Future<void> stick(Iterable<int> ns) => _onEach('UPDATE outbox SET stuck = 1', ns);

  Future<void> _onEach(String act, Iterable<int> ns) async {
    if (ns.isEmpty) return;
    await db.customStatement('$act WHERE n IN (${ns.join(', ')})');
  }

  Future<Map<String, Map<String, Object?>>> rows(SyncTable t, Iterable<String> keys) async {
    if (keys.isEmpty) return const {};
    final one = '(${List.filled(t.pk.length, '?').join(', ')})';
    final found = await db
        .customSelect(
          'SELECT * FROM "${t.name}" WHERE (${t.pk.map((c) => '"$c"').join(', ')}) '
          'IN (VALUES ${List.filled(keys.length, one).join(', ')})',
          variables: [
            for (final key in keys)
              for (final part in keyParts(key)) Variable(part),
          ],
        )
        .get();
    return {for (final row in found) rowKey(t, row.data): row.data};
  }

  Future<Set<String>> keys(SyncTable t) async => {
    for (final row in await db.customSelect('SELECT ${keySql(t, 't')} AS k FROM "${t.name}" t').get())
      row.read<String>('k'),
  };

  Future<List<Waiting>> waiting() async {
    final dayStart = (await db.prefs()).dayStartMin;
    final names = {
      for (final row in await db.customSelect('SELECT DISTINCT tbl FROM outbox WHERE doubt = 0').get())
        row.read<String>('tbl'),
    };
    final counts = <(SyncPart, String?, bool), int>{};
    for (final t in syncTables.where((t) => names.contains(t.name))) {
      final entries = await db
          .customSelect(
            'SELECT o.stuck, ${t.changedAt ?? 'NULL'} AS at FROM "${t.name}" t '
            // in dieser Reihenfolge greift der Index von outbox
            'CROSS JOIN outbox o ON o.row_key = ${keySql(t, 't')} WHERE o.tbl = ? AND o.doubt = 0',
            variables: [Variable(t.name)],
          )
          .get();
      for (final row in entries) {
        final at = DateTime.tryParse(row.read<String?>('at') ?? '');
        final group = (t.part, at == null ? null : appDayOf(at, dayStart), row.read<int>('stuck') == 1);
        counts[group] = (counts[group] ?? 0) + 1;
      }
    }
    return [
      for (final MapEntry(key: (part, day, stuck), value: count) in counts.entries)
        (part: part, day: day, stuck: stuck, count: count),
    ]..sort((a, b) => a.part == b.part ? (b.day ?? '').compareTo(a.day ?? '') : a.part.index - b.part.index);
  }
}
