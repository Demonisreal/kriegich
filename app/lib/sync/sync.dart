import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ChangeNotifier, debugPrint, mapEquals;

import '../data/cause.dart';
import '../data/db.dart';
import '../data/key.dart' show KeyUnreadable, readSyncKey;
import 'account.dart';
import 'api.dart';
import 'sealer.dart';
import 'store.dart';
import 'tables.dart';

const _pushRows = 200;
// in Base64 gezählt, der ganze Aufruf darf 2 MiB haben
const _pushBytes = 3 << 19;
// mit dem Auffüllen auf 256 Bytes passt mehr nicht in die 64 KiB des Servers
const bodyMax = 65280;
// so viele passen immer in einen Aufruf, also ganz oder gar nicht; darüber sagt der Server vorher, was noch fehlt
const _quiet = 16;
const _pageRows = 500;
const checkEvery = Duration(days: 30);
// so lange nach einem Aufruf ohne Antwort kommt er nicht mehr an, danach zählt, was auf dem Server steht
const _late = Duration(minutes: 10);

// off: nicht eingerichtet, abgemeldet oder auf einem anderen Handy; refused: eine Antwort, die hier nicht passt
enum SyncEnd { done, off, held, offline, refused, signedOut, moved, keyUnreadable, newer, failed }

// surplus liegt nur auf dem Server, broken ließ sich dort nicht öffnen und fehlt hier
typedef Compared = ({int queued, int surplus, int broken});

typedef ServerRow = ({SyncTable table, String rowKey, bool gone, Map<String, Object?> body});

// broken sind Umschläge, die sich nicht öffnen lassen; mark steht nur da, wenn er auf der Seite lag, open null: unbekannt
typedef ServerPage = ({List<ServerRow> rows, List<SealItem> broken, ({int? open})? mark, int cursor});

// auf dem Server liegt etwas aus einer neueren Fassung
class NewerRecords implements Exception {
  const NewerRecords();
}

class SyncHeld implements Exception {
  const SyncHeld();
}

class Syncer extends ChangeNotifier {
  Syncer(this.db, this.account, this.api, this.sealer, {this.readMaster = readSyncKey, this.now = DateTime.now})
    : store = SyncStore(db);

  final AppDb db;
  final Account account;
  final ApiClient api;
  final Sealer sealer;
  final SyncStore store;
  final Future<Uint8List?> Function(int slot) readMaster;
  final DateTime Function() now;

  SyncEnd? get last => _last;
  SyncEnd? _last;

  // wann ein neuer Versuch lohnt, null: nach diesem Ende keiner von selbst
  Duration? get retryIn => _retryIn;
  Duration? _retryIn;
  var _misses = 0;

  // legt den laufenden Aufruf auf, je Aufruf neu, sonst hingen alle Antworten daran fest
  Completer<Never>? _hangUp;

  // der letzte push, auch ein aufgegebener: bis zur Antwort oder zu seiner Zeitgrenze geht kein neuer hinaus
  Future<void> _flying = Future.value();
  var _marked = false;

  // defekte Datensätze, die auf dem Server bleiben, wie sie sind; nach einer Frage gilt das nicht mehr
  static Set<String> _spared(LinkState state) =>
      state.clearing ? const {} : {...state.spared.values.expand((ids) => ids)};

  bool get held => _held;
  var _held = false;

  // wartet nicht auf das Netz, eine verlorene Antwort wird einfach noch einmal gesendet
  set held(bool on) {
    _held = on;
    if (on && _hangUp?.isCompleted == false) _hangUp!.completeError(const SyncHeld());
  }

  // der letzte Vollvergleich seit dem Öffnen der App
  Compared? get compared => _compared;
  Compared? _compared;

  Future<void> _line = Future.value();
  Future<SyncEnd>? _next;

  // fertig, sobald nichts mehr an der Datenbank arbeitet
  Future<void> get idle => _line;

  Future<T> _alone<T>(Future<T> Function() work) {
    final mine = _line.then((_) => work());
    _line = mine.then((_) {}, onError: (_) {});
    return mine;
  }

  // wer während eines Laufs ruft, bekommt den einen danach
  Future<SyncEnd> run() => _next ??= _alone(() async {
    _next = null;
    final end = await _run();
    if (end != SyncEnd.held) {
      _last = end;
      notifyListeners();
    }
    return end;
  });

  @override
  Future<void> dispose() async {
    held = true;
    await idle;
    super.dispose();
  }

  Future<SyncEnd> _run() async {
    if (held) return SyncEnd.held;
    _retryIn = null;
    String? epoch;
    try {
      final state = await store.state();
      if (state.phase != SyncPhase.active) return SyncEnd.off;
      epoch = state.epoch!;
      final master = await readMaster(state.slot!);
      if (master == null) throw const KeyUnreadable();
      await _send(master, state);
      await store.succeeded(now());
      _misses = 0;
      return SyncEnd.done;
    } on SyncHeld {
      return SyncEnd.held;
    } on KeyUnreadable {
      await store.note('key');
      return SyncEnd.keyUnreadable;
    } on NewerRecords {
      await store.note('newer');
      return SyncEnd.newer;
    } on Offline {
      return _later();
    } on ApiError catch (e) {
      switch (e.code) {
        case 'taken_over':
          await store.leave(SyncPhase.moved, epoch: epoch!);
          return SyncEnd.moved;
        case 'resync' || 'key_mismatch' || 'refresh_invalid' || 'session_revoked':
          await store.leave(SyncPhase.signedOut, epoch: epoch!);
          return SyncEnd.signedOut;
        case 'internal' || 'too_many':
          debugPrint('Abgleich: ${e.code}');
          return _later(e.retryAfter);
        default:
          debugPrint('Abgleich: ${e.code}');
          return _later(e.retryAfter, SyncEnd.refused);
      }
    } catch (e) {
      logCause('Abgleich', e);
      if (!held) await store.note('failed');
      return SyncEnd.failed;
    }
  }

  Future<SyncEnd> _later([Duration? after, SyncEnd end = SyncEnd.offline]) async {
    _misses++;
    _retryIn = Duration(seconds: max(after?.inSeconds ?? 0, min(30 << min(_misses - 1, 5), 900)));
    await store.note(end.name);
    return end;
  }

  Future<void> _send(Uint8List master, LinkState state) async {
    _marked = false;
    final epoch = state.epoch!;
    final at = now();
    // zuerst, was wartet: ein langer oder scheiternder Vergleich darf es nicht aufhalten
    if (state.clearing) await _announce(master, epoch, openUnknown);
    if (!await _drain(master, epoch, silent: state.clearing)) await _ask(master, epoch);

    var unsure = state.recheckAt;
    final late = _due(unsure, at, _late);
    final check = state.checking || _due(state.checkDue, at, checkEvery);
    if (check || late) {
      try {
        await _compare(master, epoch, all: check, dropSurplus: state.clearing);
      } on ApiError catch (e) {
        // eine Übernahme sieht beim Lesen nur wie eine neue Epoche aus
        if (e.code == 'resync') await _ask(master, epoch);
        rethrow;
      }
      if (late) unsure = null;
      await _drain(master, epoch);
    }
    // gewartet wird auf nichts mehr, was inzwischen dazukam, bringt der nächste Lauf
    await _announce(master, epoch, (await store.open()).stuck);
    if (_marked || late) await store.recheck(unsure);
  }

  // damit ein anderes Handy einen halben Stand erkennt; ändert sich nichts daran, geht nichts hinaus
  Future<void> _announce(Uint8List master, String epoch, int open) async {
    if ((await store.state()).announced == open) return;
    await store.announced(null);
    final id = sealer.keyId(master, openMark, const ['1']);
    final body = jsonEncode({'open': open, '_v': db.schemaVersion});
    await _pushAll(master, epoch, [SealItem(table: openMark, id: id, deleted: false, body: body)], (answers) async {
      if (answers.single.status == PushStatus.ok) await store.announced(open);
    });
  }

  // auch, wenn es zu weit voraus liegt: dann ging die Uhr einmal vor
  static bool _due(DateTime? from, DateTime at, Duration most) =>
      from != null && (!from.isAfter(at) || from.isAfter(at.add(most)));

  // jeder Eintrag kommt höchstens einmal dran, was dabei neu entsteht, hat eine höhere Nummer
  Future<bool> _drain(Uint8List master, String epoch, {bool silent = false}) async {
    final (:waiting, :stuck) = await store.open();
    if (waiting > _quiet && !silent) await _announce(master, epoch, waiting + stuck);
    var asked = false;
    for (var after = 0; ;) {
      if (held) throw const SyncHeld();
      final entries = await store.pending(after: after, limit: _pushRows);
      if (entries.isEmpty) return asked;
      after = entries.last.n;
      asked = await _sendRows(master, epoch, entries) || asked;
    }
  }

  // ein leerer Aufruf sagt, ob dieses Handy noch schreiben darf
  Future<void> _ask(Uint8List master, String epoch) => _push(master, epoch, const [], (_) async {});

  // false: es ging nichts hinaus
  Future<bool> _sendRows(Uint8List master, String epoch, List<Pending> entries) async {
    final tables = {for (final t in syncTables) t.name: t};
    final byTable = <String, List<Pending>>{};
    for (final entry in entries) {
      (byTable[entry.table] ??= []).add(entry);
    }

    final bodies = <SealItem>[];
    final sent = <String, int>{};
    final spared = _spared(await store.state());
    final unfit = <int>[];
    for (final MapEntry(key: name, value: waiting) in byTable.entries) {
      final t = tables[name];
      final rows = t == null ? const {} : await store.rows(t, [for (final entry in waiting) entry.rowKey]);
      final lost = <int>[];
      for (final (:n, table: _, :rowKey) in waiting) {
        final row = rows[rowKey];
        if (t == null || row == null) {
          lost.add(n);
          continue;
        }
        final id = serverId(sealer, master, t, rowKey);
        final body = _packed(bodyOf(t, row, db.schemaVersion));
        if (body == null || utf8.encode(body).length > bodyMax || spared.contains(id)) {
          unfit.add(n);
          continue;
        }
        sent[id] = n;
        bodies.add(SealItem(table: name, id: id, deleted: false, body: body));
      }
      // auf dem Server bleibt der Datensatz stehen, gelöscht wird nur auf ausdrückliche Wahl
      if (lost.isNotEmpty) debugPrint('Abgleich: $name, ${lost.length} Einträge ohne Zeile');
      await store.settle(lost);
    }
    await store.stick(unfit);

    await _pushAll(master, epoch, bodies, (answers) async {
      final ok = <int>[], refused = <int>[];
      for (final answer in answers) {
        if (sent[answer.id] case final n?) (answer.status == PushStatus.ok ? ok : refused).add(n);
      }
      await store.settle(ok);
      await store.stick(refused);
    });
    return bodies.isNotEmpty;
  }

  // JSON kennt kein Unendlich
  static String? _packed(Map<String, Object?> body) {
    try {
      return jsonEncode(body);
    } on JsonUnsupportedObjectError {
      return null;
    }
  }

  Future<void> _pushAll(
    Uint8List master,
    String epoch,
    List<SealItem> bodies,
    Future<void> Function(List<PushResult> answers) took,
  ) async {
    final tags = <String, String>{};
    for (var from = 0; from < bodies.length; from += _pushRows) {
      final some = bodies.sublist(from, min(from + _pushRows, bodies.length));
      var stack = <Change>[];
      var bytes = 0;
      for (final (i, sealed) in (await sealer.sealMany(master, some)).indexed) {
        if (stack.isNotEmpty && bytes + sealed.length > _pushBytes) {
          await _push(master, epoch, stack, took);
          (stack, bytes) = ([], 0);
        }
        bytes += sealed.length;
        final SealItem(:table, :id, :deleted) = some[i];
        final tag = tags[table] ??= sealer.tableTag(master, table);
        // das Handy hat immer recht, darum keyed ohne Basis
        stack.add(Change(tbl: tag, id: id, base: 0, keyed: true, deleted: deleted, sealed: sealed));
      }
      await _push(master, epoch, stack, took);
    }
  }

  Future<void> _push(
    Uint8List master,
    String epoch,
    List<Change> changes,
    Future<void> Function(List<PushResult> answers) took,
  ) async {
    if (changes.isNotEmpty && !_marked) {
      // vorher, sonst wüsste es niemand mehr, wenn Android die App unterwegs beendet
      await store.recheck(now().add(_late));
      _marked = true;
    }
    final push = PushReq(epoch: epoch, keyCheck: sealer.keyCheck(master), changes: changes);
    final PushResp answer;
    try {
      answer = await _call((token) => api.push(token, push), writes: true);
    } on ApiError catch (e) {
      if (e.code != 'too_large' || changes.isEmpty) rethrow;
      if (changes.length == 1) {
        return took([PushResult(id: changes.single.id, status: PushStatus.rejected, reason: Reason.invalid)]);
      }
      final half = changes.length ~/ 2;
      await _push(master, epoch, changes.sublist(0, half), took);
      return _push(master, epoch, changes.sublist(half), took);
    }
    await took(answer.results);
  }

  Future<T> _call<T>(Future<T> Function(String token) send, {bool writes = false}) {
    if (held) throw const SyncHeld();
    final hangUp = _hangUp = Completer<Never>();
    if (!writes) return Future.any([account.authed(send), hangUp.future]);

    Future<T> inTurn(Future<void> before) async {
      await before;
      if (hangUp.isCompleted) throw const SyncHeld();
      return account.authed(send);
    }

    final sent = inTurn(_flying);
    _flying = sent.then((_) {}, onError: (_) {});
    return Future.any([sent, hangUp.future]);
  }

  // alles vom Server ab from, auch die als gelöscht markierten
  Stream<ServerPage> pages(Uint8List master, String epoch, {int from = 0}) async* {
    final tables = {for (final t in syncTables) sealer.tableTag(master, t.name): t};
    final markTag = sealer.tableTag(master, openMark);
    final keyCheck = sealer.keyCheck(master);
    var cursor = from;
    for (var more = true; more;) {
      final page = await _call(
        (token) => api.pull(token, PullReq(epoch: epoch, keyCheck: keyCheck, cursor: cursor, limit: _pageRows)),
      );
      cursor = page.cursor;
      more = page.more;
      if (page.records.any((r) => r.tbl != markTag && !tables.containsKey(r.tbl))) throw const NewerRecords();
      final sealed = [
        for (final r in page.records)
          SealItem(table: tables[r.tbl]?.name ?? openMark, id: r.id, deleted: r.deleted, body: r.sealed),
      ];
      final opened = await sealer.openMany(master, sealed);
      final rows = <ServerRow>[], broken = <SealItem>[];
      ({int? open})? mark;
      for (final (i, record) in page.records.indexed) {
        final body = opened[i].ok ? jsonDecode(opened[i].body) as Map<String, Object?> : null;
        if (body?['_v'] case final int v when v > db.schemaVersion) throw const NewerRecords();
        if (record.tbl == markTag) {
          mark = (
            open: switch (body?['open']) {
              final int n when n >= 0 => n,
              _ => null,
            },
          );
          continue;
        }
        // war nie zu öffnen und ist mit Zustimmung abgelegt
        if (record.deleted && (body?.containsKey('_lost') ?? false)) continue;
        final t = tables[record.tbl]!;
        final key = body == null ? null : rowKey(t, body);
        if (key == null || serverId(sealer, master, t, key) != record.id) {
          broken.add(sealed[i]);
        } else {
          rows.add((table: t, rowKey: key, gone: record.deleted, body: body!));
        }
      }
      yield (rows: rows, broken: broken, mark: mark, cursor: cursor);
    }
  }

  // legt in den Ausgang, was dort fehlt oder abweicht; bricht es ab, geht es beim nächsten Mal dort weiter
  Future<Compared> compare(Uint8List master, String epoch) => _alone(() => _compare(master, epoch));

  // all: false liest nur, was seit dem letzten Vergleich dazukam
  // dropSurplus: was nur auf dem Server liegt, wird dort als gelöscht markiert und behält seinen Inhalt
  Future<Compared> _compare(Uint8List master, String epoch, {bool all = true, bool dropSurplus = false}) async {
    if (all && !(await store.state()).checking) await store.startCheck();
    var queued = 0;
    final before = await store.state();
    final spared = _spared(before);
    ({int? open})? mark;
    await for (final page in pages(master, epoch, from: before.checkCursor)) {
      mark = page.mark ?? mark;
      final byTable = <SyncTable, Map<String, ServerRow>>{};
      for (final row in page.rows) {
        (byTable[row.table] ??= {})[row.rowKey] = row;
      }
      final same = <SyncTable, List<String>>{}, differs = <SyncTable, List<String>>{};
      final extra = <SealItem>[];
      for (final MapEntry(key: t, value: there) in byTable.entries) {
        final mine = await store.rows(t, there.keys);
        for (final (table: _, :rowKey, :gone, :body) in there.values) {
          final row = mine[rowKey];
          if (row != null) {
            (!gone && mapEquals(rowOf(t, row), rowOf(t, body)) ? same : differs).putIfAbsent(t, () => []).add(rowKey);
          } else if (!gone) {
            final id = serverId(sealer, master, t, rowKey);
            extra.add(SealItem(table: t.name, id: id, deleted: true, body: jsonEncode({...body, '_gone': 1})));
          }
        }
      }
      var surplus = extra.length, broken = 0;
      for (final MapEntry(key: t, value: lost) in _byTable(page.broken).entries) {
        final mine = {for (final key in await store.keys(t)) serverId(sealer, master, t, key): key};
        for (final sealed in lost) {
          if (spared.contains(sealed.id)) {
            broken++;
          } else if (mine[sealed.id] case final rowKey?) {
            (differs[t] ??= []).add(rowKey);
          } else {
            broken++;
            final body = jsonEncode({'_gone': 1, '_lost': sealed.body});
            // passt der alte Umschlag nicht mehr hinein, bleibt er liegen, wie er ist
            if (body.length <= bodyMax) extra.add(SealItem(table: t.name, id: sealed.id, deleted: true, body: body));
          }
        }
      }
      if (dropSurplus) {
        final lost = {for (final sealed in page.broken) sealed.id};
        await _pushAll(master, epoch, extra, (answers) async {
          for (final answer in answers.where((a) => a.status == PushStatus.ok)) {
            lost.contains(answer.id) ? broken-- : surplus--;
          }
        });
      }
      queued += differs.values.fold(0, (sum, keys) => sum + keys.length);
      await store.sawPage(
        same: same,
        differs: differs,
        cursor: page.cursor,
        surplus: all ? surplus : 0,
        broken: all ? broken : 0,
      );
    }
    if (mark == null ? all : (mark.open ?? openUnknown) != before.announced) await store.announced(null);
    if (all) queued += await store.checked(next: now().add(checkEvery), cleared: dropSurplus);
    final (:surplus, :broken) = switch (await store.state()) {
      final state => (surplus: state.surplus, broken: state.broken),
    };
    if (queued + surplus + broken > 0) {
      debugPrint('Abgleich: $queued fehlen oder weichen ab, $surplus nur auf dem Server, $broken nicht zu öffnen');
    }
    return _compared = (queued: queued, surplus: surplus, broken: broken);
  }

  static Map<SyncTable, List<SealItem>> _byTable(List<SealItem> sealed) => {
    for (final t in syncTables)
      if (sealed.where((s) => s.table == t.name).toList() case final own when own.isNotEmpty) t: own,
  };
}
