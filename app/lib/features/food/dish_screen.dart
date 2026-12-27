import 'dart:async';
import 'dart:math' show max;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/old_names.dart';
import '../../data/prices.dart';
import '../../data/stash.dart';
import '../../recipe/recipe_site.dart';
import '../../data/week_plan.dart' show reread;
import '../../src/rust/api/food.dart';
import '../../src/rust/api/shop.dart' show DishCost;
import '../../symbols.dart';
import '../../theme.dart';
import '../purchases/purchases.dart' show showUndo;
import '../shell/section_card.dart';
import '../stash/stash.dart' show eatReady, stashWhere;
import '../tasks/count_stepper.dart';
import '../tasks/editor_screen.dart' show Edited;
import '../today/today.dart';
import '../today/track.dart' show TapPause;
import 'batch.dart';
import 'batch_screen.dart';
import 'dish_editor.dart';
import 'food.dart';
import 'kcal.dart';
import 'macros.dart';
import 'meal_sheet.dart';
import 'pot_screen.dart';
import 'scan_kit.dart';
import 'worth_sheet.dart';

Future<void> openDish(BuildContext context, AppDb db, ValueListenable<Today?> live, Dish dish, {ScanKit? scan}) =>
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => DishScreen(db: db, live: live, dish: dish, scan: scan),
      ),
    );

class DishScreen extends StatefulWidget {
  const DishScreen({super.key, required this.db, required this.live, required this.dish, this.scan});

  final AppDb db;
  final ValueListenable<Today?> live;
  final Dish dish;
  final ScanKit? scan;

  @override
  State<DishScreen> createState() => _DishScreenState();
}

typedef _Stand = ({
  Dish dish,
  List<DishLine> lines,
  // nur mit Kalorien an, je Zeile aus lines eins
  List<PotItem>? parts,
  DishCost? cost,
  List<Pot> pots,
  // ganze Portionen je Topf
  Map<String, int> freezable,
  // aus dem Vorrat, nur Gezähltes
  List<Stashed> stored,
  bool listed,
  // ein Teil davon, und noch einmal dazu verdoppelte ihn
  bool partly,
  String? last,
  String day,
  // zum Vorkochen geeignet und der Bereich ist an
  bool batch,
});

class _DishScreenState extends State<DishScreen> {
  _Stand? _stand;
  FoodIdeas? _ideas;
  List<TimedDish>? _timed;
  bool _failed = false;
  int _loads = 0;
  bool _busy = false;
  // nur für diese Ansicht, null heißt wie im Rezept
  int? _servings;
  final _taps = TapPause();
  late final StreamSubscription<void> _changes;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.foodChanges.listen((_) => _load());
    widget.live.addListener(_load);
    _load();
    _loadIdeas();
  }

  @override
  void dispose() {
    _changes.cancel();
    widget.live.removeListener(_load);
    super.dispose();
  }

  Future<void> _loadIdeas() async {
    final ideas = await loadFoodIdeas();
    if (mounted) setState(() => _ideas = ideas);
  }

  Future<void> _load() async {
    final mine = ++_loads;
    final id = widget.dish.id;
    try {
      final timed = _timed ??= await loadCookTimes();
      final stand = await db.transaction(() async {
        final prefs = await db.prefs();
        final day = await db.today();
        final pots = [
          for (final p in await db.potsLeft(daysBefore(day, potDays), day))
            if (p.dishId == id) p,
        ];
        final eaten = (await db.liveMeals()).where((m) => m.dishId == id);
        final dish = await db.dish(id);
        final lines = await db.dishLines(id);
        final list = await db.shoppingList();
        return (
          dish: dish,
          lines: lines,
          parts: kcalShown(prefs) ? await db.dishParts(id) : null,
          cost: await _cost(dish),
          pots: pots,
          freezable: await db.freezable(pots),
          stored: [
            for (final s in await db.stashedFood())
              if (s.item.dishId == id || sameFood(s.item.name, dish.name)) s,
          ],
          listed: lines.isNotEmpty && lines.map(reread).every((i) => _onList(i, list)),
          partly: lines.map(reread).any((i) => i.amount != null && _onList(i, list)),
          last: eaten.lastOrNull?.day,
          day: day,
          batch: prefs.batchOn && dish.effort != Effort.none && (cookDish(dish, lines, timed)?.ahead ?? false),
        );
      });
      if (!mounted || mine != _loads) return;
      setState(() {
        _failed = false;
        if (_stand != null && _stand!.dish.servings != stand.dish.servings) _servings = null;
        _stand = stand;
      });
    } catch (e) {
      logCause('Gericht nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  // ohne lesbare Preise soll das Rezept trotzdem dastehen
  Future<DishCost?> _cost(Dish dish) async {
    try {
      return await db.costOf(dish);
    } catch (e) {
      logCause('Kosten nicht gerechnet', e);
      return null;
    }
  }

  // die Menge zählt nicht, es geht nur darum, ob ein zweiter Tipp verdoppeln würde
  static bool _onList(DishLine i, List<(ShopItem, Grocery)> list) => list.any((row) {
    final (item, g) = row;
    bool fits(double? amount, FoodUnit? unit) => unit == i.unit && (amount == null) == (i.amount == null);
    final ShopRow(:amount, :unit) = asPacks(item, g.name);
    return item.doneAt == null &&
        item.origin != ShopOrigin.low &&
        (fits(item.amount, item.unit) || fits(amount, unit)) &&
        (g.id == i.groceryId || foodNamed([g], i.name, i.unit, open: const {}) != null);
  });

  Future<void> _list(int servings) async {
    if (_busy || _taps.blocks('liste')) return;
    final _Stand(:dish, :lines, :listed, :partly) = _stand!;
    if (partly) {
      final amount = portions(servings.toDouble());
      final again = await showDialog<bool>(
        context: context,
        animationStyle: modalMotion(context),
        builder: (dialog) => AlertDialog(
          title: Text(listed ? 'Noch mal dazu?' : 'Alles dazu?'),
          content: Text(
            listed
                ? 'Die Zutaten für ${dish.name} stehen schon auf der Liste. '
                      'Dazu kämen noch einmal die Mengen für $amount.'
                : 'Ein Teil steht schon auf der Liste. Dazu kämen alle Mengen für $amount.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Nein')),
            TextButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(listed ? 'Noch mal dazu' : 'Alles dazu'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (again != true) return _taps.free('liste');
    }
    setState(() => _busy = true);
    try {
      final day = await db.today();
      // sonst fragte der Essensplan für denselben Einkauf noch einmal
      final planned = [
        for (final (row, d) in await db.planBetween(day, '9999-12-31'))
          if (d.id == dish.id && row.listedAt == null) row,
      ];
      final undo = await db.putOnList(
        [
          for (final i in lines.map(reread))
            (name: i.name, amount: i.amount, unit: i.unit, kind: _ideas!.kindOf(i.name), line: i.id),
        ],
        dishServings: dish.servings,
        servings: servings.toDouble(),
        plan: planned.firstOrNull,
      );
      if (!mounted) return;
      if (undo == null) {
        snack(context, 'Steht alles schon auf der Liste.');
      } else {
        showUndo(context, (text: 'Auf der Liste: Zutaten für ${dish.name}', undo: undo));
      }
      await _load();
    } catch (e) {
      logCause('Zutaten nicht auf der Liste', e);
      _taps.free('liste');
      if (mounted) snack(context, notSaved);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _eatStored(StashItem item) async {
    if (_busy || _taps.blocks(item.id)) return;
    setState(() => _busy = true);
    await eatReady(context, db, item, dishId: widget.dish.id);
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _edit() async {
    // sonst nähme ein stehen gebliebenes „Rückgängig“ auch die neuen Änderungen mit
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    final edited = await Navigator.push<Edited>(
      context,
      MaterialPageRoute(
        builder: (_) => DishEditor(db: db, dish: _stand!.dish, lines: _stand!.lines),
      ),
    );
    if (edited == null || !edited.deleted || !mounted) return;
    snack(context, 'Gelöscht: ${widget.dish.name}', undo: () => db.deleteDish(edited.id, deleted: false));
    Navigator.pop(context);
  }

  Future<void> _cooked() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final pot = await db.cook(_stand!.dish, await db.today(), servings: _servings);
      if (mounted) await showMealSheet(context, db, widget.live, pot: pot, scan: widget.scan);
    } catch (e) {
      logCause('Topf nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _takeSteps(DishIdeaEntry idea) async {
    if (_busy) return;
    setState(() => _busy = true);
    final _Stand(:dish, :lines) = _stand!;
    try {
      final more = await takeSteps(db, dish, lines, idea);
      if (!mounted) return;
      snack(
        context,
        switch (more) {
          0 => 'Rezept übernommen.',
          1 => 'Rezept übernommen, 1 Zutat dazu.',
          _ => 'Rezept übernommen, $more Zutaten dazu.',
        },
        undo: () => db.saveDish(
          DishesCompanion(id: Value(dish.id), steps: Value(dish.steps), servings: Value(dish.servings)),
          [for (final i in lines) i.raw].join('\n'),
        ),
      );
    } catch (e) {
      logCause('Rezept nicht übernommen', e);
      if (mounted) snack(context, notSaved);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _eat() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await showMealSheet(context, db, widget.live, dish: _stand!.dish, scan: widget.scan);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openPage(Uri page) async {
    var opened = false;
    try {
      opened = await launchUrl(page, mode: LaunchMode.externalApplication);
    } on PlatformException {
      // ohne Browser, gleich gesagt
    }
    if (!opened && mounted) snack(context, 'Die Seite ließ sich nicht öffnen.');
  }

  Future<void> _empty(Pot pot, String name) async {
    try {
      await db.deletePot(pot.id);
      if (mounted) snack(context, 'Topf ist leer: $name', undo: () => db.deletePot(pot.id, deleted: false));
    } catch (e) {
      logCause('Topf nicht geleert', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _freeze(Pot pot, int n) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final undo = await db.freezePot(pot, portions: n);
      if (mounted) showUndo(context, (text: 'Im Gefrierfach: ${pot.name}, ${portions(n.toDouble())}', undo: undo));
    } catch (e) {
      logCause('Nicht eingefroren', e);
      if (mounted) snack(context, notSaved);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sides = sideInset(context);
    final stand = _stand;
    return Scaffold(
      appBar: AppBar(
        actions: [
          MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.34,
            child: Builder(
              builder: (context) => TextButton.icon(
                onPressed: stand == null ? null : _edit,
                icon: Icon(Icons.edit_rounded, size: iconSize(context)),
                label: const Text('Bearbeiten', semanticsLabel: 'Gericht bearbeiten'),
              ),
            ),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: stand == null
          ? (_failed ? LoadFailed(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides, onRetry: _load) : null)
          : ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 24) + sides, children: _parts(stand)),
      bottomNavigationBar: stand == null
          ? null
          : SafeArea(
              left: false,
              right: false,
              minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: Padding(
                padding: sides,
                child: stand.dish.effort == Effort.none
                    ? FilledButton.icon(
                        onPressed: _eat,
                        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                        icon: Icon(Icons.add_rounded, size: iconSize(context)),
                        label: const Text('Eintragen'),
                      )
                    : FilledButton.icon(
                        onPressed: _cooked,
                        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                        icon: Icon(Icons.check_rounded, size: iconSize(context)),
                        label: const Text('Gekocht'),
                      ),
              ),
            ),
    );
  }

  List<Widget> _parts(_Stand stand) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final (:dish, :lines, :parts, :cost, :pots, :freezable, :stored, :listed, partly: _, :last, :day, :batch) = stand;
    final servings = _servings ?? dish.servings;
    final scaled = servings != dish.servings;
    final steps = cookSteps(steps: dish.steps);
    final idea = steps.isEmpty ? _ideas?.named(dish.name) : null;
    final hint = cookSteps(steps: idea?.steps ?? '');
    final page = Uri.tryParse(dish.sourceUrl ?? '');
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(header: true, child: Text(dish.name, style: type.headlineSmall)),
            const SizedBox(height: 4),
            Text(
              [effortLabels[dish.effort]!, ?lastEaten(last, day)].join(' · '),
              style: type.bodyMedium!.copyWith(color: p.inkSoft),
            ),
          ],
        ),
      ),
      if (pots.isNotEmpty)
        SectionCard(
          heading: 'Noch da',
          children: [
            for (final pot in pots)
              if (potName(pot, day) case final name)
                Column(
                  key: ValueKey(pot.id),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name, style: type.bodyLarge),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        // sonst legte „Gekocht“ für den Rest einen zweiten Topf an
                        OutlinedButton.icon(
                          onPressed: () => showMealSheet(context, db, widget.live, rest: pot, scan: widget.scan),
                          icon: Icon(Icons.add_rounded, size: iconSize(context)),
                          label: Text('Davon gegessen', semanticsLabel: 'Davon gegessen, $name'),
                        ),
                        if (freezable[pot.id] case final n?)
                          if (portions(n.toDouble()) case final portion)
                            OutlinedButton.icon(
                              onPressed: _busy ? null : () => _freeze(pot, n),
                              icon: Icon(Icons.ac_unit_rounded, size: iconSize(context)),
                              label: Text('$portion einfrieren', semanticsLabel: '$portion einfrieren, $name'),
                            ),
                        TextButton.icon(
                          onPressed: () => _empty(pot, name),
                          style: TextButton.styleFrom(foregroundColor: p.inkSoft),
                          icon: Icon(Icons.close_rounded, size: iconSize(context)),
                          label: Text('Topf ist leer', semanticsLabel: 'Topf ist leer, $name'),
                        ),
                        if (parts != null)
                          TextButton.icon(
                            onPressed: () => Navigator.push(
                              context,
                              MaterialPageRoute<void>(
                                builder: (_) => PotScreen(db: db, live: widget.live, pot: pot, scan: widget.scan),
                              ),
                            ),
                            icon: Icon(Icons.scale_rounded, size: iconSize(context)),
                            label: Text('Kalorien im Topf', semanticsLabel: 'Kalorien im Topf, $name'),
                          ),
                      ],
                    ),
                  ],
                ),
          ],
        ),
      if (stored.isNotEmpty)
        SectionCard(
          heading: 'Im Vorrat',
          children: [
            for (final s in stored)
              if (stashWhere(s) case final where)
                Column(
                  key: ValueKey(s.item.id),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${where[0].toUpperCase()}${where.substring(1)}', style: type.bodyLarge),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : () => _eatStored(s.item),
                      icon: Icon(Icons.add_rounded, size: iconSize(context)),
                      label: Text('Davon gegessen', semanticsLabel: 'Eine Portion davon gegessen, $where'),
                    ),
                  ],
                ),
          ],
        ),
      if (lines.isEmpty && steps.isEmpty && hint.isEmpty)
        const SoftNote('Hier steht noch kein Rezept. Über „Bearbeiten“ kannst du Zutaten und Schritte dazuschreiben.'),
      if (lines.isNotEmpty)
        SectionCard(
          heading: 'Zutaten',
          children: [
            CountStepper(
              label: 'Portionen',
              count: servings,
              min: 1,
              max: max(maxServings, dish.servings),
              text: (n) => 'für ${portions(n.toDouble())}',
              lessTip: 'Eine Portion weniger',
              moreTip: 'Eine Portion mehr',
              onChanged: (n) => setState(() => _servings = n),
            ),
            if (scaled)
              Text(
                'Umgerechnet. Im Rezept bleibt es bei ${portions(dish.servings.toDouble())}.',
                style: type.bodySmall!.copyWith(color: p.inkSoft),
              ),
            for (final (at, i) in lines.indexed)
              if (parts == null)
                Text(
                  lineText(i, from: dish.servings, to: servings),
                  style: type.bodyLarge,
                )
              else
                PartRow(
                  label: lineText(i, from: dish.servings, to: servings),
                  part: scaledPart(parts[at], from: dish.servings, to: servings),
                  onTap: () =>
                      fillWorth(context, db, spot: LineSpot(i.id), part: parts[at], label: i.raw, scan: widget.scan),
                ),
            if (scaled && lines.any(unreadAmount))
              Text(
                'Nicht umgerechnet: ${[for (final i in lines.where(unreadAmount)) i.raw].join(', ')}.',
                style: type.bodySmall!.copyWith(color: p.inkSoft),
              ),
            if (parts != null)
              if (potFactOf([
                    for (final part in parts) scaledPart(part, from: dish.servings, to: servings),
                  ], servings.toDouble())
                  case final pot) ...[
                if (totalText(pot) case final total?) Text(total, style: type.bodyLarge),
                if (portionLine(pot) case final line?) Text(line, style: type.bodySmall!.copyWith(color: p.inkSoft)),
              ],
            if (parts != null)
              if (gapText(parts) case final gap?) Text(gap, style: type.bodySmall!.copyWith(color: p.inkSoft)),
            if (cost != null)
              Text(
                costText(cost),
                semanticsLabel: costText(cost, spoken: true),
                style: type.bodySmall!.copyWith(color: p.inkSoft),
              ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                onPressed: _busy || _ideas == null ? null : () => _list(servings),
                icon: Icon(listed ? Icons.check_rounded : Icons.playlist_add_rounded, size: iconSize(context)),
                label: Text(
                  listed ? 'Steht auf der Liste' : 'Zutaten auf die Liste',
                  semanticsLabel: listed ? 'Steht auf der Liste, noch mal dazusetzen' : null,
                ),
              ),
            ),
          ],
        ),
      if (steps.isNotEmpty)
        SectionCard(
          heading: 'So geht es',
          children: [
            ..._numbered(steps),
            if (batch)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  onPressed: () => openBatch(context, db, dish: dish, scan: widget.scan),
                  icon: Symbol(Sym.pot, size: iconSize(context), ink: p.ink, spark: p.chip),
                  label: const Text(batchHeading, semanticsLabel: 'Für mehrere Tage vorkochen'),
                ),
              ),
          ],
        ),
      if (hint.isNotEmpty)
        SectionCard(
          heading: 'So könnte es gehen',
          children: [
            ..._numbered(hint),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                onPressed: _busy ? null : () => _takeSteps(idea!),
                icon: Icon(Icons.playlist_add_rounded, size: iconSize(context)),
                label: const Text('Rezept übernehmen'),
              ),
            ),
          ],
        ),
      if (page != null && page.isScheme('https') && page.host.isNotEmpty)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => _openPage(page),
            icon: Icon(Icons.open_in_new_rounded, size: iconSize(context)),
            label: Text('Rezept auf ${siteName(page)}'),
          ),
        ),
    ];
  }

  List<Widget> _numbered(List<CookStep> steps) {
    final type = Theme.of(context).textTheme.bodyLarge!;
    return [
      for (final CookStep(:number, :text) in steps)
        if (number == null)
          Semantics(
            header: true,
            child: Text(text, style: type.copyWith(fontWeight: FontWeight.w700)),
          )
        else
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(minWidth: iconSize(context, 28)),
                child: Text('$number.', style: type.copyWith(color: Palette.of(context).inkSoft)),
              ),
              Expanded(child: Text(text, style: type)),
            ],
          ),
    ];
  }
}
