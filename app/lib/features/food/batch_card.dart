import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../cook/bells.dart';
import '../../data/cause.dart';
import '../../data/cook.dart';
import '../../data/db.dart';
import '../../data/never.dart';
import '../../data/stash.dart';
import '../../recipe/recipe_site.dart';
import '../../src/rust/api/batch.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../purchases/purchases.dart' show showUndo;
import '../shell/section_card.dart';
import '../stash/stash.dart' show eatReady, isCooked;
import '../today/today.dart' show Today, daysBefore, weekdayOf;
import 'batch.dart';
import 'batch_run_screen.dart';
import 'batch_screen.dart';
import 'batch_share_sheet.dart';
import 'meal_sheet.dart' show showMealSheet;
import 'scan_kit.dart';

typedef _Act = ({String word, Widget Function(BuildContext context) mark, FutureOr<void> Function() tap, bool soft});
typedef _Note = ({String text, List<_Act> acts});

class BatchCard extends StatefulWidget {
  const BatchCard({
    super.key,
    required this.db,
    required this.live,
    this.recipes = const WebRecipes(),
    this.scan,
    this.now = DateTime.now,
  });

  final AppDb db;
  final ValueListenable<Today?> live;
  final RecipeSite recipes;
  final ScanKit? scan;
  final DateTime Function() now;

  @override
  State<BatchCard> createState() => _BatchCardState();
}

class _BatchCardState extends State<BatchCard> {
  List<_Note>? _notes;
  List<TimedDish>? _timed;
  bool _busy = false;
  int _loads = 0;
  String? _day;
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.foodChanges.listen((_) => _load());
    _life = AppLifecycleListener(onResume: _load);
    widget.live.addListener(_newDay);
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    _life.dispose();
    widget.live.removeListener(_newDay);
    super.dispose();
  }

  void _newDay() {
    if (widget.live.value?.day != _day) _load();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final timed = _timed ?? await loadCookTimes();
      final day = await db.today();
      final notes = await _look(day, timed);
      if (!mounted || mine != _loads) return;
      setState(() {
        _timed = timed;
        _day = day;
        _notes = notes;
      });
    } catch (e) {
      // die Karte bleibt weg, der Rest von „Essen“ steht trotzdem da
      logCause('Karte zum Vorkochen nicht geladen', e);
    }
  }

  Future<List<_Note>> _look(String day, List<TimedDish> timed) async {
    final run = await db.cookRun();
    final started = run == null ? null : await db.cookDay(run.cookDayId);
    if (run != null && started != null) {
      final parts = await cookParts(db, started, timed);
      final stove = stoveOf(run, started, [for (final part in parts) part.dish]);
      if (stove == null) {
        return [
          (
            text: 'Das Rezept hat sich geändert, der Ablauf passt nicht mehr dazu.',
            acts: [_act('Ansehen', _icon(Icons.arrow_forward_rounded), () => openCookRun(context, db))],
          ),
        ];
      }
      // wer über die Tagesgrenze kocht, ist noch dabei
      final still = started.day == day || stove.waits.any((wait) => wait.leftMin(widget.now()) > 0);
      return [still ? await _running(stove, parts) : _leftOpen(started, parts, stove)];
    }
    final notes = await _eating(day, timed);
    if (await db.nextCook(day) case final row?) return [...notes, await _planned(row, day, timed)];
    if (notes.isNotEmpty) return notes;
    final dishes = await loadCookDishes(db, await db.dishesToSuggest(), timed);
    return [
      if (dishes.any((dish) => dish.ahead))
        (text: 'Einmal kochen, vier Tage essen.', acts: [_act('Gerichte aussuchen', _pot, _open)])
      else
        (
          text: 'Dafür braucht ein Gericht seine Schritte. Such dir eins aus den Vorschlägen aus.',
          acts: [_act('Vorschläge ansehen', _pot, _open)],
        ),
    ];
  }

  Future<_Note> _running(Stove stove, List<SharePart> parts) async {
    final plan = (await batchPlan(
      dishes: [for (final part in parts) part.dish.batch],
      underway: underway(stove, [for (final part in parts) part.dish], widget.now()),
    )).plan;
    final next = plan?.steps.where((step) => step.act != BatchAct.break_).firstOrNull;
    return (
      text: ['Du kochst gerade.', if (next != null) 'Als Nächstes: ${stepText(next, parts)}'].join(' '),
      acts: [_act('Weiter', _icon(Icons.arrow_forward_rounded), () => openCookRun(context, db))],
    );
  }

  // vom Vortag; der Topf zählt trotzdem für den Kochtag
  _Note _leftOpen(CookDayRow row, List<SharePart> parts, Stove stove) {
    final out = {
      for (final mark in stove.marks)
        if (mark.out) mark.dish,
    };
    return (
      text: 'Ist das Essen vom ${weekdayOf(row.day)} fertig geworden?',
      acts: [
        _act('Abfüllen', _icon(Icons.inventory_2_rounded), () async {
          final done = await shareOut(context, db, row, [
            for (final (i, part) in parts.indexed)
              if (!out.contains(i)) part,
          ], early: true);
          if (done == null || !mounted) return;
          _quiet();
          showUndo(context, done);
        }),
        _act('Hat nicht geklappt', _icon(Icons.close_rounded), () async {
          final undo = await db.stopCook(row);
          if (!mounted) return;
          _quiet();
          showUndo(context, (text: 'Ist in Ordnung. Der Kochtag ist abgehakt.', undo: undo));
        }, soft: true),
      ],
    );
  }

  void _quiet() =>
      CookScope.maybeOf(context)?.clear().catchError((Object e) => logCause('Alte Kochtimer nicht gelöscht', e));

  Future<_Note> _planned(CookDayRow row, String day, List<TimedDish> timed) async {
    final parts = await cookParts(db, row, timed);
    if (parts.isEmpty) {
      return (
        text: '${cookDayName(row.day, day)} wolltest du vorkochen. Den Gerichten fehlen aber die Schritte.',
        acts: [_act('Ansehen', _icon(Icons.arrow_forward_rounded), _open)],
      );
    }
    final plan = (await batchPlan(dishes: [for (final part in parts) part.dish.batch])).plan;
    return (
      text:
          '${cookDayName(row.day, day)}: ${and([for (final part in parts) part.dish.dish.name])}'
          '${plan == null ? '' : ', etwa ${rounded(plan.totalMin)}'}.',
      acts: [
        row.day == day ? _act('Anfangen', _pot, _open) : _act('Ansehen', _icon(Icons.arrow_forward_rounded), _open),
      ],
    );
  }

  // was es heute davon gibt, was morgen auftauen muss und was zu alt wird
  Future<List<_Note>> _eating(String day, List<TimedDish> timed) async {
    final row = await db.lastCooked(daysBefore(day, 7), day);
    if (row == null) return const [];
    final pots = {for (final pot in await db.potsLeft(row.day, day)) pot.id: pot};
    final frozen = {
      for (final s in (await db.stashedFood()).reversed)
        if (s.item.place == StashPlace.freezer && isCooked(s.item)) ?s.item.dishId: s.item,
    };
    final eaten = {
      for (final meal in await db.liveMeals())
        if (meal.day == day) ...[?meal.potId, ?meal.dishId],
    };
    final parts = await cookParts(db, row, timed);
    final picks = [for (final (:pick, :dish) in parts) pick.copyWith(kinds: pick.kinds ?? dish.kinds)];
    final eat = eatDays(row, picks);
    final notes = <_Note>[];
    String? thaw;
    for (final (i, pick) in picks.indexed) {
      final name = parts[i].dish.dish.name;
      final until = daysBefore(row.day, -keepFor(kinds: pick.kinds!).fridgeDays);
      final pot = pots[pick.pot];
      final fresh = pot != null && day.compareTo(until) <= 0;
      if (pot != null && !fresh) {
        notes.add((
          text: '$name ist vom ${weekdayOf(row.day)}. Wenn du unsicher bist, lieber weg damit.',
          acts: [_act('Topf ist leer', _icon(Icons.close_rounded), () => _empty(pot))],
        ));
      }
      final item = frozen[pick.dish];
      if (eat.contains((day: day, dish: pick.dish)) && !eaten.contains(pick.pot) && !eaten.contains(pick.dish)) {
        if (fresh) {
          notes.insert(0, (
            text:
                'Heute gibt es $name. Steht im Kühlschrank, '
                'am besten ${until == day ? 'heute essen' : 'bis ${dayWord(until, day)}'}.',
            acts: [
              _act(
                'Davon gegessen',
                _icon(Icons.add_rounded),
                () => showMealSheet(context, db, widget.live, rest: pot, scan: widget.scan),
              ),
            ],
          ));
        } else if (item != null) {
          notes.insert(0, (
            text: 'Heute gibt es $name aus dem Gefrierfach. Richtig heiß machen, auch in der Mitte.',
            acts: [
              _act('Davon gegessen', _icon(Icons.add_rounded), () => eatReady(context, db, item, dishId: pick.dish)),
            ],
          ));
        }
      }
      final tomorrow = daysBefore(day, -1);
      if (eat.contains((day: tomorrow, dish: pick.dish)) &&
          item != null &&
          (pot == null || tomorrow.compareTo(until) > 0)) {
        thaw = 'Für morgen: $name heute Abend in den Kühlschrank legen.';
      }
    }
    return [...notes, if (thaw != null) (text: thaw, acts: const [])];
  }

  Future<void> _empty(Pot pot) async {
    await db.deletePot(pot.id);
    if (mounted) snack(context, 'Topf ist leer: ${pot.name}', undo: () => db.deletePot(pot.id, deleted: false));
  }

  Future<void> _open() => openBatch(context, db, recipes: widget.recipes, scan: widget.scan);

  _Act _act(String word, Widget Function(BuildContext) mark, FutureOr<void> Function() tap, {bool soft = false}) =>
      (word: word, mark: mark, tap: () => _once(tap), soft: soft);

  Future<void> _once(FutureOr<void> Function() tap) async {
    if (_busy) return;
    _busy = true;
    try {
      await tap();
    } catch (e) {
      logCause('Vorkochen auf „Essen“ nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    } finally {
      _busy = false;
    }
  }

  Widget _pot(BuildContext context) => switch (Palette.of(context)) {
    final p => Symbol(Sym.pot, size: iconSize(context), ink: p.ink, spark: p.chip),
  };

  Widget Function(BuildContext) _icon(IconData sign) =>
      (context) => Icon(sign, size: iconSize(context));

  @override
  Widget build(BuildContext context) {
    final notes = _notes;
    if (notes == null) return const SizedBox.shrink();
    final type = Theme.of(context).textTheme;
    return SectionCard(
      heading: batchHeading,
      children: [
        for (final (:text, :acts) in notes)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(text, style: type.bodyLarge),
              if (acts.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final (:word, :mark, :tap, :soft) in acts)
                      if (soft)
                        TextButton.icon(onPressed: tap, icon: mark(context), label: Text(word))
                      else
                        OutlinedButton.icon(onPressed: tap, icon: mark(context), label: Text(word)),
                  ],
                ),
              ],
            ],
          ),
      ],
    );
  }
}
