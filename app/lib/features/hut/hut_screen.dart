import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/hut.dart';
import '../../src/rust/api/hut.dart';
import '../../theme.dart';
import '../../weather/weather.dart';
import '../today/today.dart' show Today;
import 'hut.dart';
import 'hut_view.dart';

Future<String> hutStatus(AppDb db) async {
  if (!(await db.prefs()).hutOn) return 'Aus';
  final stand = HutStand.of(hutNow(book: await db.hutBook()));
  return stand.done.isEmpty ? bareHut : stand.done.last.$1.there;
}

class HutScreen extends StatefulWidget {
  const HutScreen({super.key, required this.db, required this.live, this.weather, this.now = DateTime.now});

  final AppDb db;
  final ValueListenable<Today?> live;
  final Weather? weather;
  final DateTime Function() now;

  @override
  State<HutScreen> createState() => _HutScreenState();
}

class _HutScreenState extends State<HutScreen> {
  HutStand? _hut;
  late var _light = _lightIn(widget.live.value?.prefs.timeZone ?? 'Europe/Berlin');
  Set<HutPart>? _seen;
  var _on = true;
  var _quiet = false;
  var _failed = false;
  var _loads = 0;
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.hutChanges.listen((_) => _load());
    widget.live.addListener(_load);
    _life = AppLifecycleListener(onResume: _load);
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    widget.live.removeListener(_load);
    _life.dispose();
    super.dispose();
  }

  HutLight _lightIn(String zone) =>
      hutLight(sun: widget.weather?.sun ?? const [], nowMs: widget.now().millisecondsSinceEpoch, timeZone: zone);

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      await widget.weather?.ready;
      final (prefs, before, quiet, hut) = await db.transaction(() async {
        final prefs = await db.prefs();
        final before = hutNow(book: await db.hutBook());
        if (!prefs.hutOn) return (prefs, before, false, before);
        final quiet = await db.countHands(await db.today()) == 0;
        return (prefs, before, quiet, hutNow(book: await db.hutBook()));
      });
      final first = _hut == null;
      if (first) _seen ??= HutStand.of(before).parts;
      if (!mounted || mine != _loads) return;
      setState(() {
        _hut = HutStand.of(hut, name: prefs.hutName);
        _light = _lightIn(prefs.timeZone);
        _on = prefs.hutOn;
        _quiet = quiet;
        _failed = false;
      });
      if (first) _reveal();
    } catch (e) {
      logCause('Hütte nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = _hut == null);
    }
  }

  void _reveal() {
    void show() {
      if (mounted) setState(() => _seen = null);
    }

    final arriving = ModalRoute.of(context)?.animation;
    if (arriving == null || arriving.isCompleted) {
      WidgetsBinding.instance.addPostFrameCallback((_) => show());
      return;
    }
    void arrived(AnimationStatus status) {
      if (!status.isCompleted) return;
      arriving.removeStatusListener(arrived);
      show();
    }

    arriving.addStatusListener(arrived);
  }

  Future<void> _switch(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(hutOn: Value(on)));
    } catch (e) {
      logCause('Schalter nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) => HutView(
    hut: _hut,
    pictured: _seen,
    light: _light,
    quiet: _quiet,
    on: _on,
    failed: _failed,
    onRetry: _load,
    onSwitch: _switch,
    onChoose: (part) async => db.chooseHutPart(part.id, await db.today()),
    onName: (name) => db.savePrefs(SettingsCompanion(hutName: Value(name))),
  );
}
