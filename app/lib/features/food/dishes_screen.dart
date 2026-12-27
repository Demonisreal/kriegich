import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/never.dart';
import '../../recipe/recipe_site.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../shell/section_card.dart';
import '../shell/suggestions.dart';
import '../today/today.dart';
import 'dish_editor.dart';
import 'dish_screen.dart';
import 'food.dart';
import 'scan_kit.dart';
import 'food_screen.dart' show DishRow;

class DishesScreen extends StatefulWidget {
  const DishesScreen({super.key, required this.db, required this.live, this.recipes = const WebRecipes(), this.scan});

  final AppDb db;
  final ValueListenable<Today?> live;
  final ScanKit? scan;
  final RecipeSite recipes;

  @override
  State<DishesScreen> createState() => _DishesScreenState();
}

class _DishesScreenState extends State<DishesScreen> {
  List<Dish>? _dishes;
  Map<String, String> _last = const {};
  String _day = '';
  FoodIdeas? _ideas;
  List<String> _toAdd = const [];
  bool _failed = false;
  int _loads = 0;
  late final StreamSubscription<void> _changes;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.foodChanges.listen((_) => _load());
    widget.live.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    widget.live.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final ideas = _ideas ?? await loadFoodIdeas();
      final (dishes, meals, day, fits) = await db.transaction(
        () async => (await db.liveDishes(), await db.liveMeals(), await db.today(), await db.ideasToSuggest(ideas)),
      );
      if (!mounted || mine != _loads) return;
      setState(() {
        _failed = false;
        _ideas = ideas;
        _toAdd = [for (final d in fits.dishes) d.name];
        _dishes = dishes;
        // nach Tagen sortiert geladen, der letzte bleibt stehen
        _last = {for (final m in meals) ?m.dishId: m.day};
        _day = day;
      });
    } catch (e) {
      logCause('Gerichte nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  Future<void> _new() => newDish(context, db, widget.recipes, account: widget.scan?.plates?.account);

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final sides = sideInset(context);
    final dishes = _dishes;
    return Scaffold(
      appBar: AppBar(title: const Text('Alle Gerichte')),
      body: dishes == null
          ? (_failed ? LoadFailed(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides, onRetry: _load) : null)
          : CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 8) + sides,
                  sliver: SliverList.list(
                    children: [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: FilledButton.icon(
                          onPressed: _new,
                          icon: Symbol(Sym.pot, size: iconSize(context), ink: p.ground, spark: p.ink),
                          label: const Text('Neues Gericht'),
                        ),
                      ),
                      if (dishes.isEmpty) ...[
                        const SizedBox(height: 16),
                        const SoftNote('Fang mit etwas an, das du oft isst.'),
                      ],
                    ],
                  ),
                ),
                SliverPadding(
                  padding: sides,
                  sliver: SliverList.builder(
                    itemCount: dishes.length,
                    itemBuilder: (context, i) {
                      final dish = dishes[i];
                      return DishRow(
                        key: ValueKey(dish.id),
                        dish: dish,
                        meta: [effortLabels[dish.effort]!, ?lastEaten(_last[dish.id], _day)].join(' · '),
                        onTap: () => openDish(context, db, widget.live, dish, scan: widget.scan),
                      );
                    },
                  ),
                ),
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(20, 0, 20, 24 + MediaQuery.paddingOf(context).bottom) + sides,
                  sliver: SliverToBoxAdapter(
                    child: AddChips(
                      heading: const Heading('Zum Dazunehmen'),
                      names: _toAdd,
                      have: [for (final d in dishes) d.name],
                      onAdd: (name) => addIdea(db, _ideas!.named(name)!),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
