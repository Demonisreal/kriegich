import 'dart:async';
import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/food.dart';
import '../../theme.dart';
import '../food/food.dart' show foodHeading;
import '../food/kcal.dart';
import '../shell/section_card.dart';
import '../tasks/count_stepper.dart';
import 'need_sheet.dart';
import 'weather_settings.dart' show SourceLink;

// so steht es in crates/domain/data/HERKUNFT.md
const _bls =
    'Max Rubner-Institut (2025): Bundeslebensmittelschlüssel (BLS), Version 4.0 — Deutsche Nährstoffdatenbank. '
    'Karlsruhe. DOI: 10.25826/Data20251217-134202-0. Lizenz CC BY 4.0 '
    '(https://creativecommons.org/licenses/by/4.0/). Gekürzt auf Schlüssel, Name, Kilokalorien, '
    'Eiweiß, Fett und Kohlenhydrate.';

// steht als Richtwert auf Verpackungen, solange nichts geschätzt ist
const _usual = 2000;
const _most = 5000;
const _step = 50;

class FoodSettingsScreen extends StatefulWidget {
  const FoodSettingsScreen({super.key, required this.db});

  final AppDb db;

  @override
  State<FoodSettingsScreen> createState() => _FoodSettingsScreenState();
}

class _FoodSettingsScreenState extends State<FoodSettingsScreen> {
  Setting? _prefs;
  int? _goal;
  late Need _need;
  bool _failed = false;
  bool _justOn = false;
  int _loads = 0;
  // solange geschrieben wird, zeigte ein Laden noch den Stand vor dem letzten Tipp
  int _writes = 0;
  late final StreamSubscription<void> _changes;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.kcalChanges.listen((_) => _load());
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final (prefs, goal, body) = await db.transaction(
        () async => (await db.prefs(), await db.kcalGoal(), await db.needInput()),
      );
      if (!mounted || mine != _loads || _writes > 0) return;
      setState(() {
        _failed = false;
        _prefs = prefs;
        _goal = goal;
        _need = need(body: body);
      });
    } catch (e) {
      logCause('Einstellungen zum Essen nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  Future<T?> _write<T>(Future<T> Function() change) async {
    _writes++;
    T? done;
    try {
      done = await change();
    } catch (e) {
      logCause('Einstellung zum Essen nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
    _writes--;
    if (mounted) await _load();
    return done;
  }

  void _switch(bool on) {
    setState(() => _justOn = on);
    _write(() => db.savePrefs(SettingsCompanion(kcalOn: Value(on))));
  }

  Future<void> _setGoal(int? goal) async {
    setState(() => _goal = goal);
    final undo = await _write(() => db.setKcalGoal(goal));
    if (goal == null && undo != null && mounted) snack(context, 'Ziel geleert', undo: undo);
  }

  Future<void> _estimate() async {
    final undo = await askNeed(context, db);
    if (undo != null && mounted) snack(context, undo.text, undo: undo.undo);
  }

  @override
  Widget build(BuildContext context) {
    final prefs = _prefs;
    return Scaffold(
      appBar: AppBar(title: const Text(foodHeading)),
      body: prefs == null
          ? (_failed ? LoadFailed(padding: const EdgeInsets.fromLTRB(20, 8, 20, 0), onRetry: _load) : null)
          : ListView(
              padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
              children: _parts(prefs),
            ),
    );
  }

  List<Widget> _parts(Setting prefs) {
    final type = Theme.of(context).textTheme;
    final note = type.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    return [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: prefs.kcalOn,
        onChanged: _switch,
        title: Text('Kalorien', style: type.titleMedium),
        subtitle: Text('Aus heißt: nirgends eine Zahl. Was du eingetragen hast, bleibt gespeichert.', style: note),
      ),
      if (prefs.kcalOn) ...[
        if (_justOn)
          Semantics(
            liveRegion: true,
            child: Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 8),
              child: Text(kcalCareful, style: type.bodyLarge),
            ),
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: prefs.kcalAlertOn,
          onChanged: (on) => _write(() => db.savePrefs(SettingsCompanion(kcalAlertOn: Value(on)))),
          title: Text('Zeigen, wenn ich über dem Ziel bin', style: type.titleMedium),
          subtitle: Text('Dann wird die Zahl rot, und daneben steht, wie viel es ist. Nur unter „Essen“.', style: note),
        ),
        const Heading('Ziel am Tag'),
        ..._goalStepper(),
        const SizedBox(height: 12),
        Text(
          _need.goal == null
              ? 'Ein Ziel ist freiwillig. Aus Gewicht, Größe und Bewegung lässt sich dein Bedarf schätzen.'
              : 'Dein Bedarf ist geschätzt etwa ${thousands(_need.goal!)} kcal am Tag.',
          style: note,
        ),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _estimate,
            icon: Icon(Icons.calculate_rounded, size: iconSize(context)),
            label: const Text('Bedarf schätzen'),
          ),
        ),
        const Heading('Woher die Nährwerte kommen'),
        Text(_bls, style: note),
        Wrap(
          spacing: 16,
          children: [
            SourceLink('blsdb.de', Uri.https('www.blsdb.de', '/')),
            SourceLink('creativecommons.org', Uri.https('creativecommons.org', '/licenses/by/4.0/')),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Packungen kommen aus Open Food Facts, einer Datenbank unter der Open Database License (ODbL). '
          'Beim Scannen fragt Kriegich dort direkt nach. Der Dienst sieht die Nummer und deine IP-Adresse, sonst '
          'nichts. Der Scanner schickt Nutzungszahlen an Google, aber keine Bilder.',
          style: note,
        ),
        Wrap(
          spacing: 16,
          children: [
            SourceLink('openfoodfacts.org', Uri.https('world.openfoodfacts.org', '/')),
            SourceLink('opendatacommons.org', Uri.https('opendatacommons.org', '/licenses/odbl/summary/')),
          ],
        ),
      ],
    ];
  }

  List<Widget> _goalStepper() {
    final floor = _need.floor;
    final goals = {
      floor,
      for (var kcal = (floor ~/ _step + 1) * _step; kcal <= _most; kcal += _step) kcal,
      ?_goal,
      ?_need.goal,
    }.toList()..sort();
    return [
      ClearableStepper(
        label: 'Ziel am Tag',
        count: _goal == null ? null : goals.indexOf(_goal!),
        max: goals.length - 1,
        start: goals.indexOf(_need.goal ?? max(_usual, floor)),
        text: (at) => '${thousands(goals[at])} kcal',
        lessTip: 'Weniger Kalorien',
        moreTip: 'Mehr Kalorien',
        onChanged: (at) => _setGoal(at == null ? null : goals[at]),
      ),
      if (_goal == floor)
        Semantics(
          liveRegion: true,
          child: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('Weniger rechnet Kriegich nicht.', style: Theme.of(context).textTheme.bodyLarge),
          ),
        ),
    ];
  }
}
