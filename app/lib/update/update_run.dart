import 'dart:async';

import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart' show AppLifecycleListener, ChangeNotifier;

import '../data/key.dart';
import 'release.dart';
import 'updater.dart';

sealed class Stage {
  const Stage();
}

class Idle extends Stage {
  const Idle();
}

class Searching extends Stage {
  const Searching();
}

class UpToDate extends Stage {
  const UpToDate();
}

class Offer extends Stage {
  const Offer(this.release);

  final Release release;
}

class NeedsRight extends Stage {
  const NeedsRight(this.release);

  final Release release;
}

class Metered extends Stage {
  const Metered(this.release);

  final Release release;
}

class Loading extends Stage {
  const Loading(this.release, this.bytes);

  final Release release;
  final int bytes;

  int get percent => bytes * 100 ~/ release.size;
}

class Installing extends Stage {
  const Installing(this.release, {this.handedOver = false});

  final Release release;
  final bool handedOver;
}

class Stopped extends Stage {
  const Stopped(this.error, [this.release]);

  final UpdateError error;
  // null: schon die Suche ist gescheitert
  final Release? release;
}

// einer für die ganze App, das Laden soll weitergehen, wenn die Seite zugeht
class UpdateRun extends ChangeNotifier {
  UpdateRun(this.updater) {
    _told = updater.outcomes.listen(_onOutcome);
    _life = AppLifecycleListener(onResume: _back);
  }

  final Updater updater;
  late final StreamSubscription<UpdateError?> _told;
  late final AppLifecycleListener _life;

  Stage get stage => _stage;
  Stage _stage = const Idle();
  // versionCode der laufenden App
  int? code;
  // zwischen Tipp und nächstem Schritt, sperrt die Knöpfe
  bool get busy => _busy;
  var _busy = false;
  var _askedRight = false;
  // für diese Version ist mobiles Laden schon erlaubt
  int? _paid;

  void _to(Stage stage) {
    _stage = stage;
    notifyListeners();
  }

  Future<void> _alone(Future<void> Function() step) async {
    if (_busy) return;
    _busy = true;
    notifyListeners();
    try {
      await step();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> readVersion() async {
    if (code != null) return;
    try {
      code = (await updater.phone()).code;
      notifyListeners();
    } catch (_) {
      // dann fehlt nur die Zeile mit der Version
    }
  }

  // auch von einem früheren Start, solange die Version noch nicht drauf ist
  bool get newer => _stage is Offer || _seen;
  var _seen = false;

  // nur nach einem Update aus der App, bis Mika sie gesehen hat
  List<String>? get news => _news;
  List<String>? _news;

  // der stille Lauf nennt keinen Fehler, außer Mika hat inzwischen selbst gesucht
  var _quiet = false;

  Future<void> search() {
    _quiet = false;
    return _search();
  }

  Future<void> _search() => _alone(() async {
    _to(const Searching());
    try {
      final own = code = (await updater.phone()).code;
      final release = await updater.check();
      _seen = release.code > own;
      _to(_seen ? Offer(release) : const UpToDate());
    } catch (e) {
      _to(_quiet ? const Idle() : Stopped(_asError(e)));
    }
  });

  // still und höchstens einmal in 24 Stunden; scheitert es, versucht es der nächste Start
  Future<void> lookUp(DateTime now) async {
    try {
      final own = code = (await updater.phone()).code;
      final (:at, :shown) = await readSearch();
      _seen = shown > own;
      _news = await readNews(own).catchError((Object _) => null);
      notifyListeners();
      if (at != null && !at.isAfter(now) && now.difference(at) < const Duration(hours: 24)) return;
    } catch (_) {
      return;
    }
    if (_busy || _stage is! Idle && _stage is! UpToDate) return;
    _quiet = true;
    await _search();
  }

  Future<void> closeNews() async {
    _news = null;
    notifyListeners();
    await dropNews();
  }

  Future<void> update(Release offered, {bool overMobile = false}) => _alone(() async {
    if (overMobile) _paid = offered.code;
    var release = offered;
    try {
      final phone = await updater.phone();
      if (phone.wakeSoon) throw const UpdateError(Hitch.wakeSoon);
      // vor dem Laden, weil Android die App beim Erteilen beenden kann
      if (!phone.mayInstall) return _to(NeedsRight(release));
      if (!await updater.loaded(release)) {
        // noch mal nachsehen: ohne Netz ist metered auch wahr, und inzwischen kann es eine neuere geben
        release = await updater.check();
        if (release.code <= phone.code) return _to(const UpToDate());
        if (phone.metered && _paid != release.code) return _to(Metered(release));
        var shown = Loading(release, 0);
        _to(shown);
        await updater.download(release, (bytes) {
          final now = Loading(release, bytes);
          if (now.percent == shown.percent) return;
          _to(shown = now);
        });
      }
      _to(Installing(release));
      await updater.install(release);
      if (_stage is Installing) _to(Installing(release, handedOver: true));
    } catch (e) {
      final error = _asError(e);
      _to(error.hitch == Hitch.notAllowed ? NeedsRight(release) : Stopped(error, release));
    }
  });

  Future<void> allow() async {
    _askedRight = true;
    try {
      await updater.openInstallSetting();
    } on PlatformException catch (e) {
      final release = (_stage as NeedsRight).release;
      _to(Stopped(UpdateError(Hitch.failed, e.message), release));
    }
  }

  static UpdateError _asError(Object e) => e is UpdateError ? e : const UpdateError(Hitch.failed);

  void _onOutcome(UpdateError? error) {
    final release = switch (_stage) {
      Installing(:final release) || Offer(:final release) => release,
      _ => null,
    };
    if (release == null) return;
    _to(error == null ? Offer(release) : Stopped(error, release));
  }

  Future<void> _back() async {
    switch (_stage) {
      case NeedsRight(:final release) when _askedRight:
        _askedRight = false;
        try {
          if (!(await updater.phone()).mayInstall) return;
        } catch (_) {
          return;
        }
        await update(release);
      // aus dem Dialog zurück und schritt läuft noch, dann kommt vielleicht gar keine Antwort mehr
      case Installing(:final release, handedOver: true):
        _to(Offer(release));
      default:
    }
  }

  @override
  void dispose() {
    _told.cancel();
    _life.dispose();
    super.dispose();
  }
}
