import 'dart:convert';
import 'dart:typed_data';

import 'package:schritt/data/db.dart';
import 'package:schritt/sync/api.dart';
import 'package:schritt/sync/tables.dart';
import 'package:uuid/uuid.dart';

import 'fake_pair.dart';

const _rowsMax = 200;
const _callMax = 2 << 20;
const _sealedMax = 64 << 10;
const _pageMax = 4 << 20;

// verhält sich wie crates/api/src/sync.rs mit records.rs, dazu claim, taken_over und behind
class FakeServer with FakePair implements ApiClient {
  FakeServer([this.keyCheck]);

  String? keyCheck;
  var epoch = const Uuid().v4();
  var epochSeq = 0;
  var lastSeq = 0;
  final records = <String, Record>{};

  // je Zugang das Refresh-Token, mit dem er kam; offen ist eine Familie, solange nichts sie widerruft
  final _access = <String, _Refresh>{};
  final _refresh = <String, _Refresh>{};
  final _open = <int>{};
  var _tokens = 0;
  int? writer;

  final pushes = <PushReq>[];
  final pulls = <PullReq>[];

  // so oft kommt die Änderung an, die Antwort aber nicht
  var loseAnswers = 0;

  // dasselbe für claim
  var loseClaims = 0;

  // so oft kommt ein neues Token nicht beim Handy an
  var loseTokens = 0;

  // so viele Aufrufe bleiben unterwegs hängen, das Handy hält sie für verloren; arrive() stellt sie zu
  var strand = 0;
  final _stranded = <(String, PushReq)>[];

  // der Reihe nach statt einer Antwort, null lässt einen Aufruf durch
  final faults = <Exception?>[];
  final loginFaults = <Exception>[];
  // kleinere Grenze davor, etwa im Proxy
  var callMax = _callMax;
  bool Function(Change change)? refuse;
  Future<void> Function(PushReq req)? beforeWrite;
  Future<void> Function(PushReq req)? beforeAnswer;
  Future<void> Function(PullReq req)? beforePage;
  Future<void> Function()? beforeClaim;

  Tokens _turn(int family, [_Refresh? parent]) {
    _tokens++;
    final mine = _Refresh(family, parent);
    _access['zugang-$_tokens'] = mine;
    _refresh['auffrischung-$_tokens'] = mine;
    return Tokens(accessToken: 'zugang-$_tokens', accessExpiresIn: 900, refreshToken: 'auffrischung-$_tokens');
  }

  int _family(String access) {
    final from = _access[access];
    if (from == null || !_open.contains(from.family)) throw const ApiError('unauthorized');
    from.accessUsed = true;
    return from.family;
  }

  // wie abgelaufen, die Sitzung selbst bleibt offen
  void expireAccess() => _access.clear();

  // die Befehle new-epoch und reset-keys melden alle ab, writer leert keiner
  void newEpoch() {
    _open.clear();
    _nextEpoch();
  }

  void resetKeys() {
    _open.clear();
    records.clear();
    keyCheck = null;
    epoch = const Uuid().v4();
  }

  void _nextEpoch() {
    epoch = const Uuid().v4();
    epochSeq = lastSeq;
  }

  @override
  Future<SessionResp> login(LoginReq req) async {
    if (loginFaults.isNotEmpty) throw loginFaults.removeAt(0);
    final family = _tokens + 1;
    _open.add(family);
    return SessionResp(userId: 'konto', keyCheck: keyCheck, epoch: epoch, tokens: _turn(family));
  }

  // wie decide() in crates/db/src/auth.rs
  @override
  Future<Tokens> refresh(String refreshToken) async {
    final token = _refresh[refreshToken];
    if (token == null) throw const ApiError('refresh_invalid');
    if (!_open.contains(token.family)) throw const ApiError('session_revoked');
    if (token.used) {
      final child = _refresh.values.where((t) => t.parent == token).firstOrNull;
      if (child == null || child.used || child.accessUsed) {
        _open.remove(token.family);
        throw const ApiError('session_revoked');
      }
      child
        ..used = true
        ..parent = null;
      _access.removeWhere((_, from) => from == child);
    }
    token.used = true;
    final next = _turn(token.family, token);
    if (loseTokens > 0) {
      loseTokens--;
      throw const Offline();
    }
    return next;
  }

  @override
  Future<void> logout(String access) async => _open.remove(_family(access));

  @override
  Future<PasskeyTask> passkeyNew(String access) => throw const ApiError(ApiError.garbled);

  @override
  Future<void> passkeySave(String access, PasskeyAnswer proof) => throw const ApiError(ApiError.garbled);

  @override
  Future<PasskeyTask> passkeyAsk() => throw const ApiError(ApiError.garbled);

  @override
  Future<PasskeySessionResp> passkeyLogin(PasskeyAnswer proof) => throw const ApiError(ApiError.garbled);

  @override
  Future<void> putKeyCheck(String access, String keyCheck) async {
    _family(access);
    if (this.keyCheck != null) throw const ApiError('key_set');
    this.keyCheck = keyCheck;
  }

  @override
  Future<ClaimResp> claim(String access, ClaimReq req) async {
    await beforeClaim?.call();
    final family = _family(access);
    _sameState(req.epoch, req.keyCheck);
    if (req.cursor > lastSeq) throw const ApiError('resync');
    if (records.values.any((r) => r.seq > req.cursor)) throw const ApiError('behind');
    // das alte Handy soll noch hören, dass es nicht mehr dran ist
    _open.retainAll({family, ?writer});
    writer = family;
    _nextEpoch();
    if (loseClaims > 0) {
      loseClaims--;
      throw const Offline();
    }
    return ClaimResp(epoch: epoch);
  }

  @override
  Future<PushResp> push(String access, PushReq req) async {
    await Future<void>.delayed(Duration.zero);
    pushes.add(req);
    _fault();
    if (strand > 0) {
      strand--;
      _stranded.add((access, req));
      throw const Offline();
    }
    await beforeWrite?.call(req);
    return _write(access, req);
  }

  Future<void> arrive() async {
    for (final (access, req) in _stranded.toList()) {
      await _write(access, req);
    }
    _stranded.clear();
  }

  Future<PushResp> _write(String access, PushReq req) async {
    final size = req.changes.fold(0, (sum, c) => sum + c.sealed.length + c.id.length + c.tbl.length + 80);
    if (req.changes.length > _rowsMax || size > callMax) throw const ApiError('too_large');
    final family = _family(access);
    if (writer != null && writer != family) throw const ApiError('taken_over');
    _sameState(req.epoch, req.keyCheck);
    final results = [for (final change in req.changes) _put(change)];
    await beforeAnswer?.call(req);
    if (loseAnswers > 0) {
      loseAnswers--;
      throw const Offline();
    }
    return PushResp(results: results);
  }

  @override
  Future<PullResp> pull(String access, PullReq req) async {
    await beforePage?.call(req);
    pulls.add(req);
    _fault();
    _family(access);
    _sameState(req.epoch, req.keyCheck);
    if (req.cursor > lastSeq) throw const ApiError('resync');
    final newer = records.values.where((r) => r.seq > req.cursor).toList()..sort((a, b) => a.seq.compareTo(b.seq));
    final page = <Record>[];
    var bytes = 0;
    for (final r in newer.take((req.limit ?? 500).clamp(1, 1000))) {
      if (bytes >= _pageMax) break;
      bytes += base64.decode(r.sealed).length;
      page.add(r);
    }
    return PullResp(
      epoch: epoch,
      epochSeq: epochSeq,
      cursor: page.lastOrNull?.seq ?? req.cursor,
      more: page.isNotEmpty && page.last.seq < lastSeq,
      records: page,
    );
  }

  // wie ein Server ohne Schlüssel für die KI
  @override
  Future<MealResp> meal(String access, MealReq req, {Future<void>? stop}) async => throw const ApiError('ai_off');

  @override
  Future<RecipeResp> recipe(String access, RecipeReq req, {Future<void>? stop}) async => throw const ApiError('ai_off');

  @override
  Future<FridgeResp> fridge(String access, ReceiptReq req, {Future<void>? stop}) async =>
      throw const ApiError('ai_off');

  @override
  Future<DishesResp> dishes(String access, DishesReq req, {Future<void>? stop}) async => throw const ApiError('ai_off');

  @override
  Future<FlyerResp> flyer(String access, FlyerReq req, {Future<void>? stop}) async => throw const ApiError('ai_off');

  @override
  Future<ReceiptResp> receipt(String access, ReceiptReq req, {Future<void>? stop}) async =>
      throw const ApiError('ai_off');

  @override
  Future<GarmentResp> garment(String access, ImageReq req, {Future<void>? stop}) async =>
      throw const ApiError('ai_off');

  @override
  Future<CareLabelResp> careLabel(String access, ImageReq req, {Future<void>? stop}) async =>
      throw const ApiError('ai_off');

  @override
  Future<PackResp> pack(String access, ImageReq req, {Future<void>? stop}) async => throw const ApiError('ai_off');

  @override
  Future<PlantResp> plant(String access, PlantReq req, {Future<void>? stop}) async => throw const ApiError('ai_off');

  @override
  Future<OutfitsResp> outfits(String access, OutfitsReq req, {Future<void>? stop}) async =>
      throw const ApiError('ai_off');

  @override
  Future<OutfitCheckResp> outfitCheck(String access, OutfitCheckReq req, {Future<void>? stop}) async =>
      throw const ApiError('ai_off');

  void _fault() {
    if (faults.isEmpty) return;
    if (faults.removeAt(0) case final fault?) throw fault;
  }

  void _sameState(String epoch, String keyCheck) {
    if (epoch != this.epoch) throw const ApiError('resync');
    if (keyCheck != this.keyCheck) throw const ApiError('key_mismatch');
  }

  PushResult _put(Change c) {
    if ((refuse?.call(c) ?? false) || !_wellFormed(c)) {
      return PushResult(id: c.id, status: PushStatus.rejected, reason: Reason.invalid);
    }
    final was = records[c.id];
    if (was != null && was.deleted && !c.deleted && !c.keyed && c.base < was.version) {
      return PushResult(id: c.id, status: PushStatus.rejected, reason: Reason.deleted, current: was);
    }
    final version = (was?.version ?? 0) + 1;
    records[c.id] = Record(
      tbl: c.tbl,
      id: c.id,
      version: version,
      seq: ++lastSeq,
      deleted: c.deleted,
      sealed: c.sealed,
    );
    return PushResult(id: c.id, status: PushStatus.ok, version: version);
  }

  static final _uuid = RegExp(r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$');
  static final _tag = RegExp(r'^~[A-Za-z0-9_-]{16}$');

  bool _wellFormed(Change c) =>
      _uuid.hasMatch(c.id) && _tag.hasMatch(c.tbl) && base64.decode(c.sealed).length <= _sealedMax;
}

class _Refresh {
  _Refresh(this.family, this.parent);

  final int family;
  _Refresh? parent;
  var used = false;
  var accessUsed = false;
}

// je Tabelle eine Zeile mit irgendetwas in jeder Spalte, ohne Rücksicht auf Verweise
Future<Map<String, Object?>> someRow(AppDb db, String table, int n) async {
  final columns = await db.customSelect('PRAGMA table_info("$table")').get();
  return {
    for (final c in columns)
      c.read<String>('name'): switch (c.read<String>('type')) {
        'INTEGER' => table == 'milestones' || c.read<String>('name') == 'id' ? n : n % 2,
        'REAL' => n + 0.5,
        'BLOB' => Uint8List.fromList([n % 256]),
        _ => c.read<String>('name').endsWith('_at') ? '2026-12-20T10:00:00.000Z' : 'Zeile „$n“ ü',
      },
  };
}

// jede gesendete Tabelle mit so vielen Zeilen, verschieden in jeder Textspalte
Future<void> fillAll(AppDb db, int count) async {
  await db.customStatement('PRAGMA foreign_keys = OFF');
  await db.customStatement('PRAGMA ignore_check_constraints = ON');
  await db.transaction(() async {
    for (final t in syncTables.where((t) => t.name != 'settings')) {
      final row = await someRow(db, t.name, 1);
      final fields = [
        for (final MapEntry(key: c, :value) in row.entries)
          switch (value) {
            String() when c.endsWith('_at') => "'$value'",
            String() => "'zeile-' || n",
            _ => 'n',
          },
      ];
      await db.customStatement(
        'WITH RECURSIVE c(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM c WHERE n < $count) '
        'INSERT OR IGNORE INTO "${t.name}" (${row.keys.map((c) => '"$c"').join(', ')}) '
        'SELECT ${fields.join(', ')} FROM c',
      );
    }
  });
}
