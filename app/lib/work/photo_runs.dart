import 'dart:async';

import '../data/db.dart';
import '../data/focus.dart';
import 'work.dart';

// die Runde lebt in Kotlin, focus_runs weiß nur, zu welcher Aufgabe sie gehört
class PhotoRuns {
  PhotoRuns(this.db, this.rounds) {
    rounds.changes.listen(_told.add);
  }

  final AppDb db;
  final Rounds rounds;
  final _told = StreamController<void>.broadcast();
  Future<void> _last = Future.value();

  // auch was von hier aus startet oder endet, davon meldet Kotlin nicht alles
  Stream<void> get changes => _told.stream;

  // nacheinander, sonst räumte state eine Zeile weg, deren Runde start gerade erst stellt
  Future<T> _turn<T>(Future<T> Function() step) {
    final mine = _last.then((_) => step());
    _last = mine.then((_) {}, onError: (_) {});
    return mine;
  }

  Future<RoundState> state() => _turn(_state);

  Future<RoundState> _state() async {
    final now = await rounds.state();
    await db.sweepPhotoRuns({?now.live?.id, ?now.done?.id});
    return now;
  }

  Future<RoundStart> start(RoundChoice chosen, {String? taskId, required String day, required DateTime now}) =>
      _turn(() async {
        if ((await _state()).live != null) return RoundStart.busy;
        if (await db.timerRunning()) return RoundStart.timer;
        final before = await db.photoRun();
        final id = newId();
        await db.savePhotoRun(id, chosen, taskId: taskId, day: day, now: now);
        var answer = RoundStart.failed;
        try {
          return answer = await rounds.start(id, chosen);
        } catch (_) {
          // Kotlin kann nach dem Speichern gescheitert sein, dann läuft die Runde
          if ((await rounds.state()).live?.id != id) rethrow;
          return answer = RoundStart.ok;
        } finally {
          if (answer != RoundStart.ok) await db.undoPhotoRun(id, before);
          _told.add(null);
        }
      });

  Future<void> stop(String id) => _turn(() async {
    await rounds.stop(id);
    _told.add(null);
  });

  // Ergebnis gesehen: Fotos weg, danach die Zeile; bricht es dazwischen ab, räumt state() sie weg
  Future<void> close(String id) => _turn(() async {
    await rounds.ack(id);
    await db.undoPhotoRun(id, null);
    _told.add(null);
  });
}
