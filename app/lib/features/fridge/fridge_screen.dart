import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/fridge.dart';
import '../../data/money.dart' show Undo;
import '../../data/never.dart';
import '../../data/purchases.dart';
import '../../data/stash.dart';
import '../../src/rust/api/food.dart';
import '../../src/rust/api/fridge.dart';
import '../../src/rust/api/week.dart' show loadFrom;
import '../../sync/api.dart' show DishesResp;
import '../../theme.dart';
import '../food/dish_editor.dart' show EffortChips;
import '../food/dish_screen.dart';
import '../food/food.dart';
import '../food/kcal.dart';
import '../food/plate.dart' show Plates;
import '../food/scan_kit.dart';
import '../history/form_sheet.dart' show leadTo;
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import '../stash/stash.dart' show isCooked, stashSpot;
import '../stash/stash_screen.dart';
import '../today/today.dart';
import '../today/track.dart';
import 'fridge.dart';
import 'fridge_dish.dart';
import 'fridge_ideas.dart';
import 'fridge_photos.dart';
import 'never_sheet.dart';

const _atOnce = 3;
const _chipsAtOnce = 10;
const _offered = 8;

typedef _Stand = ({
  String day,
  Setting prefs,
  FoodIdeas ideas,
  List<FridgeChip> chips,
  // was es zum Antippen gibt und was beim Tippen gefunden wird
  List<String> offer,
  List<String> known,
  Map<String, Dish> dishes,
  Map<String, DishIdeaEntry> templates,
  List<DishText> texts,
  List<DishPart> parts,
  List<Meal> meals,
  List<(PlanDay, Dish)> plan,
  List<String> never,
  int? drive,
  Stashed? ready,
  // was Claude heute vorgeschlagen hat
  List<FridgeIdea> claude,
  bool signedIn,
});

class FridgeScreen extends StatefulWidget {
  const FridgeScreen({super.key, required this.db, required this.live, this.ai, this.scan});

  final AppDb db;
  final ValueListenable<Today?> live;
  final Plates? ai;
  final ScanKit? scan;

  @override
  State<FridgeScreen> createState() => _FridgeScreenState();
}

class _FridgeScreenState extends State<FridgeScreen> {
  _Stand? _stand;
  bool _failed = false;
  int _loads = 0;
  List<FridgeChip> _chips = const [];
  List<FridgeFit> _fits = const [];
  List<FridgeFit> _ideas = const [];
  // je Portion, null heißt nachgesehen und nichts gefunden
  final _kcal = <String, String?>{};
  // null, bis man selbst wählt; dann gilt, was zum Tag passt
  Effort? _effort;
  int _page = 0;
  // bleiben bis zum Verlassen der Seite stehen, sonst wäre „Rückgängig“ weg
  final _picked = <String, Picked>{};
  // Ideen, die hier zu eigenen Gerichten wurden
  final _mine = <String, String>{};
  bool _adding = false;
  bool _wide = false;
  // vom letzten Foto; null, solange diese Seite keins gelesen hat
  ({int count, bool other})? _photo;
  // nach einem Foto kommen die Gerichte erst mit „Was geht damit?“
  bool _held = false;
  // was „Auf die Liste“ geschrieben hat, bis es zurückgenommen ist
  final _listed = <String, Undo>{};
  // das Gericht, zu dem das „Rückgängig“ unten gehört
  String? _bar;
  // eigene Schreibvorgänge, deren Meldung noch kommt
  int _echoes = 0;
  final _dishesAt = GlobalKey();
  final _ideasAt = GlobalKey();
  Future<void> _writing = Future.value();
  final _more = TextEditingController();
  final _addLine = GlobalKey();
  final _taps = TapPause();
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _more.addListener(() => setState(() {}));
    _changes = db.foodChanges.listen((_) => _echoes > 0 ? _echoes-- : _load());
    _life = AppLifecycleListener(onResume: _load);
    // bringt auch den neuen Tag und „Heute geht nichts“
    widget.live.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    _life.dispose();
    widget.live.removeListener(_load);
    _more.dispose();
    super.dispose();
  }

  bool get _quiet => widget.live.value?.standing?.quietToday ?? false;

  Effort get _at {
    if (_effort case final own?) return own;
    if (_quiet) return Effort.none;
    return switch (_stand!.drive) {
      1 || 2 => Effort.quick,
      _ => Effort.cook,
    };
  }

  // erst nach dem letzten Tipp, sonst käme dessen alter Stand zurück
  Future<void> _load() {
    final mine = ++_loads;
    return _writing = _writing.then((_) async {
      if (mounted && mine == _loads) await _read();
    });
  }

  Future<void> _read() async {
    try {
      final ideas = _stand?.ideas ?? await loadFoodIdeas();
      final input = await db.fridgeInput(ideas);
      final signedIn = await widget.ai?.account.signedIn() ?? false;
      final stand = await db.transaction(() async {
        final day = await db.today();
        final dishes = await db.liveDishes();
        final templates = {for (final idea in ideas.dishes) ideaId(idea): idea};
        final start = fridgeStart(home: input.home, never: input.never, hidden: input.hidden, today: input.day);
        final round = await db.fridgeRound();
        final saved = round?.things ?? const <FridgeThing>[];
        final eaten = {
          ...await db.foodsToSuggest([for (final t in saved) t.name]),
        };
        final chips = fridgeChips(input.home, start, [
          for (final t in saved)
            if (eaten.contains(t.name)) t,
        ]);
        final there = {for (final s in chips.where((c) => c.home != null)) nameKey(name: s.thing.name)};
        final moods = await db.moodsBetween(daysBefore(day, 1), day);
        return (
          day: day,
          prefs: await db.prefs(),
          ideas: ideas,
          chips: chips,
          offer: [
            for (final name in await db.eatable([...await db.mostBought(), ...ideas.food], ideas, input))
              if (!there.contains(nameKey(name: name))) name,
          ].take(_offered).toList(),
          known: await db.eatable([for (final g in await db.liveGroceries()) g.name, ...ideas.food], ideas, input),
          dishes: {for (final d in dishes) d.id: d},
          templates: templates,
          texts: [...await db.dishTexts(dishes), for (final idea in ideas.dishes) ideaText(idea)],
          parts: [...await db.allParts(), ..._needs(templates)],
          meals: await db.liveMeals(),
          plan: await db.planBetween(day, daysBefore(day, -7)),
          never: input.never,
          drive: moods.reversed.map((m) => m.drive).nonNulls.firstOrNull,
          ready: await db.readyStash(ideas),
          claude: switch (round?.ideas) {
            null => const <FridgeIdea>[],
            final got => DishesResp.fromJson(jsonDecode(got)).dishes,
          },
          signedIn: signedIn,
        );
      });
      if (!mounted) return;
      setState(() {
        if (stand.day != _stand?.day) {
          _picked.clear();
          _listed.clear();
          _page = 0;
          _photo = null;
          _held = false;
          _effort = null;
        }
        _stand = stand;
        _failed = false;
        _chips = stand.chips;
        _reckon();
      });
      await _countKcal();
    } catch (e) {
      logCause('Kühlschrank nicht geladen', e);
      if (mounted) setState(() => _failed = true);
    }
  }

  void _reckon() {
    final stand = _stand!;
    final ask = _ask(stand);
    final fits = fridgeDishes(
      ask: ask,
      texts: stand.texts,
      dishes: [
        for (final d in stand.dishes.values) dishFact(d),
        for (final MapEntry(key: id, value: idea) in stand.templates.entries) DishFact(id: id, effort: idea.effort),
      ],
      meals: [for (final m in stand.meals) mealFact(m)],
      plan: [for (final (row, _) in stand.plan) DishDay(day: row.day, dishId: row.dishId)],
      needs: stand.parts,
    );
    _fits = [
      for (final fit in fits)
        FridgeFit(fit, dish: stand.dishes[fit.dishId], idea: stand.templates[fit.dishId], thawing: _thawing(fit)),
    ];
    final own = {for (final d in stand.dishes.values) nameKey(name: d.name)};
    final entries = {
      for (final idea in stand.claude)
        if (_claudeId(idea) case final id
            when _mine.containsKey(id) || !own.contains(nameKey(name: idea.name)) && ideaFits(idea: idea, ask: ask))
          id: ideaEntry(idea, stand.ideas),
    };
    _ideas = [
      for (final fit in fridgeDishes(
        ask: ask,
        texts: [
          for (final MapEntry(key: id, value: idea) in entries.entries)
            DishText(dishId: id, name: idea.name, ingredients: idea.ingredients, own: false),
        ],
        dishes: [for (final MapEntry(key: id, value: idea) in entries.entries) DishFact(id: id, effort: idea.effort)],
        meals: const [],
        plan: const [],
        needs: _needs(entries),
      ))
        FridgeFit(fit, idea: entries[fit.dishId], claude: true, thawing: _thawing(fit)),
    ];
  }

  String _claudeId(FridgeIdea idea) => 'idee:${nameKey(name: idea.name)}';

  FridgeAsk _ask(_Stand stand) => FridgeAsk(
    today: stand.day,
    quiet: _quiet,
    load: loadFrom(drive: stand.drive),
    maxEffort: _at,
    here: [
      for (final c in _chips)
        if (c.here) c.food(stand.ideas),
    ],
    never: stand.never,
  );

  Set<String> _thawing(FridgeDish fit) => {
    for (final name in fit.thaw)
      if (rawMeat(name: name, aisle: _stand!.ideas.aisleNamed(name)) != null) name,
  };

  Future<void> _countKcal() async {
    if (!kcalShown(_stand!.prefs) || _quiet) return;
    for (final fit in _fits) {
      if (fit.dish case final dish? when !_kcal.containsKey(dish.id)) {
        final one = estimate(await recipeFact(db, dish), 1, ShareKind.portion);
        _kcal[dish.id] = switch (kcalText(one)) {
          null => null,
          final kcal => 'eine Portion $kcal',
        };
      }
    }
    if (mounted) setState(() {});
  }

  Future<void> _save(List<FridgeChip> chips, {Value<String?> ideas = const Value.absent()}) async {
    _echoes++;
    try {
      await db.saveFridgeRound([for (final c in chips) c.thing], ideas: ideas);
    } catch (_) {
      _echoes--;
      rethrow;
    }
  }

  // nacheinander, sonst überschriebe der zweite schnelle Tipp den ersten
  Future<void> _change(List<FridgeChip> Function(List<FridgeChip> chips) by, {VoidCallback? along}) =>
      _writing = _writing.then((_) async {
        try {
          final next = by(_chips);
          // lag die Seite über Mitternacht offen, gehört die Liste noch zu gestern
          if (await db.today() != _stand!.day) return await _read();
          await _save(next);
          if (!mounted) return;
          setState(() {
            _chips = next;
            _page = 0;
            along?.call();
            _reckon();
          });
          await _countKcal();
        } catch (e) {
          logCause('Kühlschrank nicht gespeichert', e);
          if (mounted) snack(context, notSaved);
        }
      });

  Future<void> _set(String id, {bool? here, bool? first}) => _change(
    (chips) => [
      for (final c in chips)
        if (c.thing.id == id)
          FridgeChip(
            c.thing.copyWith(here: here, first: first),
            home: c.home,
            start: c.start,
          )
        else
          c,
    ],
  );

  Future<void> _add(String typed) async {
    final name = typed.trim();
    if (name.isEmpty) return;
    if ((await db.foodsToSuggest([name])).isEmpty) {
      if (mounted) snack(context, '$name isst du nie, das lasse ich weg.');
      return;
    }
    // was „Zuhause“ schon kennt, bekommt nur seinen Haken zurück; Frisches vor Gefrorenem
    final known = _chips.where((c) => sameFood(c.thing.name, name)).toList()
      ..sort((a, b) => (a.frozen ? 1 : 0) - (b.frozen ? 1 : 0));
    if (known.firstOrNull case final chip?) return _set(chip.thing.id, here: true);
    return _change((chips) => [...chips, FridgeChip(FridgeThing.typed(name))]);
  }

  void _take(String name) {
    _more.clear();
    unawaited(_add(name));
  }

  Future<void> _byHand() async {
    setState(() => _adding = true);
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) await leadTo(_addLine);
  }

  Future<void> _shoot() async {
    if (_taps.blocks('foto')) return;
    try {
      final read = await photoFridge(context, db, widget.ai!);
      if (read == null || !mounted) return;
      // nach Mitternacht ist die Liste schon die neue
      await _load();
      final ideas = _stand!.ideas;
      final input = await db.fridgeInput(ideas);
      final names = fridgeNames(read: read.foods, never: input.never, hidden: input.hidden);
      await _change(
        (chips) {
          final things = {for (final t in withSeen(chips, names, ideas)) t.id: t};
          return [
            for (final c in chips) FridgeChip(things.remove(c.thing.id)!, home: c.home, start: c.start),
            for (final t in things.values) FridgeChip(t),
          ];
        },
        along: () {
          _photo = (count: names.length, other: read.other);
          _held = names.isNotEmpty;
        },
      );
    } catch (e) {
      logCause('Gesehenes nicht übernommen', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _showDishes() async {
    setState(() => _held = false);
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) await leadTo(_dishesAt);
  }

  Future<void> _pick(FridgeFit fit, int at) async {
    if (_taps.blocks(fit.id)) return;
    try {
      final (row, made) = await db.transaction(() async {
        final own = _mine[fit.id] ?? fit.dish?.id;
        final made = own == null ? await addIdea(db, fit.idea!) : null;
        return (await db.planDish(await db.today(), own ?? made!), made);
      });
      if (!mounted) return;
      setState(() => _picked[fit.id] = (at: at, fit: fit, row: row, made: made, asked: false));
      _noUndo(fit.id);
    } catch (e) {
      _taps.free(fit.id);
      logCause('Gericht aus dem Kühlschrank nicht geplant', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _keep(FridgeFit fit) async {
    if (_taps.blocks('behalten-${fit.id}')) return;
    try {
      final id = await addIdea(db, fit.idea!);
      if (!mounted) return;
      setState(() => _mine[fit.id] = id);
      snack(context, '${fit.name} steht bei deinen Gerichten.', undo: () => _unkeep(fit.id));
      _bar = fit.id;
    } catch (e) {
      _taps.free('behalten-${fit.id}');
      logCause('Idee nicht übernommen', e);
      if (mounted) snack(context, notSaved);
    }
  }

  // sonst bliebe unten ein „Rückgängig“ stehen, das nichts mehr tut
  void _noUndo(String id) {
    if (_bar == id) ScaffoldMessenger.of(context).hideCurrentSnackBar();
  }

  Future<void> _unkeep(String id) async {
    // steht sie inzwischen auf dem Plan, bleibt das Gericht
    if (_picked.containsKey(id)) return;
    try {
      await db.deleteDish(_mine[id]!);
      if (mounted) setState(() => _mine.remove(id));
    } catch (e) {
      logCause('Idee nicht wieder entfernt', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _askIdeas() async {
    if (_taps.blocks('ideen')) return;
    try {
      final stand = _stand!;
      final input = await db.fridgeInput(stand.ideas);
      final here = _chips.where((c) => c.here).toList();
      final first = {
        for (final c in here)
          if (c.thing.first) c.thing.name,
      };
      final names = {
        ...first,
        for (final c in here)
          if (c.thing.own) c.thing.name,
        for (final c in here) c.thing.name,
      };
      final foods = await db.foodToSend(names, stand.ideas, input);
      final sorted = {for (final name in foods.send.followedBy(foods.kept)) nameKey(name: name)};
      final never = await db.foodToSend(stand.never, stand.ideas, input);
      if (!mounted) return;
      final ask = _ask(stand);
      final got = await askIdeas(context, db, widget.ai!.account, (
        foods: foods,
        over: names.where((name) => !sorted.contains(nameKey(name: name))).toList(),
        first: first,
        never: never,
        effort: _at,
      ), fits: (idea) => ideaFits(idea: idea, ask: ask));
      if (got == null || !mounted) return;
      await _writing;
      // inzwischen ist morgen, dann gehören die Ideen zur Liste von gestern
      if (await db.today() != stand.day) return await _load();
      await _save(_chips, ideas: Value(jsonEncode(DishesResp(dishes: got))));
      await _load();
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) await leadTo(_ideasAt);
    } catch (e) {
      logCause('Ideen nicht übernommen', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _unpick(Picked picked) async {
    try {
      await db.transaction(() async {
        await db.unplan(picked.row.id);
        if (picked.made case final id?) await db.deleteDish(id);
        await _listed[picked.fit.id]?.call();
      });
      if (!mounted) return;
      if (_listed.remove(picked.fit.id) != null) _noUndo(picked.fit.id);
      setState(() => _picked.remove(picked.fit.id));
    } catch (e) {
      logCause('Gericht nicht vom Plan genommen', e);
      if (mounted) snack(context, notSaved);
    }
  }

  void _asked(Picked picked) => setState(
    () => _picked[picked.fit.id] = (at: picked.at, fit: picked.fit, row: picked.row, made: picked.made, asked: true),
  );

  Future<void> _list(Picked picked) async {
    if (_taps.blocks('liste-${picked.fit.id}')) return;
    final missing = picked.fit.fit.missing;
    try {
      final dish = await db.dish(picked.row.dishId);
      final undo = await db.putOnList(
        [
          for (final line in await db.dishLines(dish.id))
            if (missing.any((name) => sameFood(name, line.name)))
              (
                name: line.name,
                amount: line.amount,
                unit: line.unit,
                kind: _stand!.ideas.kindOf(line.name),
                line: line.id,
              ),
        ],
        dishServings: dish.servings,
        servings: dish.servings.toDouble(),
        plan: picked.row,
      );
      if (!mounted) return;
      _asked(picked);
      if (undo == null) return snack(context, 'Steht schon auf der Liste.');
      _listed[picked.fit.id] = undo;
      snack(context, 'Auf der Liste: ${missing.join(' und ')}', undo: () => _unlist(picked.fit.id));
      _bar = picked.fit.id;
    } catch (e) {
      _taps.free('liste-${picked.fit.id}');
      logCause('Fehlendes nicht auf der Liste', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _unlist(String id) async {
    try {
      await _listed.remove(id)?.call();
    } catch (e) {
      logCause('Einkauf nicht zurückgenommen', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _open(FridgeFit fit) async {
    final id = _picked[fit.id]?.made ?? _mine[fit.id] ?? fit.dish?.id;
    if (id == null) return showTemplate(context, fit.idea!, claude: fit.claude);
    final dish = await db.dish(id);
    if (mounted) await openDish(context, db, widget.live, dish, scan: widget.scan);
  }

  Future<void> _never() async {
    if (await showNever(context, db)) await _load();
  }

  Future<void> _switch(SettingsCompanion area) async {
    try {
      await db.savePrefs(area);
      await _load();
    } catch (e) {
      logCause('Kühlschrank nicht umgeschaltet', e);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    final prefs = stand?.prefs ?? widget.live.value?.prefs;
    final off = prefs != null && !(prefs.foodOn && prefs.fridgeOn);
    return SectionPage(
      title: fridgeHeading,
      photo: 'kuehlschrank',
      line: off ? 'Aus' : fridgeAsk,
      children: [
        if (prefs != null && !prefs.foodOn)
          AreaRow(
            name: foodHeading,
            off: foodOff,
            on: false,
            onChanged: (on) => _switch(SettingsCompanion(foodOn: Value(on))),
          )
        else if (off)
          AreaRow(
            name: fridgeHeading,
            off: fridgeOff,
            on: false,
            onChanged: (on) => _switch(SettingsCompanion(fridgeOn: Value(on))),
          )
        else ...[
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 16),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (stand?.signedIn ?? false)
                  _top(Icons.photo_camera_rounded, 'Kühlschrank fotografieren', _shoot, black: !_seen),
                _top(
                  Icons.add_rounded,
                  'Selbst antippen',
                  stand == null ? null : _byHand,
                  black: !(stand?.signedIn ?? false),
                ),
              ],
            ),
          ),
          if (stand == null && _failed) LoadFailed(onRetry: _load),
          if (stand != null) ...[
            _here(stand),
            if (!_held && (_chips.any((c) => c.here) || _picked.isNotEmpty)) ...[_dishes(stand), ..._claude(stand)],
            _neverRow(),
          ],
        ],
      ],
    );
  }

  bool get _seen => _chips.any((c) => c.thing.seen);

  Widget _top(IconData mark, String word, VoidCallback? onPressed, {required bool black}) {
    final icon = Icon(mark, size: iconSize(context));
    return black
        ? FilledButton.icon(onPressed: onPressed, icon: icon, label: Text(word))
        : OutlinedButton.icon(onPressed: onPressed, icon: icon, label: Text(word));
  }

  // eigener Knoten, sonst liest TalkBack den Satz darunter als Überschrift mit
  Widget _part(String heading) =>
      Semantics(container: true, child: Heading(heading, padding: const EdgeInsets.only(top: 8)));

  Widget _wrap(List<Widget> chips) => Wrap(spacing: 8, runSpacing: 8, children: chips);

  Widget _here(_Stand stand) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final soft = type.bodyMedium!.copyWith(color: p.inkSoft);
    final read = [
      for (final c in _chips)
        if (!c.asked && c.thing.seen) c,
    ];
    final there = [
      for (final c in _chips)
        if (!c.asked && !c.thing.seen) c,
    ];
    final asked = [
      for (final c in _chips)
        if (c.asked) c,
    ];
    final now = _chips.where((c) => c.here).toList();
    final shown = _wide ? there : there.take(_chipsAtOnce);
    final urgent = [...now.where((c) => c.thing.first), ...now.where((c) => !c.thing.first)];
    return SectionCard(
      key: const ValueKey('da'),
      heading: _seen ? 'Das habe ich gesehen' : 'Das ist wohl da',
      children: [
        if (_photo case final photo?) ...[
          Semantics(
            container: true,
            liveRegion: true,
            child: Text(photo.count == 0 ? '$nothingSeen $tapAnyway' : seenText(photo.count), style: type.bodyLarge),
          ),
          if (photo.other) Text(fridgeOther, style: soft),
        ],
        if (read.isNotEmpty) _wrap([for (final c in read) _chip(c, stand.day)]),
        if (_seen && there.isNotEmpty) _part('Dazu wohl noch da'),
        if (_chips.isEmpty) Text(fridgeEmpty, style: type.bodyLarge!.copyWith(color: p.inkSoft)),
        if (there.isNotEmpty) _wrap([for (final c in shown) _chip(c, stand.day)]),
        if (!_wide && there.length > _chipsAtOnce) _wider('Alle ${there.length} zeigen'),
        if (asked.isNotEmpty) ...[
          _part('Noch da?'),
          for (final c in asked) ...[
            Align(alignment: Alignment.centerLeft, child: _chip(c, stand.day)),
            if (c.start?.here != Here.askFrozen)
              if (c.raw(stand.ideas) case final raw?) Text(rawText(c.thing.name, raw), style: type.bodyMedium),
          ],
        ],
        if (_adding || _chips.isEmpty) ...[
          KeyedSubtree(key: _addLine, child: _part('Noch etwas da?')),
          ..._addField(stand),
        ],
        if (now.isNotEmpty) ...[
          _part('Was soll zuerst weg?'),
          _wrap([
            for (final c in _wide ? urgent : urgent.take(_chipsAtOnce))
              PickChip(
                c.thing.name,
                mark: c.thing.first ? Icons.check_rounded : null,
                spoken: '${c.thing.name}, soll zuerst weg',
                selected: c.thing.first,
                onSelected: (on) => _set(c.thing.id, first: on),
              ),
          ]),
          if (!_wide && urgent.length > _chipsAtOnce && there.length <= _chipsAtOnce)
            _wider('Alle ${urgent.length} zeigen'),
          if (oldest(_chips) case final c?)
            Text('Am längsten da: ${c.thing.name}, ${boughtOn(c.home!.bought!, stand.day)}.', style: soft),
          Text(fridgeUnsure, style: type.bodyMedium),
        ],
        if (_held)
          FilledButton.icon(
            onPressed: now.isEmpty ? null : _showDishes,
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            icon: Icon(Icons.arrow_forward_rounded, size: iconSize(context)),
            label: const Text('Was geht damit?'),
          ),
      ],
    );
  }

  Widget _wider(String word) => Align(
    alignment: Alignment.centerLeft,
    child: TextButton.icon(
      onPressed: () => setState(() => _wide = true),
      style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
      icon: Icon(Icons.expand_more_rounded, size: iconSize(context)),
      label: Text(word),
    ),
  );

  Widget _chip(FridgeChip c, String day) {
    final label = c.label(day);
    return PickChip(
      label,
      mark: c.here ? Icons.check_rounded : null,
      spoken: '$label, ${c.here ? 'ist da' : 'ist nicht da'}',
      selected: c.here,
      onSelected: (on) => _set(c.thing.id, here: on),
    );
  }

  List<Widget> _addField(_Stand stand) {
    final typed = nameKey(name: _more.text);
    int starts(String name) => nameKey(name: name).startsWith(typed) ? 0 : 1;
    final matches = typed.isEmpty
        ? const <String>[]
        : ([
            for (final name in stand.known)
              if (nameKey(name: name).contains(typed) && !_chips.any((c) => c.here && sameFood(c.thing.name, name)))
                name,
          ]..sort((a, b) => starts(a) - starts(b))).take(4).toList();
    return [
      Row(
        children: [
          Expanded(
            child: Semantics(
              label: 'Noch etwas da',
              child: TextField(
                controller: _more,
                maxLength: 60,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(hintText: 'Etwas anderes', counterText: ''),
                // die Tastatur bleibt offen, meist kommt gleich das Nächste
                onEditingComplete: () => _take(_more.text),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Ist auch da',
            onPressed: typed.isEmpty ? null : () => _take(_more.text),
            icon: Icon(Icons.add_rounded, size: iconSize(context, 24)),
          ),
        ],
      ),
      if (matches.isNotEmpty)
        _wrap([for (final name in matches) MarkedChip(Icons.add_rounded, name, onPressed: () => _take(name))])
      else if (typed.isEmpty)
        AddChips(
          names: stand.offer,
          have: [
            for (final c in _chips)
              if (c.here) c.thing.name,
          ],
          onAdd: _add,
        ),
    ];
  }

  Widget _dishes(_Stand stand) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final most = _quiet ? 1 : _atOnce;
    final picks = _picked.values.where((picked) => !picked.fit.claude).toList();
    final open = [
      for (final fit in _fits)
        if (!_picked.containsKey(fit.id) && !_mine.containsValue(fit.id)) fit,
    ];
    final each = (most - picks.length).clamp(0, most);
    final pages = each == 0 ? 0 : (open.length / each).ceil();
    final rows = pages == 0 ? <FridgeFit>[] : open.skip(_page % pages * each).take(each).toList();
    _putBack(rows, picks);
    const edge = EdgeInsets.symmetric(horizontal: 16);
    return Panel(
      key: const ValueKey('geht'),
      padding: const EdgeInsets.only(top: 14, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: edge,
            child: Semantics(
              key: _dishesAt,
              container: true,
              header: true,
              child: Text('Das geht damit', style: cardTitle(context)),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
            child: EffortChips(
              at: _at,
              onPicked: (effort) {
                setState(() {
                  _effort = effort;
                  _page = 0;
                  _reckon();
                });
                unawaited(_countKcal());
              },
            ),
          ),
          if (stand.ready case final ready?) _ready(ready, stand.day),
          if (rows.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Text(_quiet ? fridgeQuiet : fridgeNothing, style: type.bodyLarge!.copyWith(color: p.inkSoft)),
            ),
          ..._rows(rows, stand.day),
          if (pages > 1)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16 - 12),
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => setState(() => _page++),
                  icon: Icon(Icons.refresh_rounded, size: iconSize(context)),
                  label: const Text('Andere', semanticsLabel: 'Andere Gerichte'),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // an ihrem alten Platz, sonst rutscht die Zeile unter dem Finger weg
  void _putBack(List<FridgeFit> rows, List<Picked> picks) {
    for (final picked in picks..sort((a, b) => a.at - b.at)) {
      rows.insert(picked.at.clamp(0, rows.length), picked.fit);
    }
  }

  List<Widget> _rows(List<FridgeFit> rows, String day) => [
    for (final (i, fit) in rows.indexed) ...[
      if (i > 0) const Divider(indent: 16, endIndent: 16),
      FridgeDishRow(
        key: ValueKey(fit.id),
        fit: fit,
        day: day,
        kcal: _kcal[fit.id],
        picked: _picked[fit.id],
        kept: _mine.containsKey(fit.id),
        onOpen: () => _open(fit),
        onPick: () => _pick(fit, i),
        onUndo: () => _unpick(_picked[fit.id]!),
        onList: () => _list(_picked[fit.id]!),
        onNoList: () => _asked(_picked[fit.id]!),
        onKeep: fit.claude ? () => _keep(fit) : null,
      ),
    ],
  ];

  List<Widget> _claude(_Stand stand) {
    final picks = _picked.values.where((picked) => picked.fit.claude).toList();
    final rows = [
      for (final fit in _ideas)
        if (!_picked.containsKey(fit.id)) fit,
    ];
    _putBack(rows, picks);
    return [
      if (rows.isNotEmpty)
        Panel(
          key: const ValueKey('ideen'),
          padding: const EdgeInsets.only(top: 14, bottom: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Semantics(
                  key: _ideasAt,
                  container: true,
                  header: true,
                  child: Text('Neue Ideen', style: cardTitle(context)),
                ),
              ),
              ..._rows(rows, stand.day),
            ],
          ),
        ),
      if (stand.signedIn && _chips.any((c) => c.here))
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 4, 12),
          child: Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: _askIdeas,
              icon: Icon(Icons.lightbulb_rounded, size: iconSize(context)),
              label: const Text('Neue Ideen holen'),
            ),
          ),
        ),
    ];
  }

  Widget _ready(Stashed ready, String day) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${isCooked(ready.item) ? 'Schon fertig' : 'Noch da'}: ${stashSpot(ready, day)}.',
          style: Theme.of(context).textTheme.bodyLarge,
        ),
        Transform.translate(
          offset: const Offset(-12, 0),
          child: TextButton.icon(
            onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => StashScreen(db: db))),
            icon: Icon(Icons.arrow_forward_rounded, size: iconSize(context)),
            label: Text('Ansehen', semanticsLabel: '${ready.item.name} ansehen'),
          ),
        ),
      ],
    ),
  );

  Widget _neverRow() => MergeSemantics(
    child: Semantics(
      button: true,
      child: Panel(
        onTap: _never,
        child: Row(
          children: [
            Expanded(child: Text(neverHeading, style: cardTitle(context))),
            Icon(Icons.chevron_right_rounded, color: Palette.of(context).inkSoft),
          ],
        ),
      ),
    ),
  );
}

List<DishPart> _needs(Map<String, DishIdeaEntry> entries) => [
  for (final MapEntry(key: id, value: idea) in entries.entries)
    for (final line in idea.ingredients)
      if (ingredientLine(line: line) case final part) DishPart(dishId: id, name: part.name, unit: part.unit),
];
