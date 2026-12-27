import 'dart:convert';

import 'package:drift/drift.dart' show QueryExecutor, QueryInterceptor, Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/cook.dart';
import 'package:schritt/data/cook_tables.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/health.dart' show Undo;
import 'package:schritt/data/stash.dart';
import 'package:schritt/data/visits.dart';
import 'package:schritt/data/week_plan.dart';
import 'package:schritt/features/food/food.dart' show FoodIdeas, addIdea, loadFoodIdeas;
import 'package:schritt/features/today/today.dart' show nextDay;
import 'package:schritt/src/rust/api/batch.dart';
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

class _Reads extends QueryInterceptor {
  var seen = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) {
    seen++;
    return super.runSelect(executor, statement, args);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // ein Samstag
  const day = '2027-01-16';
  late DatedDb db;
  late FoodIdeas ideas;
  late Dish chili, soup;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  Future<void> fresh() async {
    rootBundle.clear();
    db = await dbOn(day);
    await db.savePrefs(
      const SettingsCompanion(foodOn: Value(true), stashOn: Value(true), shopOn: Value(true), batchOn: Value(true)),
    );
    ideas = await loadFoodIdeas();
    Future<Dish> take(String name) async =>
        db.dish(await addIdea(db, ideas.dishes.firstWhere((idea) => idea.name == name)));
    chili = await take('Chili');
    soup = await take('Linsensuppe');
  }

  setUp(fresh);
  tearDown(() => db.close());

  Future<CookDayRow> plan({int days = 4, int portions = 4}) async => (await db.saveCook(
    null,
    day: day,
    days: days,
    perDay: 1,
    picks: [
      CookPick(dish: chili.id, portions: portions, kinds: const [KeepKind.rice]),
      CookPick(dish: soup.id, portions: portions, kinds: const []),
    ],
  )).row;

  Future<List<(String, double?)>> list() async => [
    for (final (row, food) in await db.shoppingList()) (food.name, row.amount),
  ];

  Future<List<(String, String)>> planned() async => [
    for (final (row, dish) in await db.planBetween(day, '2027-01-31')) (row.day.substring(8), dish.name),
  ];

  List<EatDay> eat(BatchShare share, List<String> dishes) => [
    for (final serving in share.servings) (day: '2027-01-${16 + serving.day}', dish: dishes[serving.dish]),
  ];

  test('einmal einkaufen, 8 Portionen rein, 8 raus, Rückgängig holt alles zurück', () async {
    var row = await plan();
    final share = shareOf(picksOf(row), days: 4, perDay: 1);
    expect(share.servings, hasLength(4));

    final planning = await db.putCookInPlan(row, eat(share, [chili.id, soup.id]));
    row = planning.row;
    expect(await planned(), hasLength(4));

    final shopping = await db.shopForCook(row.id, ideas.kindOf);
    row = shopping.row;
    final once = await list();
    expect(once.where((g) => g.$1 == 'Zwiebeln'), hasLength(1));
    for (final (eaten, _) in await db.planBetween(day, '2027-01-31')) {
      expect(eaten.listedAt, isNotNull, reason: eaten.day);
    }

    expect((await db.shopForCook(row.id, ideas.kindOf)).undo, isNull);
    expect(await list(), once);

    final before = row;
    final undo = await db.shareCook(row, [
      for (final (i, pick) in picksOf(row).indexed) (pick: pick, freeze: share.splits[i].freeze + share.splits[i].over),
    ]);
    expect(undo, isNotNull);
    final pots = await db.potsBetween(day, day);
    expect({for (final pot in pots) pot.name: pot.servings}, {'Chili': 4.0, 'Linsensuppe': 4.0});
    final frozen = await db.stashedFood();
    final gone = await db.potsGone(pots);
    final inPots = pots.fold(0.0, (sum, pot) => sum + pot.servings * (1 - (gone[pot.id] ?? 0)));
    expect(inPots + frozen.fold(0, (sum, kept) => sum + kept.item.left), closeTo(8, 1e-6));
    expect((await db.cookDay(row.id))!.state, CookState.cooked);
    expect(picksOf((await db.cookDay(row.id))!).map((pick) => pick.pot), {for (final pot in pots.reversed) pot.id});

    await undo!();
    expect(await db.potsBetween(day, day), isEmpty);
    expect(await db.stashedFood(), isEmpty);
    final back = (await db.cookDay(row.id))!;
    expect((back.state, back.picks), (CookState.planned, before.picks));

    await shopping.undo!();
    expect(await list(), isEmpty);
    await planning.undo();
    expect(await planned(), isEmpty);
  });

  test('ein zweiter Tipp macht keinen zweiten Topf und keine zweite Zeile im Plan', () async {
    var row = await plan();
    final eaten = eat(shareOf(picksOf(row), days: 4, perDay: 1), [chili.id, soup.id]);
    row = (await db.putCookInPlan(row, eaten)).row;
    row = (await db.putCookInPlan(row, eaten)).row;
    expect(await planned(), hasLength(4));

    final split = [for (final pick in picksOf(row)) (pick: pick, freeze: 2)];
    final undos = await Future.wait([db.shareCook(row, split), db.shareCook(row, split)]);
    expect(undos.nonNulls, hasLength(1));
    expect(await db.potsBetween(day, day), hasLength(2));
    expect((await db.stashedFood()).map((kept) => kept.item.left), [2, 2]);
  });

  test('was schon im Plan steht, bleibt beim Umplanen und beim Rückgängigmachen', () async {
    final roast = await db.dish(await addIdea(db, ideas.dishes.firstWhere((idea) => idea.name == 'Ofengemüse')));
    await db.planDish('2027-01-17', roast.id);
    await db.planDish('2027-01-18', soup.id);
    var row = await plan();
    final put = await db.putCookInPlan(row, [(day: '2027-01-17', dish: chili.id), (day: '2027-01-18', dish: soup.id)]);
    row = put.row;
    expect(put.beside, [(day: '2027-01-17', dish: 'Ofengemüse')]);
    expect(await planned(), unorderedEquals([('17', 'Ofengemüse'), ('17', 'Chili'), ('18', 'Linsensuppe')]));

    row = (await db.putCookInPlan(row, [(day: '2027-01-19', dish: chili.id)])).row;
    // die Suppe am 18. stand schon vorher da
    expect(await planned(), unorderedEquals([('17', 'Ofengemüse'), ('18', 'Linsensuppe'), ('19', 'Chili')]));

    final fewer = await db.saveCook(row, day: day, days: 4, perDay: 1, picks: [picksOf(row).last]);
    expect(await planned(), unorderedEquals([('17', 'Ofengemüse'), ('18', 'Linsensuppe')]));
    await fewer.undo();
    expect(await planned(), hasLength(3));

    final undo = await db.dropCook(row);
    expect(await planned(), unorderedEquals([('17', 'Ofengemüse'), ('18', 'Linsensuppe')]));
    expect(await db.nextCook(day), isNull);
    await undo();
    expect((await planned()).last, ('19', 'Chili'));
    expect((await db.nextCook(day))!.id, row.id);
  });

  test('Kalorien je Portion bleiben gleich, egal wie viel im Topf ist', () async {
    await db.savePrefs(const SettingsCompanion(kcalOn: Value(true)));
    final id = await db.saveDish(
      const DishesCompanion(
        name: Value('Reispfanne'),
        effort: Value(Effort.cook),
        servings: Value(2),
        steps: Value('Reis 15 Minuten kochen.'),
      ),
      '200 g Reis',
    );
    await db.pickKcal(LineSpot((await db.dishLines(id)).single.id), kcal100: const Value(350));
    final row = (await db.saveCook(
      null,
      day: day,
      days: 2,
      perDay: 1,
      picks: [CookPick(dish: id, portions: 4)],
    )).row;
    await db.shareCook(row, [(pick: picksOf(row).single, freeze: 2)]);
    final pot = (await db.potsBetween(day, day)).single;
    await db.saveMeal(
      MealsCompanion(
        day: const Value(day),
        name: Value(pot.name),
        potId: Value(pot.id),
        share: const Value(1),
        shareKind: const Value(ShareKind.portion),
      ),
    );
    final eaten = (await db.countedMeals(day, day))[day]!.single;
    expect(eaten.kcal.range!.min, 350);
  });

  test('App mittendrin zu: Haken und Timer sind noch da', () async {
    final row = await plan();
    final start = DateTime(2027, 1, 16, 12);
    await db.startCook(row, start);
    await db.markCook(CookMark(dish: 0, step: 0, at: start.add(const Duration(minutes: 5))));
    await db.markCook(
      CookMark(dish: 0, step: 1, at: start.add(const Duration(minutes: 10))),
      wait: CookWait(dish: 0, step: 1, end: start.add(const Duration(minutes: 40))),
    );
    // noch einmal „Anfangen“ darf nichts wegwerfen
    await db.startCook(row, start.add(const Duration(minutes: 11)));
    final run = (await db.cookRun())!;
    expect(run.startedAt, start);
    expect(marksOf(run).map((m) => (m.dish, m.step)), [(0, 0), (0, 1)]);
    expect(waitsOf(run).single.leftMin(start.add(const Duration(minutes: 12, seconds: 20))), 28);
  });

  test('zweimal Fertig zählt einmal, Rückgängig nimmt auch den Timer zurück', () async {
    final row = await plan();
    final start = DateTime(2027, 1, 16, 12);
    await db.startCook(row, start);
    final wait = CookWait(dish: 1, step: 2, end: start.add(const Duration(minutes: 15)));
    final undo = await db.markCook(CookMark(dish: 1, step: 2, at: start), wait: wait);
    expect(await db.markCook(CookMark(dish: 1, step: 2, at: start), wait: wait), isNull);
    expect(waitsOf((await db.cookRun())!), hasLength(1));
    await undo!();
    final run = (await db.cookRun())!;
    expect((run.done, run.waits), ('[]', '[]'));
  });

  test('ein späteres Rückgängig belebt keinen beendeten Ablauf', () async {
    final row = await plan();
    final at = DateTime(2027, 1, 16, 12);
    await db.startCook(row, at);
    final undo = await db.markCook(CookMark(dish: 0, step: 0, at: at));
    final reopen = await db.stopCook(row);
    await undo!();
    expect(await db.cookRun(), isNull);
    await reopen();
    expect(marksOf((await db.cookRun())!), hasLength(1));
    expect((await db.cookDay(row.id))!.state, CookState.planned);
  });

  test('Rückgängig nimmt nur den eigenen Haken zurück, „5 Minuten länger“ bleibt', () async {
    final row = await plan();
    final at = DateTime(2027, 1, 16, 12);
    await db.startCook(row, at);
    final end = at.add(const Duration(minutes: 15));
    await db.markCook(
      CookMark(dish: 1, step: 2, at: at),
      wait: CookWait(dish: 1, step: 2, end: end),
    );
    await db.markCook(
      CookMark(dish: 0, step: 1, at: at),
      wait: CookWait(dish: 0, step: 1, end: end),
    );
    final undo = await db.markCook(CookMark(dish: 0, out: true, at: at), drop: {'0:1'});
    await db.moveWaits({'1:2': end.add(const Duration(minutes: 5))});
    await undo!();
    final run = (await db.cookRun())!;
    expect(marksOf(run).map((m) => (m.dish, m.step)), [(1, 2), (0, 1)]);
    expect(
      {for (final wait in waitsOf(run)) wait.id: wait.end},
      {'1:2': end.add(const Duration(minutes: 5)), '0:1': end},
    );
  });

  test('ein Gericht ab- und wieder antippen kauft nicht doppelt ein', () async {
    final row = (await db.shopForCook((await plan()).id, ideas.kindOf)).row;
    final once = await list();
    final less = await db.saveCook(row, day: day, days: 4, perDay: 1, picks: [picksOf(row).last]);
    expect(picksOf(less.row).map((pick) => pick.dish), [soup.id]);
    final again = await db.saveCook(
      less.row,
      day: day,
      days: 4,
      perDay: 1,
      picks: [
        ...picksOf(less.row),
        CookPick(dish: chili.id, portions: 4),
      ],
    );
    expect((await db.shopForCook(again.row.id, ideas.kindOf)).undo, isNull);
    expect(await list(), once);
  });

  // so viele Zutaten für Chili, wie der Essensplan für eine Zeile auf die Liste setzt
  Future<Future<void> Function()?> buyInPlan(String on, {int persons = 2}) async {
    final (row, dish) = (await db.planBetween(on, on)).firstWhere((e) => e.$2.id == chili.id);
    return db.listDishes([(row: row, dish: dish, lines: await db.dishLines(dish.id))], ideas.kindOf, persons: persons);
  }

  Future<double?> mince() async => (await list()).where((g) => g.$1 == 'Hackfleisch').firstOrNull?.$2;

  Future<CookDayRow> chiliPlanned() async {
    final row = (await db.saveCook(
      null,
      day: day,
      days: 4,
      perDay: 1,
      picks: [CookPick(dish: chili.id, portions: 4)],
    )).row;
    return (await db.putCookInPlan(row, [(day: day, dish: chili.id), (day: '2027-01-17', dish: chili.id)])).row;
  }

  test('erst über den Essensplan eingekauft, dann fürs Vorkochen: nur was noch fehlt', () async {
    final row = await chiliPlanned();
    final planUndo = await buyInPlan(day);
    expect(await mince(), 250);
    final shopping = await db.shopForCook(row.id, ideas.kindOf);
    expect(await mince(), 500);
    expect((await db.shopForCook(row.id, ideas.kindOf)).undo, isNull);
    expect(await db.unlisted(day, '2027-01-22'), isEmpty);

    await shopping.undo!();
    expect(await mince(), 250);
    await planUndo!();
    expect(await mince(), isNull);
    await db.shopForCook(row.id, ideas.kindOf);
    expect(await mince(), 500);
  });

  test('erst fürs Vorkochen eingekauft: der Essensplan fragt nicht noch mal, erst nach dem Rückgängig', () async {
    final row = await chiliPlanned();
    final shopping = await db.shopForCook(row.id, ideas.kindOf);
    expect(await mince(), 500);
    expect(await db.unlisted(day, '2027-01-22'), isEmpty);
    await shopping.undo!();
    expect(await mince(), isNull);
    expect(await db.unlisted(day, '2027-01-22'), hasLength(2));
    await buyInPlan(day);
    await buyInPlan('2027-01-17');
    expect((await db.shopForCook(row.id, ideas.kindOf)).undo, isNull);
    expect(await mince(), 500);
  });

  test('eingekauft, bevor es den Kochtag gab, zählt auch, für Besuch Gekauftes nicht', () async {
    await db.planDish('2027-01-17', chili.id);
    await buyInPlan('2027-01-17');
    await db.applyVisit((
      who: 'Oma',
      at: DateTime(2027, 1, 18, 18),
      people: 1,
      serve: Treat.meal,
      mustOnly: true,
      dishId: chili.id,
      newDish: null,
      snacks: const [],
      steps: const [],
    ), ideas.kindOf);
    expect(await mince(), 500);
    final row = await chiliPlanned();
    await db.shopForCook(row.id, ideas.kindOf);
    expect(await mince(), 750);
  });

  test('eine offene Seite überschreibt nicht, was inzwischen im Essensplan eingekauft wurde', () async {
    final stale = await chiliPlanned();
    await buyInPlan(day);
    final saved = await db.saveCook(stale, day: day, days: 3, perDay: 1, picks: picksOf(stale));
    await db.shopForCook(saved.row.id, ideas.kindOf);
    expect(await mince(), 500);
  });

  test('verschoben bleibt an der richtigen Zeile stehen, dass eingekauft ist', () async {
    final row = await chiliPlanned();
    await buyInPlan(day);
    Future<Map<String, bool>> listed() async => {
      for (final (plan, _) in await db.planBetween(day, '2027-01-31')) plan.day.substring(8): plan.listedAt != null,
    };
    final moved = await db.saveCook(row, day: '2027-01-17', days: 4, perDay: 1, picks: picksOf(row));
    expect(await listed(), {'17': true, '18': false});
    await moved.undo();
    expect(await listed(), {'16': true, '17': false});
  });

  // Chili ist ein Rezept für 2 mit 250 g Hackfleisch, der Kochtag braucht 500 g, der Besuch zu viert auch
  group('Hackfleisch in Gramm', () {
    late Map<String, Undo> undos;
    late CookDayRow cook;
    setUp(() => undos = {});

    Future<CookDayRow> cookOn(String on) async {
      final row = (await db.saveCook(
        null,
        day: on,
        days: 4,
        perDay: 1,
        picks: [CookPick(dish: chili.id, portions: 4)],
      )).row;
      final from = int.parse(on.substring(8));
      return (await db.putCookInPlan(row, [
        for (var i = from; i < from + 4; i++) (day: '2027-01-$i', dish: chili.id),
      ])).row;
    }

    Future<Undo?> visit(int on, {Visit? was}) => db.applyVisit(
      (
        who: 'Oma',
        at: DateTime(2027, 1, on, 18),
        people: 3,
        serve: Treat.meal,
        mustOnly: true,
        dishId: chili.id,
        newDish: null,
        snacks: const [],
        steps: const [],
      ),
      ideas.kindOf,
      was: was,
    );

    // die Zahl hinter dem Schritt ist der Tag im Januar 2027
    Future<void> act(String step) async {
      final [what, ...rest] = step.split(' ');
      final on = rest.isEmpty ? 0 : int.parse(rest.first);
      final back = await switch (what) {
        'geplant' =>
          db
              .planDish('2027-01-$on', chili.id)
              .then(
                (row) =>
                    () => db.unplan(row.id),
              ),
        'gekauft' => buyInPlan('2027-01-$on'),
        'eine' => buyInPlan('2027-01-$on', persons: 1),
        'Kochtag' => cookOn('2027-01-$on').then((row) {
          cook = row;
          return () => db.dropCook(row).then((_) {});
        }),
        'Vorkochen' => db.shopForCook(cook.id, ideas.kindOf).then((shopped) => shopped.undo),
        'Woche' => db.unlisted(day, '2027-01-31').then((open) => db.listDishes(open, ideas.kindOf)),
        'Besuch' => visit(on),
        'umgezogen' => db.liveVisits().then((all) => visit(on, was: all.single)),
        'verschoben' => () async {
          final row = (await db.cookDay(cook.id))!;
          return (await db.saveCook(row, day: '2027-01-$on', days: 4, perDay: 1, picks: picksOf(row))).undo;
        }(),
        'Portionen' => () async {
          final row = (await db.cookDay(cook.id))!;
          final picks = [for (final pick in picksOf(row)) pick.copyWith(portions: on)];
          return (await db.saveCook(row, day: row.day, days: 4, perDay: 1, picks: picks)).undo;
        }(),
        'gekocht' => () async {
          for (final (row, _) in await db.shoppingList()) {
            await db.tickItem(row.id);
          }
          final row = (await db.cookDay(cook.id))!;
          return db.shareCook(row, [for (final pick in picksOf(row)) (pick: pick, freeze: 0)]);
        }(),
        _ => throw ArgumentError(step),
      };
      if (back != null) undos[step] = back;
    }

    // nur was noch offen auf der Liste steht
    Future<double> open() async => [
      for (final (row, food) in await db.shoppingList())
        if (food.name == 'Hackfleisch' && row.doneAt == null) row.amount ?? 0,
    ].fold<double>(0, (sum, grams) => sum + grams);

    for (final (steps, want) in <(String, List<int>)>[
      // Essensplan und Kochtag
      ('Kochtag 16, Vorkochen', [0, 500]),
      ('Kochtag 16, Vorkochen, Vorkochen', [0, 500, 500]),
      ('Kochtag 16, gekauft 16, Vorkochen', [0, 250, 500]),
      ('Kochtag 16, gekauft 16, gekauft 17, Vorkochen', [0, 250, 500, 500]),
      ('geplant 17, gekauft 17, Kochtag 16, Vorkochen', [0, 250, 250, 500]),
      ('geplant 17, Kochtag 16, gekauft 17, Vorkochen', [0, 0, 250, 500]),
      ('geplant 17, gekauft 17, Kochtag 16, gekauft 16, Vorkochen', [0, 250, 250, 500, 500]),
      // ein eigenes Essen außerhalb der vier Tage bleibt eins
      ('geplant 22, gekauft 22, Kochtag 16, Vorkochen', [0, 250, 250, 750]),
      // verschoben
      ('Kochtag 16, Vorkochen, verschoben 18, Vorkochen', [0, 500, 500, 500]),
      ('Kochtag 16, gekauft 16, verschoben 18, Vorkochen', [0, 250, 250, 500]),
      ('Kochtag 16, verschoben 18, gekauft 18, Vorkochen', [0, 0, 250, 500]),
      ('geplant 17, gekauft 17, Kochtag 16, Vorkochen, verschoben 17, Vorkochen', [0, 250, 250, 500, 500, 500]),
      ('geplant 22, gekauft 22, Kochtag 16, Vorkochen, verschoben 20, Vorkochen', [0, 250, 250, 750, 750, 750]),
      // Besuch
      ('Kochtag 16, Besuch 18, Vorkochen', [0, 500, 1000]),
      ('Besuch 18, Kochtag 16, Vorkochen', [500, 500, 1000]),
      ('Besuch 22, Kochtag 16, Vorkochen', [500, 500, 1000]),
      ('Kochtag 16, Besuch 22, Vorkochen', [0, 500, 1000]),
      ('Kochtag 16, gekauft 16, Besuch 18, Vorkochen', [0, 250, 750, 1000]),
      ('Kochtag 16, Besuch 18, verschoben 17, Vorkochen', [0, 500, 500, 1000]),
      ('Kochtag 16, Vorkochen, Besuch 22', [0, 500, 1000]),
      // auf einer schon eingekauften Zeile fragt der Besuch selbst nach, das war schon immer so
      ('Kochtag 16, Vorkochen, Besuch 18', [0, 500, 500]),
      ('geplant 17, Besuch 17, Kochtag 16, Vorkochen', [0, 500, 500, 1000]),
      // der Besuch kommt an einem anderen Tag, sein Einkauf zieht mit
      ('Kochtag 16, Besuch 18, umgezogen 22, Vorkochen', [0, 500, 500, 1000]),
      ('Besuch 22, Kochtag 16, umgezogen 18, Vorkochen', [500, 500, 500, 1000]),
      ('Kochtag 16, Besuch 18, Vorkochen, umgezogen 22, Vorkochen', [0, 500, 1000, 1000, 1000]),
      ('geplant 17, Besuch 17, umgezogen 22, Kochtag 16, Vorkochen', [0, 500, 500, 500, 1000]),
      ('geplant 17, Besuch 17, Kochtag 16, umgezogen 22, Vorkochen', [0, 500, 500, 500, 1000]),
      ('geplant 17, Besuch 17, umgezogen 22, gekauft 17, Kochtag 16, Vorkochen', [0, 500, 500, 750, 750, 1000]),
      // zweiter Kochtag, der erste ist gekocht und seine Liste abgehakt
      ('Kochtag 16, Vorkochen, gekocht, Kochtag 18, Vorkochen', [0, 500, 0, 0, 500]),
      ('Kochtag 16, gekauft 18, gekocht, Kochtag 18, Vorkochen', [0, 250, 0, 0, 500]),
      ('Kochtag 16, Vorkochen, gekocht, Kochtag 18, gekauft 20, Vorkochen', [0, 500, 0, 0, 250, 500]),
      ('Kochtag 16, Vorkochen, gekocht, Kochtag 18, verschoben 17, Vorkochen', [0, 500, 0, 0, 0, 500]),
      ('Kochtag 16, Vorkochen, gekocht, Kochtag 18, Besuch 19, Vorkochen', [0, 500, 0, 0, 0, 500]),
      ('Kochtag 16, Vorkochen, gekocht, Kochtag 18, Besuch 21, Vorkochen', [0, 500, 0, 0, 500, 1000]),
      ('geplant 18, gekauft 18, Kochtag 16, Vorkochen, gekocht, Kochtag 18, Vorkochen', [0, 250, 250, 500, 0, 0, 500]),
      // der 18. ist nach dem Verschieben auf den 19. wieder frei, der Besuch kauft für sich
      ('Kochtag 16, Vorkochen, verschoben 19, Besuch 18', [0, 500, 500, 1000]),
      // „Zutaten auf die Liste“ im Wochenplan kauft den Topf des Kochtags einmal
      ('Kochtag 16, Woche', [0, 500]),
      ('Kochtag 16, Woche, Vorkochen', [0, 500, 500]),
      ('Kochtag 16, Vorkochen, Woche', [0, 500, 500]),
      ('Kochtag 16, gekauft 16, Woche', [0, 250, 500]),
      ('Kochtag 16, Woche, verschoben 18, Woche, Vorkochen', [0, 500, 500, 500, 500]),
      ('Kochtag 16, gekauft 16, verschoben 18, Woche', [0, 250, 250, 500]),
      ('geplant 17, Kochtag 16, Woche', [0, 0, 500]),
      ('geplant 17, gekauft 17, Kochtag 16, Woche', [0, 250, 250, 500]),
      ('geplant 17, Woche, Kochtag 16, Woche', [0, 250, 250, 500]),
      ('Kochtag 16, geplant 22, Woche', [0, 0, 750]),
      ('Kochtag 16, Besuch 18, Woche', [0, 500, 1000]),
      ('Kochtag 16, Woche, Besuch 22', [0, 500, 1000]),
      ('Kochtag 16, Woche, gekocht, Kochtag 18, Woche', [0, 500, 0, 0, 500]),
      // gekocht ohne Einkaufsliste, da fehlt nichts mehr
      ('Kochtag 16, gekocht, Woche', [0, 0, 0]),
      // ohne Kochtag: ein Rezept für 2 reicht für zwei Tage, Reis hält nur bis zum nächsten
      ('geplant 17, Woche', [0, 250]),
      ('geplant 17, geplant 18, Woche', [0, 0, 250]),
      ('geplant 17, geplant 18, geplant 19, Woche', [0, 0, 0, 500]),
      ('geplant 17, geplant 19, Woche', [0, 0, 500]),
      ('geplant 17, Woche, geplant 18, Woche', [0, 250, 250, 250]),
      ('geplant 17, gekauft 17, geplant 18, Woche', [0, 250, 250, 250]),
      ('geplant 17, geplant 18, Besuch 18, Woche', [0, 0, 500, 750]),
      ('geplant 17, geplant 18, Woche, Kochtag 16, Vorkochen', [0, 0, 250, 250, 500]),
      ('geplant 17, geplant 18, Woche, Kochtag 16, Woche', [0, 0, 250, 250, 500]),
      ('geplant 17, gekauft 17, geplant 18, gekauft 18, Kochtag 16, Vorkochen', [0, 250, 250, 500, 500, 500]),
      // der Topf vom 19. reicht auch für den 20., davon bleibt dem Kochtag nur eine Portion
      ('geplant 19, geplant 20, Woche, Kochtag 16, Vorkochen', [0, 0, 250, 250, 625]),
      ('geplant 17, geplant 19, Woche, Kochtag 16, Vorkochen', [0, 0, 500, 500, 500]),
      ('geplant 17, geplant 18, Woche, Kochtag 16, gekauft 17, Vorkochen', [0, 0, 250, 250, 500, 500]),
      // ein Tag davor findet im vollen Topf keine Portion mehr
      ('geplant 18, geplant 19, Woche, geplant 17, Woche', [0, 0, 250, 250, 500]),
      ('geplant 17, geplant 18, Woche, geplant 16, Woche', [0, 0, 250, 250, 500]),
      ('geplant 18, Woche, geplant 17, Woche', [0, 250, 250, 250]),
      ('geplant 19, geplant 20, Woche, Kochtag 16, geplant 21, Woche', [0, 0, 250, 250, 250, 875]),
      // nur eine Portion gekauft, die reicht nicht für zwei Tage
      ('geplant 17, eine 17, geplant 18, Woche', [0, 125, 125, 375]),
      ('geplant 17, eine 17, Kochtag 16, Vorkochen', [0, 125, 125, 500]),
      // der 17. gehört nach dem Verschieben nicht mehr zum Kochtag und behält seine Portion
      ('geplant 17, gekauft 17, Kochtag 16, Vorkochen, verschoben 18, Vorkochen', [0, 250, 250, 500, 500, 625]),
      ('geplant 17, gekauft 17, Kochtag 16, Vorkochen, verschoben 25, Vorkochen', [0, 250, 250, 500, 500, 625]),
      ('geplant 17, Kochtag 16, Woche, verschoben 18, Woche', [0, 0, 500, 500, 625]),
      ('geplant 17, Kochtag 16, Woche, verschoben 18, verschoben 16, Vorkochen', [0, 0, 500, 500, 500, 500]),
      ('geplant 17, Kochtag 16, Woche, verschoben 18, Woche, geplant 16, Woche', [0, 0, 500, 500, 625, 625, 875]),
      // mehr Portionen als eingekauft, der Wochenplan fragt nach dem Rest
      ('Kochtag 16, Besuch 19, Vorkochen, Portionen 8, Woche', [0, 500, 1000, 1000, 1500]),
      ('Kochtag 16, Vorkochen, Portionen 6, Woche', [0, 500, 500, 750]),
      // beide offen, so kommt es nur über ein zweites Gerät
      ('Kochtag 16, Vorkochen, Kochtag 18, Vorkochen', [0, 500, 500, 1000]),
      ('Kochtag 16, Kochtag 18, gekauft 18, Vorkochen', [0, 0, 250, 750]),
      ('geplant 18, gekauft 18, Kochtag 16, Vorkochen, Kochtag 18, Vorkochen', [0, 250, 250, 500, 500, 1000]),
    ]) {
      test(steps, () async {
        final done = <int>[];
        for (final step in steps.split(', ')) {
          await act(step);
          done.add((await open()).round());
        }
        expect(done, want);
      });
    }

    test('der Wochenplan kauft vom Kochtag nur die Gerichte, nach denen er fragt', () async {
      final row = await plan();
      await db.putCookInPlan(row, [
        for (final (i, pick) in picksOf(row).indexed) (day: '2027-01-${16 + i}', dish: pick.dish),
      ]);
      await db.refuseLists('2027-01-31', {soup.id});
      final back = await db.listDishes(await db.unlisted(day, '2027-01-31'), ideas.kindOf);
      final picks = picksOf((await db.cookDay(row.id))!);
      expect({for (final pick in picks) pick.dish: pick.listed != null}, {chili.id: true, soup.id: false});
      await back!();
      expect(await list(), isEmpty);
      expect(picksOf((await db.cookDay(row.id))!).every((pick) => pick.listed == null), isTrue);
    });

    test('vom Kochtag abgewählt und selbst geplant: der Wochenplan kauft nur, was noch fehlt', () async {
      for (final (steps, want) in [
        (['Kochtag 16'], 250),
        (['Kochtag 16', 'Vorkochen'], 500),
      ]) {
        await db.close();
        await fresh();
        for (final step in steps) {
          await act(step);
        }
        final row = (await db.cookDay(cook.id))!;
        await db.saveCook(
          row,
          day: day,
          days: 4,
          perDay: 1,
          picks: [CookPick(dish: soup.id, portions: 4)],
        );
        await act('geplant 17');
        await act('Woche');
        expect(await open(), want, reason: '$steps');
      }
    });

    test('Rückgängig im Wochenplan gibt alle Tage des Topfs wieder frei', () async {
      await db.planDish('2027-01-17', chili.id);
      await db.planDish('2027-01-18', chili.id);
      final back = await db.listDishes(await db.unlisted(day, '2027-01-31'), ideas.kindOf);
      expect(await db.unlisted(day, '2027-01-31'), isEmpty);
      await back!();
      expect(await db.unlisted(day, '2027-01-31'), hasLength(2));
      expect(await mince(), isNull);
    });

    for (final (servings, every, want) in [(2, 2, 11), (4, 1, 14), (2, 1, 21)]) {
      test('Linsensuppe für $servings alle $every Tage: über sechs Wochen reicht jeder Einkauf gleich lang', () async {
        await db.saveDish(soup.toCompanion(false).copyWith(servings: Value(servings)), '200 g Linsen');
        var on = day;
        var bought = 0;
        for (var i = 0; i < 42; i++, on = nextDay(on)) {
          if (i % every > 0) continue;
          await db.planDish(on, soup.id);
          if (await db.listDishes(await db.unlisted(on, on), ideas.kindOf) != null) bought++;
        }
        expect(bought, want);
      });
    }

    test('alte Kochtage machen den Wochenplan nicht langsamer', () async {
      for (var i = 17; i < 24; i++) {
        await db.planDish('2027-01-$i', chili.id);
      }
      Future<int> reads() async {
        final count = _Reads();
        await db.runWithInterceptor(() => db.unlisted(day, '2027-01-31'), interceptor: count);
        return count.seen;
      }

      final before = await reads();
      for (var i = 0; i < 20; i++) {
        final cook = await db.saveCook(
          null,
          day: '2026-11-${10 + i}',
          days: 4,
          perDay: 1,
          picks: [CookPick(dish: chili.id, portions: 4)],
        );
        await db.shareCook(cook.row, [for (final pick in picksOf(cook.row)) (pick: pick, freeze: 0)]);
      }
      expect(await reads(), before);
    });

    // jede Reihenfolge, am Ende „Einkauf auf die Liste“ und dann alles rückwärts zurück
    Iterable<List<String>> orders(List<String> steps) sync* {
      if (steps.isEmpty) yield const [];
      for (final first in steps) {
        for (final rest in orders([...steps]..remove(first))) {
          yield [first, ...rest];
        }
      }
    }

    test('jede Reihenfolge führt zur selben Menge, Rückgängig zurück auf null', () async {
      const all = ['geplant 17', 'gekauft 17', 'Kochtag 16', 'verschoben 17', 'Besuch 18', 'Woche'];
      var seen = 0;
      for (var skip = 0; skip < 1 << all.length; skip++) {
        final some = [
          for (final (i, step) in all.indexed)
            if (skip & 1 << i == 0) step,
        ];
        if (!some.contains('Kochtag 16')) continue;
        for (final order in orders(some)) {
          int at(String step) => order.indexOf(step);
          if (at('verschoben 17') >= 0 && at('verschoben 17') < at('Kochtag 16')) continue;
          // gekauft wird nur, was im Plan steht
          if (at('gekauft 17') >= 0 && (at('geplant 17') < 0 || at('gekauft 17') < at('geplant 17'))) continue;
          // danach hieße es „Noch mal dazu“
          if (at('Woche') >= 0 && at('gekauft 17') > at('Woche')) continue;
          await db.close();
          await fresh();
          undos.clear();
          final steps = [...order, 'Vorkochen'];
          var want = 500;
          for (final step in steps) {
            if (step == 'Besuch 18') {
              // steht das Gericht dort schon als eingekauft, fragt der Besuch nach, statt zu kaufen
              final there = await db.planBetween('2027-01-18', '2027-01-18');
              if (there.every((row) => row.$1.listedAt == null)) want += 500;
            }
            await act(step);
          }
          expect(await open(), want, reason: steps.join(', '));
          for (final step in steps.reversed) {
            await undos[step]?.call();
          }
          expect(await open(), 0, reason: 'zurück: ${steps.join(', ')}');
          seen++;
        }
      }
      expect(seen, greaterThan(200));
    });
  });

  test('alte Haken und Timer ohne Schlüssel lassen sich weiter lesen', () {
    final mark = CookMark.fromJson({'dish': 0, 'step': 4, 'at': 5});
    final wait = CookWait.fromJson({'dish': 0, 'step': 4, 'end': 9});
    expect(mark.toJson(), {'dish': 0, 'step': 4, 'at': 5});
    expect(wait.toJson(), {'dish': 0, 'step': 4, 'end': 9});
    expect(wait.id, '0:4');
  });

  test('ein verschobener Kochtag nimmt seinen Essensplan mit, von Hand Geändertes bleibt', () async {
    var row = await plan();
    row = (await db.putCookInPlan(row, [
      (day: day, dish: soup.id),
      (day: '2027-01-17', dish: soup.id),
      (day: '2027-01-18', dish: chili.id),
    ])).row;
    await db.planDish('2027-01-19', chili.id);
    // den Chili-Tag hat Mika selbst gestrichen
    await db.unplan((await db.planBetween('2027-01-18', '2027-01-18')).single.$1.id);
    final before = await planned();

    final moved = await db.saveCook(row, day: '2027-01-17', days: 4, perDay: 1, picks: picksOf(row));
    expect(await planned(), [('17', 'Linsensuppe'), ('18', 'Linsensuppe'), ('19', 'Chili')]);
    await moved.undo();
    expect(await planned(), before);
    expect(picksOf((await db.cookDay(row.id))!).last.days, picksOf(row).last.days);
  });

  test('abgebrochen oder nichts übrig: der Essensplan ist wieder frei', () async {
    final row = await plan();
    final eating = [(day: day, dish: chili.id), (day: '2027-01-17', dish: soup.id)];
    final put = (await db.putCookInPlan(row, eating)).row;
    await db.planDish('2027-01-20', soup.id);
    final before = await planned();

    await db.startCook(put, DateTime(2027, 1, 16, 12));
    final reopen = await db.stopCook(put);
    expect(await planned(), [('20', 'Linsensuppe')]);
    await reopen();
    expect(await planned(), before);

    final [first, second] = picksOf((await db.cookDay(row.id))!);
    final undo = await db.shareCook((await db.cookDay(row.id))!, [
      (pick: first, freeze: 0),
      (pick: second.copyWith(portions: 0), freeze: 0),
    ]);
    expect(await planned(), [('16', 'Chili'), ('20', 'Linsensuppe')]);
    await undo!();
    expect(await planned(), before);
  });

  test('einfrieren nur, solange es sich hält, und nicht, was noch verplant ist', () async {
    final row = await plan();
    await db.shareCook(row, [
      (pick: picksOf(row).first, freeze: 0),
      (pick: picksOf(row).last.copyWith(kinds: const [KeepKind.cooked]), freeze: 0),
    ]);
    db.day = '2027-01-18';
    final pots = await db.potsBetween(day, day);
    final free = await db.freezable(pots);
    // Reis hält einen Tag, von der Suppe ist heute noch eine dran
    expect(free, {pots.firstWhere((pot) => pot.dishId == soup.id).id: 3});
  });

  test('ohne Änderung bleibt updated_at stehen', () async {
    final row = await plan();
    final again = await db.saveCook(row, day: row.day, days: row.days, perDay: row.perDay, picks: picksOf(row));
    expect((await db.cookDay(row.id))!.updatedAt, again.row.updatedAt);

    final steps = cookSteps(steps: chili.steps);
    final timing = timingJson(steps, stepTimes(steps: steps, known: const []));
    await db.saveTiming(chili, timing);
    final saved = await db.dish(chili.id);
    await db.saveTiming(saved, timing);
    expect((await db.dish(chili.id)).updatedAt, saved.updatedAt);
  });

  test('Zeiten hin und zurück, eine Lücke bleibt eine Lücke', () {
    final steps = cookSteps(steps: 'Zwiebeln schneiden.\nIm Ofen garen, bis alles weich ist.');
    final read = stepTimes(steps: steps, known: const []);
    final back = stepTimes(
      steps: steps,
      known: readTiming(timingJson(steps, read, hand: {0})),
    );
    expect(back.map((t) => (t.handsMin, t.waitMin, t.place, t.heat, t.missing)), [
      for (final t in read) (t.handsMin, t.waitMin, t.place, t.heat, t.missing),
    ]);
    expect((jsonDecode(timingJson(steps, read, hand: {0})) as List).map((s) => (s as Map)['by']), ['hand', 'read']);
  });
}
