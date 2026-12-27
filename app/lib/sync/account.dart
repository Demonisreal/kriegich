import 'dart:async';

import '../data/key.dart';
import 'api.dart';

class _Session {
  _Session(Tokens tokens, DateTime asked, {required this.kept, required this.saved})
    : access = tokens.accessToken,
      refresh = tokens.refreshToken,
      until = asked.add(Duration(seconds: tokens.accessExpiresIn) - _early);

  final String access;
  final String refresh;
  DateTime until;
  // gehört in den Keystore; nach login() erst mit keep()
  bool kept;
  bool saved;
}

// so viel früher holt die App ein neues Token, sonst läuft es unterwegs ab
const _early = Duration(minutes: 1);

// Access-Token nur im Speicher, Refresh-Token im Keystore
class Account {
  Account(this._api, {this._now = DateTime.now, this._pauses = const [Duration(seconds: 1), Duration(seconds: 4)]});

  final ApiClient _api;
  ApiClient get api => _api;
  final DateTime Function() _now;
  final List<Duration> _pauses;

  _Session? _session;
  Future<String>? _running;

  // steigt mit jeder An- und Abmeldung, damit ein alter Refresh nichts mehr überschreibt
  var _era = 0;

  // gespeichert ist noch nichts, das macht erst keep()
  Future<SessionResp> login(String email, String password, {String? code, String? recoveryCode}) async {
    final asked = _now();
    final session = await _api.login(
      LoginReq(email: email, password: password, code: code, recoveryCode: recoveryCode),
    );
    _switchTo(_Session(session.tokens, asked, kept: false, saved: false));
    return session;
  }

  // wie login()
  Future<PasskeySessionResp> passkeyLogin(PasskeyAnswer proof) async {
    final asked = _now();
    final welcome = await _api.passkeyLogin(proof);
    _switchTo(_Session(welcome.session.tokens, asked, kept: false, saved: false));
    return welcome;
  }

  // wirft KeyUnreadable, dann noch einmal rufen
  Future<void> keep() async {
    _session?.kept = true;
    await access();
  }

  // ApiError refresh_invalid und session_revoked heißen: neu anmelden; dazu Offline und KeyUnreadable
  Future<String> access() {
    final open = _session;
    if (open != null && open.saved == open.kept && _now().isBefore(open.until)) return Future.value(open.access);
    return _running ??= _renew(open);
  }

  // lehnt der Server das Token ab, einmal mit einem neuen
  Future<T> authed<T>(Future<T> Function(String access) send) async {
    final first = await access();
    try {
      return await send(first);
    } on ApiError catch (e) {
      if (e.code != 'unauthorized') rethrow;
    }
    if (_session case final open? when open.access == first) open.until = _now();
    return send(await access());
  }

  Future<void> setKeyCheck(String keyCheck) => authed((access) => _api.putKeyCheck(access, keyCheck));

  // nur in den ersten 10 Minuten nach der Anmeldung mit Passwort, sonst login_again
  Future<PasskeyTask> newPasskey() => authed(_api.passkeyNew);

  Future<void> savePasskey(PasskeyAnswer proof) => authed((access) => _api.passkeySave(access, proof));

  Future<MealResp> meal(MealReq req, {Future<void>? stop}) => authed((access) => _api.meal(access, req, stop: stop));

  Future<RecipeResp> recipe(RecipeReq req, {Future<void>? stop}) =>
      authed((access) => _api.recipe(access, req, stop: stop));

  Future<ReceiptResp> receipt(ReceiptReq req, {Future<void>? stop}) =>
      authed((access) => _api.receipt(access, req, stop: stop));

  Future<FridgeResp> fridge(ReceiptReq req, {Future<void>? stop}) =>
      authed((access) => _api.fridge(access, req, stop: stop));

  Future<DishesResp> dishes(DishesReq req, {Future<void>? stop}) =>
      authed((access) => _api.dishes(access, req, stop: stop));

  Future<FlyerResp> flyer(FlyerReq req, {Future<void>? stop}) =>
      authed((access) => _api.flyer(access, req, stop: stop));

  Future<PackResp> pack(ImageReq req, {Future<void>? stop}) => authed((access) => _api.pack(access, req, stop: stop));

  // ob der Server noch zustimmt, zeigt erst der nächste Aufruf
  Future<bool> signedIn() async {
    if (_session case final open?) return open.kept;
    try {
      return await readSyncRefresh() != null;
    } on KeyUnreadable {
      return false;
    }
  }

  // nach login() ohne keep() verwirft es nur diese Anmeldung
  Future<void> signOut() async {
    final kept = _session?.kept ?? true;
    String? open;
    try {
      open = await access().timeout(const Duration(seconds: 10));
    } on Exception {
      // dann läuft die Sitzung auf dem Server von selbst ab
    }
    _switchTo(null);
    if (kept) await dropSyncRefresh();
    if (open == null) return;
    try {
      await _api.logout(open);
    } on Exception {
      // wie oben
    }
  }

  void _switchTo(_Session? session) {
    _era++;
    _session = session;
    _running = null;
  }

  Future<String> _renew(_Session? open) async {
    final era = _era;
    try {
      final session = open == null || !_now().isBefore(open.until) ? await _next(open, era) : open;
      // erst speichern, dann benutzen: sonst legt der nächste Start ein verbrauchtes Token vor
      if (session.kept) {
        await writeSyncRefresh(session.refresh);
        session.saved = true;
      }
      return session.access;
    } finally {
      if (era == _era) _running = null;
    }
  }

  Future<_Session> _next(_Session? open, int era) async {
    final token = open?.refresh ?? await readSyncRefresh();
    if (token == null) throw const ApiError('refresh_invalid');
    final asked = _now();
    final Tokens tokens;
    try {
      tokens = await _refresh(token);
    } on ApiError catch (e) {
      if (era == _era && _over.contains(e.code)) await _end(kept: open?.kept ?? true);
      rethrow;
    }
    if (era != _era) throw const Offline();
    return _session = _Session(tokens, asked, kept: open?.kept ?? true, saved: false);
  }

  // ging nur die Antwort verloren, gilt das alte Token weiter, bis das neue benutzt ist
  Future<Tokens> _refresh(String token) async {
    for (final pause in _pauses) {
      try {
        return await _api.refresh(token);
      } on Offline {
        // gleich noch einmal
      } on ApiError catch (e) {
        if (!_maybeLost.contains(e.code)) rethrow;
      }
      await Future<void>.delayed(pause);
    }
    return _api.refresh(token);
  }

  Future<void> _end({required bool kept}) async {
    _switchTo(null);
    if (!kept) return;
    try {
      await dropSyncRefresh();
    } on KeyUnreadable {
      // beim nächsten Mal sagt der Server dasselbe
    }
  }
}

const _over = {'refresh_invalid', 'session_revoked'};
const _maybeLost = {'internal', ApiError.garbled};
