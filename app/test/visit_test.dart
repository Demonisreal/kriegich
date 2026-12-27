import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/calendar/calendar.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/visits.dart';
import 'package:schritt/data/week_plan.dart';
import 'package:schritt/features/household/rooms.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/visit/visit.dart';
import 'package:schritt/src/rust/api/food.dart' show Effort;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

const _zone = 'Europe/Berlin';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;
  late String day;
  late String visitDay;
  late DateTime at;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await dbOn(sevenDays[1]);
    await db.savePrefs(const SettingsCompanion(householdOn: Value(true), foodOn: Value(true), visitOn: Value(true)));
    day = await db.today();
    visitDay = daysBefore(day, -3);
    at = dayStart(visitDay, 18 * 60);
  });
  tearDown(() => db.close());

  VisitDraft draft({
    DateTime? on,
    String? dishId,
    String? newDish,
    int people = 3,
    Treat serve = Treat.nothing,
    List<String> snacks = const [],
    List<PlannedStep>? steps,
  }) => (
    who: 'Freunde',
    at: on ?? at,
    people: people,
    serve: serve,
    mustOnly: false,
    dishId: dishId,
    newDish: newDish,
    snacks: snacks,
    steps: steps ?? [(title: 'Müll rausbringen', day: visitDay, minutes: 5, must: true, spare: false)],
  );

  GroceryKind food(String _) => GroceryKind.food;

  Future<String> bin() async =>
      addChore(db, await db.addRoom('Küche'), (title: 'Müll  rausbringen', every: 3, minutes: 5));

  Future<VisitStep> step() async => (await db.stepsOf((await db.liveVisits()).single.id)).single;

  Future<List<ShopItem>> list() async => [
    for (final s in await db.select(db.shopping).get())
      if (s.deletedAt == null) s,
  ];

  group('Schritt und Haushaltssache', () {
    test('offene Sache: Haken schreibt die Erledigung und nimmt sie zurück', () async {
      final task = await bin();
      await db.applyVisit(draft(), food);
      expect((await step()).taskId, task);
      await db.tickStep((await step()).id, done: true);
      final tick = (await db.liveCompletions()).single;
      expect((tick.taskId, tick.localDay), (task, day));
      expect((await step()).taskDoneAt!.isAtSameMomentAs(tick.doneAt), isTrue);
      await db.tickStep((await step()).id, done: false);
      expect(await db.liveCompletions(), isEmpty);
      expect(((await step()).doneAt, (await step()).taskDoneAt), (null, null));
    });

    test('schon selbst abgehakt: die Erledigung bleibt Mikas', () async {
      final task = await bin();
      await db.applyVisit(draft(), food);
      await db.complete(task, day, _zone);
      final mine = (await db.liveCompletions()).single;
      await db.tickStep((await step()).id, done: true);
      expect((await step()).taskDoneAt, isNull);
      await db.tickStep((await step()).id, done: false);
      expect((await db.liveCompletions()).single, mine);
    });

    test('danach selbst zurückgenommen und neu abgehakt: bleibt', () async {
      final task = await bin();
      await db.applyVisit(draft(), food);
      await db.tickStep((await step()).id, done: true);
      await db.undo(task, day);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await db.complete(task, day, _zone);
      await db.tickStep((await step()).id, done: false);
      expect(await db.liveCompletions(), hasLength(1));
    });

    test('Rückgängig nach „Wieder offen“ lässt eine inzwischen eigene Erledigung stehen', () async {
      final task = await bin();
      await db.applyVisit(draft(), food);
      await db.tickStep((await step()).id, done: true);
      final back = await db.tickStep((await step()).id, done: false);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await db.complete(task, day, _zone);
      final mine = (await db.liveCompletions()).single;
      await back();
      expect((await db.liveCompletions()).single, mine);
      expect((await step()).doneAt, isNotNull);
      await db.tickStep((await step()).id, done: false);
      expect((await db.liveCompletions()).single, mine);
    });

    test(
      'nach Rückgängig nimmt der Schritt die Erledigung wieder mit, auch wenn Mika dazwischen selbst dran war',
      () async {
        final task = await bin();
        await db.applyVisit(draft(), food);
        await db.tickStep((await step()).id, done: true);
        final back = await db.tickStep((await step()).id, done: false);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await db.complete(task, day, _zone);
        await db.undo(task, day);
        await back();
        expect(await db.liveCompletions(), hasLength(1));
        await db.tickStep((await step()).id, done: false);
        expect(await db.liveCompletions(), isEmpty);
      },
    );

    test('Sache gelöscht: nur der Schritt', () async {
      final task = await bin();
      await db.applyVisit(draft(), food);
      await db.deleteTask(task);
      await db.tickStep((await step()).id, done: true);
      expect(await db.liveCompletions(), isEmpty);
      expect((await step()).doneAt, isNotNull);
    });

    test('gleicher Name in zwei Räumen: keine von beiden', () async {
      await bin();
      await addChore(db, await db.addRoom('Bad'), (title: 'Müll rausbringen', every: 7, minutes: 5));
      await db.applyVisit(draft(), food);
      expect((await step()).taskId, isNull);
    });

    test('ohne Haushalt wird nichts verknüpft', () async {
      await bin();
      await db.savePrefs(const SettingsCompanion(householdOn: Value(false)));
      await db.applyVisit(draft(), food);
      expect((await step()).taskId, isNull);
    });
  });

  group('Übernehmen', () {
    Future<String> chili() => db.saveDish(
      const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook), servings: Value(2)),
      '400 g Bohnen',
    );

    test('Gericht kommt in den Plan, Zutaten für alle auf die Liste, Rückgängig nimmt alles zurück', () async {
      final back = await db.applyVisit(draft(dishId: await chili(), serve: Treat.meal), food);
      expect(await db.planBetween(visitDay, visitDay), hasLength(1));
      // drei Gäste und Mika, das Rezept ist für zwei
      expect((await list()).single.amount, 800);
      await back();
      expect(await db.planBetween(visitDay, visitDay), isEmpty);
      expect(await list(), isEmpty);
      expect(await db.liveVisits(), isEmpty);
    });

    test('Gericht stand schon im Plan: Rückgängig lässt es stehen', () async {
      final dish = await chili();
      await db.planDish(visitDay, dish);
      final back = await db.applyVisit(draft(dishId: dish, serve: Treat.meal), food);
      await back();
      expect(await db.planBetween(visitDay, visitDay), hasLength(1));
    });

    test('eigenes Gericht entsteht mit und geht mit', () async {
      final back = await db.applyVisit(draft(newDish: 'Lasagne', serve: Treat.meal), food);
      expect((await db.liveDishes()).single.name, 'Lasagne');
      expect((await db.liveVisits()).single.dishId, (await db.liveDishes()).single.id);
      await back();
      expect(await db.liveDishes(), isEmpty);
    });

    test('Knabberzeug steht auf der Einkaufsliste', () async {
      final back = await db.applyVisit(draft(snacks: ['Kaffee', 'Kekse'], serve: Treat.coffee), food);
      expect(await list(), hasLength(2));
      await back();
      expect(await list(), isEmpty);
    });

    test('Fehler mittendrin: nichts gespeichert', () async {
      await db.customStatement(
        "CREATE TRIGGER voll BEFORE INSERT ON visit_steps BEGIN SELECT RAISE(ABORT, 'voll'); END",
      );
      await expectLater(db.applyVisit(draft(newDish: 'Lasagne', serve: Treat.meal), food), throwsA(anything));
      expect(await db.liveVisits(), isEmpty);
      expect(await db.liveDishes(), isEmpty);
    });

    test('Tag verschoben: Erledigtes bleibt, das Gericht zieht mit, Rückgängig stellt alles her', () async {
      final dish = await chili();
      PlannedStep planned(String title, String on) => (title: title, day: on, minutes: 10, must: true, spare: false);
      await db.applyVisit(
        draft(
          dishId: dish,
          serve: Treat.meal,
          steps: [planned('Bad kurz putzen', visitDay), planned('Lüften', visitDay)],
        ),
        food,
      );
      final was = (await db.liveVisits()).single;
      final steps = await db.stepsOf(was.id);
      await db.tickStep(steps.firstWhere((s) => s.title == 'Bad kurz putzen').id, done: true);
      final later = nextDay(visitDay);
      final back = await db.applyVisit(
        draft(on: at.add(const Duration(days: 1)), dishId: dish, serve: Treat.meal, steps: [planned('Lüften', later)]),
        food,
        was: was,
      );
      expect(
        {for (final s in await db.stepsOf(was.id)) (s.title, s.day)},
        {('Bad kurz putzen', visitDay), ('Lüften', later)},
      );
      expect(await db.planBetween(visitDay, visitDay), isEmpty);
      expect(await db.planBetween(later, later), hasLength(1));
      // nicht ein zweites Mal
      expect((await list()).single.amount, 800);
      await back();
      expect({for (final s in await db.stepsOf(was.id)) s.day}, {visitDay});
      expect(await db.planBetween(visitDay, visitDay), hasLength(1));
      expect((await db.liveVisits()).single.at, was.at);
    });

    Future<Visit> only() async => (await db.liveVisits()).single;

    test('selbst geplantes Gericht bleibt beim Bearbeiten stehen', () async {
      final dish = await chili();
      await db.planDish(visitDay, dish);
      await db.applyVisit(draft(dishId: dish, serve: Treat.meal), food);
      final later = at.add(const Duration(days: 1));
      final back = await db.applyVisit(
        draft(on: later, dishId: dish, serve: Treat.meal),
        food,
        was: await only(),
      );
      expect(await db.planBetween(visitDay, visitDay), hasLength(1));
      expect(await db.planBetween(nextDay(visitDay), nextDay(visitDay)), hasLength(1));
      await back();
      expect(await db.planBetween(nextDay(visitDay), nextDay(visitDay)), isEmpty);
      await db.applyVisit(draft(), food, was: await only());
      expect(await db.planBetween(visitDay, visitDay), hasLength(1));
    });

    test('was der Besuch selbst geplant hat, geht mit „Nichts“ wieder weg, auch nach zweimal Ändern', () async {
      final dish = await chili();
      await db.applyVisit(draft(dishId: dish, serve: Treat.meal), food);
      await db.applyVisit(
        draft(dishId: dish, serve: Treat.meal),
        food,
        was: await only(),
      );
      final back = await db.applyVisit(draft(), food, was: await only());
      expect(await db.planBetween(visitDay, visitDay), isEmpty);
      await back();
      expect(await db.planBetween(visitDay, visitDay), hasLength(1));
      await db.applyVisit(draft(), food, was: await only());
      expect(await db.planBetween(visitDay, visitDay), isEmpty);
    });

    test('mehr Gäste: nur der Unterschied kommt dazu, weniger und wieder mehr verdoppelt nichts', () async {
      final dish = await chili();
      VisitDraft meal(int people) => draft(dishId: dish, serve: Treat.meal, people: people);
      await db.applyVisit(meal(1), food);
      expect((await list()).single.amount, 400);
      await db.applyVisit(meal(1), food, was: await only());
      expect((await list()).single.amount, 400);
      final back = await db.applyVisit(meal(3), food, was: await only());
      expect((await list()).single.amount, 800);
      await back();
      expect((await list()).single.amount, 400);
      await db.applyVisit(meal(3), food, was: await only());
      await db.applyVisit(meal(1), food, was: await only());
      await db.applyVisit(meal(3), food, was: await only());
      expect((await list()).single.amount, 800);
    });

    test('schon Gekauftes: nur der Unterschied steht neu da, Salz nicht noch einmal', () async {
      final dish = await db.saveDish(
        const DishesCompanion(name: Value('Suppe'), effort: Value(Effort.cook), servings: Value(2)),
        '400 g Linsen\nSalz',
      );
      await db.applyVisit(draft(dishId: dish, serve: Treat.meal, people: 1), food);
      for (final bought in await list()) {
        await db.tickItem(bought.id);
      }
      await db.applyVisit(
        draft(dishId: dish, serve: Treat.meal, people: 3),
        food,
        was: await only(),
      );
      expect(
        [
          for (final s in await list())
            if (s.doneAt == null) s.amount,
        ],
        [400],
      );
    });

    test('aus dem Essensplan genommen und nur die Uhrzeit geändert: nichts doppelt auf der Liste', () async {
      final dish = await chili();
      await db.applyVisit(draft(dishId: dish, serve: Treat.meal), food);
      await db.unplan((await db.planBetween(visitDay, visitDay)).single.$1.id);
      final later = at.add(const Duration(hours: 1));
      await db.applyVisit(
        draft(on: later, dishId: dish, serve: Treat.meal),
        food,
        was: await only(),
      );
      expect((await list()).single.amount, 800);
    });

    test('Gericht weg und wieder zurück: die Zutaten kommen nicht noch einmal', () async {
      final dish = await chili();
      final meal = draft(dishId: dish, serve: Treat.meal);
      await db.applyVisit(meal, food);
      await db.applyVisit(draft(serve: Treat.order), food, was: await only());
      await db.applyVisit(meal, food, was: await only());
      expect((await list()).single.amount, 800);
      await db.applyVisit(draft(), food, was: await only());
      final later = at.add(const Duration(days: 1));
      await db.applyVisit(
        draft(on: later, dishId: dish, serve: Treat.meal),
        food,
        was: await only(),
      );
      expect((await list()).single.amount, 800);
    });

    test('Zutaten im Essensplan selbst auf die Liste gesetzt: Verschieben schreibt sie nicht noch einmal', () async {
      await db.applyVisit(draft(newDish: 'Lasagne', serve: Treat.meal), food);
      final dish = (await db.liveDishes()).single;
      await db.saveDish(dish.toCompanion(false), '500 g Nudelplatten');
      await db.listDishes(await db.unlisted(visitDay, visitDay), food);
      final later = at.add(const Duration(days: 1));
      await db.applyVisit(
        draft(on: later, dishId: dish.id, serve: Treat.meal),
        food,
        was: await only(),
      );
      expect((await list()).single.amount, 500);
    });

    test('selbst eingekauft: der Besuch ergänzt nichts, auch nicht bei mehr Gästen', () async {
      final dish = await chili();
      await db.planDish(visitDay, dish);
      await db.listDishes(await db.unlisted(visitDay, visitDay), food);
      await db.applyVisit(draft(dishId: dish, serve: Treat.meal, people: 5), food);
      await db.applyVisit(
        draft(dishId: dish, serve: Treat.meal, people: 6),
        food,
        was: await only(),
      );
      expect((await list()).single.amount, 400);
    });

    test('aus dem Plan genommen und von Hand wieder eingetragen: gehört nicht mehr dem Besuch', () async {
      final dish = await chili();
      await db.applyVisit(draft(dishId: dish, serve: Treat.meal), food);
      await db.unplan((await db.planBetween(visitDay, visitDay)).single.$1.id);
      await db.planDish(visitDay, dish);
      await db.applyVisit(draft(), food, was: await only());
      expect(await db.planBetween(visitDay, visitDay), hasLength(1));
    });

    test('zwei Besuche, ein Gericht: es geht erst weg, wenn es keiner mehr braucht', () async {
      final dish = await chili();
      final meal = draft(dishId: dish, serve: Treat.meal);
      Future<Visit> visit(String id) async => (await db.liveVisits()).firstWhere((v) => v.id == id);
      await db.applyVisit(meal, food);
      final first = (await only()).id;
      await db.applyVisit(meal, food);
      final second = (await db.liveVisits()).firstWhere((v) => v.id != first).id;
      final before = await db.liveVisits();
      final back = await db.applyVisit(draft(), food, was: await visit(first));
      expect(await db.planBetween(visitDay, visitDay), hasLength(1));
      await back();
      expect([for (final v in await db.liveVisits()) (v.id, v.planId)], [for (final v in before) (v.id, v.planId)]);
      await db.applyVisit(draft(), food, was: await visit(first));
      await db.applyVisit(draft(), food, was: await visit(second));
      expect(await db.planBetween(visitDay, visitDay), isEmpty);
    });

    test('„Reicht so“ lässt Erledigtes stehen', () async {
      PlannedStep planned(String title) => (title: title, day: visitDay, minutes: 10, must: true, spare: false);
      await db.applyVisit(draft(steps: [planned('A'), planned('B')]), food);
      final id = (await db.liveVisits()).single.id;
      await db.tickStep((await db.stepsOf(id)).firstWhere((s) => s.title == 'A').id, done: true);
      final back = await db.dropOpenSteps(id);
      expect([for (final s in await db.stepsOf(id)) s.title], ['A']);
      await back();
      expect(await db.stepsOf(id), hasLength(2));
    });
  });

  test('Schritte: bestellt fällt Einkaufen und Kochen weg, Handwerker braucht zwei, geputzt wird nur einmal', () {
    List<String> titles(Treat serve, {bool repair = false, Set<String> have = const {}}) => [
      for (final t in tasksFor(serve, repair: repair, have: have)) t.title,
    ];
    expect(titles(Treat.meal), containsAll(['Einkaufen', 'Kochen', 'Lüften']));
    expect(titles(Treat.order), isNot(anyOf(contains('Einkaufen'), contains('Kochen'))));
    expect(titles(Treat.nothing, repair: true), ['Platz zum Arbeiten freiräumen', 'Lüften']);
    expect(titles(Treat.meal, have: {...titles(Treat.meal)}), ['Einkaufen', 'Kochen', 'Lüften']);
    expect((isRepair(' handwerker'), isRepair('Eltern')), (true, false));
  });

  for (final today in sevenDays) {
    test('${weekdayOf(today)}: Stand der Kachel', () async {
      day = db.day = today;
      visitDay = daysBefore(day, -3);
      at = dayStart(visitDay, 18 * 60);
      final now = dayStart(day, 12 * 60);
      expect(await visitStatus(db, now), 'Nichts geplant');
      await db.applyVisit(draft(), food);
      expect(await visitStatus(db, now), '${weekdayOf(visitDay)} 18:00');
      // abgesagt und vorbei zählen nicht
      expect(await visitStatus(db, at.add(const Duration(hours: 1))), 'Nichts geplant');
      await db.cancelVisit((await db.liveVisits()).single.id);
      expect(await visitStatus(db, now), 'Nichts geplant');
      await db.savePrefs(const SettingsCompanion(visitOn: Value(false)));
      expect(await visitStatus(db, now), 'Aus');
    });
  }

  test('gelöscht: auch in der Datenbank steht kein Name mehr', () async {
    Future<List<String>> names() async => [for (final v in await db.select(db.visits).get()) v.who];
    final back = await db.applyVisit(draft(), food);
    await back();
    expect(await names(), ['']);
    await db.applyVisit(draft(), food);
    await db.deleteVisit((await db.liveVisits()).single.id);
    expect(await names(), ['', '']);
  });

  test('gelöscht: auch der Wortlaut eigener Schritte ist weg, Rückgängig stellt ihn genau her', () async {
    const gift = 'Geschenk für die Nachbarin';
    PlannedStep planned(String title) => (title: title, day: visitDay, minutes: 10, must: true, spare: false);
    Future<Map<String, String>> titles() async => {for (final s in await db.select(db.visitSteps).get()) s.id: s.title};
    final task = await addChore(db, await db.addRoom('Flur'), (title: gift, every: 7, minutes: 5));
    await db.applyVisit(
      draft(steps: [planned(gift), planned('Lüften'), planned('Kochen'), planned('Karten holen')]),
      food,
    );
    final id = (await db.liveVisits()).single.id;
    final steps = {for (final s in await db.stepsOf(id)) s.title: s};
    await db.tickStep(steps[gift]!.id, done: true);
    // auch einzeln Weggelassenes steht noch in der Datenbank
    await db.dropStep(steps['Karten holen']!.id);
    final before = await titles();
    final live = await db.stepsOf(id);

    final back = await db.deleteVisit(id);
    expect((await titles()).values.toList()..sort(), ['', '', 'Kochen', 'Lüften']);
    expect((await db.task(task)).title, gift);
    expect(await db.liveCompletions(), hasLength(1));
    await back();
    expect(await titles(), before);
    expect([for (final s in await db.stepsOf(id)) (s.id, s.doneAt)], [for (final s in live) (s.id, s.doneAt)]);
  });

  test('neuer Besuch zurückgenommen: kein eigener Wortlaut bleibt', () async {
    final back = await db.applyVisit(
      draft(steps: [(title: 'Geschenk einpacken', day: visitDay, minutes: 10, must: true, spare: false)]),
      food,
    );
    await back();
    expect([for (final s in await db.select(db.visitSteps).get()) s.title], ['']);
  });

  test('ein Besuch bringt auf „Heute“ nichts Neues', () async {
    Future<String> shown() async {
      final now = await loadToday(db, day);
      return '${now.open.length} ${now.chore} ${now.food} ${now.dismissed} ${now.sessionsDue.length}';
    }

    final before = await shown();
    await db.applyVisit(draft(on: dayStart(day, 18 * 60)), food);
    expect(await shown(), before);
  });
}
