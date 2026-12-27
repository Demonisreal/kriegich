import 'dart:async';

import 'package:drift/drift.dart' show TableUpdateQuery;

import 'together.dart';

// wann der Lauf startet: beim Öffnen, kurz nach einer Änderung und laufend, solange die Liste offen ist
class PairPace {
  PairPace(this.together) {
    final db = together.db;
    _changes = [
      db.tableUpdates(TableUpdateQuery.onTable(db.shopping)).listen((_) => _changed()),
      together.ledger.changes.listen((_) => _changed()),
    ];
  }

  static const afterChange = Duration(seconds: 5);
  static const often = Duration(seconds: 15);

  final Together together;

  late final List<StreamSubscription<void>> _changes;
  Timer? _soon;
  Timer? _next;
  // offene Seiten, die Neues gleich zeigen sollen
  var _watching = 0;
  var _front = false;
  var _held = false;
  // beim Einspielen, das Entsperren darf das nicht aufheben
  var _stopped = false;

  bool get held => _held;
  set held(bool on) {
    _held = on;
    _apply();
  }

  bool get _rests => _held || _stopped;

  // beim Öffnen und Zurückkommen
  Future<void> refresh() async {
    if (_rests) return;
    _front = true;
    await _run();
  }

  // im Hintergrund geht nur noch die letzte Änderung hinaus
  void leave() {
    _front = false;
    _next?.cancel();
  }

  void watch() {
    _watching++;
    if (_watching == 1 && !_rests) unawaited(_run());
  }

  void unwatch() {
    _watching--;
    if (_watching == 0) _next?.cancel();
  }

  Future<void> _run() async {
    _soon?.cancel();
    _soon = null;
    _next?.cancel();
    await together.run();
    _next?.cancel();
    if (_front && _watching > 0 && !_rests) _next = Timer(often, _run);
  }

  void _changed() {
    if (_rests) return;
    _soon ??= Timer(afterChange, () async {
      _soon = null;
      // ein laufender Lauf hat die Änderung vielleicht nicht mehr gesehen
      await together.idle;
      if (!_rests) await _run();
    });
  }

  // kommt zurück, wenn niemand mehr an der Datenbank arbeitet
  Future<void> stop({Duration within = const Duration(seconds: 10)}) async {
    _stopped = true;
    _apply();
    await together.idle.timeout(within, onTimeout: () {});
  }

  void resume() {
    if (!_stopped) return;
    _stopped = false;
    _apply();
    unawaited(refresh());
  }

  void dispose() {
    for (final sub in _changes) {
      sub.cancel();
    }
    _stopped = true;
    _apply();
  }

  void _apply() {
    together.held = _rests;
    if (!_rests) return;
    _soon?.cancel();
    _soon = null;
    _next?.cancel();
  }
}
