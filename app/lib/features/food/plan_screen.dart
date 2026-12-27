import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/never.dart';
import '../../data/week_plan.dart' show reread;
import '../../src/rust/api/food.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import '../tasks/count_stepper.dart';
import '../today/today.dart';
import '../today/track.dart' show TapPause;
import 'dish_screen.dart';
import 'food.dart';
import 'scan_kit.dart';

Future<void> openPlan(BuildContext context, AppDb db, ValueListenable<Today?> live, String day, {ScanKit? scan}) =>
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => PlanScreen(db: db, live: live, day: day, scan: scan),
      ),
    );

// was es an einem Tag geben soll
class PlanScreen extends StatefulWidget {
  const PlanScreen({super.key, required this.db, required this.live, required this.day, this.scan});

  final AppDb db;
  final ValueListenable<Today?> live;
  final ScanKit? scan;
  final String day;

  @override
  State<PlanScreen> createState() => _PlanScreenState();
}

class _PlanScreenState extends State<PlanScreen> {
  final _own = TextEditingController();
  List<(PlanDay, Dish)>? _plan;
  List<Dish> _dishes = const [];
  Set<String> _withLines = const {};
  List<String> _names = const [];
  FoodIdeas? _ideas;
  bool _failed = false;
  int _loads = 0;
  // das nächste Gericht rückt unter den Finger
  final _taps = TapPause(across: const Duration(milliseconds: 400));
  late final StreamSubscription<void> _changes;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.foodChanges.listen((_) => _load());
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    _own.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final ideas = _ideas ?? await loadFoodIdeas();
      final (plan, dishes, meals, withLines, fits, starters) = await db.transaction(() async {
        final plan = await db.planBetween(widget.day, widget.day);
        return (
          plan,
          await db.liveDishes(),
          await db.liveMeals(),
          {
            for (final (_, d) in plan)
              if ((await db.dishLines(d.id)).isNotEmpty) d.id,
          },
          await db.dishesToSuggest(),
          (await db.ideasToSuggest(ideas)).starters(),
        );
      });
      if (!mounted || mine != _loads) return;
      final own = [for (final d in byUse(fits, meals, widget.day)) d.name];
      setState(() {
        _failed = false;
        _ideas = ideas;
        _plan = plan;
        _dishes = dishes;
        _withLines = withLines;
        // einmal festgelegt, sonst rücken die Chips nach jedem Tipp
        if (_names.isEmpty) {
          final more = starters.where((n) => !own.any((o) => sameFood(o, n)));
          _names = [...own, ...more.take(own.length < 8 ? 8 - own.length : 0)];
        }
      });
    } catch (e) {
      logCause('Plan nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  // gibt das Rückgängig zurück, null, wenn es schon im Plan steht
  Future<Future<void> Function()?> _add(String name) async {
    final known = _dishes.where((d) => sameFood(d.name, name)).firstOrNull;
    if (known != null && (_plan ?? const []).any((planned) => planned.$2.id == known.id)) return null;
    final idea = _ideas?.named(name);
    final id =
        known?.id ??
        await (idea != null
            ? addIdea(db, idea)
            // Aufwand unbekannt: als „Kochen“ kommt es an schweren Tagen nicht ungefragt
            : db.saveDish(DishesCompanion(name: Value(name.trim()), effort: const Value(Effort.cook)), ''));
    final row = await db.planDish(widget.day, id);
    return () async {
      await db.unplan(row.id);
      if (known == null) await db.deleteDish(id);
    };
  }

  Future<void> _take(String name) async {
    // angefangen zu tippen und dann den Vorschlag genommen, sonst käme „Mü“ bei „Fertig“ noch dazu
    if (nameKey(name: name).startsWith(nameKey(name: _own.text))) _own.clear();
    await _add(name);
  }

  Future<void> _takeOwn() async {
    final name = _own.text.trim();
    if (name.isEmpty) return;
    _own.clear();
    try {
      await _add(name);
    } catch (e) {
      logCause('Nicht geplant', e);
      if (!mounted) return;
      if (_own.text.isEmpty) _own.text = name;
      snack(context, notSaved);
    }
  }

  Future<void> _takeLeft() async {
    final name = _own.text.trim();
    if (name.isEmpty) return;
    // diese Seite ist schon zu, bis es gespeichert ist
    final below = Navigator.of(context).context;
    try {
      final undo = await _add(name);
      if (undo != null && below.mounted) snack(below, 'Geplant: $name', undo: undo);
    } catch (e) {
      logCause('Nicht geplant', e);
      if (below.mounted) snack(below, '„$name“ steht nicht im Plan. $notSaved');
    }
  }

  Future<void> _remove(PlanDay row, Dish dish) async {
    if (_taps.blocks(row.id)) return;
    await db.unplan(row.id);
    if (mounted) snack(context, 'Aus dem Plan: ${dish.name}', undo: () => db.unplan(row.id, deleted: false));
  }

  Future<void> _list(PlanDay row, Dish dish) async {
    if (row.listedAt != null) {
      final again = await showDialog<bool>(
        context: context,
        animationStyle: modalMotion(context),
        builder: (dialog) => AlertDialog(
          title: const Text('Noch mal dazu?'),
          content: Text('Die Zutaten für ${dish.name} hast du schon auf die Liste gesetzt.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Nein')),
            TextButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Noch mal dazu')),
          ],
        ),
      );
      if (again != true || !mounted) return;
    }
    final lines = await db.dishLines(dish.id);
    if (!mounted) return;
    final listed = await showModalBottomSheet<_Listed>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _ListSheet(db: db, row: row, dish: dish, lines: lines, kindOf: _ideas!.kindOf),
    );
    if (listed == null || !mounted) return;
    snack(
      context,
      listed.undo == null ? 'Steht alles schon auf der Liste.' : 'Auf der Liste: Zutaten für ${dish.name}',
      undo: listed.undo,
    );
  }

  @override
  Widget build(BuildContext context) {
    final sides = sideInset(context);
    final plan = _plan;
    return PopScope(
      // auch ohne „Fertig“ geht Getipptes nicht verloren
      onPopInvokedWithResult: (popped, _) {
        if (popped) _takeLeft();
      },
      child: Scaffold(
        appBar: AppBar(title: Text(dayName(widget.day, widget.live.value?.day ?? widget.day))),
        body: plan == null
            ? (_failed ? LoadFailed(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides, onRetry: _load) : null)
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 24) + sides,
                children: [
                  for (final (row, dish) in plan) _planned(row, dish),
                  SectionCard(
                    heading: 'Was soll es geben?',
                    children: [
                      AddChips(names: _names, have: [for (final (_, d) in plan) d.name], onAdd: _take),
                      Semantics(
                        label: 'Eigenes Gericht',
                        child: TextField(
                          controller: _own,
                          maxLength: 80,
                          textCapitalization: TextCapitalization.sentences,
                          textInputAction: TextInputAction.done,
                          decoration: const InputDecoration(hintText: 'Etwas anderes', counterText: ''),
                          onSubmitted: (_) => _takeOwn(),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
        bottomNavigationBar: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          child: SafeArea(
            left: false,
            right: false,
            minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: Padding(
              padding: sides,
              child: FilledButton.icon(
                onPressed: () => Navigator.pop(context),
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                icon: Icon(Icons.check_rounded, size: iconSize(context)),
                label: const Text('Fertig'),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _planned(PlanDay row, Dish dish) {
    final p = Palette.of(context);
    final size = iconSize(context);
    final listed = row.listedAt != null;
    return Panel(
      key: ValueKey(row.id),
      padding: const EdgeInsets.fromLTRB(16, 6, 6, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(dish.name, style: cardTitle(context))),
              IconButton(
                tooltip: '${dish.name} aus dem Plan nehmen',
                onPressed: () => _remove(row, dish),
                icon: Icon(Icons.close_rounded, color: p.inkSoft),
              ),
            ],
          ),
          // 12 Innenabstand des Textknopfs abgezogen, so fluchtet er mit dem Namen
          Transform.translate(
            offset: const Offset(-12, 0),
            child: Wrap(
              children: [
                if (_withLines.contains(dish.id))
                  TextButton.icon(
                    onPressed: () => _list(row, dish),
                    icon: listed ? Icon(Icons.check_rounded, size: size) : Icon(Icons.playlist_add_rounded, size: size),
                    label: Text(
                      listed ? 'Steht auf der Liste' : 'Zutaten auf die Liste',
                      semanticsLabel: listed
                          ? '${dish.name} steht auf der Liste, noch mal dazusetzen'
                          : 'Zutaten für ${dish.name} auf die Liste',
                    ),
                  ),
                TextButton.icon(
                  onPressed: () => openDish(context, db, widget.live, dish, scan: widget.scan),
                  icon: Icon(Icons.chevron_right_rounded, size: size),
                  label: Text('Ansehen', semanticsLabel: '${dish.name} ansehen'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ohne undo stand alles schon da
typedef _Listed = ({Future<void> Function()? undo});

class _ListSheet extends StatefulWidget {
  const _ListSheet({
    required this.db,
    required this.row,
    required this.dish,
    required this.lines,
    required this.kindOf,
  });

  final AppDb db;
  final PlanDay row;
  final Dish dish;
  final List<DishLine> lines;
  final GroceryKind Function(String name) kindOf;

  @override
  State<_ListSheet> createState() => _ListSheetState();
}

class _ListSheetState extends State<_ListSheet> {
  late final _on = {for (final i in widget.lines) i.id};
  late var _servings = widget.dish.servings;
  bool _busy = false;
  bool _failed = false;

  Future<void> _put() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final undo = await widget.db.putOnList(
        [
          for (final i in widget.lines.map(reread))
            if (_on.contains(i.id))
              (name: i.name, amount: i.amount, unit: i.unit, kind: widget.kindOf(i.name), line: i.id),
        ],
        dishServings: widget.dish.servings,
        servings: _servings.toDouble(),
        plan: widget.row,
      );
      if (mounted) closeRoute<_Listed>(context, (undo: undo));
    } catch (e) {
      logCause('Zutaten nicht auf der Liste', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    return FormSheet(
      busy: _busy,
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: _on.isEmpty || _busy ? null : _put,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.playlist_add_rounded, size: iconSize(context)),
        label: const Text('Auf die Liste'),
      ),
      children: [
        Semantics(header: true, child: Text('Was musst du kaufen?', style: type.headlineSmall)),
        const SizedBox(height: 4),
        Text(
          'Zutaten für ${widget.dish.name}. Was du noch hast, nimmst du heraus.',
          style: type.bodyLarge!.copyWith(color: p.inkSoft),
        ),
        const SizedBox(height: 12),
        CountStepper(
          label: 'Portionen',
          count: _servings,
          min: 1,
          max: maxServings,
          text: (n) => portions(n.toDouble()),
          lessTip: 'Eine Portion weniger',
          moreTip: 'Eine Portion mehr',
          onChanged: (n) => setState(() => _servings = n),
        ),
        const SizedBox(height: 8),
        for (final i in widget.lines)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: _on.contains(i.id),
            onChanged: (on) => setState(() => on! ? _on.add(i.id) : _on.remove(i.id)),
            title: Text(i.name, style: type.titleMedium),
            subtitle: i.amount == null
                ? null
                : Text(
                    amountText(scaledAmount(i.amount, i.unit, from: widget.dish.servings, to: _servings), i.unit),
                    style: type.bodySmall!.copyWith(color: p.inkSoft),
                  ),
          ),
      ],
    );
  }
}
