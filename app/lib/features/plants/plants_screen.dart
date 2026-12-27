import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/plants.dart';
import '../../src/rust/api/plants.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../settings/area_row.dart';
import '../shell/ask_line.dart';
import '../shell/camera_screen.dart';
import '../shell/editor_page.dart';
import '../shell/own_photo.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../today/track.dart';
import 'plant_editor.dart';
import 'plants.dart';

class PlantsScreen extends StatefulWidget {
  const PlantsScreen({
    super.key,
    required this.db,
    required this.kit,
    required this.onHelp,
    this.ai,
    this.kinds = loadPlantKinds,
  });

  final AppDb db;
  final PhotoKit kit;
  // öffnet „Hilfe“ mit dem Giftnotruf
  final VoidCallback onHelp;
  // null: ohne eigenen Server gebaut
  final AskAi? ai;
  final Future<PlantKinds> Function() kinds;

  @override
  State<PlantsScreen> createState() => _PlantsScreenState();
}

typedef _Stand = ({bool on, List<Plant> plants, List<PlantEvent> log, String day});

class _PlantsScreenState extends State<PlantsScreen> {
  _Stand? _stand;
  PlantKinds? _kinds;
  // nur mit Anmeldung
  AskAi? _ai;
  bool _failed = false;
  bool _busy = false;
  // nach „Gegossen“ rückt die nächste Pflanze unter den Finger
  final _taps = TapPause(across: const Duration(milliseconds: 400));
  int _loads = 0;
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.plantChanges.listen((_) => _load());
    _life = AppLifecycleListener(onResume: _load);
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    _life.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final kinds = _kinds ?? await widget.kinds();
      final open = widget.ai;
      final ai = open != null && await open.account.signedIn() ? open : null;
      final stand = await db.transaction(
        () async => (
          on: (await db.prefs()).plantsOn,
          plants: await db.livePlants(),
          log: await db.plantEvents(),
          day: await db.today(),
        ),
      );
      if (!mounted || mine != _loads) return;
      setState(() {
        _kinds = kinds;
        _ai = ai;
        _stand = stand;
        _failed = false;
      });
    } catch (e) {
      logCause('Pflanzen nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  Future<void> _mark(List<Plant> plants, PlantAct what) async {
    if (_busy || _taps.blocks(plants.first.id)) return;
    _busy = true;
    try {
      final undo = await db.markPlants([for (final p in plants) p.id], await db.today(), what);
      if (!mounted) return;
      snack(context, switch (what) {
        PlantAct.moist => 'Noch feucht: ${plants.single.name}',
        _ when plants.length == 1 => 'Gegossen: ${plants.single.name}',
        _ => 'Gegossen: ${plants.length} Pflanzen',
      }, undo: () => _undo(undo));
    } catch (e) {
      logCause('Pflanze nicht gespeichert', e);
      _taps.free(plants.first.id);
      if (mounted) snack(context, notSaved);
    } finally {
      _busy = false;
    }
  }

  Future<void> _undo(Future<void> Function() undo) async {
    try {
      await undo();
    } catch (e) {
      logCause('Rückgängig ging nicht', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _switch(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(plantsOn: Value(on)));
    } catch (e) {
      logCause('Schalter nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _edit(_Stand stand, [Plant? plant]) async {
    final change = await Navigator.push<Change>(
      context,
      MaterialPageRoute(
        builder: (_) => PlantEditor(
          db: db,
          kit: widget.kit,
          kinds: _kinds!,
          ai: _ai,
          day: stand.day,
          plant: plant,
          log: [
            for (final e in stand.log)
              if (e.plantId == plant?.id) e,
          ],
        ),
      ),
    );
    if (change != null && mounted) snack(context, change.text, undo: () => _undo(change.undo));
  }

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    final byId = {for (final p in stand?.plants ?? const <Plant>[]) p.id: p};
    final feel = stand == null || !stand.on
        ? null
        : plantsToFeel(
            plants: [for (final p in stand.plants) plantFact(p)],
            log: [for (final e in stand.log) plantMark(e)],
            today: stand.day,
          );
    return SectionPage(
      title: plantsHeading,
      photo: 'pflanzen',
      line: switch (stand) {
        null => null,
        _ when !stand.on => 'Aus',
        _ => plantsLine(stand.plants, askFrom(feel!, byId)),
      },
      children: [
        if (_failed) LoadFailed(padding: const EdgeInsets.only(top: 4), onRetry: _load),
        if (stand != null && !stand.on) AreaRow(name: plantsHeading, off: plantsOff, on: false, onChanged: _switch),
        if (stand != null && stand.on) ..._content(stand, feel!, byId),
      ],
    );
  }

  List<Widget> _content(_Stand stand, ToFeel feel, Map<String, Plant> byId) {
    final type = Theme.of(context).textTheme;
    final icon = iconSize(context);
    final watered = <String, String>{};
    for (final e in stand.log) {
      if (e.what == PlantAct.watered && e.day.compareTo(stand.day) <= 0) watered[e.plantId] = e.day;
    }
    return [
      if (stand.plants.isEmpty)
        const SoftNote('Trag eine Pflanze ein. Kriegich sagt dir dann, wann du mal die Erde fühlen kannst.'),
      Padding(
        key: const ValueKey('neu'),
        padding: const EdgeInsets.only(top: 4, bottom: 10),
        child: Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.icon(
            onPressed: () => _edit(stand),
            icon: Icon(Icons.add_rounded, size: icon),
            label: const Text('Pflanze', semanticsLabel: 'Pflanze anlegen'),
          ),
        ),
      ),
      if (feel.shown.isNotEmpty) ...[
        const Heading('Mal fühlen', padding: groupHeading),
        for (final id in feel.shown)
          _FeelCard(
            key: ValueKey('fuehlen-$id'),
            db: db,
            plant: byId[id]!,
            onWatered: () => _mark([byId[id]!], PlantAct.watered),
            onMoist: () => _mark([byId[id]!], PlantAct.moist),
          ),
        if (feel.shown.length > 1 || feel.more > 0)
          Padding(
            key: const ValueKey('alle'),
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (feel.shown.length > 1)
                  OutlinedButton.icon(
                    onPressed: () => _mark([for (final id in feel.shown) byId[id]!], PlantAct.watered),
                    icon: Icon(Icons.water_drop_rounded, size: icon),
                    label: const Text('Alle gegossen'),
                  ),
                if (feel.more > 0)
                  Text(moreText(feel.more), style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft)),
              ],
            ),
          ),
      ],
      if (stand.plants.isNotEmpty) ...[
        const Heading('Alle Pflanzen', padding: groupHeading),
        for (final p in stand.plants)
          _PlantCard(
            key: ValueKey(p.id),
            db: db,
            plant: p,
            kinds: _kinds!,
            watered: switch (watered[p.id]) {
              null => null,
              final last => wateredText(last, stand.day),
            },
            onWatered: watered[p.id] == stand.day ? null : () => _mark([p], PlantAct.watered),
            onEdit: () => _edit(stand, p),
          ),
        const SizedBox(height: 6),
        const SoftNote(
          'Hat jemand davon gegessen, hilft der Giftnotruf. Hat ein Tier davon gegessen, hilft die Tierarztpraxis.',
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: widget.onHelp,
            icon: Icon(Icons.call_rounded, size: icon),
            label: const Text('Hilfe'),
          ),
        ),
      ],
    ];
  }
}

class _FeelCard extends StatelessWidget {
  const _FeelCard({super.key, required this.db, required this.plant, required this.onWatered, required this.onMoist});

  final AppDb db;
  final Plant plant;
  final VoidCallback onWatered;
  final VoidCallback onMoist;

  @override
  Widget build(BuildContext context) {
    final icon = iconSize(context);
    return Panel(
      due: true,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              OwnPhoto(dir: db.dir, path: plant.photo, sym: Sym.plant),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(plant.name, style: cardTitle(context)),
                    const SizedBox(height: 2),
                    Text('Ist die Erde oben trocken?', style: Theme.of(context).textTheme.bodyLarge),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: onWatered,
                icon: Icon(Icons.water_drop_rounded, size: icon),
                label: Text('Gegossen', semanticsLabel: '${plant.name} gegossen'),
              ),
              OutlinedButton.icon(
                onPressed: onMoist,
                icon: Icon(Icons.schedule_rounded, size: icon),
                label: Text('Noch feucht', semanticsLabel: '${plant.name} noch feucht'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PlantCard extends StatelessWidget {
  const _PlantCard({
    super.key,
    required this.db,
    required this.plant,
    required this.kinds,
    required this.watered,
    required this.onWatered,
    required this.onEdit,
  });

  final AppDb db;
  final Plant plant;
  final PlantKinds kinds;
  final String? watered;
  // null, wenn sie heute schon gegossen ist
  final VoidCallback? onWatered;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final icon = iconSize(context);
    final type = Theme.of(context).textTheme;
    final soft = TextStyle(color: Palette.of(context).inkSoft);
    final guess = kinds.guessOf(plant);
    return Panel(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              OwnPhoto(dir: db.dir, path: plant.photo, sym: Sym.plant),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(plant.name, style: cardTitle(context)),
                    for (final line in [if (plant.place.isNotEmpty) plant.place, ?watered])
                      Text(line, style: type.bodySmall!.merge(soft)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            [
              if (plant.light.isNotEmpty) 'Steht gern ${plant.light}.',
              if (plant.water case final water?) 'Wasserbedarf: $water.',
              if (guess != null && guess.kind == null && (plant.light.isNotEmpty || plant.water != null)) guessedNote,
              ...kinds.toxicFor(plant.name, guess?.kind ?? kinds.named(plant.species), guess),
            ].join(' '),
            style: type.bodyMedium!.merge(soft),
          ),
          Transform.translate(
            offset: const Offset(-12, 0),
            child: Wrap(
              children: [
                if (onWatered case final tap?)
                  TextButton.icon(
                    onPressed: tap,
                    icon: Icon(Icons.water_drop_rounded, size: icon),
                    label: Text('Gegossen', semanticsLabel: '${plant.name} gegossen'),
                  ),
                TextButton.icon(
                  onPressed: onEdit,
                  icon: Icon(Icons.edit_rounded, size: icon),
                  label: Text('Ändern', semanticsLabel: '${plant.name} ändern'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
