import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/walks.dart';
import '../../src/rust/api/walks.dart';
import '../../walk/walk.dart';

const mapHeading = 'Deine Wege';
const mapOff = 'Aus heißt: Kriegich merkt sich keinen Weg. Was schon da ist, bleibt gespeichert.';

class BadStreets implements Exception {
  const BadStreets();
}

class NotStarted implements Exception {
  const NotStarted();
}

// broken: ohne Schlusszeile, die Aufnahme brach unterwegs ab
enum Ending { whole, gaps, broken }

typedef Home = ({Walk walk, Fresh? fresh, Ending ending});

// einer für die ganze App wie das Wetter; was gegangen ist, steht nur hier im Speicher und nie in der Datenbank
class Ways extends ChangeNotifier {
  Ways(this.db, this.walker) {
    _told = walker.changes.listen((_) => refresh());
    _rows = db.walkChanges.listen((_) => refresh());
  }

  final AppDb db;
  final Walker walker;
  late final StreamSubscription<void> _told;
  late final StreamSubscription<void> _rows;

  // draußen kommt der erste Punkt meist schneller
  static const patience = Duration(seconds: 45);

  bool get loaded => _loaded;
  var _loaded = false;

  bool get failed => _failed;
  var _failed = false;

  bool get on => _on;
  var _on = true;

  String? get running => _running;
  String? _running;

  // läuft schon eine Weile und hat noch keinen Punkt
  bool get lost => _lost;
  var _lost = false;
  Timer? _waiting;

  // was beim letzten Tipp oder gerade jetzt im Weg steht
  WalkRight? get hitch => _hitch;
  WalkRight? _hitch;

  List<Walk> get walks => _walks;
  var _walks = <Walk>[];

  Sketch? get sketch => _sketch;
  Sketch? _sketch;

  Strokes? get streets => _strokes;
  Strokes? _strokes;
  StreetNet? _net;
  var _netRead = false;

  // die laufende Aufnahme schreibt gerade nicht mit
  bool get failing => _failing;
  var _failing = false;

  // liegt noch eine Linie auf dem Handy, auch von einem gelöschten Weg
  bool get stored => _stored;
  var _stored = false;

  // Rohdateien, zu denen der Schlüssel fehlt
  Set<String> get unread => _unread;
  final _unread = <String>{};

  // so endeten Aufnahmen, die für keine Linie gereicht haben
  Set<Ending> get lineless => {
    for (final ending in Ending.values)
      if (_lineless.containsValue(ending)) ending,
  };
  final _lineless = <String, Ending>{};

  // ihre Rohdateien bleiben liegen, bis die Seite es gesagt hat, sonst ginge der Hinweis beim Beenden verloren
  final _unseen = <String>{};

  // kommt bei jedem Zeichnen der Seite
  Future<void> seen() async {
    if (_unseen.isEmpty) return;
    await _next(() async {
      if (held) return;
      for (final id in [..._unseen]) {
        try {
          await walker.drop(id);
        } catch (e) {
          logCause('Aufnahme nicht weggeräumt', e);
        }
        _unseen.remove(id);
      }
    });
  }

  // unter der Sperre wird nichts eingelesen, auch nicht, wenn die Karte darunter offen liegt
  var held = false;

  Home? get home => _home;
  Home? _home;

  // eine lange Aufnahme zu entschlüsseln dauert einen Moment
  bool get reading => _reading;
  var _reading = false;

  Future<void> _turn = Future.value();
  var _gone = false;

  // immer nur eins zugleich, sonst legte ein Einlesen nach „Alle Wege löschen“ wieder eine Zeile an
  Future<T> _next<T>(Future<T> Function() job) {
    final mine = _turn.then((_) => job());
    _turn = mine.then((_) {}, onError: (_) {});
    return mine;
  }

  Future<void> refresh() => _next(() async {
    if (_gone || held) return;
    try {
      await _look();
      await db.emptyOld(DateTime.now());
      final whole = await _takeIn();
      final streets = await _readStreets();
      await _draw();
      _failed = !whole || !streets;
    } catch (e) {
      logCause('Wege nicht geladen', e);
      _failed = true;
    }
    _reading = false;
    if (!_gone) notifyListeners();
  });

  Future<void> _look() async {
    _on = (await db.prefs()).mapOn;
    if (!_on && await walker.running() != null) await walker.stop();
    final before = _running;
    _running = await walker.running();
    if (_running != before) forget();
    if (_running == null) {
      _searching(false);
      _failing = false;
      if (_hitch != null) _hitch = _blocking(await walker.state());
      return;
    }
    _hitch = _blocking(await walker.state());
    _failing = await walker.failing();
    _searching(!await walker.found());
  }

  WalkRight? _blocking(WalkRight right) => right == WalkRight.ready ? null : right;

  void _searching(bool on) {
    if (!on) {
      _waiting?.cancel();
      _waiting = null;
      _lost = false;
    } else {
      _waiting ??= Timer(patience, () {
        _lost = true;
        notifyListeners();
      });
    }
  }

  Future<bool> _takeIn() async {
    var whole = true;
    final waiting = [
      for (final id in await walker.pending())
        if (!_unread.contains(id) && !_lineless.containsKey(id)) id,
    ];
    if (waiting.isNotEmpty && !_gone) {
      _reading = true;
      notifyListeners();
    }
    for (final id in waiting) {
      if (held) break;
      try {
        final rows = await walker.read(id);
        final ending = switch (rows.lastOrNull?.split(',').first) {
          'ende' => Ending.whole,
          'luecke' => Ending.gaps,
          _ => Ending.broken,
        };
        final walk = await readWalk(rows: rows);
        if (walk == null) {
          _lineless[id] = ending;
          _unseen.add(id);
          continue;
        }
        await db.addWalk(id, walk, partial: ending != Ending.whole);
        // erst jetzt, bricht es vorher ab, liest der nächste Start sie noch einmal
        await walker.drop(id);
        _arrived = (id: id, ending: ending);
      } on UnreadableWalk {
        _unread.add(id);
      } catch (e) {
        logCause('Weg nicht eingelesen', e);
        whole = false;
      }
    }
    return whole;
  }

  ({String id, Ending ending})? _arrived;

  // fürs Aufnehmen braucht sie niemand, darum hält ein Lesefehler hier nichts auf
  Future<bool> _readStreets() async {
    if (_netRead) return true;
    try {
      final file = await walker.streets();
      await _use(file == null ? null : await StreetNet.read(file: file));
    } catch (e) {
      logCause('Straßen nicht gelesen', e);
    }
    return _netRead;
  }

  Future<void> _draw() async {
    _stored = await db.anyLine();
    final walks = await db.liveWalks();
    final lines = [for (final w in walks) w.line];
    final net = _net;
    int? placeOf(String? id) => switch (walks.indexWhere((w) => w.id == id)) {
      -1 => null,
      final i => i,
    };
    if (_arrived case (:final id, :final ending)?) {
      final which = placeOf(id);
      _home = which == null
          ? null
          : (walk: walks[which], fresh: await net?.fresh(lines: lines, which: which), ending: ending);
      _arrived = null;
    }
    // gelöscht, dann gibt es dazu nichts mehr zu sagen
    final after = placeOf(_home?.walk.id);
    if (after == null) _home = null;
    if (_loaded && _drawnWith == (net, after) && listEquals(walks, _walks)) return;
    _sketch = await (net == null ? sketchAlone(lines: lines) : net.sketch(lines: lines, after: after));
    _walks = walks;
    _drawnWith = (net, after);
    _loaded = true;
  }

  (StreetNet?, int?)? _drawnWith;

  Future<void> _use(StreetNet? net) async {
    _strokes = await net?.strokes();
    _net = net;
    _netRead = true;
  }

  // wirft NotStarted; steht etwas im Weg, sagt es hitch
  Future<void> begin() async {
    var right = await walker.state();
    if (right == WalkRight.denied || right == WalkRight.coarse) right = await walker.ask();
    _hitch = _blocking(right);
    if (right == WalkRight.ready && !await walker.start(newId())) throw const NotStarted();
    await refresh();
  }

  Future<void> finish() async {
    await walker.stop();
    await refresh();
  }

  Future<void> dropUnread() async {
    for (final id in [..._unread]) {
      await walker.drop(id);
      _unread.remove(id);
    }
    await refresh();
  }

  // die Zeichnung zieht erst beim nächsten Öffnen nach
  void forget() {
    _home = null;
    _lineless.removeWhere((id, _) => !_unseen.contains(id));
  }

  // null: nichts gewählt; sonst für „Rückgängig“; wirft BadStreets, dann gilt die alte Datei weiter
  Future<Future<void> Function()?> loadStreets() async {
    final file = await walker.pickStreets();
    if (file == null) return null;
    final net = await StreetNet.read(file: file);
    if (net == null) throw const BadStreets();
    return _swap(file, net);
  }

  Future<Future<void> Function()> dropStreets() => _swap(null, null);

  Future<Future<void> Function()> _swap(Uint8List? file, StreetNet? net) async {
    final (was, before) = await _next(() async {
      // ließ sich die alte nicht lesen, gibt es zu ihr auch kein Zurück
      final was = _netRead ? await walker.streets() : null;
      final before = _net;
      await (file == null ? walker.dropStreets() : walker.saveStreets(file));
      await _use(net);
      return (was, before);
    });
    await refresh();
    return () => _swap(was, before);
  }

  // wirft, solange noch etwas übrig ist
  Future<void> wipe() async {
    try {
      await _next(() async {
        await walker.stop();
        for (final id in await walker.pending()) {
          await walker.drop(id);
        }
        _unread.clear();
        _lineless.clear();
        _unseen.clear();
        await db.wipeWalks();
        _running = null;
        _home = null;
      });
    } finally {
      await refresh();
    }
  }

  Future<void> setOn(bool on) async {
    await db.savePrefs(SettingsCompanion(mapOn: Value(on)));
    await refresh();
  }

  @override
  void dispose() {
    _gone = true;
    _waiting?.cancel();
    _told.cancel();
    _rows.cancel();
    super.dispose();
  }
}

Future<String> mapStatus(AppDb db, Walker walker) async {
  if (!(await db.prefs()).mapOn) return 'Aus';
  if (await walker.running() != null) return 'Dein Weg wird gemerkt';
  return await db.anyWalk() ? 'Hier warst du schon' : 'Noch kein Weg';
}

String? homeMore(Ending ending) => switch (ending) {
  Ending.whole => null,
  Ending.broken => 'Die Aufnahme hat unterwegs aufgehört. Bis dahin ist dein Weg da.',
  Ending.gaps => 'Das Speichern hat unterwegs nicht geklappt. Auf der Karte kann ein Stück fehlen.',
};

String linelessText(Ending ending, {required bool other}) => switch (ending) {
  Ending.whole when other => 'Eine andere Aufnahme hat nicht für eine Linie gereicht.',
  Ending.whole => 'Für eine Linie hat es diesmal nicht gereicht.',
  Ending.broken =>
    '${other ? 'Eine andere' : 'Die'} Aufnahme hat unterwegs aufgehört. Für eine Linie hat es nicht gereicht.',
  Ending.gaps =>
    'Das Speichern hat ${other ? 'bei einer anderen Aufnahme' : 'unterwegs'} nicht geklappt. '
        'Für eine Linie hat es nicht gereicht.',
};

String homeText(Fresh? fresh) => switch (fresh) {
  Fresh(:final names, :final more) when names.isNotEmpty =>
    'Neu dabei: ${names.join(', ')}${more ? ' und weitere' : ''}.',
  Fresh(any: true) => 'Neue Ecken sind dabei.',
  _ => 'Schön, dass du draußen warst.',
};
