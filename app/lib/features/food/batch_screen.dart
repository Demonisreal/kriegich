import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../cook/bells.dart';
import '../../data/cause.dart';
import '../../data/cook.dart';
import '../../data/db.dart';
import '../../data/never.dart';
import '../../data/stash.dart';
import '../../recipe/recipe_site.dart';
import '../../src/rust/api/batch.dart';
import '../../src/rust/api/food.dart' show Effort;
import '../../src/rust/api/week.dart' show Load, loadFrom;
import '../../symbols.dart';
import '../../theme.dart';
import '../purchases/purchases.dart' show showUndo;
import '../round/round_scope.dart';
import '../shell/pick_time.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import '../stash/stash.dart' show isCooked;
import '../tasks/count_stepper.dart';
import '../tasks/labels.dart' show shortDay;
import '../today/today.dart' show daysBefore;
import '../trips/trips.dart' show clockOf;
import '../wake/labels.dart' show nextRing;
import 'batch.dart';
import 'batch_muted.dart';
import 'batch_run_screen.dart';
import 'batch_times_screen.dart';
import 'dish_editor.dart' show newDish;
import 'food.dart';
import 'own_number.dart';
import 'scan_kit.dart';

const _atOnce = 8;

// läuft schon einer, geht es dorthin
Future<void> openBatch(
  BuildContext context,
  AppDb db, {
  Dish? dish,
  RecipeSite recipes = const WebRecipes(),
  ScanKit? scan,
}) async {
  final bool cooking;
  try {
    cooking = await db.cookRun() != null;
  } catch (e) {
    logCause('Vorkochen nicht geöffnet', e);
    if (context.mounted) snack(context, notSaved);
    return;
  }
  if (!context.mounted) return;
  if (cooking) return openCookRun(context, db);
  await Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => BatchScreen(db: db, dish: dish, recipes: recipes, scan: scan),
    ),
  );
}

class BatchScreen extends StatefulWidget {
  const BatchScreen({
    super.key,
    required this.db,
    this.dish,
    this.recipes = const WebRecipes(),
    this.scan,
    this.now = DateTime.now,
  });

  final AppDb db;
  // von der Seite dieses Gerichts aus geöffnet
  final Dish? dish;
  final RecipeSite recipes;
  final ScanKit? scan;
  final DateTime Function() now;

  @override
  State<BatchScreen> createState() => _BatchScreenState();
}

typedef _Stand = ({
  String day,
  List<CookDish> dishes,
  FoodIdeas ideas,
  FoodIdeas starters,
  List<TimedDish> timed,
  Set<String> all,
  // Mikas Gerichte, mit denen sich nicht vorkochen lässt
  List<String> others,
  int? drive,
  List<StashItem> frozen,
});

// fits sind die Gerichte, die zur Kraft passen; null, wenn alle passen oder Zeiten fehlen
typedef _Sum = ({List<String> dishes, BatchPlan? plan, List<String>? fits, int? fitMin, bool clash, DateTime? ring});

class _BatchScreenState extends State<BatchScreen> {
  _Stand? _stand;
  _Sum? _sum;
  bool _failed = false;
  bool _busy = false;
  bool _wide = false;
  int _loads = 0;
  int _sums = 0;
  CookDayRow? _row;
  var _picks = <CookPick>[];
  // hier selbst gezählt, sonst rechnet die App die Portionen
  final _counted = <String>{};
  int? _days = 4;
  int _perDay = 1;
  String? _day;
  // „Trotzdem beide“ gilt, bis sich die Auswahl ändert
  String? _anyway;
  // vor „Eigenes Gericht“ da gewesen; null, wenn keins erwartet wird
  Set<String>? _before;
  String? _stepless;
  StreamSubscription<void>? _changes;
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
    _changes?.cancel();
    _life.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    final first = _stand == null;
    try {
      final ideas = _stand?.ideas ?? await loadFoodIdeas();
      final timed = _stand?.timed ?? await loadCookTimes();
      final (stand, row) = await db.transaction(() async {
        final day = await db.today();
        final live = await db.liveDishes();
        final moods = await db.moodsBetween(daysBefore(day, 1), day);
        final dishes = await loadCookDishes(db, byUse(live, await db.liveMeals(), day), timed);
        final row = await db.nextCook(day);
        final kept = {?widget.dish?.id, if (row != null) ...picksOf(row).map((pick) => pick.dish)};
        // eben Angelegtes und schon Gewähltes ist kein Vorschlag
        final fits = {
          ...kept,
          ..._picks.map((pick) => pick.dish),
          for (final dish in await db.dishesToSuggest()) dish.id,
          if (_before case final before?)
            for (final dish in live)
              if (!before.contains(dish.id)) dish.id,
        };
        final fit = [
          for (final dish in dishes)
            if (dish.ahead &&
                fits.contains(dish.dish.id) &&
                (dish.dish.effort == Effort.cook || kept.contains(dish.dish.id)))
              dish,
        ];
        final ids = {for (final dish in fit) dish.dish.id};
        final stand = (
          day: day,
          dishes: fit,
          ideas: ideas,
          starters: await db.ideasToSuggest(ideas),
          timed: timed,
          all: {for (final dish in live) dish.id},
          others: [
            for (final dish in live)
              if (!ids.contains(dish.id)) dish.name,
          ],
          drive: moods.reversed.map((m) => m.drive).nonNulls.firstOrNull,
          frozen: [
            for (final s in await db.heatable(ideas))
              if (!s.bought && s.item.place == StashPlace.freezer) s.item,
          ],
        );
        return (stand, row);
      });
      if (!mounted || mine != _loads) return;
      setState(() {
        _stand = stand;
        _failed = false;
        if (first) _begin(stand, row);
        // inzwischen gelöscht oder ohne Schritte
        _picks.removeWhere((pick) => _of(pick.dish) == null);
        _arrived(stand);
      });
      await _reckon();
    } catch (e) {
      logCause('Vorkochen nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  void _begin(_Stand stand, CookDayRow? row) {
    _row = row;
    _day = row?.day ?? stand.day;
    if (row != null) {
      _picks = picksOf(row);
      _counted.addAll(_picks.map((pick) => pick.dish));
      _days = row.days;
      _perDay = row.perDay;
    }
    final asked = widget.dish?.id;
    if (asked != null && _of(asked) != null && !_has(asked)) _toggle(asked);
  }

  // ein eben angelegtes Gericht ist gleich angetippt
  void _arrived(_Stand stand) {
    final before = _before;
    if (before == null) return;
    final fresh = stand.all.difference(before);
    if (fresh.isEmpty) return;
    _before = null;
    _stepless = null;
    for (final id in fresh) {
      if (_of(id) == null) {
        _stepless = id;
      } else if (!_has(id)) {
        _toggle(id);
      }
    }
  }

  CookDish? _of(String id) => _stand!.dishes.where((dish) => dish.dish.id == id).firstOrNull;

  bool _has(String id) => _picks.any((pick) => pick.dish == id);

  void _toggle(String id) {
    if (_has(id)) {
      _picks.removeWhere((pick) => pick.dish == id);
      _counted.remove(id);
    } else {
      // schon Eingekauftes und Eingeplantes gehört wieder dazu
      final before = _row == null ? null : pickedBefore(_row!, id);
      _picks.add(before?.copyWith(portions: 4) ?? CookPick(dish: id, portions: 4));
    }
    _count();
  }

  void _count() {
    final each = firstPortions(_picks.isEmpty ? 1 : _picks.length, _days ?? 4, _perDay);
    _picks = [for (final pick in _picks) _counted.contains(pick.dish) ? pick : pick.copyWith(portions: each)];
  }

  void _set(VoidCallback change) {
    setState(() {
      change();
      _count();
    });
    unawaited(_reckon());
  }

  Future<void> _reckon() async {
    final mine = ++_sums;
    final stand = _stand!;
    final chosen = [for (final pick in _picks) _of(pick.dish)!];
    if (chosen.isEmpty) return setState(() => _sum = null);
    final batch = [for (final dish in chosen) dish.batch];
    try {
      final plan = (await batchPlan(dishes: batch)).plan;
      List<String>? fits;
      int? fitMin;
      if (plan != null) {
        // wie viel Kraft an einem anderen Tag da ist, weiß keiner
        final load = _day == stand.day ? loadFrom(drive: stand.drive) : Load.some;
        final fit = (await batchFit(dishes: batch, load: load)).dishes;
        if (fit.isNotEmpty && fit.length < chosen.length) {
          fits = [for (final i in fit) chosen[i].dish.id];
          fitMin = (await batchPlan(dishes: [for (final i in fit) batch[i]])).plan!.totalMin;
        }
      }
      final ring = plan == null || _day != stand.day ? null : await _ringWithin(plan.totalMin);
      if (!mounted || mine != _sums) return;
      setState(
        () => _sum = (
          dishes: [for (final dish in chosen) dish.dish.id],
          plan: plan,
          fits: fits,
          fitMin: fitMin,
          clash: batchOvenClash(dishes: batch),
          ring: ring,
        ),
      );
    } catch (e) {
      logCause('Kochtag nicht gerechnet', e);
      if (mounted && mine == _sums) setState(() => _failed = true);
    }
  }

  Future<DateTime?> _ringWithin(int min) async {
    final waker = RoundScope.maybeOf(context)?.kit.waker;
    if (waker == null) return null;
    try {
      final now = widget.now();
      final at = await nextRing(waker, await db.liveAlarms(), (await db.prefs()).timeZone, now);
      if (at == null) return null;
      final ring = DateTime.fromMillisecondsSinceEpoch(at);
      return ring.isAfter(now.add(Duration(minutes: min))) ? null : ring;
    } catch (e) {
      logCause('Weckzeit beim Kochen nicht gelesen', e);
      return null;
    }
  }

  Future<void> _write(String what, Future<void> Function() change) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await change();
    } catch (e) {
      logCause(what, e);
      if (mounted) snack(context, notSaved);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // back ist der Kochtag davor und wie es dahin zurückgeht, wenn der Essensplan mit umgezogen ist
  Future<({CookDayRow row, (CookDayRow, Future<void> Function())? back})> _saved() async {
    final was = _row;
    final saved = await db.saveCook(was, day: _day!, days: _days!, perDay: _perDay, picks: _picks);
    return (row: _took(saved.row), back: saved.replanned ? (was!, saved.undo) : null);
  }

  CookDayRow _took(CookDayRow row) {
    if (mounted) {
      setState(() {
        _row = row;
        _picks = picksOf(row);
        _counted.addAll(_picks.map((pick) => pick.dish));
      });
    }
    return row;
  }

  Future<void> _undo(CookDayRow row, Future<void> Function()? undo, (CookDayRow, Future<void> Function())? back) async {
    await db.transaction(() async {
      await undo?.call();
      await back?.$2();
    });
    _took(back?.$1 ?? row);
  }

  Future<void> _shop() => _write('Einkauf fürs Vorkochen nicht auf der Liste', () async {
    final (:row, :back) = await _saved();
    final shopped = await db.shopForCook(row.id, _stand!.ideas.kindOf);
    _took(shopped.row);
    if (!mounted) return;
    final undo = shopped.undo;
    if (undo == null && back == null) return snack(context, 'Steht alles schon auf der Liste.');
    showUndo(context, (
      text: [
        undo == null ? 'Steht alles schon auf der Liste.' : 'Auf der Liste: Zutaten für ${and(_names)}.',
        if (back != null) 'Der Essensplan ist angepasst.',
      ].join(' '),
      undo: () => _undo(row, undo, back),
    ));
  });

  Future<void> _plan() => _write('Kochtag nicht im Essensplan', () async {
    final (:row, :back) = await _saved();
    final put = await db.putCookInPlan(row, _eat);
    _took(put.row);
    if (!mounted) return;
    final beside = [for (final (:day, :dish) in put.beside) '${onDay(day, _stand!.day)} auch $dish'];
    showUndo(context, (
      text: ['Im Essensplan.', if (beside.isNotEmpty) 'Dort steht ${and(beside)}.'].join(' '),
      undo: () => _undo(row, put.undo, back),
    ));
  });

  Future<void> _drop() => _write('Kochtag nicht verworfen', () async {
    final undo = await db.dropCook(_row!);
    if (!mounted) return;
    showUndo(context, (text: 'Der Kochtag ist gestrichen. Die Einkaufsliste bleibt, wie sie ist.', undo: undo));
    closeRoute(context);
  });

  Future<void> _start() async {
    if (_busy) return;
    final ask = [
      for (final pick in _picks)
        if (_of(pick.dish) case final dish? when dish.ask) dish,
    ];
    if (ask.isNotEmpty && !await askTimes(context, db, ask)) return;
    if (!mounted) return;
    await _write('Kochen nicht angefangen', () async {
      final notifier = RoundScope.maybeOf(context)?.notifier;
      final (:row, back: _) = await _saved();
      await db.startCook(row, widget.now());
      try {
        if (!(await notifier?.permitted() ?? true)) await notifier!.requestPermission();
      } catch (e) {
        // dann steht der Hinweis über dem Ablauf
        logCause('Recht für Meldungen nicht gefragt', e);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      unawaited(Navigator.pushReplacement(context, MaterialPageRoute<void>(builder: (_) => BatchRunScreen(db: db))));
    });
  }

  Future<void> _takePair(List<String> names) async {
    final missing = [
      for (final name in names)
        if (!_stand!.dishes.any((dish) => sameFood(dish.dish.name, name))) name,
    ];
    await _write('Gerichte nicht angelegt', () async {
      if (missing.isNotEmpty) {
        final made = await db.transaction(
          () async => [for (final name in missing) await addIdea(db, _stand!.ideas.named(name)!)],
        );
        await _load();
        if (!mounted) return;
        snack(
          context,
          'Angelegt: ${and(missing)}',
          undo: () => db.transaction(() async {
            for (final id in made) {
              await db.deleteDish(id);
            }
          }),
        );
      }
      if (!mounted) return;
      final ids = [
        for (final name in names) _stand!.dishes.firstWhere((dish) => sameFood(dish.dish.name, name)).dish.id,
      ];
      _set(() {
        final same = _isPair(names);
        _picks.removeWhere((pick) => same || !ids.contains(pick.dish));
        if (!same) ids.where((id) => !_has(id)).toList().forEach(_toggle);
      });
    });
  }

  bool _isPair(List<String> names) =>
      _picks.length == names.length &&
      _picks.every((pick) => names.any((name) => sameFood(name, _of(pick.dish)!.dish.name)));

  Future<void> _ownDish() async {
    _before = _stand!.all;
    await newDish(context, db, widget.recipes, account: widget.scan?.plates?.account);
    if (mounted) await _load();
    _before = null;
  }

  Future<void> _otherDay() async {
    final today = _stand!.day;
    final picked = await pickDate(
      context,
      from: DateTime.parse(_day!),
      first: DateTime.parse(today),
      last: DateTime.parse(daysBefore(today, -60)),
      today: DateTime.parse(today),
      help: 'Wann willst du kochen?',
    );
    if (picked != null && mounted) _set(() => _day = picked.toIso8601String().substring(0, 10));
  }

  List<String> get _names => [for (final pick in _picks) _of(pick.dish)!.dish.name];

  List<CookPick> get _kept => [for (final pick in _picks) pick.copyWith(kinds: pick.kinds ?? _of(pick.dish)!.kinds)];

  BatchShare get _share => shareOf(_kept, days: _days!, perDay: _perDay);

  List<EatDay> get _eat => servingDays(_day!, _picks, _share);

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    return SectionPage(
      title: batchHeading,
      photo: 'vorkochen',
      line: stand == null ? null : 'Einmal kochen, mehrere Tage essen',
      children: [
        if (stand == null && _failed) LoadFailed(onRetry: _load),
        if (stand != null) ...[
          _what(stand),
          if (_picks.isNotEmpty) ...[_howMuch(stand), _outcome(stand)],
          if (_row != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _busy ? null : _drop,
                icon: Icon(Icons.close_rounded, size: iconSize(context)),
                label: const Text('Kochtag streichen'),
              ),
            ),
        ],
      ],
    );
  }

  Widget _what(_Stand stand) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final shown = _wide
        ? stand.dishes
        : [
            for (final (i, dish) in stand.dishes.indexed)
              if (i < _atOnce || _has(dish.dish.id)) dish,
          ];
    return SectionCard(
      key: const ValueKey('was'),
      heading: 'Was soll es geben?',
      children: [
        Text('Passt gut zusammen, je etwa 90\u00a0Minuten', style: type.bodyMedium!.copyWith(color: p.inkSoft)),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (a, b) in cookPairs)
              // ein gleichnamiges Gericht ohne Schritte ist Mikas eigenes, daneben kommt kein zweites
              if (![
                a,
                b,
              ].any((name) => stand.starters.named(name) == null || stand.others.any((own) => sameFood(own, name))))
                PickChip('$a und $b', selected: _isPair([a, b]), onSelected: (_) => _takePair([a, b])),
          ],
        ),
        const SizedBox(height: 4),
        if (stand.dishes.isEmpty)
          Text('Von deinen Gerichten hat noch keins Schritte.', style: type.bodyLarge!.copyWith(color: p.inkSoft))
        else ...[
          Text('Oder selbst aussuchen', style: type.bodyMedium!.copyWith(color: p.inkSoft)),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final dish in shown)
                PickChip(
                  dish.dish.name,
                  mark: _has(dish.dish.id) ? Icons.check_rounded : null,
                  selected: _has(dish.dish.id),
                  onSelected: (_) => _set(() => _toggle(dish.dish.id)),
                ),
            ],
          ),
        ],
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: _ownDish,
              icon: Icon(Icons.add_rounded, size: iconSize(context)),
              label: const Text('Eigenes Gericht'),
            ),
            if (shown.length < stand.dishes.length)
              TextButton.icon(
                onPressed: () => setState(() => _wide = true),
                icon: Icon(Icons.expand_more_rounded, size: iconSize(context)),
                label: Text('Alle ${stand.dishes.length} zeigen'),
              ),
          ],
        ),
        if (_stepless != null)
          Semantics(
            liveRegion: true,
            child: Text(
              'Dem neuen Gericht fehlen noch die Schritte. Schreib sie dazu, dann steht es hier.',
              style: type.bodyLarge,
            ),
          ),
      ],
    );
  }

  Widget _howMuch(_Stand stand) {
    final type = Theme.of(context).textTheme;
    final today = stand.day;
    final weekday = DateTime.parse(today).weekday;
    final saturday = daysBefore(today, weekday - DateTime.saturday);
    final near = {today: 'Heute', daysBefore(today, -1): 'Morgen', if (weekday < DateTime.friday) saturday: 'Samstag'};
    Widget question(String text) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Semantics(header: true, child: Text(text, style: type.titleMedium)),
    );
    return SectionCard(
      key: const ValueKey('wie-viel'),
      heading: 'Für wie viele Tage?',
      children: [
        NumberPicks(
          label: 'Tage',
          names: const {2: '2\u00a0Tage', 3: '3\u00a0Tage', 4: '4\u00a0Tage'},
          min: 1,
          max: mostCookDays,
          unit: 'Tage',
          value: _days,
          onChanged: (n) => _set(() => _days = n),
        ),
        question('Wie oft am Tag davon?'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (n, word) in const [(1, 'Einmal'), (2, 'Zweimal')])
              PickChip(word, selected: _perDay == n, onSelected: (_) => _set(() => _perDay = n)),
          ],
        ),
        question('Wann?'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final MapEntry(key: day, value: word) in near.entries)
              PickChip(word, selected: _day == day, onSelected: (_) => _set(() => _day = day)),
            PickChip(
              near.containsKey(_day) ? 'Anderer Tag' : shortDay(_day!),
              mark: Icons.event_rounded,
              selected: !near.containsKey(_day),
              onSelected: (_) => _otherDay(),
            ),
          ],
        ),
        question('Wie viel davon?'),
        for (final (i, pick) in _picks.indexed)
          Column(
            key: ValueKey(pick.dish),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_of(pick.dish)!.dish.name, style: type.bodyLarge),
              const SizedBox(height: 4),
              CountStepper(
                label: 'Portionen ${_of(pick.dish)!.dish.name}',
                count: pick.portions,
                min: 1,
                max: pick.portions > 20 ? pick.portions : 20,
                text: (n) => portions(n.toDouble()),
                lessTip: 'Eine Portion weniger',
                moreTip: 'Eine Portion mehr',
                onChanged: (n) => _set(() {
                  _counted.add(pick.dish);
                  _picks[i] = pick.copyWith(portions: n);
                }),
              ),
              TextButton.icon(
                onPressed: () => _kinds(pick),
                style: TextButton.styleFrom(
                  foregroundColor: Palette.of(context).inkSoft,
                  textStyle: type.bodyMedium,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                ),
                icon: Icon(Icons.tune_rounded, size: iconSize(context)),
                label: Text(_keepText(pick), semanticsLabel: '${_keepText(pick)}, ändern'),
              ),
            ],
          ),
      ],
    );
  }

  String _keepText(CookPick pick) {
    final keep = keepFor(kinds: pick.kinds ?? _of(pick.dish)!.kinds);
    final weeks = keep.freezerWeeks;
    return [
      'Im Kühlschrank bis ${dayWord(daysBefore(_day!, -keep.fridgeDays), _stand!.day)}',
      weeks == null ? 'nicht einfrieren' : 'eingefroren $weeks Wochen',
    ].join(', ');
  }

  Future<void> _kinds(CookPick pick) async {
    final dish = _of(pick.dish)!;
    final kinds = await showModalBottomSheet<List<KeepKind>>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _KindSheet(name: dish.dish.name, kinds: pick.kinds ?? dish.kinds),
    );
    if (kinds == null || !mounted) return;
    _set(() => _picks = [for (final p in _picks) p.dish == pick.dish ? p.copyWith(kinds: kinds) : p]);
  }

  Widget _outcome(_Stand stand) {
    final type = Theme.of(context).textTheme;
    final sum = _sum;
    if (_days == null || sum == null) return const SizedBox.shrink();
    final plan = sum.plan;
    final share = _share;
    final today = share.splits.fold(0, (n, split) => n + split.today);
    final whole = _picks.fold(0, (n, pick) => n + pick.portions);
    final here = _day == stand.day;
    final gaps = [
      for (final pick in _picks)
        if (_of(pick.dish)!.gap) _of(pick.dish)!,
    ];
    return SectionCard(
      key: const ValueKey('ergebnis'),
      heading: switch (onDay(_day!, stand.day)) {
        final day => '${day[0].toUpperCase()}${day.substring(1)} kochen',
      },
      children: [
        if (plan != null)
          Text('Etwa ${rounded(plan.totalMin)}, davon ${plan.handsMin} mit den Händen.', style: type.bodyLarge),
        Text(yieldText(whole, share, _days! * _perDay), style: type.bodyLarge),
        Text(boxText(whole - today), style: type.bodyLarge),
        if (sum.clash)
          Text('Die beiden brauchen verschiedene Hitze. Das geht nur nacheinander.', style: type.bodyLarge),
        if (gaps.isNotEmpty) ...[
          Text('Bei ${and(gaps.map((dish) => dish.dish.name))} fehlen noch Zeiten.', style: type.bodyLarge),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () => askTimes(context, db, gaps),
              icon: Icon(Icons.schedule_rounded, size: iconSize(context)),
              label: const Text('Zeiten eintragen'),
            ),
          ),
        ],
        if (here && loadFrom(drive: stand.drive) == Load.little && stand.frozen.isNotEmpty)
          Text(
            [
              'Im Gefrierfach liegt ${stand.frozen.first.name}.',
              if (isCooked(stand.frozen.first)) 'Nur warm machen reicht heute auch.',
            ].join(' '),
            style: type.bodyLarge,
          ),
        if (sum.fits case final fits? when _anyway != _key) ..._smaller(fits, sum.fitMin!, here: here),
        if (sum.ring case final ring? when here)
          Text('Um ${clockOf(ring)} klingelt dein Wecker. Der geht vor.', style: type.bodyLarge),
        Folded('Welcher Tag bekommt was?', children: [for (final line in _dayLines(share)) line]),
        if (here && plan != null) MutedNotes(CookScope.maybeOf(context)),
        ..._steps(stand, here: here, timed: plan != null),
      ],
    );
  }

  String get _key => _picks.map((pick) => pick.dish).join(' ');

  List<Widget> _smaller(List<String> fits, int min, {required bool here}) {
    final names = and([for (final id in fits) _of(id)!.dish.name]);
    final type = Theme.of(context).textTheme;
    final one = fits.length == 1;
    final count = one ? 'ein Gericht' : 'zwei Gerichte';
    return [
      Text(
        '${here ? 'Heute ${one ? 'reicht' : 'reichen'} $count.' : 'Es ${one ? 'reicht auch' : 'reichen auch'} $count.'} '
        '$names ${one ? 'allein dauert' : 'dauern'} etwa ${rounded(min)}.',
        style: type.bodyLarge,
      ),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: () => _set(() {
              _picks.removeWhere((pick) => !fits.contains(pick.dish));
              _counted.removeWhere((id) => !fits.contains(id));
            }),
            icon: Icon(Icons.check_rounded, size: iconSize(context)),
            label: Text('Nur $names'),
          ),
          TextButton.icon(
            onPressed: () => setState(() => _anyway = _key),
            icon: Icon(Icons.arrow_forward_rounded, size: iconSize(context)),
            label: Text(_picks.length == 2 ? 'Trotzdem beide' : 'Trotzdem alle'),
          ),
        ],
      ),
    ];
  }

  List<Widget> _dayLines(BatchShare share) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    return [
      for (final serving in share.servings)
        MergeSemantics(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  cookDayName(daysBefore(_day!, -serving.day), _stand!.day),
                  style: type.bodySmall!.copyWith(color: p.inkSoft),
                ),
                Text(
                  [_of(_picks[serving.dish].dish)!.dish.name, if (serving.frozen) 'aus dem Gefrierfach'].join(', '),
                  style: type.bodyLarge,
                ),
              ],
            ),
          ),
        ),
    ];
  }

  // schwarz ist nur, was als Nächstes dran ist
  List<Widget> _steps(_Stand stand, {required bool here, required bool timed}) {
    final p = Palette.of(context);
    final listed = _picks.every((pick) => pick.listed != null && pick.portions <= pick.listedFor);
    final eat = {for (final e in _eat) (e.day, e.dish)};
    final put = {
      for (final pick in _picks)
        for (final day in pick.days) (day, pick.dish),
    };
    final planned = put.isNotEmpty && put.length == eat.length && put.containsAll(eat) && _row?.day == _day;
    final wide = FilledButton.styleFrom(minimumSize: const Size.fromHeight(52));
    Widget next(bool first, Widget icon, String word, VoidCallback tap) => first
        ? FilledButton.icon(onPressed: _busy ? null : tap, style: wide, icon: icon, label: Text(word))
        : OutlinedButton.icon(onPressed: _busy ? null : tap, icon: icon, label: Text(word));
    final shopFirst = !here;
    final planFirst = !here && listed;
    Widget sym(Sym sym, bool first) =>
        Symbol(sym, size: iconSize(context), ink: first ? p.ground : p.ink, spark: first ? p.ground : p.chip);
    return [
      const SizedBox(height: 4),
      if (here && timed) next(true, sym(Sym.pot, true), 'Anfangen', _start),
      listed
          ? const _Settled('Steht auf der Einkaufsliste.')
          : next(shopFirst, sym(Sym.cart, shopFirst), 'Einkauf auf die Liste', _shop),
      planned
          ? const _Settled('Steht im Essensplan.')
          : next(planFirst, Icon(Icons.event_rounded, size: iconSize(context)), 'In den Essensplan', _plan),
    ];
  }
}

String yieldText(int whole, BatchShare share, int wanted) {
  final eaten = share.servings.length;
  final over = share.splits.fold(0, (n, split) => n + split.over);
  final spare = whole - eaten - over;
  return [
    'Ergibt ${portions(whole.toDouble())}${spare > 0 && eaten == wanted ? ': $eaten für die Tage, $spare als Vorrat' : ''}.',
    if (eaten < wanted) 'Das reicht für $eaten von $wanted Mahlzeiten.',
    if (over > 0)
      over == 1
          ? 'Eine Portion ist zu viel, die lässt sich nicht einfrieren.'
          : '$over Portionen sind zu viel, die lassen sich nicht einfrieren.',
  ].join(' ');
}

String boxText(int boxes) => switch (boxes) {
  0 => 'Dosen brauchst du keine.',
  1 => 'Du brauchst eine Dose.',
  _ => 'Du brauchst etwa $boxes Dosen.',
};

class _Settled extends StatelessWidget {
  const _Settled(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Row(
      children: [
        Icon(Icons.check_rounded, size: iconSize(context), color: p.inkSoft),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text, style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: p.inkSoft)),
        ),
      ],
    );
  }
}

const _kindWords = {
  KeepKind.cooked: 'Ganz durchgekocht',
  KeepKind.fat: 'Hack, Wurst, Sahne oder Käse',
  KeepKind.rice: 'Reis',
  KeepKind.raw: 'Etwas Rohes, etwa Salat oder Quark',
  KeepKind.fish: 'Fisch',
};

class _KindSheet extends StatefulWidget {
  const _KindSheet({required this.name, required this.kinds});

  final String name;
  final List<KeepKind> kinds;

  @override
  State<_KindSheet> createState() => _KindSheetState();
}

class _KindSheetState extends State<_KindSheet> {
  late final _kinds = {...widget.kinds};

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(header: true, child: Text('Was ist drin?', style: type.headlineSmall)),
            const SizedBox(height: 4),
            Text(
              'Danach richtet sich, wie lange ${widget.name} hält.',
              style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final MapEntry(key: kind, value: word) in _kindWords.entries)
                  PickChip(
                    word,
                    selected: _kinds.contains(kind),
                    onSelected: (on) => setState(() => on ? _kinds.add(kind) : _kinds.remove(kind)),
                  ),
              ],
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: () => Navigator.pop(context, [..._kinds]),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              icon: Icon(Icons.check_rounded, size: iconSize(context)),
              label: const Text('Übernehmen'),
            ),
          ],
        ),
      ),
    );
  }
}
