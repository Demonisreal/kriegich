import 'dart:async';
import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/never.dart';
import '../../data/stash.dart';
import '../../src/rust/api/food.dart';
import '../../sync/api.dart' show MealResp, PlatePart;
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../shell/pick_time.dart';
import '../shell/suggestions.dart';
import '../stash/stash.dart' show eat, stashWhere;
import '../tasks/count_stepper.dart';
import '../today/today.dart';
import 'eat_sheet.dart';
import 'food.dart';
import 'kcal.dart';
import 'macros.dart';
import 'plate.dart';
import 'pot_screen.dart';
import 'scan_kit.dart';
import 'worth_sheet.dart' show FieldNote;

// so viele Chips, dass sie bei normaler Schrift ohne Scrollen hinpassen
const _shown = 8;

// from ist der Topf der Mahlzeit, auch wenn er leer, gelöscht oder zu alt für pots ist
typedef MealChoices = ({
  String day,
  List<Dish> dishes,
  // davon, was als Chip dasteht
  Set<String> fits,
  List<Pot> pots,
  List<Stashed> stash,
  FoodIdeas ideas,
  List<String> starters,
  Pot? from,
  bool kcal,
});

// ohne das Sheet, ein Tipp in „Heute“ reicht; dort steht dann genau eine Portion
Future<String> eatDish(AppDb db, Dish dish) => db.transaction(() async {
  final counting = kcalShown(await db.prefs());
  final recipe = counting ? await recipeFact(db, dish) : null;
  final kcal = estimate(recipe, 1, ShareKind.portion);
  return db.saveMeal(
    withMacros(
      MealsCompanion(
        day: Value(await db.today()),
        at: Value(DateTime.now()),
        name: Value(dish.name),
        dishId: Value(dish.id),
        share: Value(counting ? 1 : null),
        shareKind: Value(counting ? ShareKind.portion : null),
        kcalMin: Value(kcal?.min.round()),
        kcalMax: Value(kcal?.max.round()),
      ),
      estimateMacros(recipe, 1, ShareKind.portion),
    ),
  );
});

bool _opening = false;

// pot ist gerade gekocht, Rückgängig nimmt ihn mit weg; rest stand schon da
Future<void> showMealSheet(
  BuildContext context,
  AppDb db,
  ValueListenable<Today?> live, {
  Meal? meal,
  Dish? dish,
  Pot? pot,
  Pot? rest,
  ScanKit? scan,
}) async {
  // bis das Sheet da ist, träfe ein zweiter Tipp noch einmal den Knopf
  if (_opening) return;
  _opening = true;
  final MealChoices choices;
  final Plates? plates;
  try {
    // steht das Essen schon fest, gibt es nichts zu erkennen
    final open = meal == null && dish == null && pot == null && rest == null ? scan?.plates : null;
    plates = open != null && await open.account.signedIn() ? open : null;
    final day = await db.today();
    final ideas = await loadFoodIdeas();
    choices = (
      day: day,
      dishes: byUse(await db.liveDishes(), await db.liveMeals(), day),
      fits: {for (final d in await db.dishesToSuggest()) d.id},
      pots: await db.potsLeft(daysBefore(day, potDays + 1), day, also: meal?.potId),
      // beim Ändern hängt der Abzug schon an der Mahlzeit
      stash: meal == null ? await db.stashedFood() : const [],
      ideas: ideas,
      starters: (await db.ideasToSuggest(ideas)).starters(),
      from: meal?.potId == null ? pot ?? rest : await db.potRow(meal!.potId!),
      kcal: kcalShown(await db.prefs()),
    );
  } finally {
    _opening = false;
  }
  if (!context.mounted) return;
  final eaten = await showModalBottomSheet<_Eaten>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: modalMotion(context),
    builder: (_) => MealSheet(
      db: db,
      live: live,
      choices: choices,
      meal: meal,
      dish: dish,
      pot: pot ?? rest,
      scan: scan,
      plates: plates,
    ),
  );
  if (!context.mounted) return;
  if (eaten == null) {
    if (pot != null) snack(context, 'Gekocht: ${pot.name}', undo: () => db.deletePot(pot.id));
    return;
  }
  snack(
    context,
    eaten.text,
    undo: () async {
      await eaten.undo();
      if (pot != null) await db.deletePot(pot.id);
    },
  );
}

typedef _Eaten = ({String text, Future<void> Function() undo});

class MealSheet extends StatefulWidget {
  const MealSheet({
    super.key,
    required this.db,
    required this.live,
    required this.choices,
    this.meal,
    this.dish,
    this.pot,
    this.scan,
    this.plates,
  });

  final AppDb db;
  final ValueListenable<Today?> live;
  final MealChoices choices;
  // zum Ändern
  final Meal? meal;
  final Dish? dish;
  final Pot? pot;
  final ScanKit? scan;
  // null: ohne Server oder nicht angemeldet, dann fehlt „Foto“
  final Plates? plates;

  @override
  State<MealSheet> createState() => _MealSheetState();
}

// ein Feld für Mikas eigene Zahl; leer gilt, was Rezept oder Foto sagen
class _Own {
  final field = TextEditingController();
  // so stand sie beim Öffnen da, sie gehört zu dieser Speise
  String was = '';
  // nicht Mika hat das Feld geleert, dann darf sie zurück
  bool setAside = false;
  // die Menge, zu der sie gehört
  late (ShareKind, double?) at;

  void take(String text, (ShareKind, double?) amount) {
    field.text = text;
    at = amount;
  }

  void follow({required bool same}) {
    if (was.isEmpty) return;
    if (same) {
      if (setAside && field.text.isEmpty) field.text = was;
      setAside = false;
    } else if (field.text == was) {
      field.clear();
      setAside = true;
    }
  }
}

class _MealSheetState extends State<MealSheet> {
  late final _name = TextEditingController(text: widget.meal?.name ?? widget.pot?.name ?? widget.dish?.name ?? '');
  late var _dishId = widget.meal?.dishId ?? widget.pot?.dishId ?? widget.dish?.id;
  late var _potId = widget.meal?.potId ?? widget.pot?.id;
  // so hieß, was ausgewählt ist; ein anderer Text hebt die Auswahl auf
  late var _picked = _dishId == null && _potId == null ? '' : _name.text;
  // null heißt „Heute“ und wird erst beim Speichern zum Tag
  late String? _day = widget.meal?.day;
  // in halben Portionen
  late var _halves = switch (widget.meal) {
    null => widget.pot == null && widget.dish == null ? null : 2,
    final m => m.share == null || _kind != ShareKind.portion ? null : (m.share! * 2).round(),
  };
  late var _kind = widget.meal?.shareKind ?? ShareKind.portion;
  // von Mika gewählt, auch geleert; dann ändert kein Foto sie mehr
  bool _ownShare = false;
  late double? _part = widget.meal?.shareKind == ShareKind.fraction ? widget.meal!.share : null;
  late final _percent = TextEditingController(text: _part == null ? null : _round(_part!));
  late final _grams = TextEditingController(
    text: widget.meal?.shareKind == ShareKind.grams && widget.meal!.share != null
        ? plainNumber(widget.meal!.share!)
        : null,
  );
  final _ownKcal = _Own();
  // ob die gespeicherten Kalorien aus dem Rezept stammen; null, bis es gelesen ist
  bool? _guessed;
  final _ownGrams = [_Own(), _Own(), _Own()];
  late final _stored = storedGrams(widget.meal);
  // wie _guessed, je Wert
  final _gramsGuessed = <bool?>[null, null, null];
  bool _gramsOpen = false;
  bool _sameName = true;
  late final _pots = {
    for (final p in [...widget.choices.pots, ?widget.choices.from]) p.id: p,
  };
  // was das Foto vorschlägt, gilt, solange der Name dazu passt
  ({String name, Pot? pot, double? share})? _found;
  // „Anderes Gericht wählen“ ist aufgeklappt
  bool _others = false;
  // vom Foto geschätzt; Topf, Rezept und eigene Zahl gehen vor
  KcalRange? _guess;
  MacroRanges _guessGrams = const MacroRanges();
  List<PlatePart> _guessParts = const [];
  // zum gewählten Gericht, solange kein Topf gewählt ist
  PotFact? _recipe;
  late var _liked = widget.meal?.liked;
  bool _wholeStash = false;
  bool _busy = false;
  bool _failed = false;
  // der zweite Tipp auf den Knopf davor träfe sonst einen Chip oder „Speichern“
  bool _settling = true;
  late final Timer _settled;
  late String _start;

  AppDb get db => widget.db;

  TextEditingController get _kcal => _ownKcal.field;

  List<TextEditingController> get _gramFields => [for (final own in _ownGrams) own.field];

  String get _today => widget.live.value?.day ?? widget.choices.day;

  @override
  void initState() {
    super.initState();
    _start = _shape();
    for (final own in [_ownKcal, ..._ownGrams]) {
      own.at = (_kind, _share);
    }
    if (_counts) _firstKcal();
    _settled = Timer(const Duration(milliseconds: 400), () => _settling = false);
    _name.addListener(_typed);
    widget.live.addListener(_newDay);
  }

  @override
  void dispose() {
    _settled.cancel();
    widget.live.removeListener(_newDay);
    for (final field in [_name, _percent, _grams, _kcal, ..._gramFields]) {
      field.dispose();
    }
    super.dispose();
  }

  String _shape() => [
    _name.text.trim(),
    _dishId,
    _potId,
    _day,
    _kind,
    _halves,
    _part,
    _grams.text,
    _liked,
    for (final own in [_ownKcal, ..._ownGrams]) own.field.text,
  ].join('\n');

  static String _round(double part) => plainNumber((part * 100).roundToDouble());

  double? get _share => switch (_kind) {
    ShareKind.portion => _halves == null ? null : _halves! / 2,
    ShareKind.fraction => _part,
    ShareKind.grams => numberIn(_grams.text),
  };

  // ein leeres Feld heißt „weiß ich nicht“, Unsinn darin sperrt „Speichern“
  bool get _fits {
    final share = _share;
    final typed = switch (_kind) {
      ShareKind.portion => '',
      ShareKind.fraction => _percent.text,
      ShareKind.grams => _grams.text,
    };
    if (typed.trim().isNotEmpty && (share == null || share <= 0)) return false;
    if (_kind == ShareKind.grams && (share ?? 0) > maxGrams) return false;
    if (_potId != null) return true;
    if (!readable(_gramFields, most: maxGrams)) return false;
    if (_kcal.text.trim().isEmpty) return true;
    final own = numberIn(_kcal.text);
    return own != null && own <= maxKcal;
  }

  KcalRange? get _estimate {
    if (_potId case final id?) {
      final pot = _pots[id];
      final share = _share;
      return pot == null || share == null ? null : mealKcal(pot: potFact(pot), share: share, kind: _kind).range;
    }
    return estimate(_recipe, _share, _kind);
  }

  // ausgeschaltet nur für Mahlzeiten, an denen schon Kalorien stehen
  bool get _counts => widget.choices.kcal || _rated;

  bool get _rated => widget.meal?.kcalMin != null || _stored.any((ends) => ends.$1 != null);

  // passt sie nicht zum Rezept, ist es Mikas eigene; sie ändert sich nur, wenn er es will
  Future<void> _firstKcal() async {
    await _readRecipe();
    final meal = widget.meal;
    if (!mounted || meal == null) return;
    _firstGrams();
    if (meal.kcalMin == null) return;
    final fresh = _estimate;
    setState(() => _guessed = fresh?.min.round() == meal.kcalMin && fresh?.max.round() == meal.kcalMax);
    if (_guessed! || meal.kcalMin != meal.kcalMax || _kcal.text.isNotEmpty) return;
    _kcal.text = _ownKcal.was = '${meal.kcalMin}';
    setState(() => _start = _shape());
  }

  void _firstGrams() {
    if (_potId != null) return;
    final fresh = rangesOf(estimateMacros(_recipe, _share, _kind));
    for (final (i, (min, max)) in _stored.indexed) {
      if (min == null) continue;
      final guessed = _gramsGuessed[i] = switch (fresh[i]) {
        final range? => tenth(range.min) == min && tenth(range.max) == max,
        null => false,
      };
      final own = _ownGrams[i];
      if (!guessed && min == max && own.field.text.isEmpty) own.field.text = own.was = shownGrams(min);
    }
    setState(() {
      if (_ownGrams.every((own) => own.was.isEmpty)) return;
      _gramsOpen = true;
      _start = _shape();
    });
  }

  // je Wert: was Mika tippt, dann das Gespeicherte wie bei _keeps, das Rezept, das Foto
  MacroRanges _macros(MacroRanges fresh) {
    final same = widget.meal != null && sameFood(_name.text, widget.meal!.name);
    final (read, seen) = (rangesOf(fresh), rangesOf(_guessGrams));
    return rangesFrom([
      for (final (i, (min, max)) in _stored.indexed)
        if (numberIn(_ownGrams[i].field.text) case final own?)
          exactly(own)
        else if (min != null &&
            same &&
            switch (_gramsGuessed[i]) {
              null => true,
              true => _sameAmount || read[i] == null,
              false => min != max,
            })
          KcalRange(min: min, max: max!, atLeast: false)
        else
          read[i] ?? seen[i],
    ]);
  }

  Future<void> _readRecipe() async {
    final dish = widget.choices.dishes.where((d) => d.id == _dishId).firstOrNull;
    final recipe = dish == null || !_counts ? null : await recipeFact(db, dish, hidden: true);
    if (mounted && dish?.id == _dishId) _change(() => _recipe = recipe);
  }

  bool get _sameAmount {
    final meal = widget.meal!;
    return _share == meal.share && (_share == null || _kind == (meal.shareKind ?? ShareKind.portion));
  }

  // was gespeichert ist und in keinem Feld steht: die eigene Spanne immer, eine Schätzung nur bis zur nächsten
  bool _keeps(KcalRange? fresh) {
    final meal = widget.meal;
    if (meal?.kcalMin == null || _potId != null || _kcal.text.trim().isNotEmpty) return false;
    if (!sameFood(_name.text, meal!.name)) return false;
    return switch (_guessed) {
      null => true,
      true => _sameAmount || fresh == null,
      false => meal.kcalMin != meal.kcalMax,
    };
  }

  // Mikas Zahlen waren für eine andere Menge, das Rezept ergäbe jetzt das hier
  ({KcalRange? kcal, List<KcalRange?> grams})? get _offer {
    if (_potId != null) return null;
    final now = (_kind, _share);
    final fresh = _ownKcal.at == now ? null : _estimate;
    final own = numberIn(_kcal.text)?.round();
    final kept = fresh != null && (own == null ? _guessed == false && _keeps(fresh) : own != fresh.min.round());
    final grams = [
      for (final (i, read) in rangesOf(estimateMacros(_recipe, _share, _kind)).indexed)
        read != null && _ownGrams[i].at != now && _keepsGrams(i, read) ? read : null,
    ];
    if (!kept && grams.nonNulls.isEmpty) return null;
    return (kcal: kept ? fresh : null, grams: grams);
  }

  bool _keepsGrams(int i, KcalRange read) {
    if (numberIn(_ownGrams[i].field.text) case final own?) return own != tenth(read.min);
    final (min, max) = _stored[i];
    return _gramsGuessed[i] == false && min != max && sameFood(_name.text, widget.meal!.name);
  }

  void _take(KcalRange? kcal, List<KcalRange?> grams) => setState(() {
    if (kcal != null) _ownKcal.take('${kcal.min.round()}', (_kind, _share));
    for (final (i, read) in grams.indexed) {
      if (read != null) _ownGrams[i].take(shownGrams(tenth(read.min)), (_kind, _share));
    }
    _gramsOpen |= grams.nonNulls.isNotEmpty;
  });

  void _change(VoidCallback set) => setState(() {
    set();
    final all = [_ownKcal, ..._ownGrams];
    if (all.every((own) => own.was.isEmpty)) return;
    final same = sameFood(_name.text, widget.meal!.name);
    if (same == _sameName) return;
    _sameName = same;
    for (final own in all) {
      own.follow(same: same);
    }
  });

  void _changeShare(VoidCallback set) {
    _ownShare = true;
    _change(set);
  }

  void _newDay() => setState(() {});

  void _typed() {
    _change(() {
      if (sameFood(_name.text, _picked)) return;
      final meal = widget.meal;
      final back = meal != null && sameFood(_name.text, meal.name);
      final dish = widget.choices.dishes.where((d) => sameFood(d.name, _name.text)).firstOrNull;
      _dishId = (back ? meal.dishId : null) ?? dish?.id;
      _potId = back && !_tooEarly(widget.choices.from, _day) ? meal.potId : null;
      _picked = _dishId == null && _potId == null ? '' : _name.text;
      _recipe = null;
    });
    if (_recipe == null && _dishId != null) _readRecipe();
  }

  void _suggest(MealResp seen, Pot? pot) {
    if (_busy) return;
    final counting = widget.choices.kcal;
    final name = pot?.name ?? seen.name.characters.take(80).toString();
    // beim Warten auf „Gestern“ gestellt
    if (_tooEarly(pot, _day)) pot = null;
    final share = switch (seen.portions) {
      final n? when counting && pot != null && !_ownShare => (n * 2).round().clamp(1, 20) / 2,
      _ => null,
    };
    if (!_ownShare) {
      _kind = ShareKind.portion;
      _halves = share != null
          ? (share * 2).round()
          : counting && pot != null
          ? 2
          : null;
    }
    if (pot != null) {
      _choose(name, dish: pot.dishId, pot: pot.id, share: false);
    } else {
      _drop();
      _name.text = name;
    }
    setState(() {
      _found = (name: name, pot: pot, share: share);
      _others = false;
      _guess = switch (seen) {
        MealResp(:final kcalLow?, :final kcalHigh?) when counting && pot == null => photoRange(
          low: kcalLow,
          high: kcalHigh,
        ),
        _ => null,
      };
      _guessGrams = !counting || pot != null
          ? const MacroRanges()
          : rangesFrom([
              for (final span in [seen.protein, seen.fat, seen.carbs])
                span == null ? null : photoGrams(low: span.low, high: span.high),
            ]);
      _guessParts = seen.parts;
    });
  }

  String? get _said {
    final found = _found;
    if (found == null || !sameFood(_name.text, found.name)) return null;
    if (found.pot case final pot?) {
      final share = found.share;
      return 'Sieht nach ${potName(pot, _today)} aus${share == null ? '' : ', etwa ${portions(share)}'}.';
    }
    final kcal = kcalText(_rough);
    return 'Sieht nach ${found.name} aus${kcal == null ? '' : ': $kcal, geschätzt'}.';
  }

  static String _partText(PlatePart part) => [
    if (part.count case final count? when count > 1) '$count\u00a0× ${part.name}' else part.name,
    '${thousands(part.grams)}\u00a0g',
    '${thousands(part.kcal)}\u00a0kcal',
  ].join(', ');

  // die Schätzung vom Foto, solange nichts Besseres da ist
  KcalRange? get _rough => _potId != null || numberIn(_kcal.text) != null || _estimate != null ? null : _guess;

  // was nach dem Hinweis verschickt werden darf, auch wenn für gestern eingetragen wird
  List<Pot> get _sentPots {
    final from = daysBefore(_today, potDays);
    return _left.where((p) => p.day.compareTo(from) >= 0).take(maxSentPots).toList();
  }

  // share: ohne Angabe gilt eine Portion
  void _choose(String name, {String? dish, String? pot, bool share = true}) {
    _forgetGuess();
    _picked = name;
    _dishId = dish;
    _potId = pot;
    // nach der Auswahl gesetzt, sonst hebt _typed sie gleich wieder auf
    _name.value = TextEditingValue(
      text: name,
      selection: TextSelection.collapsed(offset: name.length),
    );
    FocusScope.of(context).unfocus();
    _change(() {
      if (share) _halves ??= 2;
    });
    _readRecipe();
  }

  void _forgetGuess() {
    _guess = null;
    _guessGrams = const MacroRanges();
    _guessParts = const [];
  }

  void _drop() {
    _picked = '';
    _dishId = null;
    _potId = null;
    _name.clear();
    _change(() => _recipe = null);
  }

  void _setDay(String? day) => _change(() {
    _day = day;
    if (_tooEarly(_pots[_potId], day)) _potId = null;
  });

  // aus einem Topf von heute gab es gestern noch nichts
  static bool _tooEarly(Pot? pot, String? day) => pot != null && day != null && day.compareTo(pot.day) < 0;

  Future<void> _otherDay() async {
    final picked = await pickDate(
      context,
      from: DateTime.parse(_day ?? _today),
      first: DateTime.parse('2020-01-01'),
      last: DateTime.parse(_today),
      help: 'Gegessen am',
    );
    if (picked != null) _setDay(picked.toIso8601String().substring(0, 10));
  }

  // scheitert es, bleibt alles stehen und der nächste Tipp versucht es noch mal
  Future<void> _finish(Future<_Eaten> Function() write) async {
    if (_busy || _settling) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final eaten = await db.transaction(write);
      if (mounted) closeRoute(context, eaten);
    } catch (e) {
      logCause('Mahlzeit nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  Future<void> _save() => _finish(() async {
    final meal = widget.meal;
    final typed = _name.text.trim();
    // ein getipptes Gericht soll genauso zählen wie ein angetipptes
    final dish = widget.choices.dishes.where((d) => d.id == _dishId || sameFood(d.name, typed)).firstOrNull;
    final idea = _dishId == null && dish == null && sameFood(_picked, typed) ? widget.choices.ideas.named(typed) : null;
    final made = idea == null ? null : await addIdea(db, idea);
    final day = _day ?? await db.today();
    final share = _share;
    final dishId = _dishId ?? dish?.id ?? made;
    final worth = await _worth(dishId, share);
    final id = await db.saveMeal(
      worth.copyWith(
        id: meal == null ? const Value.absent() : Value(meal.id),
        day: Value(day),
        at: Value(
          meal != null && day == meal.day
              ? meal.at
              : _day == null
              ? DateTime.now()
              : null,
        ),
        name: Value(dish != null && sameFood(dish.name, typed) ? dish.name : typed),
        dishId: Value(dishId),
        potId: Value(_potId),
        share: Value(share),
        shareKind: Value(share == null ? null : _kind),
        liked: Value(_liked),
      ),
    );
    return (
      text: meal == null ? 'Eingetragen: $typed' : 'Geändert: $typed',
      undo: () async {
        await (meal == null ? db.deleteMeal(id) : db.saveMeal(meal.toCompanion(false)));
        if (made != null) await db.deleteDish(made);
      },
    );
  });

  Future<void> _eatStashed(Stashed s) => _finish(
    () => eat(
      db,
      s.item,
      day: _day,
      share: _kind == ShareKind.portion ? (_halves ?? 2) / 2 : 1,
      liked: _liked,
      kcal: numberIn(_kcal.text)?.round(),
      macros: gramsFrom(_gramFields),
    ),
  );

  // leer heißt: saveMeal entscheidet, ob die alten Werte noch passen
  Future<MealsCompanion> _worth(String? dishId, double? share) async {
    final meal = widget.meal;
    if (_potId != null) return const MealsCompanion();
    // ausgeschaltet kommt nichts dazu, und zu einem anderen Essen passt die alte Zahl nicht
    if (!widget.choices.kcal && !(_rated && sameFood(_name.text, meal!.name))) return const MealsCompanion();
    // der Tipp auf einen Chip speichert, bevor das Rezept gelesen ist
    final recipe = dishId == null ? null : await recipeFact(db, await db.dish(dishId), hidden: true);
    final fresh = estimate(recipe, share, _kind);
    final kcal = fresh ?? _guess;
    final (min, max) = switch (numberIn(_kcal.text)?.round()) {
      final own? => (own, own),
      null when _keeps(fresh) => (meal!.kcalMin, meal.kcalMax),
      null => (kcal?.min.round(), kcal?.max.round()),
    };
    return withMacros(
      MealsCompanion(kcalMin: Value(min), kcalMax: Value(max)),
      _macros(estimateMacros(recipe, share, _kind)),
    );
  }

  // die Packung ist eine eigene Mahlzeit, Getipptes ginge dabei verloren
  Future<void> _scan(ScanKit kit) async {
    if (_busy || _settling) return;
    setState(() => _busy = true);
    final typed = [_name, _kcal, ..._gramFields].any((f) => f.text.trim().isNotEmpty);
    final eaten = typed && !await askDiscard(context) || !mounted
        ? null
        : await eatPack(context, db, kit, day: _day, liked: _liked);
    if (!mounted) return;
    setState(() => _busy = false);
    if (eaten != null) closeRoute(context, eaten);
  }

  Future<void> _delete() => _finish(() async {
    final meal = widget.meal!;
    await db.deleteMeal(meal.id);
    return (text: 'Gelöscht: ${meal.name}', undo: () => db.deleteMeal(meal.id, deleted: false));
  });

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final cooked = widget.pot != null;
    // bleibt auch bei anderem Namen so, sonst spränge das Feld beim Tippen weg
    final seen = _found != null && _found!.pot == null;
    return FormSheet(
      changed: _shape() != _start,
      busy: _busy,
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: _name.text.trim().isEmpty || _busy || !_fits ? null : _save,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Speichern'),
      ),
      children: [
        Semantics(
          header: true,
          child: Text(
            cooked
                ? 'Wie viel hast du gegessen?'
                : widget.meal == null
                ? 'Eintragen'
                : 'Mahlzeit ändern',
            style: type.headlineSmall,
          ),
        ),
        if (cooked)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(widget.pot!.name, style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft)),
          )
        else ...[
          if (widget.plates case final plates?)
            PlateLine(
              db: db,
              plates: plates,
              pots: () => _sentPots,
              name: _name,
              locked: () => _busy || _settling,
              said: _said,
              under: seen
                  ? [const Heading('Was gab es?'), ..._naming(), ..._amount(), if (widget.choices.kcal) ..._worthNow()]
                  : const [],
              onFound: _suggest,
            ),
          if (widget.scan case final kit? when !seen && widget.meal == null && widget.dish == null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : () => _scan(kit),
                  icon: Icon(Icons.qr_code_scanner_rounded, size: iconSize(context)),
                  label: const Text('Packung scannen'),
                ),
              ),
            ),
          if (seen && !_others)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: () => setState(() => _others = true),
                  icon: Icon(Icons.expand_more_rounded, size: iconSize(context)),
                  label: const Text('Anderes Gericht wählen'),
                ),
              ),
            ),
          if (seen && _others) ...[..._fromStash(), const Heading('Anderes Gericht'), _names()],
          const Heading('Wann?'),
          _days(),
          if (!seen) ...[
            ..._fromStash(),
            const Heading('Was gab es?'),
            _names(),
            const SizedBox(height: 12),
            ..._naming(),
          ],
        ],
        if (!seen) ..._amount(),
        if (widget.choices.kcal) ...[if (!seen) ..._worthNow(), ..._ownWorth()],
        const Heading('Wie war es?'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final MapEntry(key: liked, value: label) in likedLabels.entries)
              PickChip(
                label,
                selected: _liked == liked,
                onSelected: (on) => setState(() => _liked = on ? liked : null),
              ),
          ],
        ),
        if (widget.meal != null) ...[
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy ? null : _delete,
              style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
              icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
              label: const Text('Löschen'),
            ),
          ),
        ],
      ],
    );
  }

  List<Widget> _naming() => [
    Semantics(
      label: 'Was gab es?',
      child: TextField(
        controller: _name,
        maxLength: 80,
        textCapitalization: TextCapitalization.sentences,
        textInputAction: TextInputAction.done,
        decoration: const InputDecoration(hintText: 'Ein Wort reicht', counterText: ''),
      ),
    ),
    if (_stash.any((s) => sameFood(s.item.name, _name.text)))
      const Padding(
        padding: EdgeInsets.only(top: 8),
        child: Text('Liegt auch im Vorrat. „Speichern“ zieht dort nichts ab.'),
      ),
  ];

  List<Widget> _amount() {
    final stepper = ClearableStepper(
      label: 'Portionen',
      count: _halves,
      min: 1,
      max: 20,
      start: 2,
      text: (n) => portions(n / 2),
      lessTip: 'Eine halbe Portion weniger',
      moreTip: 'Eine halbe Portion mehr',
      onChanged: (n) => _changeShare(() => _halves = n),
    );
    // ein Teil vom Topf braucht einen; was schon so dasteht, muss trotzdem lesbar bleiben
    if (!(widget.choices.kcal && _potId != null) &&
        _kind == ShareKind.portion &&
        (widget.meal?.shareKind ?? ShareKind.portion) == ShareKind.portion) {
      return [const Heading('Portionen'), stepper];
    }
    return [
      const Heading('Wie viel?'),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final (kind, word) in const [
            (ShareKind.portion, 'Portionen'),
            (ShareKind.fraction, 'Anteil'),
            (ShareKind.grams, 'Gramm'),
          ])
            PickChip(word, selected: _kind == kind, onSelected: (_) => _changeShare(() => _kind = kind)),
        ],
      ),
      const SizedBox(height: 12),
      ...switch (_kind) {
        ShareKind.portion => [stepper],
        ShareKind.fraction => [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (part, word) in fractions)
                PickChip(
                  word,
                  selected: _part != null && sameShare(_part!, part),
                  onSelected: (on) {
                    _percent.text = on ? _round(part) : '';
                    _changeShare(() => _part = on ? part : null);
                  },
                ),
            ],
          ),
          const Heading('Oder in Prozent'),
          _number('Anteil in Prozent', _percent, 'z. B. 30', (text) {
            _ownShare = true;
            final percent = numberIn(text);
            _part = percent == null || percent > 100 ? null : percent / 100;
          }),
        ],
        ShareKind.grams => [_number('Gegessen in Gramm', _grams, 'z. B. 300', (_) => _ownShare = true)],
      },
    ];
  }

  static String _listed(List<String> parts) =>
      parts.length < 2 ? parts.join() : '${parts.take(parts.length - 1).join(', ')} und ${parts.last}';

  Widget _number(String label, TextEditingController field, String hint, ValueChanged<String> typed) => Semantics(
    label: label,
    child: TextField(
      controller: field,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      textInputAction: TextInputAction.done,
      decoration: InputDecoration(hintText: hint),
      onChanged: (text) => _change(() => typed(text)),
    ),
  );

  List<Widget> _worthNow() {
    final pot = _pots[_potId];
    final kcal = numberIn(_kcal.text) != null && pot == null
        ? null
        : _keeps(_estimate)
        ? KcalRange(min: widget.meal!.kcalMin!.toDouble(), max: widget.meal!.kcalMax!.toDouble(), atLeast: false)
        : _estimate;
    final share = _share;
    final grams = pot == null
        ? _macros(estimateMacros(_recipe, share, _kind))
        : share == null
        ? const MacroRanges()
        : mealMacros(pot: potFact(pot), share: share, kind: _kind);
    return [
      if (numberIn(_kcal.text) case final own? when _found != null && pot == null)
        FieldNote('Deine Zahl: ${thousands(own.round())}\u00a0kcal.'),
      if (kcalText(kcal) case final text?) FieldNote('Ergibt $text.'),
      if (kcalText(_rough) case final text?) FieldNote('Nach dem Foto $text, eher zu hoch geschätzt.'),
      if (_rough != null)
        for (final part in _guessParts)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(_partText(part), style: Theme.of(context).textTheme.bodyMedium),
          ),
      if (rangeLine(grams) case final text?)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(text, style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
        ),
      if (_rough != null || (pot == null && _guessGrams != const MacroRanges()))
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _busy ? null : () => setState(_forgetGuess),
            style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
            icon: Icon(Icons.close_rounded, size: iconSize(context)),
            label: const Text('Schätzung weglassen'),
          ),
        ),
    ];
  }

  List<Widget> _ownWorth() {
    final pot = _pots[_potId];
    return [
      if (pot != null) ...[
        if (_kind == ShareKind.grams && pot.weightG == null) ...[
          const FieldNote('Dafür fehlt noch das Gewicht vom Topf.'),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: _busy ? null : () => _weigh(pot),
              icon: Icon(Icons.scale_rounded, size: iconSize(context)),
              label: const Text('Gewicht eintragen'),
            ),
          ),
        ],
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _busy ? null : () => _openPot(pot),
            style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
            icon: Icon(Icons.scale_rounded, size: iconSize(context)),
            label: const Text('Kalorien im Topf'),
          ),
        ),
      ] else ...[
        const Heading('Kalorien der ganzen Mahlzeit'),
        _number('Kalorien der ganzen Mahlzeit', _kcal, 'Nur wenn du es weißt', (_) => _ownKcal.at = (_kind, _share)),
        if (_offer case (:final kcal, :final grams)?) ...[
          FieldNote('Nach dem Rezept sind es bei dieser Menge ${_listed([?kcalText(kcal), ...gramsEach(grams)])}.'),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: _busy ? null : () => _take(kcal, grams),
              icon: Icon(Icons.calculate_rounded, size: iconSize(context)),
              label: const Text('Schätzung nehmen'),
            ),
          ),
        ],
        const SizedBox(height: 12),
        if (_gramsOpen) ...[
          const Heading('Eiweiß, Fett und Kohlenhydrate der ganzen Mahlzeit', padding: EdgeInsets.only(bottom: 8)),
          MacroFields(
            fields: _gramFields,
            of: 'in der ganzen Mahlzeit',
            onChanged: (i) => _change(() => _ownGrams[i].at = (_kind, _share)),
          ),
        ] else
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: _busy ? null : () => setState(() => _gramsOpen = true),
              icon: Icon(Icons.add_rounded, size: iconSize(context)),
              label: const Text('Eiweiß, Fett, Kohlenhydrate'),
            ),
          ),
      ],
    ];
  }

  Future<void> _weigh(Pot pot) async {
    if (await askPotWeight(context, db, pot) != null) await _readPot(pot.id);
  }

  Future<void> _openPot(Pot pot) async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => PotScreen(db: db, live: widget.live, pot: pot, scan: widget.scan),
      ),
    );
    await _readPot(pot.id);
  }

  Future<void> _readPot(String id) async {
    final pot = await db.potRow(id);
    if (mounted) setState(() => _pots[id] = pot);
  }

  Widget _days() {
    final yesterday = daysBefore(_today, 1);
    final day = _day == _today ? null : _day;
    final other = day != null && day != yesterday;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        PickChip('Heute', selected: day == null, onSelected: (_) => _setDay(null)),
        PickChip('Gestern', selected: day == yesterday, onSelected: (_) => _setDay(daysBefore(_today, 1))),
        // auch ausgewählt noch antippbar, sonst ließe sich der Tag nicht ändern
        PickChip(other ? dateLabel(day) : 'Anderer Tag', selected: other, onSelected: (_) => _otherDay()),
      ],
    );
  }

  // was erst später eingelagert wurde, gab es an dem Tag noch nicht
  List<Stashed> get _stash => [
    for (final s in widget.choices.stash)
      if (s.since.compareTo(_day ?? _today) <= 0) s,
  ];

  List<Widget> _fromStash() {
    final all = _stash;
    if (all.isEmpty) return const [];
    return [
      const Heading('Aus dem Vorrat, wird abgezogen'),
      Wrap(
        key: const ValueKey('vorrat'),
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final s in _wholeStash ? all : all.take(_shown))
            if ('${s.item.name}, ${stashWhere(s)}' case final label)
              MarkedChip(
                Icons.add_rounded,
                label,
                spoken: '$label, eintragen',
                // der Ort steht hinten und darf nicht wegfallen
                maxLines: 8,
                onPressed: () {
                  if (!_busy && !_settling && _fits) _eatStashed(s);
                },
              ),
        ],
      ),
      if (!_wholeStash && all.length > _shown)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => setState(() => _wholeStash = true),
            style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
            icon: Icon(Icons.expand_more_rounded, size: iconSize(context)),
            label: const Text('Alles aus dem Vorrat'),
          ),
        ),
    ];
  }

  // die neuesten zuerst
  List<Pot> get _left {
    final day = _day ?? _today;
    final from = daysBefore(day, potDays);
    return [
      for (final p in widget.choices.pots)
        if (p.day.compareTo(from) >= 0 && p.day.compareTo(day) <= 0) p,
    ];
  }

  Widget _names() {
    final (day: _, :dishes, :fits, pots: _, stash: _, ideas: _, :starters, from: _, kcal: _) = widget.choices;
    final left = _left;
    final plain = [
      for (final d in dishes)
        if ((fits.contains(d.id) || d.id == _dishId) && !left.any((p) => p.dishId == d.id)) d,
    ].take(_shown);
    final more = [
      for (final name in starters)
        if (!dishes.any((d) => sameFood(d.name, name))) name,
    ].take(max(0, _shown - left.length - plain.length));
    // neu reicht ein Tipp zum Eintragen; beim Ändern wird nur ausgewählt
    Widget chip(String label, bool on, VoidCallback choose) => widget.meal == null
        ? MarkedChip(
            Icons.add_rounded,
            label,
            spoken: '$label eintragen',
            onPressed: () {
              if (_busy || _settling || !_fits) return;
              choose();
              _save();
            },
          )
        : PickChip(label, selected: on, onSelected: (on) => on ? choose() : _drop());
    return Wrap(
      key: const ValueKey('auswahl'),
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final p in left)
          chip(potName(p, _today), _potId == p.id, () => _choose(p.name, dish: p.dishId, pot: p.id)),
        for (final d in plain) chip(d.name, _dishId == d.id && _potId == null, () => _choose(d.name, dish: d.id)),
        for (final name in more)
          chip(name, _dishId == null && _picked.isNotEmpty && sameFood(_picked, name), () => _choose(name)),
      ],
    );
  }
}
