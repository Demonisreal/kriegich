import 'dart:async';

import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:flutter/foundation.dart';

import '../data/cause.dart';
import 'sync.dart';
import 'tables.dart';

// wann der Sender läuft, solange die App offen ist
class SyncPace {
  SyncPace(this.syncer) {
    final db = syncer.db;
    final sent = {for (final t in syncTables) t.name};
    _changes = db
        .tableUpdates(TableUpdateQuery.onAllTables(db.allTables.where((t) => sent.contains(t.actualTableName))))
        .listen((_) => _changed());
    syncer.addListener(_windUp);
  }

  static const afterChange = Duration(seconds: 5);
  static const often = Duration(minutes: 15);

  final Syncer syncer;
  // seit diesem Lauf schreibt ein anderes Handy
  VoidCallback? onMoved;

  late final StreamSubscription<void> _changes;
  Timer? _soon;
  Timer? _next;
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

  Future<void> _run() async {
    _soon?.cancel();
    _soon = null;
    try {
      if (await syncer.run() == SyncEnd.moved) onMoved?.call();
    } catch (e) {
      logCause('Abgleich', e);
    }
  }

  // im Hintergrund kommt kein neuer Lauf mehr, der angefangene und die letzte Änderung gehen noch hinaus
  void leave() {
    _front = false;
    _next?.cancel();
  }

  // kommt zurück, wenn niemand mehr an der Datenbank arbeitet
  Future<void> stop({Duration within = const Duration(seconds: 10)}) async {
    _stopped = true;
    _apply();
    await syncer.idle.timeout(within, onTimeout: () {});
  }

  void resume() {
    if (!_stopped) return;
    _stopped = false;
    _apply();
    unawaited(refresh());
  }

  void dispose() {
    _changes.cancel();
    syncer.removeListener(_windUp);
    _stopped = true;
    _apply();
  }

  void _apply() {
    syncer.held = _rests;
    if (!_rests) return;
    _soon?.cancel();
    _soon = null;
    _next?.cancel();
  }

  // nach einem Fehler gilt der wachsende Abstand, nicht jede Änderung
  void _changed() {
    if (_rests || syncer.retryIn != null) return;
    _soon ??= Timer(afterChange, _run);
  }

  void _windUp() {
    _next?.cancel();
    if (_front && !_rests) _next = Timer(syncer.retryIn ?? often, _run);
  }
}
