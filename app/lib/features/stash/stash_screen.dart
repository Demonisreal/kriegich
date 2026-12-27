import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/purchases.dart';
import '../../data/stash.dart';
import '../../src/rust/api/food.dart' show Effort;
import '../../theme.dart';
import '../money/money.dart' show Done;
import '../purchases/purchases.dart' show showUndo;
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../today/track.dart';
import 'stash.dart';
import 'stash_sheet.dart';

class StashScreen extends StatefulWidget {
  const StashScreen({super.key, required this.db});

  final AppDb db;

  @override
  State<StashScreen> createState() => _StashScreenState();
}

typedef _Stand = ({String day, Setting prefs, List<Stashed> all, StashChoice choice});

class _StashScreenState extends State<StashScreen> {
  _Stand? _stand;
  bool _failed = false;
  int _loads = 0;
  // die nächste Zeile rückt unter den Finger
  final _taps = TapPause(across: const Duration(milliseconds: 400));
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.foodChanges.listen((_) => _load());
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
      final stand = await db.transaction(() async {
        final all = await db.stashed();
        final page = await db.homePage();
        final dishes = {for (final d in await db.liveDishes()) d.id: d};
        final eaten = {for (final m in (await db.liveMeals()).reversed) ?m.dishId};
        final linked = {for (final s in all) ?s.item.groceryId};
        final home = [
          for (final t in page.things)
            if (!linked.contains(t.grocery.id)) t,
        ]..sort((a, b) => b.bought.first.day.compareTo(a.bought.first.day));
        return (
          day: page.day,
          prefs: await db.prefs(),
          all: all,
          choice: (
            // zuletzt Gekochtes zuerst, davon bleibt am ehesten etwas übrig
            dishes: [
              for (final id in {...eaten, ...dishes.keys})
                if (dishes[id] case final dish? when dish.effort != Effort.none) dish,
            ],
            home: [for (final t in home) t.grocery],
            kept: [
              for (final s in all)
                if (s.bought) s.item,
            ],
          ),
        );
      });
      if (!mounted || mine != _loads) return;
      setState(() {
        _stand = stand;
        _failed = false;
      });
    } catch (e) {
      logCause('Vorrat nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  Future<void> _switch(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(stashOn: Value(on)));
      await _load();
    } catch (e) {
      logCause('Vorrat nicht umgeschaltet', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _sheet({Stashed? edit}) async {
    final done = await showStashSheet(context, db, choice: _stand!.choice, edit: edit);
    if (done != null && mounted) showUndo(context, done);
  }

  Future<Done> _taken(Stashed s) async {
    final StashItem(:id, :name, :kind, :groceryId) = s.item;
    // ohne „Essen“ sähe Mika weder die Liste noch die Mahlzeit
    final food = _stand!.prefs.foodOn;
    if (s.bought) {
      final undo = await db.usedUp(groceryId!);
      return (text: food ? 'Auf der Liste: $name' : leftText(name, kind, 0), undo: undo);
    }
    if (food && kind == StashKind.food) return eat(db, s.item);
    final (:left, :undo) = await db.takeOne(id);
    return (text: leftText(name, kind, left!), undo: undo);
  }

  Future<void> _take(Stashed s) async {
    final id = s.item.id;
    if (_taps.blocks(id)) return;
    try {
      final done = await _taken(s);
      if (mounted) showUndo(context, done);
    } catch (e) {
      logCause('Vorrat nicht gespeichert', e);
      _taps.free(id);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    return SectionPage(
      title: stashHeading,
      photo: 'vorrat',
      line: stand == null
          ? null
          : stand.prefs.stashOn
          ? stashStand(stand.all)
          : 'Aus',
      inset: 0,
      children: [
        if (stand == null)
          if (_failed)
            LoadFailed(padding: const EdgeInsets.symmetric(horizontal: 16), onRetry: _load)
          else
            const SizedBox.shrink()
        else if (!stand.prefs.stashOn)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: AreaRow(name: stashHeading, off: stashOff, on: false, onChanged: _switch),
          )
        else ...[
          if (stand.all.isEmpty)
            const Padding(padding: EdgeInsets.fromLTRB(16, 0, 16, 12), child: SoftNote(stashEmpty)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: FilledButton.icon(
              onPressed: _sheet,
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              icon: Icon(Icons.add_rounded, size: iconSize(context)),
              label: const Text('In den Vorrat'),
            ),
          ),
          for (final MapEntry(key: kind, value: heading) in stashGroups.entries)
            if (stand.all.any((s) => s.item.kind == kind)) ...[
              Heading(heading, padding: const EdgeInsets.fromLTRB(20, 20, 20, 2)),
              for (final s in stand.all)
                if (s.item.kind == kind) _row(s, stand.day),
            ],
        ],
      ],
    );
  }

  Widget _row(Stashed s, String today) {
    final name = s.item.name;
    final (icon, word, spoken) = switch (s) {
      (bought: true, item: _, since: _) => (Icons.add_shopping_cart_rounded, 'Leer', '$name ist leer'),
      _ when s.item.kind == StashKind.food => (Icons.check_rounded, 'Gegessen', 'Eine Portion $name gegessen'),
      _ => (Icons.check_rounded, 'Benutzt', '$name benutzt'),
    };
    // am Kauftag geht der neue Kauf vor, „Leer“ täte dann nichts
    final button = s.bought && s.since.compareTo(today) >= 0
        ? null
        : TextButton.icon(
            onPressed: () => _take(s),
            icon: Icon(icon, size: iconSize(context)),
            label: Text(word, semanticsLabel: spoken),
          );
    final beside = roomForSymbol(context);
    return Column(
      key: ValueKey(s.item.id),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TrackRow(
          area: Area.essen,
          cover: false,
          title: stashTitle(s),
          meta: stashMeta(s, today),
          onTap: () => _sheet(edit: s),
          trailing: beside ? button : null,
        ),
        if (!beside && button != null) Padding(padding: const EdgeInsets.only(left: 8), child: button),
      ],
    );
  }
}
