import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/kcal_days.dart';
import '../../data/never.dart';
import '../../data/purchases.dart';
import '../../recipe/recipe_site.dart';
import '../../src/rust/api/food.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../fridge/fridge.dart' show fridgeHeading;
import '../fridge/fridge_screen.dart';
import '../history/history.dart' show HistoryRange;
import '../purchases/home_screen.dart';
import '../purchases/purchases.dart' show homeCount, homeHeading;
import '../settings/food_settings_screen.dart';
import '../settings/need_sheet.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import '../today/today.dart';
import '../today/track.dart';
import 'batch_card.dart';
import 'dish_editor.dart';
import 'dish_screen.dart';
import 'dishes_screen.dart';
import 'earlier_screen.dart';
import 'eat_sheet.dart';
import 'food.dart';
import 'kcal.dart';
import 'kcal_line.dart';
import 'kcal_screen.dart';
import 'meal_sheet.dart';
import 'often_screen.dart';
import 'plan_screen.dart';
import 'scan_kit.dart';
import 'shopping_screen.dart';

const _atOnce = 3;

String dishCount(int n) => switch (n) {
  0 => 'Noch keine Gerichte',
  1 => '1 Gericht',
  _ => '$n Gerichte',
};

class FoodScreen extends StatefulWidget {
  const FoodScreen({
    super.key,
    required this.db,
    required this.live,
    required this.selected,
    this.recipes = const WebRecipes(),
    this.scan,
  });

  final AppDb db;
  final ValueListenable<Today?> live;
  final bool selected;
  final RecipeSite recipes;
  final ScanKit? scan;

  @override
  State<FoodScreen> createState() => _FoodScreenState();
}

// status ist null, wenn es sich nicht lesen ließ
typedef HomeShelf = ({String? status, List<NamedFood> foods, List<DishPart> parts});

typedef _Stand = ({
  String day,
  List<Dish> dishes,
  // ohne die, die Mika nie isst
  List<Dish> fits,
  FoodIdeas starters,
  List<Meal> meals,
  List<(PlanDay, Dish)> plan,
  int toBuy,
  HomeShelf home,
  int? drive,
  List<DishCount> often,
  // ob Kalorien beim Laden an waren, sonst passte kcal nicht zur Karte
  bool counting,
  KcalDay? kcal,
  int? goal,
  // die Karte zum Einschalten ist noch nicht ausgeblendet
  bool offer,
});

class _FoodScreenState extends State<FoodScreen> {
  _Stand? _stand;
  FoodIdeas? _ideas;
  bool _failed = false;
  int _loads = 0;
  bool _covered = false;
  bool _stale = false;
  // null, bis man selbst wählt; dann gilt, was zum Tag passt
  Effort? _effort;
  int _page = 0;
  // Vorlagen bleiben nach dem ersten Tipp stehen, bis die Seite neu gewählt wird
  bool _starting = false;
  // eben hier eingeschaltet, dann stehen Ziel und Bedarf gleich dabei
  bool _justOn = false;
  late final StreamSubscription<void> _changes;
  late final StreamSubscription<void> _kcal;
  late final AppLifecycleListener _life;
  late (String?, bool, bool) _told;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.foodChanges.listen((_) => _refresh());
    _kcal = db.kcalChanges.listen((_) => _refresh());
    _told = _telling;
    widget.live.addListener(_newDay);
    _life = AppLifecycleListener(onResume: _refresh);
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _covered = !(ModalRoute.isCurrentOf(context) ?? true);
    if (_stale && !_covered) _load();
  }

  @override
  void didUpdateWidget(FoodScreen old) {
    super.didUpdateWidget(old);
    if (!widget.selected || old.selected) return;
    _starting = false;
    _justOn = false;
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    _kcal.cancel();
    widget.live.removeListener(_newDay);
    _life.dispose();
    super.dispose();
  }

  // was aus „Heute“ hier hineinspielt
  (String?, bool, bool) get _telling => (widget.live.value?.day, _quiet, _counting);

  void _newDay() {
    if (_telling == _told) return;
    setState(() => _told = _telling);
    _refresh();
  }

  // unter einer anderen Seite reicht es, bei der Rückkehr einmal zu laden
  void _refresh() {
    if (!widget.selected) return;
    if (_covered) {
      _stale = true;
    } else {
      _load();
    }
  }

  Future<HomeShelf> _home() async {
    try {
      final things = (await db.homePage()).things;
      return (
        status: homeCount(things.length),
        foods: [for (final t in things) NamedFood(groceryId: t.grocery.id, name: t.grocery.name)],
        parts: things.isEmpty ? const <DishPart>[] : await db.allParts(),
      );
    } catch (e) {
      logCause('Zuhause nicht geladen', e);
      return (status: null, foods: const <NamedFood>[], parts: const <DishPart>[]);
    }
  }

  Future<void> _load() async {
    final mine = ++_loads;
    _stale = false;
    try {
      final ideas = _ideas ?? await loadFoodIdeas();
      final stand = await db.transaction(() async {
        final day = await db.today();
        final moods = await db.moodsBetween(daysBefore(day, 1), day);
        final meals = await db.liveMeals();
        final often = countDishes(await db.allDishes(), meals, day, HistoryRange.quarter).often.take(_atOnce).toList();
        return (
          day: day,
          dishes: await db.liveDishes(),
          fits: await db.dishesToSuggest(),
          starters: await db.ideasToSuggest(ideas),
          meals: meals,
          plan: await db.planBetween(day, daysBefore(day, -7)),
          toBuy: (await db.shoppingList()).where((row) => row.$1.doneAt == null).length,
          home: await _home(),
          drive: moods.reversed.map((m) => m.drive).nonNulls.firstOrNull,
          // was es nur einmal gab, ist noch nicht „oft“
          often: often.length == _atOnce && often.last.times > 1 ? often : const <DishCount>[],
          counting: kcalShown(await db.prefs()),
          kcal: await db.kcalDay(day),
          goal: await db.kcalGoal(),
          offer: await db.kcalOfferOpen(),
        );
      });
      if (!mounted || mine != _loads) return;
      setState(() {
        _ideas = ideas;
        _stand = stand;
        _failed = false;
        _starting = _starting || stand.dishes.isEmpty;
      });
    } catch (e) {
      logCause('Essen nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  bool get _quiet => widget.live.value?.standing?.quietToday ?? false;

  bool get _counting => switch (widget.live.value) {
    null => false,
    final today => kcalShown(today.prefs),
  };

  Effort _fits(_Stand stand) {
    if (_quiet) return Effort.none;
    return switch (stand.drive) {
      1 || 2 => Effort.quick,
      _ => Effort.cook,
    };
  }

  Future<void> _newDish() => newDish(context, db, widget.recipes, account: widget.scan?.plates?.account);

  // null, wenn es nicht geklappt hat
  Future<T?> _write<T>(Future<T> Function() change) async {
    try {
      return await change();
    } catch (e) {
      logCause('Kalorien unter „Essen“ nicht umgestellt', e);
      if (mounted) snack(context, notSaved);
      return null;
    }
  }

  Future<void> _count(bool on) async {
    await db.savePrefs(SettingsCompanion(kcalOn: Value(on)));
    if (mounted) setState(() => _justOn = on);
  }

  Future<void> _countOn() async {
    final done = await _write(() => _count(true).then((_) => true));
    if (done != null && mounted) {
      snack(context, 'Kalorien sind eingeschaltet', undo: () => _write(() => _count(false)));
    }
  }

  Future<void> _hideOffer() async {
    final undo = await _write(db.closeKcalOffer);
    if (undo == null || !mounted) return;
    // hints_dismissed meldet sich in keinem der beiden Ströme
    _refresh();
    snack(
      context,
      'Ausgeblendet. Einschalten geht weiter unter „Mehr“, „Einstellungen“, „Essen“.',
      undo: () async {
        await _write(undo);
        if (mounted) _refresh();
      },
    );
  }

  Future<void> _estimate() async {
    final filled = await askNeed(context, db);
    if (filled != null && mounted) snack(context, filled.text, undo: filled.undo);
  }

  void _push(Widget page) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    final p = Palette.of(context);
    return SectionPage(
      title: foodHeading,
      photo: 'essen',
      line: stand == null ? null : dishCount(stand.dishes.length),
      children: [
        if (stand == null && _failed) LoadFailed(onRetry: _load),
        if (stand != null) ...[
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 16),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: () => showMealSheet(context, db, widget.live, scan: widget.scan),
                  icon: Icon(Icons.add_rounded, size: iconSize(context)),
                  label: const Text('Eintragen'),
                ),
                OutlinedButton.icon(
                  onPressed: _newDish,
                  icon: Symbol(Sym.pot, size: iconSize(context), ink: p.ink, spark: p.chip),
                  label: const Text('Gericht', semanticsLabel: 'Gericht anlegen'),
                ),
                if (widget.scan case final kit?)
                  OutlinedButton.icon(
                    onPressed: () => scanMeal(context, db, kit),
                    icon: Icon(Icons.qr_code_scanner_rounded, size: iconSize(context)),
                    label: const Text('Packung scannen'),
                  ),
              ],
            ),
          ),
          // der geladene Stand kann noch von gestern sein oder von vor dem Ausschalten
          if (!_quiet && _counting == stand.counting && stand.day == widget.live.value?.day)
            if (stand.counting) _kcalToday(stand) else if (stand.offer) _kcalOffer(),
          if (widget.live.value?.prefs.batchOn ?? false)
            BatchCard(
              key: const ValueKey('vorkochen'),
              db: db,
              live: widget.live,
              recipes: widget.recipes,
              scan: widget.scan,
            ),
          if (_starting) _starters(stand),
          if (stand.dishes.isNotEmpty) _suggestions(stand),
          _eaten(stand),
          _week(stand),
          _link(Sym.cart, 'Einkaufsliste', switch (stand.toBuy) {
            0 => 'Leer',
            1 => '1 Sache',
            final n => '$n Sachen',
          }, () => _push(ShoppingScreen(db: db, ai: widget.scan?.plates))),
          _link(Sym.fridge, homeHeading, stand.home.status, () => _push(HomeScreen(db: db))),
          _link(
            Sym.cutlery,
            'Alle Gerichte',
            stand.dishes.isEmpty ? 'Noch keine' : dishCount(stand.dishes.length),
            () => _push(DishesScreen(db: db, live: widget.live, recipes: widget.recipes, scan: widget.scan)),
          ),
          if (stand.often.isNotEmpty)
            _often(stand)
          else
            _link(
              Sym.history,
              oftenHeading,
              stand.meals.isEmpty ? 'Noch nichts eingetragen' : 'Wie oft und wie gern',
              () => _push(OftenScreen(db: db, live: widget.live, scan: widget.scan)),
            ),
        ],
      ],
    );
  }

  Widget _kcalOffer() => _RowCard(
    key: const ValueKey('kalorien-aus'),
    heading: 'Kalorien',
    rows: [
      const _Quiet('Eingeschaltet steht hier die Summe von heute, dazu eine Übersicht der letzten 7 oder 30 Tage.'),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 8, 8),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: _countOn,
              icon: Icon(Icons.check_rounded, size: iconSize(context)),
              label: const Text('Einschalten', semanticsLabel: 'Kalorien einschalten'),
            ),
            TextButton.icon(
              onPressed: _hideOffer,
              icon: Icon(Icons.visibility_off_rounded, size: iconSize(context)),
              label: const Text('Ausblenden', semanticsLabel: 'Kalorien ausblenden'),
            ),
          ],
        ),
      ),
    ],
  );

  Widget _kcalToday(_Stand stand) => _RowCard(
    key: const ValueKey('kalorien-heute'),
    heading: 'Kalorien heute',
    rows: [
      if (stand.kcal case final kcal?)
        KcalLine(kcal)
      else
        _Quiet(
          ['Noch nichts eingetragen', if (stand.goal case final goal?) 'Ziel\u00a0${thousands(goal)}'].join(' · '),
        ),
      if (_justOn && stand.goal == null) ...[
        Semantics(liveRegion: true, child: const _Quiet('$kcalCareful Ein Ziel ist freiwillig.')),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: () => _push(FoodSettingsScreen(db: db)),
                icon: Icon(Icons.flag_rounded, size: iconSize(context)),
                label: const Text('Ziel wählen'),
              ),
              OutlinedButton.icon(
                onPressed: _estimate,
                icon: Icon(Icons.calculate_rounded, size: iconSize(context)),
                label: const Text('Bedarf schätzen'),
              ),
            ],
          ),
        ),
      ],
    ],
    foot: Wrap(
      children: [
        TextButton.icon(
          onPressed: () => _push(KcalScreen(db: db, live: widget.live, recipes: widget.recipes, scan: widget.scan)),
          icon: Icon(Icons.bar_chart_rounded, size: iconSize(context)),
          label: const Text('Übersicht', semanticsLabel: 'Übersicht der Kalorien'),
        ),
        // gleich nach dem Einschalten steht darüber schon „Bedarf schätzen“
        if (!_justOn || stand.goal != null)
          TextButton.icon(
            onPressed: _estimate,
            icon: Icon(Icons.flag_rounded, size: iconSize(context)),
            label: const Text('Abnehmen, halten, zunehmen'),
          ),
      ],
    ),
  );

  Widget _starters(_Stand stand) => _RowCard(
    key: const ValueKey('anfang'),
    heading: 'Zum Anfangen',
    rows: [
      if (stand.dishes.isEmpty) const _Quiet('Fang mit etwas an, das du oft isst.'),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
        child: AddChips(
          names: stand.starters.starters(),
          have: [for (final d in stand.dishes) d.name],
          onAdd: (name) => addIdea(db, _ideas!.named(name)!),
        ),
      ),
    ],
  );

  Widget _suggestions(_Stand stand) {
    final p = Palette.of(context);
    final effort = _effort ?? _fits(stand);
    final byId = {for (final d in stand.dishes) d.id: d};
    final dishes = [for (final d in stand.fits) dishFact(d)];
    final meals = [for (final m in stand.meals) mealFact(m)];
    var ideas = suggestHome(
      dishes: dishes,
      meals: meals,
      plan: [for (final (row, _) in stand.plan) DishDay(day: row.day, dishId: row.dishId)],
      today: stand.day,
      maxEffort: effort,
      needs: stand.home.parts,
      home: stand.home.foods,
    );
    if (ideas.isEmpty && _quiet) {
      ideas = longestAgo(dishes: dishes, meals: meals, today: stand.day, maxEffort: effort);
    }
    final pages = (ideas.length / _atOnce).ceil();
    final shown = pages == 0 ? ideas : ideas.skip(_page % pages * _atOnce).take(_atOnce);
    return _RowCard(
      key: const ValueKey('ideen'),
      heading: 'Was geht heute?',
      under: EffortChips(
        at: effort,
        onPicked: (e) => setState(() {
          _effort = e;
          _page = 0;
        }),
      ),
      rows: [
        for (final idea in shown)
          if (byId[idea.dishId] case final dish?)
            DishRow(
              dish: dish,
              meta: [effortLabels[dish.effort]!, ?lastEaten(idea.lastDay, stand.day)].join(' · '),
              home: homeText(idea),
              onTap: () => openDish(context, db, widget.live, dish, scan: widget.scan),
            ),
        if (ideas.isEmpty) const _Quiet('Gerade nichts Neues. Unter „Alle Gerichte“ steht alles.'),
      ],
      foot: Wrap(
        children: [
          if (pages > 1)
            TextButton.icon(
              onPressed: () => setState(() => _page++),
              icon: Icon(Icons.refresh_rounded, size: iconSize(context)),
              label: const Text('Andere', semanticsLabel: 'Andere Vorschläge'),
            ),
          if (widget.live.value?.prefs.fridgeOn ?? false)
            TextButton.icon(
              onPressed: () =>
                  _push(FridgeScreen(db: db, live: widget.live, ai: widget.scan?.plates, scan: widget.scan)),
              icon: Symbol(Sym.fridgeOpen, size: iconSize(context), ink: p.ink, spark: p.chip),
              label: const Text(fridgeHeading),
            ),
        ],
      ),
    );
  }

  Widget _eaten(_Stand stand) {
    final today = [
      for (final m in stand.meals)
        if (m.day == stand.day) m,
    ];
    return _RowCard(
      key: const ValueKey('gegessen'),
      heading: 'Heute gegessen',
      rows: [
        for (final m in today)
          MealRow(
            meal: m,
            onTap: () => showMealSheet(context, db, widget.live, meal: m, scan: widget.scan),
          ),
        if (today.isEmpty) const _Quiet('Heute noch nichts eingetragen.'),
      ],
      foot: TextButton.icon(
        onPressed: () => _push(EarlierScreen(db: db, live: widget.live, scan: widget.scan)),
        icon: Symbol(
          Sym.history,
          size: iconSize(context),
          ink: Palette.of(context).ink,
          spark: Palette.of(context).chip,
        ),
        label: const Text('Früher', semanticsLabel: 'Früher gegessen'),
      ),
    );
  }

  Widget _week(_Stand stand) => _RowCard(
    key: const ValueKey('woche'),
    heading: 'Diese Woche',
    rows: [
      for (var i = 0; i < 7; i++)
        if (daysBefore(stand.day, -i) case final day)
          _DayRow(
            key: ValueKey('plan-$i'),
            day: dayName(day, stand.day),
            dishes: [
              for (final (row, dish) in stand.plan)
                if (row.day == day) (name: dish.name, listed: row.listedAt != null),
            ],
            onTap: () => openPlan(context, db, widget.live, day, scan: widget.scan),
          ),
    ],
  );

  Widget _often(_Stand stand) {
    final p = Palette.of(context);
    final byId = {for (final d in stand.dishes) d.id: d};
    return _RowCard(
      key: const ValueKey('oft'),
      heading: oftenHeading,
      under: Text('In den letzten 90 Tagen', style: Theme.of(context).textTheme.bodySmall!.copyWith(color: p.inkSoft)),
      rows: [
        for (final c in stand.often)
          MergeSemantics(
            child: Semantics(
              button: byId[c.dishId] != null,
              child: TrackRow(
                area: Area.essen,
                cover: false,
                title: c.name,
                meta: [timesText(c.times), ?likedLabels[c.liked]?.toLowerCase()].join(' · '),
                onTap: switch (byId[c.dishId]) {
                  null => null,
                  final dish => () => openDish(context, db, widget.live, dish, scan: widget.scan),
                },
              ),
            ),
          ),
      ],
      foot: TextButton.icon(
        onPressed: () => _push(OftenScreen(db: db, live: widget.live, scan: widget.scan)),
        icon: Icon(Icons.format_list_numbered_rounded, size: iconSize(context)),
        label: const Text('Alle ansehen', semanticsLabel: 'Alle ansehen, was du oft isst'),
      ),
    );
  }

  Widget _link(Sym sym, String name, String? status, VoidCallback onTap) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    return MergeSemantics(
      child: Semantics(
        button: true,
        child: Panel(
          onTap: onTap,
          child: Row(
            children: [
              if (roomForSymbol(context)) ...[
                Symbol(sym, size: 32, ink: p.ink, spark: apricot),
                const SizedBox(width: 14),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name, style: cardTitle(context)),
                    if (status != null) Text(status, style: type.bodySmall!.copyWith(color: p.inkSoft)),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: p.inkSoft),
            ],
          ),
        ),
      ),
    );
  }
}

class DishRow extends StatelessWidget {
  const DishRow({super.key, required this.dish, required this.meta, this.home, required this.onTap});

  final Dish dish;
  final String meta;
  // was davon zuhause ist
  final String? home;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => TrackRow(
    area: Area.essen,
    sym: dish.effort == Effort.none ? Sym.cutlery : Sym.pot,
    cover: roomForSymbol(context),
    title: dish.name,
    meta: [meta, ?home].join('\n'),
    metaLines: 8,
    onTap: onTap,
  );
}

class MealRow extends StatelessWidget {
  const MealRow({super.key, required this.meal, required this.onTap});

  final Meal meal;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => TrackRow(
    area: Area.essen,
    sym: Sym.cutlery,
    cover: false,
    title: meal.name,
    meta: [
      if (meal.share case final share?) shareText(share, meal.shareKind, pot: meal.potId != null),
      if (meal.liked case final liked?) likedLabels[liked]!.toLowerCase(),
    ].join(' · '),
    onTap: onTap,
  );
}

// Karte, deren Zeilen bis an den Rand tippbar sind
class _RowCard extends StatelessWidget {
  const _RowCard({super.key, required this.heading, this.under, required this.rows, this.foot});

  final String heading;
  final Widget? under;
  final List<Widget> rows;
  final Widget? foot;

  @override
  Widget build(BuildContext context) => Panel(
    padding: const EdgeInsets.only(top: 14, bottom: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Semantics(container: true, header: true, child: Text(heading, style: cardTitle(context))),
        ),
        if (under case final under?) Padding(padding: const EdgeInsets.fromLTRB(20, 10, 20, 4), child: under),
        ...rows,
        if (foot case final foot?)
          // 12 Innenabstand des Textknopfs abgezogen, so fluchtet er mit den Zeilen
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20 - 12),
            child: Align(alignment: Alignment.centerLeft, child: foot),
          ),
      ],
    ),
  );
}

class _Quiet extends StatelessWidget {
  const _Quiet(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
    child: Text(text, style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft)),
  );
}

class _DayRow extends StatelessWidget {
  const _DayRow({super.key, required this.day, required this.dishes, required this.onTap});

  final String day;
  final List<({String name, bool listed})> dishes;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final label = Text(
      day,
      style: type.bodyMedium!.copyWith(color: dishes.isEmpty ? p.inkSoft : p.ink, fontWeight: FontWeight.w600),
    );
    final names = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final d in dishes) ...[
          Text(d.name, maxLines: 3, overflow: TextOverflow.ellipsis, style: type.titleMedium),
          if (d.listed) Text('Steht auf der Liste', style: type.bodySmall!.copyWith(color: p.inkSoft)),
        ],
      ],
    );
    return MergeSemantics(
      child: Semantics(
        button: true,
        hint: dishes.isEmpty ? 'Gericht planen' : null,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 16, 8),
              child: Row(
                children: [
                  // bei großer Schrift passt „Donnerstag“ nicht neben ein Gericht
                  if (roomForSymbol(context)) ...[
                    SizedBox(width: withText(context, 92), child: label),
                    Expanded(child: names),
                  ] else
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [label, names]),
                    ),
                  if (dishes.isEmpty) Icon(Icons.add_rounded, size: iconSize(context), color: p.inkSoft),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
