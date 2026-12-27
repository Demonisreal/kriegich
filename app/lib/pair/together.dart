import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/cause.dart';
import '../data/db.dart';
import '../data/key.dart' show KeyUnreadable;
import '../data/money.dart' show Undo;
import '../src/rust/api/food.dart' show FoodUnit;
import '../src/rust/api/pair.dart';
import '../sync/account.dart';
import '../sync/api.dart';
import '../sync/sealer.dart';
import 'ledger.dart';
import 'shared_list.dart';
import 'vault.dart';

// was unter der Liste dazu steht
enum PairTrouble { offline, unreachable }

// der Code ist abgelaufen, benutzt oder nicht von hier; mehr verrät auch der Server nicht
class InviteInvalid implements Exception {
  const InviteInvalid();
}

// told: der Server weiß es, later: er erfährt es noch, lost: die Marke war nicht mehr lesbar
enum Goodbye { told, later, lost }

// verbunden wurde inzwischen beendet oder neu
class PairOver implements Exception {
  const PairOver();
}

const _batch = 50;

class Together extends ChangeNotifier {
  Together(this.db, this._api, this._sealer, {this._account, this._pause = const Duration(seconds: 1)});

  final AppDb db;
  late final ledger = PairLedger(db);
  late final list = SharedList(db, ledger, _sealer);
  final ApiClient _api;
  // null: ohne eigenen Server kann man nur eingeladen werden
  final Account? _account;
  final Sealer _sealer;
  final Duration _pause;

  Future<void>? _running;
  Future<void> _turn = Future.value();
  // der zuletzt gelesene Code mit der Marke dafür, eine verlorene Antwort braucht dieselbe noch einmal
  ({String secret, PairSecrets secrets})? _tried;

  // die laufende Einladung; geht die Antwort auf ein neues Paar verloren, ist das alte schon weg
  ({String label, bool sameHome, List<String> ids})? _asked;

  // unter der Sperre und beim Einspielen
  bool held = false;

  PairTrouble? trouble;
  // seit diesem Lauf ist der zweite Platz belegt
  bool joined = false;
  // auf einem der beiden Handys passt keine Zeile mehr dazu
  bool full = false;
  // der Server nimmt nichts Neues mehr, dort zählt auch Gelöschtes
  bool worn = false;
  // etwas Gemeinsames kommt aus einer neueren Fassung
  bool newer = false;
  // seit dem Start einmal ganz geholt
  bool fetched = false;

  // was zuletzt hinausging; kommt genau das zurück, fehlte nur die Antwort
  final _sent = <String, String>{};

  Future<void> get idle => _running ?? Future.value();

  // Speicher und Ablage gehören zusammen, zwei Wechsel dürfen sich nicht verschränken
  Future<T> _inTurn<T>(Future<T> Function() act) {
    final mine = _turn.then((_) => act());
    _turn = mine.then((_) {}, onError: (_) {});
    return mine;
  }

  Future<(PairRow, PairSecrets)> _live() async {
    final pair = await ledger.pair();
    if (pair == null || pair.state == PairState.ended) throw const PairOver();
    return (pair, await _secrets(pair));
  }

  // false: der Eintrag ist nicht lesbar, dann kennt niemand mehr die Marke
  Future<bool> _retire() async {
    final PairSecrets? old;
    try {
      old = await readSecrets();
    } on KeyUnreadable {
      await dropSecrets();
      return false;
    }
    if (old != null) await retireSecrets(old.mark);
    return true;
  }

  Future<PairSecrets> _secrets(PairRow pair) async {
    final now = await readSecrets();
    if (now == null || now.id != pair.id) throw const PairOver();
    return now;
  }

  // nach einer Sicherung oder einem Absturz passen Schlüssel und Ablage nicht mehr zusammen
  Future<(PairRow, PairSecrets)?> _matched() => _inTurn(() async {
    final pair = await ledger.pair();
    final now = await readSecrets();
    if (now != null && (pair == null || pair.state == PairState.ended || pair.id != now.id)) {
      await retireSecrets(now.mark);
    } else if (now != null) {
      return (pair!, now);
    }
    if (pair == null || pair.state == PairState.ended) return null;
    await _close(pair, keyless: true);
    return null;
  });

  // die Zeilen bleiben als eigene stehen
  Future<void> _close(PairRow pair, {bool keyless = false}) => db.transaction(() async {
    if (pair.state == PairState.waiting) return ledger.drop(pair.id);
    await ledger.dropRows();
    await ledger.save(pair.ended(keyless: keyless));
  });

  PairSecrets _fresh(Uint8List key) => PairSecrets(id: newId(), key: key, mark: markOf(_sealer.newMaster()));

  PairRow _waiting(PairSecrets fresh, {String label = '', required int place, bool sameHome = false}) => PairRow(
    id: fresh.id,
    label: label,
    place: place,
    sameHome: sameHome,
    addShared: false,
    cursor: 0,
    state: PairState.waiting,
    updatedAt: DateTime.now(),
  );

  Future<void> _begin(PairSecrets fresh, PairRow pair) => _inTurn(() async {
    final before = await ledger.pair();
    await _retire();
    await writeSecrets(fresh);
    await db.transaction(() async {
      if (before != null) await ledger.drop(before.id);
      await ledger.save(pair);
    });
    trouble = null;
    joined = full = worn = newer = fetched = false;
    _sent.clear();
  });

  // hinaus geht davon erst nach confirm() etwas; code ist der Text für den Code, over blieb ohne Platz
  Future<({String code, int over})> invite({
    required String label,
    required bool sameHome,
    required Iterable<String> ids,
  }) async {
    _asked = (label: label, sameHome: sameHome, ids: [...ids]);
    final fresh = _fresh(_sealer.newMaster());
    await _account!.authed((access) => _api.pairNew(access, markHash: hashOf(fresh.mark)));
    final pair = _waiting(fresh, label: label, place: 1, sameHome: sameHome);
    await _begin(fresh, pair);
    final shared = await db.transaction(() => list.share(fresh.key, ids));
    notifyListeners();
    return (code: await _code(fresh), over: shared.over);
  }

  // wer den vorigen Code gesehen hat, kennt dessen Schlüssel, darum fängt ein neuer Code ganz von vorn an
  Future<String> inviteAgain() async {
    final waits = await ledger.pair();
    if (waits == null) {
      final asked = _asked;
      if (asked == null) throw const PairOver();
      return (await invite(label: asked.label, sameHome: asked.sameHome, ids: asked.ids)).code;
    }
    final (pair, now) = await _live();
    if (pair.state != PairState.waiting) throw const PairOver();
    try {
      if ((await _api.pairPull(now.mark, 0)).joined) throw const ApiError('pair_taken');
    } on ApiError catch (e) {
      if (e.code != 'pair_gone') rethrow;
    }
    final ids = [for (final row in await ledger.rows()) ?row.localId];
    return (await invite(label: pair.label, sameHome: pair.sameHome, ids: ids)).code;
  }

  Future<String> _code(PairSecrets now) async {
    final secret = markOf(_sealer.newMaster());
    await _api.pairInvite(now.mark, secretHash: hashOf(secret));
    return inviteText(secret, now.key);
  }

  // auf dem anderen Handy steht „Verbunden“
  Future<void> confirm() async {
    final pair = await ledger.pair();
    if (pair == null || pair.state != PairState.waiting) return;
    await ledger.save(pair.copyWith(state: PairState.open));
    _asked = null;
    notifyListeners();
    await run();
  }

  Future<void> join(String code) async {
    final invite = readInvite(code);
    if (invite == null) throw const InviteInvalid();
    final tried = _tried?.secret == invite.secret ? _tried! : (secret: invite.secret, secrets: _fresh(invite.key));
    _tried = tried;
    for (var left = 2; ; left--) {
      try {
        await _api.pairJoin(secret: invite.secret, markHash: hashOf(tried.secrets.mark));
        break;
      } on Offline {
        if (left == 0) rethrow;
        await Future<void>.delayed(_pause);
      } on ApiError catch (e) {
        if (e.code == 'invite_invalid') throw const InviteInvalid();
        rethrow;
      }
    }
    await _begin(tried.secrets, _waiting(tried.secrets, place: 2));
    _tried = null;
    notifyListeners();
  }

  // die Antworten nach dem Scannen
  Future<int> settleIn({required String label, required bool sameHome, required Iterable<String> ids}) async {
    final (pair, now) = await _live();
    final shared = await db.transaction(() async {
      await ledger.save(pair.copyWith(label: label, sameHome: sameHome, state: PairState.open));
      return list.share(now.key, ids);
    });
    notifyListeners();
    unawaited(run());
    return shared.over;
  }

  Future<({int over, Undo undo})> share(Iterable<String> ids) async {
    final (_, now) = await _live();
    return db.transaction(() => list.share(now.key, ids));
  }

  Future<Undo> unshare(String id) async {
    final pair = await ledger.pair();
    final back = await db.transaction(() => list.unshare(id));
    return () async {
      if ((await _live()).$1.id != pair?.id) throw const PairOver();
      await db.transaction(back);
    };
  }

  Future<({Undo undo, bool over})?> add(
    String name, {
    double? amount,
    FoodUnit? unit,
    required GroceryKind kind,
  }) async {
    final (_, now) = await _live();
    return db.transaction(() => list.add(now.key, name, amount: amount, unit: unit, kind: kind));
  }

  Future<void> change({String? label, bool? sameHome, bool? addShared}) => db.transaction(() async {
    final pair = await ledger.pair();
    if (pair != null) await ledger.save(pair.copyWith(label: label, sameHome: sameHome, addShared: addShared));
  });

  // hier endet es sofort
  Future<Goodbye> leave() async {
    _asked = null;
    final known = await _inTurn(() async {
      final pair = await ledger.pair();
      if (pair != null) await db.transaction(() => ledger.drop(pair.id));
      return _retire();
    });
    trouble = null;
    notifyListeners();
    final told = await _sayBye();
    if (!known) return Goodbye.lost;
    return told ? Goodbye.told : Goodbye.later;
  }

  // „Ihr seid nicht mehr verbunden“ gelesen
  Future<void> close() async {
    final pair = await ledger.pair();
    if (pair?.state == PairState.ended) await db.transaction(() => ledger.drop(pair!.id));
    notifyListeners();
  }

  Future<bool> _sayBye() async {
    var all = true;
    for (final mark in await _inTurn(readLeaving)) {
      try {
        await _api.pairLeave(mark);
      } on ApiError catch (e) {
        if (e.code != 'pair_gone') {
          all = false;
          continue;
        }
      } on Offline {
        return false;
      }
      await _inTurn(() => left(mark));
    }
    return all;
  }

  Future<void> run() => _running ??= _go().whenComplete(() => _running = null);

  Future<void> _go() async {
    if (held) return;
    String? id;
    try {
      if (!(await db.prefs()).togetherOn) {
        // was beendet ist, soll auf dem Server nicht liegen bleiben
        await _sayBye();
        trouble = null;
        return notifyListeners();
      }
      final there = await _matched();
      id = there?.$1.id;
      await _sayBye();
      if (there == null) return notifyListeners();
      final (pair, now) = there;
      if (pair.state == PairState.waiting) {
        final there = (await _api.pairPull(now.mark, 0)).joined;
        // inzwischen kann die Einladung eine andere sein
        if ((await ledger.pair())?.id == id) joined = there;
      } else {
        await _pull(pair, now);
        await _push(pair, now);
        fetched = true;
      }
      trouble = null;
    } on PairOver {
      return;
    } on Offline catch (e) {
      trouble = e is NoAnswer || e is Untrusted ? PairTrouble.unreachable : PairTrouble.offline;
    } on ApiError catch (e) {
      if (e.code == 'pair_gone') {
        if (id != null) await _ended(id);
      } else {
        logCause('Zu zweit, ${e.code}', e);
        trouble = PairTrouble.unreachable;
      }
    } catch (e) {
      logCause('Zu zweit', e);
      trouble = PairTrouble.unreachable;
    }
    notifyListeners();
  }

  // eine Antwort zur alten Verbindung lässt eine neue in Ruhe
  Future<void> _ended(String id) => _inTurn(() async {
    final pair = await ledger.pair();
    if (pair?.id == id) await _close(pair!);
    if ((await readSecrets())?.id == id) await dropSecrets();
    trouble = null;
  });

  // jeder Schritt nach einer Antwort prüft zuerst, ob es die Verbindung noch gibt und der Bereich an ist
  Future<T> _still<T>(PairRow pair, Future<T> Function(PairRow now) act) => db.transaction(() async {
    final now = await ledger.pair();
    if (held || now?.id != pair.id || now!.state != PairState.open) throw const PairOver();
    if (!(await db.prefs()).togetherOn) throw const PairOver();
    return act(now);
  });

  Future<List<Came>> _opened(PairSecrets now, List<PairRecord> records) async {
    if (records.isEmpty) return const [];
    final table = pairTable();
    final plain = await _sealer.openMany(now.key, [
      for (final r in records)
        SealItem(
          table: table,
          id: pairSealedId(id: r.id, version: r.version),
          deleted: r.deleted,
          body: r.sealed,
        ),
    ]);
    final shut = plain.where((one) => !one.ok).length;
    if (shut > 0) debugPrint('Zu zweit: $shut Umschläge gehen nicht auf');
    return [
      for (final (i, record) in records.indexed)
        if (plain[i].ok)
          (
            id: record.id,
            version: record.version,
            body: record.deleted ? null : plain[i].body,
            own: _sent[record.id] == record.sealed,
          ),
    ];
  }

  Future<void> _pull(PairRow pair, PairSecrets now) async {
    var cursor = pair.cursor;
    for (var more = true; more;) {
      final page = await _api.pairPull(now.mark, cursor);
      final opened = await _opened(now, page.records);
      await _still(pair, (pair) async {
        await list.take(opened, sameHome: pair.sameHome);
        if (page.cursor > cursor) await ledger.moveTo(pair.id, page.cursor);
      });
      // ohne Fortschritt liefe es für immer
      more = page.more && page.cursor > cursor;
      cursor = page.cursor;
    }
  }

  Future<void> _push(PairRow pair, PairSecrets now) async {
    final table = pairTable();
    // voll, ungültig oder schon hinausgegangen; das wartet auf den nächsten Lauf
    final done = <String>{};
    full = worn = false;
    for (var tries = 0; tries < pairMaxTries(); tries++) {
      final due = await _still(
        pair,
        (_) async => [
          for (final row in await list.gather())
            if (row.due && !done.contains(row.id)) row,
        ],
      );
      if (due.isEmpty) break;
      for (var at = 0; at < due.length; at += _batch) {
        final rows = {for (final row in due.skip(at).take(_batch)) row.id: row};
        final sealed = await _sealer.sealMany(now.key, [
          for (final row in rows.values)
            SealItem(
              table: table,
              id: pairSealedId(id: row.id, version: row.version + 1),
              deleted: row.mine == null,
              body: row.mine ?? '',
            ),
        ]);
        await _still(pair, (_) async {});
        _sent.addAll({for (final (i, id) in rows.keys.indexed) id: sealed[i]});
        final answer = await _api.pairPush(
          now.mark,
          PairPushReq(
            changes: [
              for (final (i, row) in rows.values.indexed)
                PairChange(id: row.id, base: row.version, deleted: row.mine == null, sealed: sealed[i]),
            ],
          ),
        );
        final current = await _opened(now, [
          for (final one in answer.results)
            if (one.current case final there? when one.status == PairStatus.conflict && there.id == one.id) there,
        ]);
        await _still(pair, (pair) async {
          for (final one in answer.results) {
            final sent = rows[one.id];
            if (sent == null) continue;
            switch (one.status) {
              case PairStatus.ok:
                done.add(sent.id);
                final kept = (await ledger.row(sent.id))!;
                await ledger.put(kept.at(version: sent.version + 1, base: sent.mine, mine: kept.mine));
              case PairStatus.full:
                worn = true;
                done.add(sent.id);
              case PairStatus.invalid:
                debugPrint('Zu zweit: ein Eintrag gilt dem Server nicht');
                done.add(sent.id);
              case PairStatus.conflict:
                break;
            }
          }
          await list.take(current.where((came) => rows.containsKey(came.id)), sameHome: pair.sameHome);
        });
      }
    }
    await _still(pair, (_) async {
      if (!await list.settle()) full = true;
      newer = (await ledger.rows()).any((row) => row.base != null && pairRead(body: row.base!).read == PairRead.newer);
    });
  }
}
