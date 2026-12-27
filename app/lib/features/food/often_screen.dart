import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/food.dart';
import '../../theme.dart';
import '../history/history.dart' show HistoryRange;
import '../history/labels.dart' show rangeNames;
import '../shell/section_card.dart';
import '../today/today.dart';
import 'dish_screen.dart';
import 'food.dart';
import 'scan_kit.dart';

const oftenEmpty = 'Hier ist noch nichts eingetragen. Tipp unter „Essen“ auf „Eintragen“, wenn du etwas gegessen hast.';
const oftenNotThen = 'In dieser Zeit ist nichts eingetragen. Wähl oben eine längere.';
const oftenUnrated =
    'Hier steht ein Gericht, sobald es in dieser Zeit zwei Bewertungen hat. '
    'Tipp dafür beim Eintragen unter „Wie war es?“ zum Beispiel auf „Gern“.';

class OftenScreen extends StatefulWidget {
  const OftenScreen({super.key, required this.db, required this.live, this.scan});

  final AppDb db;
  final ValueListenable<Today?> live;
  final ScanKit? scan;

  @override
  State<OftenScreen> createState() => _OftenScreenState();
}

typedef _Stand = ({String day, List<Dish> dishes, List<Meal> meals});

class _OftenScreenState extends State<OftenScreen> {
  _Stand? _stand;
  late DishStats _stats;
  // wie auf der Karte unter „Essen“, sonst stünden dort andere Zahlen
  var _range = HistoryRange.quarter;
  bool _byTaste = false;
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
      final stand = await db.transaction(
        () async => (day: await db.today(), dishes: await db.allDishes(), meals: await db.liveMeals()),
      );
      if (!mounted || mine != _loads) return;
      setState(() {
        _failed = false;
        _stand = stand;
        _count();
      });
    } catch (e) {
      logCause('Häufige Gerichte nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  void _count() => _stats = countDishes(_stand!.dishes, _stand!.meals, _stand!.day, _range);

  @override
  Widget build(BuildContext context) {
    final sides = sideInset(context);
    final stand = _stand;
    return Scaffold(
      appBar: AppBar(title: const Text(oftenHeading)),
      body: switch (stand) {
        null when _failed => LoadFailed(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides, onRetry: _load),
        null => null,
        _ when stand.meals.isEmpty => Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides,
          child: const SoftNote(oftenEmpty),
        ),
        _ => _list(stand, sides),
      },
    );
  }

  Widget _list(_Stand stand, EdgeInsets sides) {
    final rows = _byTaste ? _stats.favorites : _stats.often;
    final byId = {for (final d in stand.dishes) d.id: d};
    // nebeneinander passen die Wörter ab 360 dp und nur bei normaler Schrift
    final beside = MediaQuery.sizeOf(context).width >= withText(context, 360);
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 12) + sides,
          sliver: SliverList.list(
            children: [
              SegmentedButton<bool>(
                showSelectedIcon: false,
                direction: beside ? Axis.horizontal : Axis.vertical,
                style: beside
                    ? null
                    : SegmentedButton.styleFrom(shape: const RoundedRectangleBorder(borderRadius: cardRadius)),
                segments: [
                  _segment(false, Icons.repeat_rounded, 'Am häufigsten', beside),
                  _segment(true, Icons.favorite_rounded, 'Am liebsten', beside),
                ],
                selected: {_byTaste},
                onSelectionChanged: (now) => setState(() => _byTaste = now.single),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final r in HistoryRange.values)
                    ChoiceChip(
                      label: Text(rangeNames[r]!),
                      selected: r == _range,
                      onSelected: (_) => setState(() {
                        _range = r;
                        _count();
                      }),
                    ),
                ],
              ),
            ],
          ),
        ),
        if (rows.isEmpty)
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16) + sides,
            sliver: SliverToBoxAdapter(child: SoftNote(_stats.often.isEmpty ? oftenNotThen : oftenUnrated)),
          ),
        SliverPadding(
          padding: EdgeInsets.only(bottom: 24 + MediaQuery.paddingOf(context).bottom) + sides,
          sliver: SliverList.builder(
            itemCount: rows.length,
            itemBuilder: (context, i) => CountRow(
              count: rows[i],
              day: stand.day,
              // ein Balken allein vergleicht nichts
              bar: _stats.often.length > 1,
              onTap: switch (byId[rows[i].dishId]) {
                null => null,
                final dish => () => openDish(context, db, widget.live, dish, scan: widget.scan),
              },
            ),
          ),
        ),
      ],
    );
  }

  ButtonSegment<bool> _segment(bool byTaste, IconData icon, String name, bool beside) => ButtonSegment(
    value: byTaste,
    icon: Icon(icon, size: iconSize(context, 16)),
    // mit Symbol gilt der Innenabstand aus dem Stil nicht
    label: Padding(
      padding: EdgeInsets.symmetric(vertical: beside ? 0 : 8),
      child: Text(name),
    ),
  );
}

class CountRow extends StatelessWidget {
  const CountRow({super.key, required this.count, required this.day, required this.bar, required this.onTap});

  final DishCount count;
  final String day;
  final bool bar;
  // null, wenn es das Gericht nicht mehr gibt
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final name = Text(count.name, style: type.titleMedium);
    final times = Text(
      timesText(count.times),
      style: type.titleMedium!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
    );
    return MergeSemantics(
      child: Semantics(
        button: onTap != null,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 12, 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (roomForSymbol(context))
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: name),
                            const SizedBox(width: 12),
                            times,
                          ],
                        )
                      else ...[
                        name,
                        times,
                      ],
                      if (bar)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            // neben sehr vielen soll einmal noch zu sehen sein
                            widthFactor: max(count.share, 0.02),
                            child: SizedBox(
                              height: 8,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: p.ink,
                                  borderRadius: const BorderRadius.all(Radius.circular(3)),
                                ),
                              ),
                            ),
                          ),
                        ),
                      Text(
                        [?likedLabels[count.liked]?.toLowerCase(), lastTime(count.lastDay, day)].join(' · '),
                        style: type.bodySmall!.copyWith(color: p.inkSoft),
                      ),
                    ],
                  ),
                ),
                // der Platz bleibt auch ohne Pfeil frei, sonst wären die Balken nicht vergleichbar
                SizedBox(
                  width: 32,
                  child: onTap == null
                      ? null
                      : Align(
                          alignment: Alignment.centerRight,
                          child: Icon(Icons.chevron_right_rounded, color: p.inkSoft),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
