import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier, VoidCallback, mapEquals, visibleForTesting;
import 'package:flutter/services.dart' show PlatformException;

import '../data/cause.dart';
import '../data/db.dart';
import '../data/key.dart';
import '../data/restore.dart';
import '../data/swap.dart';
import '../features/restore/restorer.dart';
import 'account.dart';
import 'api.dart';
import 'copy.dart';
import 'sealer.dart';
import 'store.dart';
import 'sync.dart';
import 'tables.dart';

// last ist der letzte Eintrag, count zählt ohne Gelöschtes, waiting ist noch nicht gesendet, null: unbekannt
typedef Stand = ({DateTime? last, int count, int? waiting});

enum LinkStep { signingIn, reading, copying, claiming, sending, switching }

// rows zählt beim Lesen mit, was schon da ist
typedef LinkProgress = ({LinkStep step, int rows});

sealed class Next {
  const Next();
}

// der Server kennt noch keinen Schlüssel: text zeigen, zwei Gruppen abtippen lassen, dann setUp
class SetUp extends Next {
  const SetUp(this.text);

  final String text;

  List<String> get groups => text.split('-');

  // wie beim Einlesen: O gilt als 0, I und L gelten als 1
  bool matches(int group, String typed) =>
      typed.trim().toUpperCase().replaceAll('O', '0').replaceAll(RegExp('[IL]'), '1') == groups[group];
}

// recover; unreadable: vielleicht liegt der richtige hier und ist nur gerade nicht lesbar
class NeedsKey extends Next {
  const NeedsKey({required this.unreadable});

  final bool unreadable;
}

// dieses Handy war zuletzt dran: resume, ohne zu fragen
class Continue extends Next {
  const Continue();
}

// ein anderes Handy hat angefangen, aber noch nichts hochgeladen: resume nur nach einer Frage
class NothingYet extends Next {
  const NothingYet();
}

// hier steht noch nichts: takeServer, ohne zu fragen; broken Datensätze lassen sich nicht öffnen
class Fetch extends Next {
  const Fetch(this.server, {required this.broken});

  final Stand server;
  final int broken;
}

// takeServer oder sendPhone
class Choose extends Next {
  const Choose({required this.phone, required this.server, required this.broken});

  final Stand phone;
  final Stand server;
  final int broken;

  bool get phoneNewer => switch ((phone.last, server.last)) {
    (final mine?, final theirs?) => mine.isAfter(theirs),
    (_, null) => true,
    _ => false,
  };
}

enum LinkFault {
  offline,
  // das Zertifikat gilt nicht, meist geht die Uhr falsch
  untrusted,
  // der Server oder etwas davor antwortet, aber nicht richtig
  server,
  // at ist dann die Uhr des Servers
  badLogin,
  // retryAfter sagt, wie lange es dauert
  tooMany,
  // inzwischen hat sich auf dem Server etwas geändert, nach dem Anmelden zeigt sich der Weg neu
  signInAgain,
  typo,
  // richtig getippt, aber nicht der Schlüssel zu diesem Konto
  wrongKey,
  passkeysFull,
  keyUnreadable,
  newer,
  // count Datensätze lassen sich nicht öffnen, ohne sie geht es nur mit withoutBroken
  broken,
  // dasselbe, aber es bliebe nichts zum Holen übrig
  allBroken,
  noSpace,
  wakeSoon,
  // die App war im Hintergrund, oder stop
  paused,
  // ein anderer Weg läuft noch
  busy,
  failed,
}

enum PasskeyEnd {
  made,
  // im Passwortmanager abgebrochen
  stopped,
  // er hat schon einen zu diesem Konto
  needless,
}

class LinkRefused implements Exception {
  const LinkRefused(
    this.fault, {
    this.count = 0,
    this.broken = const {},
    this.retryAfter,
    this.at,
    this.cause,
    this.leftover = false,
  });

  final LinkFault fault;
  final int count;
  // count je Tabelle
  final Map<String, int> broken;
  final Duration? retryAfter;
  final DateTime? at;
  // nur die Art, nie Inhalte
  final String? cause;
  // im Passwortmanager liegt schon ein Passkey, vom Server kam kein Ja
  final bool leftover;

  @override
  String toString() => 'LinkRefused(${fault.name}, $count, $cause)';
}

const _over = {
  'resync', 'key_mismatch', 'taken_over', 'behind', 'unauthorized', 'refresh_invalid', 'session_revoked',
  'login_again', //
};

LinkRefused _refused(Object e) => switch (e) {
  LinkRefused() => e,
  Untrusted() => const LinkRefused(LinkFault.untrusted),
  Offline() => const LinkRefused(LinkFault.offline),
  ApiError(code: 'internal' || ApiError.garbled) => const LinkRefused(LinkFault.server),
  ApiError(code: 'bad_login', :final at) => LinkRefused(LinkFault.badLogin, at: at),
  ApiError(code: 'too_many', :final retryAfter) => LinkRefused(LinkFault.tooMany, retryAfter: retryAfter),
  ApiError(code: 'passkeys_full') => const LinkRefused(LinkFault.passkeysFull),
  ApiError(:final code) when _over.contains(code) => const LinkRefused(LinkFault.signInAgain),
  ApiError(:final code) => LinkRefused(LinkFault.failed, cause: code),
  RecoveryError() => const LinkRefused(LinkFault.typo),
  KeyUnreadable() => const LinkRefused(LinkFault.keyUnreadable),
  NewerRecords() || BackupRefused(fault: BackupFault.newer) => const LinkRefused(LinkFault.newer),
  SyncHeld() => const LinkRefused(LinkFault.paused),
  BackupRefused(fault: BackupFault.noSpace) => const LinkRefused(LinkFault.noSpace),
  BackupRefused(fault: BackupFault.wakeSoon) => const LinkRefused(LinkFault.wakeSoon),
  BackupRefused(:final fault, :final cause) => LinkRefused(LinkFault.failed, cause: cause ?? fault.name),
  _ => LinkRefused(LinkFault.failed, cause: causeOf(e)),
};

// dieselben wie bei lastEntry, ohne das, was auf dem Gerät bleibt
final _counted = {
  for (final t in syncTables)
    if (!selfMade.contains(t.name) && (t.stamps.contains('updated_at') || t.name == 'completions')) t.name,
};

// Anmelden und die Wege danach; jede Methode wirft nur LinkRefused, und dann gelten hier noch die alten Einträge
class Link {
  Link(this.syncer, this.restorer, {@visibleForTesting this._after});

  final Syncer syncer;
  final Restorer restorer;
  final void Function(String step)? _after;

  final progress = ValueNotifier<LinkProgress?>(null);

  Account get _account => syncer.account;
  Sealer get _sealer => syncer.sealer;
  SyncStore get _store => syncer.store;
  AppDb get _db => syncer.db;

  late String _email;
  late String _userId;
  late String _epoch;
  String? _keyCheck;
  late Uint8List _master;
  int? _slot;

  // der Stand vom Server, so weit gelesen wie _cursor
  final _rows = <(String, String), ServerRow>{};
  final _broken = <String, String>{};
  int? _open;
  var _cursor = 0;

  var _busy = false;
  var _stopped = false;

  Future<Next> login(String email, String password, {String? code, String? recoveryCode}) => _go(() async {
    _show(LinkStep.signingIn);
    return _arrive(await _account.login(email, password, code: code, recoveryCode: recoveryCode), email);
  });

  // manager bekommt die Aufgabe und gibt die Antwort zurück; null: dort abgebrochen
  Future<({Next next, String email})?> loginWithPasskey(Future<String?> Function(String options) manager) =>
      _go(() async {
        _show(LinkStep.signingIn);
        final proof = await _sign(await _account.api.passkeyAsk(), manager);
        if (proof == null) return null;
        final PasskeySessionResp(:session, :email) = await _account.passkeyLogin(proof);
        return (next: await _arrive(session, email), email: email);
      });

  Future<Next> _arrive(SessionResp session, String email) async {
    _email = email;
    _userId = session.userId;
    _epoch = session.epoch;
    _keyCheck = session.keyCheck;
    _slot = null;
    _rows.clear();
    _broken.clear();
    _open = null;
    _cursor = 0;
    try {
      return await _way();
    } catch (_) {
      // der Code ist verbraucht, ohne neuen geht es hier nicht weiter; eine frühere Anmeldung gilt wieder
      _account.signOut().ignore();
      rethrow;
    }
  }

  Future<PasskeyAnswer?> _sign(PasskeyTask task, Future<String?> Function(String options) manager) async {
    final signed = await manager(jsonEncode(task.options));
    if (signed == null) return null;
    return PasskeyAnswer(ticket: task.ticket, credential: jsonDecode(signed) as Map<String, Object?>);
  }

  // jeder Fehler heißt nein, gebraucht wird ein Passkey nie
  Future<bool> offersPasskey() async {
    try {
      await _account.newPasskey();
      return true;
    } on Exception {
      return false;
    }
  }

  // ohne _go, der erste Abgleich darf dabei noch laufen
  Future<PasskeyEnd> addPasskey(Future<String?> Function(String options) manager) async {
    PasskeyAnswer? proof;
    try {
      proof = await _sign(await _account.newPasskey(), manager);
      if (proof == null) return PasskeyEnd.stopped;
      await _account.savePasskey(proof);
      return PasskeyEnd.made;
    } catch (e, trace) {
      if (e case PlatformException(code: 'passkey_there')) return PasskeyEnd.needless;
      logCause('Passkey', e);
      // eine kaputte Antwort kommt erst nach dem Anlegen
      final made = proof != null || e is PlatformException && e.code == 'bad_answer';
      final LinkRefused(:fault, :retryAfter, :cause) = _refused(e);
      final refused = LinkRefused(fault, retryAfter: retryAfter, cause: cause, leftover: made);
      Error.throwWithStackTrace(refused, trace);
    }
  }

  Future<Next> _way() async {
    if (_keyCheck == null) return _newKey();

    var unreadable = false;
    for (final slot in await syncSlots()) {
      final Uint8List? master;
      try {
        master = await readSyncKey(slot);
      } on KeyUnreadable {
        unreadable = true;
        continue;
      }
      if (master == null || _sealer.keyCheck(master) != _keyCheck) continue;
      _master = master;
      _slot = slot;
      return _decide();
    }
    return NeedsKey(unreadable: unreadable);
  }

  // nur für Fotos vom Essen, gesichert wird nichts
  Future<void> signInOnly() => _go(() async {
    try {
      await _account.keep();
      await writeSyncEmail(_email);
    } on KeyUnreadable {
      _account.signOut().ignore();
      rethrow;
    }
  });

  // nach dem Entsperren, für einen neuen Zettel
  Future<String> showKey() => _go(() async {
    final master = await readSyncKey((await _store.state()).slot!);
    if (master == null) throw const KeyUnreadable();
    return _sealer.recoveryText(master);
  });

  Future<Next> recover(String text) => _go(() async {
    final master = _sealer.parseRecovery(text);
    if (_sealer.keyCheck(master) != _keyCheck) throw const LinkRefused(LinkFault.wrongKey);
    // bricht danach das Lesen ab, liegt er schon da
    _slot ??= await newSyncKey(master);
    _master = master;
    return _decide();
  });

  // Einrichten: alles von hier geht auf den leeren Server
  Future<SyncEnd> setUp() => _go(() async {
    _show(LinkStep.claiming);
    if (_slot == null) await _store.firstKey(_slot = await newSyncKey(_master));
    _after?.call('Schlüssel');
    try {
      await _account.setKeyCheck(_sealer.keyCheck(_master));
    } on ApiError catch (e) {
      // vielleicht ging nur die erste Antwort verloren; liegt dort ein anderer, sagt es claim
      if (e.code != 'key_set') rethrow;
    }
    _after?.call('Prüfwert');
    await _claim(clearing: false);
    return _activate(first: syncer.now().add(checkEvery));
  });

  // nach Continue, bei NothingYet erst auf Wunsch
  Future<SyncEnd> resume() => _go(() async {
    final before = await _store.state();
    if (before.epoch != _epoch) await _store.forgetCheck();
    await _store.countOn();
    await _untilRead(() async {
      _show(LinkStep.reading);
      await syncer.compare(_master, _epoch);
      _cursor = (await _store.state()).checkCursor;
      _after?.call('verglichen');
      await _claim(clearing: before.clearing);
    });
    // das Aufräumen auf dem Server braucht einen eigenen Durchgang mit Schreibrecht
    if (before.clearing) await _store.forgetCheck();
    return _activate();
  });

  // Hochladen; ask bekommt, was vom Stand des Servers nicht in die Reserve passt; null: abgelehnt
  Future<SyncEnd?> sendPhone({required Future<bool> Function(Gaps gaps) ask}) => _go(() async {
    Gaps asked = _noGaps;
    final go = await _untilRead(() async {
      await _readOn();
      // der Server folgt gleich diesem Handy, sein bisheriger Stand bleibt als geprüfte Datenbank liegen
      _show(LinkStep.copying);
      final file = await dbFile();
      final copy = freshFile(file);
      final (:left, :cleared) = await copyWith(_db, copy, (await readDbKey())!, [..._rows.values]);
      final Gaps gaps = (left: left, cleared: cleared, broken: _perTable(_brokenIds()), unsent: 0);
      if (!_same(gaps, asked) && !await ask(asked = gaps)) {
        await dropWork(file);
        return false;
      }
      await keepReserve(file, copy);
      await dropWork(file);
      _after?.call('Reserve');
      await _claim(clearing: true);
      return true;
    });
    if (!go) return null;
    await _store.forgetCheck();
    return _activate();
  }, copies: true);

  // Holen; ask bekommt, was nicht vollständig mitkommt; false: abgelehnt
  // withoutBroken: der Rest kommt, die defekten Datensätze bleiben auf dem Server, wie sie sind
  // ab onSwitched gilt der Stand vom Server, die App öffnet sich gleich neu
  Future<bool> takeServer({
    required Future<bool> Function(Gaps gaps) ask,
    required VoidCallback onSwitched,
    bool withoutBroken = false,
  }) => _go(() async {
    // ein früheres „Stand von diesem Handy“ gilt jetzt nicht mehr
    await _store.asking();
    final copy = freshFile(await dbFile());
    final key = (await readDbKey())!;
    Gaps asked = _noGaps;
    return _untilRead(() async {
      await _readOn();
      final spared = _brokenIds();
      final broken = _perTable(spared);
      if (_broken.isNotEmpty) {
        final none = _rows.values.every((row) => row.table.name == 'settings');
        if (none || !withoutBroken) {
          throw LinkRefused(none ? LinkFault.allBroken : LinkFault.broken, count: _broken.length, broken: broken);
        }
      }

      _show(LinkStep.copying);
      var seen = await _writes();
      final (:left, :cleared) = await copyWith(_db, copy, key, [..._rows.values], join: true);
      final Gaps gaps = (left: left, cleared: cleared, broken: broken, unsent: _unsent);
      _after?.call('kopiert');
      if (!_same(gaps, asked) && !await ask(asked = gaps)) {
        await dropWork(await dbFile());
        return false;
      }

      // was inzwischen ein Wecker oder die Uhr eingetragen hat, muss mit
      Future<void> catchUp() async {
        for (var now = await _writes(); now != seen; now = await _writes()) {
          seen = now;
          await copyWith(_db, copy, key, [..._rows.values], join: true);
        }
      }

      await restorer.takeOver(() async {
        await catchUp();
        await _claim();
        _show(LinkStep.switching);
        await catchUp();
        await takeSeat(copy, key, (
          slot: _slot!,
          email: _email,
          userId: _userId,
          epoch: _epoch,
          cursor: _cursor,
          nextCheck: syncer.now().add(checkEvery),
          spared: spared,
        ));
        _after?.call('fertig');
      }, onSwitched: onSwitched);
      return true;
    });
  }, copies: true);

  // die Anmeldung verwerfen, ohne einen Weg zu Ende zu gehen
  Future<void> cancel() => _go(_account.signOut);

  Future<void> signOut() => _go(() async {
    final state = await _store.state();
    if (state.phase == SyncPhase.active) {
      await _store.leave(SyncPhase.signedOut, epoch: state.epoch!, why: leftByHand);
    }
    await _account.signOut();
  });

  // bricht mit paused ab, solange dieses Handy noch nicht übernommen hat; danach geht der Weg zu Ende
  void stop() {
    if (!_busy) return;
    _stopped = true;
    syncer.held = true;
  }

  Future<T> _go<T>(Future<T> Function() way, {bool copies = false}) async {
    if (_busy) throw const LinkRefused(LinkFault.busy);
    _busy = true;
    try {
      return await way();
    } catch (e, trace) {
      logCause('Verbinden', e);
      if (copies) await dropWork(await dbFile());
      Error.throwWithStackTrace(_refused(e), trace);
    } finally {
      _busy = false;
      if (_stopped) syncer.held = _stopped = false;
      progress.value = null;
    }
  }

  void _show(LinkStep step) => progress.value = (step: step, rows: _rows.length);

  // hat das andere Handy inzwischen noch etwas gesendet, noch einmal ab dem Lesen
  Future<T> _untilRead<T>(Future<T> Function() way) async {
    for (var tries = 1; ; tries++) {
      try {
        return await way();
      } on ApiError catch (e) {
        if (e.code != 'behind' || tries == 3) rethrow;
      }
    }
  }

  // ein begonnenes Einrichten zeigt denselben Schlüssel noch einmal, vielleicht ist er schon aufgeschrieben
  Future<Next> _newKey() async {
    final state = await _store.state();
    Uint8List? begun;
    if (state.slot case final slot? when state.phase == SyncPhase.none) {
      try {
        begun = await readSyncKey(slot);
        if (begun != null) _slot = slot;
      } on KeyUnreadable {
        // dann ein neuer, auf dem Server liegt ja noch nichts
      }
    }
    _master = begun ?? _sealer.newMaster();
    return SetUp(_sealer.recoveryText(_master));
  }

  Future<Next> _decide() async {
    final state = await _store.state();
    if (state.epoch == _epoch) return const Continue();
    await _readOn();
    // neue Epoche, aber nichts Neues: die eigene Übernahme kam an, nur ihre Antwort nicht
    final lost = state.askedEpoch != null && state.askedEpoch != _epoch && state.askedCursor == _cursor;
    if (lost) return const Continue();
    // mit demselben Schlüssel hat dieses Handy selbst angefangen
    if (_cursor == 0) return state.slot == _slot ? const Continue() : const NothingYet();

    final server = _serverStand();
    final phone = await _phoneStand();
    // Einträge ohne lesbare Zeit sind auch welche
    if (phone.last == null && phone.count == 0) return Fetch(server, broken: _broken.length);
    return Choose(phone: phone, server: server, broken: _broken.length);
  }

  Future<void> _readOn() async {
    _show(LinkStep.reading);
    await for (final page in syncer.pages(_master, _epoch, from: _cursor)) {
      _broken.addAll({for (final sealed in page.broken) sealed.id: sealed.table});
      for (final row in page.rows) {
        final key = (row.table.name, row.rowKey);
        row.gone ? _rows.remove(key) : _rows[key] = row;
        if (_broken.isNotEmpty) _broken.remove(serverId(_sealer, _master, row.table, row.rowKey));
      }
      if (page.mark case (:final open)) _open = open;
      _cursor = page.cursor;
      _show(LinkStep.reading);
    }
    _after?.call('gelesen');
  }

  // clearing nur, wenn der Stand vom Handy gilt: ging die Antwort verloren, erkennt es die nächste Anmeldung
  Future<void> _claim({bool? clearing}) async {
    if (_stopped) throw const SyncHeld();
    _show(LinkStep.claiming);
    if (clearing != null) await _store.asking(epoch: _epoch, cursor: _cursor, clearing: clearing);
    await _account.keep();
    final claim = ClaimReq(epoch: _epoch, keyCheck: _sealer.keyCheck(_master), cursor: _cursor);
    _epoch = (await _account.authed((token) => syncer.api.claim(token, claim))).epoch;
    _after?.call('übernommen');
  }

  Future<SyncEnd> _activate({DateTime? first}) async {
    await _store.activate(slot: _slot!, email: _email, userId: _userId, epoch: _epoch, first: first);
    _after?.call('aktiv');
    _show(LinkStep.sending);
    return syncer.run();
  }

  // zählt jede geschriebene Zeile, die App hat nur diese eine Verbindung
  Future<int> _writes() async => (await _db.customSelect('SELECT total_changes() AS n').getSingle()).read<int>('n');

  static const Gaps _noGaps = (left: {}, cleared: {}, broken: {}, unsent: 0);

  static bool _same(Gaps a, Gaps b) =>
      mapEquals(a.left, b.left) &&
      mapEquals(a.cleared, b.cleared) &&
      mapEquals(a.broken, b.broken) &&
      a.unsent == b.unsent;

  // ohne die eine Zeile der Einstellungen ist der Stand auf keinen Fall ganz
  int? get _unsent => _rows.keys.any((k) => k.$1 == 'settings') || _broken.containsValue('settings') ? _open : null;

  static Map<String, int> _perTable(Map<String, List<String>> ids) =>
      ids.map((table, own) => MapEntry(table, own.length));

  Map<String, List<String>> _brokenIds() {
    final ids = <String, List<String>>{};
    for (final MapEntry(key: id, value: table) in _broken.entries) {
      (ids[table] ??= []).add(id);
    }
    return ids;
  }

  Stand _serverStand() {
    DateTime? last;
    var count = 0;
    for (final (:table, rowKey: _, gone: _, :body) in _rows.values) {
      if (!_counted.contains(table.name)) continue;
      if (ownWith[table.name] case final column? when body[column] == null) continue;
      if (body['deleted_at'] == null) count++;
      final at = changedOf(table, body)?.toLocal();
      if (at != null && (last == null || at.isAfter(last))) last = at;
    }
    return (last: last, count: count, waiting: _unsent);
  }

  Future<Stand> _phoneStand() async {
    var count = 0;
    for (final t in _db.allTables.where((t) => _counted.contains(t.actualTableName))) {
      final live = t.$columns.any((c) => c.name == 'deleted_at') ? 'WHERE deleted_at IS NULL' : '';
      final row = await _db.customSelect('SELECT count(*) AS n FROM ${ownRows(t.actualTableName)} $live').getSingle();
      count += row.read<int>('n');
    }
    final waiting = await _store.waiting();
    final state = await _store.state();
    // ohne Epoche zählt der Ausgang erst seit eben, etwa nach einer eingespielten Sicherung
    final known = state.epoch != null && !notCompared(state);
    return (
      last: await lastEntry(_db, only: _counted),
      count: count,
      waiting: known ? waiting.fold<int>(0, (sum, w) => sum + w.count) : null,
    );
  }
}
