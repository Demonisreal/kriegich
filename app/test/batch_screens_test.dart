import 'dart:async';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/cook/bells.dart';
import 'package:schritt/data/cook.dart';
import 'package:schritt/data/cook_tables.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/stash.dart';
import 'package:schritt/features/food/batch.dart';
import 'package:schritt/features/food/batch_card.dart';
import 'package:schritt/features/food/batch_muted.dart';
import 'package:schritt/features/food/batch_run_screen.dart';
import 'package:schritt/features/food/batch_screen.dart';
import 'package:schritt/features/food/batch_times_screen.dart';
import 'package:schritt/features/food/food.dart' show addIdea, loadFoodIdeas;
import 'package:schritt/features/food/in_shop_screen.dart' show screenChannel;
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/api/batch.dart';
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

class _Bells implements CookBells {
  final timers = <String, DateTime>{};
  final names = <String>[];
  Map<String, String> next = const {};
  var cleared = 0;
  bool broken = false;
  Completer<void>? held;
  final _changed = StreamController<void>.broadcast();
  late DateTime Function() now;

  Map<String, DateTime> _all() => broken ? throw StateError('Kanal klemmt') : {...timers};

  @override
  Future<Map<String, DateTime>> ends() async {
    await held?.future;
    return _all();
  }

  @override
  Future<Map<String, DateTime>> start(String id, String name, int minutes, {bool off = false}) async {
    _all();
    names.add('$name $minutes${off ? ' aus' : ''}');
    timers[id] = now().add(Duration(minutes: minutes));
    return _all();
  }

  @override
  Future<Map<String, DateTime>> longer(String id) async {
    if (timers[id] case final end?) timers[id] = (end.isAfter(now()) ? end : now()).add(const Duration(minutes: 5));
    return _all();
  }

  @override
  Future<Map<String, DateTime>> stop(Iterable<String> ids) async {
    _all();
    timers.removeWhere((id, _) => ids.contains(id));
    return _all();
  }

  @override
  Future<void> then(Map<String, String> next) async => this.next = next;

  @override
  Future<void> clear() async {
    cleared++;
    timers.clear();
  }

  List<CookMute> silent = const [];
  final opened = <CookMute>[];

  @override
  Future<List<CookMute>> mute() async => silent;

  @override
  Future<void> settings(CookMute why) async => opened.add(why);

  @override
  Stream<void> get changes => _changed.stream;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // ein Samstag
  const day = '2027-01-16';
  const stew =
      'Zwiebeln und Paprika in grobe Stücke schneiden, dabei die Kerne gründlich entfernen und das Brett gleich wieder abwischen.\n'
      'Alles nach Packung kochen.\n'
      '30 Minuten auf niedriger Stufe köcheln.';
  late DatedDb db;
  late _Bells bells;
  late DateTime clock;
  final kept = <Object?>[];

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    kept.clear();
    clock = DateTime(2027, 1, 16, 12);
    bells = _Bells()..now = () => clock;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(screenChannel, (
      call,
    ) async {
      kept.add(call.arguments);
      return null;
    });
    db = await dbOn(day);
    await db.savePrefs(
      const SettingsCompanion(
        foodOn: Value(true),
        stashOn: Value(true),
        shopOn: Value(true),
        batchOn: Value(true),
        onboarded: Value(true),
      ),
    );
  });
  tearDown(() => db.close());

  Future<T> ask<T>(WidgetTester tester, Future<T> Function() query) async => (await tester.runAsync(query)) as T;

  // eine offene Seite lüde dazwischen in der stehenden Zeit des Tests und sperrte die Datenbank
  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await settled(tester, db);
    // was die Seite geladen hat, antwortet nur in ihrer Zeit
    rootBundle.clear();
  }

  Future<void> until(WidgetTester tester, Finder f) async {
    for (var i = 0; i < 40 && f.evaluate().isEmpty; i++) {
      await settled(tester, db);
    }
    expect(f, findsWidgets);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await until(tester, f);
    await tester.ensureVisible(f.first);
    await tester.pumpAndSettle();
    await tester.tap(f.first);
    await settled(tester, db);
  }

  Future<void> show(
    WidgetTester tester,
    Widget page,
    Finder ready, {
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(360, 1500),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    // der Minutentakt läuft sonst nach dem Test weiter
    addTearDown(() => tester.pumpWidget(const SizedBox()));
    await tester.pumpWidget(
      CookScope(
        bells: bells,
        child: MaterialApp(
          key: UniqueKey(),
          debugShowCheckedModeBanner: false,
          theme: buildTheme(look),
          builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
          home: page,
        ),
      ),
    );
    await until(tester, ready);
  }

  Future<Dish> template(String name) async =>
      db.dish(await addIdea(db, (await loadFoodIdeas()).dishes.firstWhere((idea) => idea.name == name)));

  Future<Dish> own(String name, String steps) async => db.dish(
    await db.saveDish(
      DishesCompanion(
        name: Value(name),
        effort: const Value(Effort.cook),
        servings: const Value(2),
        steps: Value(steps),
      ),
      '2 Zwiebeln\n200 g Hackfleisch',
    ),
  );

  Future<void> strip(String name) async {
    final dish = (await db.liveDishes()).firstWhere((dish) => dish.name == name);
    await db.saveDish(DishesCompanion(id: Value(dish.id), steps: const Value('')), '1 Zwiebel');
  }

  Future<CookDayRow> planned({List<String> names = const ['Chili', 'Linsensuppe'], String on = day}) async =>
      (await db.saveCook(
        null,
        day: on,
        days: 4,
        perDay: 1,
        picks: [for (final name in names) CookPick(dish: (await template(name)).id, portions: 4)],
      )).row;

  Future<CookDayRow> cooking(WidgetTester tester, {List<String> names = const ['Chili', 'Linsensuppe']}) =>
      ask(tester, () async {
        final row = await planned(names: names);
        await db.startCook(row, clock);
        return row;
      });

  Widget run() => BatchRunScreen(db: db, now: () => clock);
  Widget pick([Dish? dish]) => BatchScreen(db: db, dish: dish, now: () => clock);

  // hakt ab, was gerade dran ist, und lässt die Uhr mitlaufen
  Future<void> cookOn(WidgetTester tester, {int steps = 40, bool Function()? stop}) async {
    for (var i = 0; i < steps; i++) {
      if (find.text('Portionen verteilen').evaluate().isNotEmpty || (stop?.call() ?? false)) return;
      final button = ['Fertig', 'Weiter'].map(find.text).where((f) => f.evaluate().isNotEmpty).firstOrNull;
      clock = clock.add(const Duration(minutes: 3));
      if (button == null) {
        await tester.pump(const Duration(minutes: 1));
        await settled(tester, db);
      } else {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1100)));
        await tap(tester, button);
      }
    }
  }

  group('Aussuchen', () {
    testWidgets('ein Paar antippen legt an, rechnet und schreibt Einkauf und Plan nur einmal', (tester) async {
      await show(tester, pick(), find.text('Was soll es geben?'));
      expect(find.text('Von deinen Gerichten hat noch keins Schritte.'), findsOneWidget);
      await takePicture(tester, 'a-leer');
      await tap(tester, find.text('Chili und Linsensuppe'));
      await until(tester, find.text('Etwa 90\u00a0Minuten, davon 59 mit den Händen.'));
      expect(find.text('Ergibt 8 Portionen: 4 für die Tage, 4 als Vorrat.'), findsOneWidget);
      expect(find.text('Du brauchst etwa 7 Dosen.'), findsOneWidget);
      await takePicture(tester, 'a-gewaehlt');

      await tap(tester, find.text('Einkauf auf die Liste'));
      await until(tester, find.text('Steht auf der Einkaufsliste.'));
      // „Rückgängig“ liegt noch über dem nächsten Knopf
      await tester.pump(const Duration(seconds: 5));
      await tap(tester, find.text('In den Essensplan'));
      await until(tester, find.text('Steht im Essensplan.'));
      expect(await ask(tester, () => db.planBetween(day, '2027-02-01')), hasLength(4));
      expect((await ask(tester, () => db.nextCook(day)))!.days, 4);
    });

    testWidgets('auf morgen verschoben zieht der Essensplan mit, Rückgängig holt ihn zurück', (tester) async {
      Future<Set<String>> eating() async => {for (final (row, _) in await db.planBetween(day, '2027-02-01')) row.day};
      await ask(tester, () => planned());
      await show(tester, pick(), find.text('In den Essensplan'));
      await tap(tester, find.text('In den Essensplan'));
      await until(tester, find.text('Steht im Essensplan.'));
      final before = await ask(tester, eating);
      expect(before, contains(day));
      await tester.pump(const Duration(seconds: 5));
      await tap(tester, find.text('Morgen'));
      await tap(tester, find.text('In den Essensplan'));
      expect(await ask(tester, eating), {for (final d in before) daysBefore(d, -1)});
      await tap(tester, find.text('Rückgängig'));
      expect(await ask(tester, eating), before);
      expect((await ask(tester, () => db.nextCook(day)))!.day, day);
    });

    testWidgets('bei wenig Kraft reicht ein Gericht, gesperrt ist nichts', (tester) async {
      await ask(tester, () => planned());
      await ask(
        tester,
        () => db
            .into(db.moods)
            .insert(
              MoodsCompanion.insert(
                id: 'm',
                day: day,
                mood: const Value(2),
                drive: const Value(1),
                updatedAt: DateTime.now(),
              ),
            ),
      );
      await show(tester, pick(), find.textContaining('Heute reicht ein Gericht.'));
      expect(find.text('Anfangen'), findsOneWidget);
      await tap(tester, find.text('Trotzdem beide'));
      expect(find.textContaining('Heute reicht ein Gericht.'), findsNothing);
    });

    testWidgets('„Nur warm machen“ steht nur bei Gekochtem, Rohes und anderes als das Gefrierfach fehlen', (
      tester,
    ) async {
      Future<void> put(String name, int ago, {StashPlace place = StashPlace.freezer, String? dishId}) => db.putAway(
        StashItemsCompanion(
          name: Value(name),
          kind: const Value(StashKind.food),
          place: Value(place),
          sinceDay: Value(daysBefore(day, ago)),
          dishId: Value(dishId),
        ),
      );
      final dish = await ask(tester, () async {
        await db
            .into(db.moods)
            .insert(MoodsCompanion.insert(id: 'm', day: day, drive: const Value(1), updatedAt: DateTime.now()));
        await put('Hackfleisch', 40);
        final salmon = await db.saveDish(
          const DishesCompanion(name: Value('Lachs'), effort: Value(Effort.cook), steps: Value('')),
          '',
        );
        await put('Lachs', 30, dishId: salmon);
        await put('Bohnen', 25);
        await put('Eintopf', 20, place: StashPlace.fridge);
        return template('Chili');
      });
      await show(tester, pick(dish), find.byKey(const ValueKey('ergebnis')));
      expect(find.textContaining('Im Gefrierfach liegt'), findsNothing);
      await leave(tester);

      await ask(tester, () => put('Suppe', 2));
      await show(tester, pick(dish), find.byKey(const ValueKey('ergebnis')));
      expect(find.text('Im Gefrierfach liegt Suppe.'), findsOneWidget);
      await leave(tester);

      await ask(tester, () => put('Chili', 3, dishId: dish.id));
      await show(tester, pick(dish), find.byKey(const ValueKey('ergebnis')));
      expect(find.text('Im Gefrierfach liegt Chili.'), findsOneWidget);
      await leave(tester);

      await ask(tester, () async {
        for (final s in await db.stashed()) {
          await db.dropStashed(s.item.id);
        }
        await db.freezePot(await db.cook(dish, daysBefore(day, 1)));
      });
      await show(tester, pick(dish), find.byKey(const ValueKey('ergebnis')));
      expect(find.text('Im Gefrierfach liegt Chili. Nur warm machen reicht heute auch.'), findsOneWidget);
    });

    testWidgets('kein Laden: Hinweis und noch mal versuchen', (tester) async {
      await tester.runAsync(() => db.customStatement('ALTER TABLE cook_days RENAME TO weg'));
      await show(tester, pick(), find.text('Noch mal versuchen'));
      await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO cook_days'));
      await tap(tester, find.text('Noch mal versuchen'));
      await until(tester, find.text('Was soll es geben?'));
    });

    testWidgets('dunkel, 200 %, lange Namen', (tester) async {
      final long = await ask(
        tester,
        () => own('Überbackener Gemüseauflauf mit Süßkartoffeln, Zucchini und ganz viel geriebenem Käse', stew),
      );
      await show(
        tester,
        pick(long),
        find.text('Zeiten eintragen'),
        scale: 2,
        look: Brightness.dark,
        size: const Size(360, 3600),
      );
      expect(tester.takeException(), isNull);
      await takePicture(tester, 'a-dunkel-200');
    });
  });

  group('Zeiten', () {
    testWidgets('eigenes Rezept fragt vor dem Start, Lücken zuerst, danach nie wieder', (tester) async {
      final dish = await ask(tester, () => own('Paprikagulasch', stew));
      await show(tester, pick(dish), find.text('Zeiten eintragen'));
      expect(find.text('Anfangen'), findsNothing);
      await tap(tester, find.text('Zeiten eintragen'));
      await until(tester, find.text('Wie lange dauert das?'));
      expect(find.text('Hier fehlt die Zeit'), findsOneWidget);
      expect(find.text('Wie lange?'), findsOneWidget);
      await takePicture(tester, 'b-luecke');

      await tap(tester, find.text('Passt so'));
      await until(tester, find.text('Bei einem Schritt fehlt noch die Zeit.'));
      await tap(tester, find.text('Wie lange?'));
      await until(tester, find.text('So lange hast du zu tun'));
      await takePicture(tester, 'b-sheet');
      await tap(tester, find.text('3\u00a0Minuten'));
      await tap(tester, find.text('15\u00a0Minuten').last);
      await tap(tester, find.text('Übernehmen'));
      await until(tester, find.textContaining('Etwa 3\u00a0Minuten Arbeit, dann 15\u00a0Minuten warten'));
      await tap(tester, find.text('Passt so'));
      await until(tester, find.text('Anfangen'));

      await leave(tester);
      final saved = await ask(tester, () async {
        final now = await db.dish(dish.id);
        return cookDish(now, await db.dishLines(dish.id), await loadCookTimes())!;
      });
      expect((saved.ask, saved.gap), (false, false));
      final changed = await ask(tester, () async {
        await db.saveDish(
          DishesCompanion(id: Value(dish.id), steps: const Value('$stew\nMit Salz abschmecken.')),
          '2 Zwiebeln',
        );
        return cookDish(await db.dish(dish.id), await db.dishLines(dish.id), await loadCookTimes())!;
      });
      expect(changed.ask, isTrue);
      expect(changed.times[1].waitMin, 15);
    });

    testWidgets('Vorlagen fragen nicht, unlesbar Gespeichertes stört nicht', (tester) async {
      await ask(tester, () async {
        final timed = await loadCookTimes();
        final chili = await template('Chili');
        final lines = await db.dishLines(chili.id);
        expect(cookDish(chili, lines, timed)!.ask, isFalse);
        final odd = chili.copyWith(timing: const Value('[{"mark":"a1","hands":10,"waits":30}]'));
        expect(cookDish(odd, lines, timed)!.gap, isFalse);
        expect(
          cookDish(chili, lines, [
            (name: 'Chili', ahead: false, steps: timed.firstWhere((t) => t.name == 'Chili').steps),
          ])!.ahead,
          isFalse,
        );
      });
    });

    testWidgets('über zehn Stunden steht der Hinweis dabei', (tester) async {
      const step = CookStep(number: 1, text: 'Über Nacht 12 Stunden ziehen lassen.');
      final time = stepTimes(steps: [step], known: const []).single;
      expect((time.missing, time.waitMin), (true, 600));
      await show(
        tester,
        Material(
          child: StepTimeSheet(step: step, time: time),
        ),
        find.text(tooLong),
      );
    });
  });

  group('Ablauf', () {
    testWidgets('der Timer startet mit Fertig, Rückgängig nimmt ihn zurück', (tester) async {
      await cooking(tester);
      await show(tester, run(), find.text('Fertig'));
      expect(kept, [true]);
      expect(find.textContaining('Linsensuppe, etwa 12\u00a0Minuten'), findsOneWidget);
      await cookOn(tester, stop: () => bells.timers.isNotEmpty);
      expect(bells.timers, hasLength(1));
      expect(find.text('Läuft nebenbei'), findsOneWidget);
      expect(find.textContaining('noch 6\u00a0Minuten'), findsOneWidget);
      await takePicture(tester, 'c-laeuft');
      await tap(tester, find.text('Rückgängig'));
      expect(bells.timers, isEmpty);
      await until(tester, find.text('Fertig'));
      expect(find.text('Läuft nebenbei'), findsNothing);
    });

    testWidgets('5 Minuten länger und schon so weit', (tester) async {
      await cooking(tester);
      await show(tester, run(), find.text('Fertig'));
      await cookOn(tester, stop: () => bells.timers.isNotEmpty);
      // sonst träfe der Tipp noch die Sperre nach „Fertig“
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
      await tap(tester, find.text('5\u00a0Minuten länger'));
      await until(tester, find.textContaining('noch 11\u00a0Minuten'));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1100)));
      await tap(tester, find.text('Ist schon so weit'));
      await until(tester, find.textContaining('die Zeit ist um'));
      expect(bells.timers, isEmpty);
    });

    testWidgets('mittendrin zu und wieder auf: gleicher Schritt, Restzeit läuft weiter', (tester) async {
      await cooking(tester);
      await show(tester, run(), find.text('Fertig'));
      await cookOn(tester, stop: () => bells.timers.isNotEmpty);
      await tester.pumpWidget(const SizedBox());
      expect(kept.last, false);
      // auch Kotlin hat alles vergessen
      bells.timers.clear();
      clock = clock.add(const Duration(minutes: 2, seconds: 10));
      await show(tester, run(), find.textContaining('noch 4\u00a0Minuten'));
      expect(bells.timers, hasLength(1));
    });

    testWidgets('ganz durch: abfüllen, verteilen, ein Topf je Gericht', (tester) async {
      final row = await cooking(tester);
      await show(tester, run(), find.text('Fertig'));
      await cookOn(tester);
      await tap(tester, find.text('Portionen verteilen'));
      await until(tester, find.text('So ist es verteilt'));
      expect(find.text('Chili: 4 Portionen'), findsOneWidget);
      expect(find.text('1 für heute, 3 einfrieren'), findsOneWidget);
      expect(find.text('2 in den Kühlschrank für Sonntag und Montag, 2 einfrieren'), findsOneWidget);
      await takePicture(tester, 'd-verteilen');
      await tap(tester, find.text('So ist es verteilt'));
      expect(await ask(tester, () => db.potsBetween(day, day)), hasLength(2));
      final frozen = await ask(tester, db.stashedFood);
      expect({for (final s in frozen) s.item.name: s.item.left}, {'Chili': 3, 'Linsensuppe': 2});
      expect((await ask(tester, () => db.cookDay(row.id)))!.state, CookState.cooked);
      expect(bells.cleared, greaterThan(0));
    }, timeout: const Timeout(Duration(minutes: 4)));

    testWidgets('Aufhören: nichts übrig, kein Topf', (tester) async {
      final row = await cooking(tester);
      await show(tester, run(), find.text('Fertig'));
      await tap(tester, find.text('Aufhören'));
      await until(tester, find.text('Mach bitte Herd und Ofen aus.'));
      await takePicture(tester, 'c-aufhoeren');
      await tap(tester, find.text('Für heute gut so'));
      await tap(tester, find.text('Nichts übrig'));
      expect(await ask(tester, () => db.potsBetween(day, day)), isEmpty);
      expect((await ask(tester, () => db.cookDay(row.id)))!.state, CookState.stopped);
    });

    testWidgets('ein Gericht weglassen lässt das andere weiterlaufen', (tester) async {
      await cooking(tester);
      await show(tester, run(), find.text('Fertig'));
      await tap(tester, find.text('Aufhören'));
      await tap(tester, find.text('Ein Gericht weglassen'));
      await tap(tester, find.widgetWithText(OutlinedButton, 'Linsensuppe'));
      await until(tester, find.textContaining('Chili, etwa'));
    });

    testWidgets('nach langer Pause wird gefragt statt weitergemacht', (tester) async {
      await cooking(tester);
      clock = clock.add(const Duration(minutes: 90));
      await show(tester, run(), find.text('Weiterkochen oder neu planen?'));
      await takePicture(tester, 'c-pause');
      await tap(tester, find.text('Weiterkochen'));
      await until(tester, find.text('Fertig'));
    });

    testWidgets('Speichern klemmt: Hinweis, der Schritt bleibt offen', (tester) async {
      await cooking(tester);
      await show(tester, run(), find.text('Fertig'));
      await tester.runAsync(
        () =>
            db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON cook_runs BEGIN SELECT RAISE(ABORT, 'voll'); END"),
      );
      await tap(tester, find.text('Fertig'));
      await until(tester, find.text(notSaved));
      expect(find.textContaining('Linsensuppe, etwa 12\u00a0Minuten'), findsOneWidget);
    });

    testWidgets('klemmt der Kanal, zählt der Haken trotzdem', (tester) async {
      await cooking(tester);
      bells.broken = true;
      await show(tester, run(), find.text('Fertig'));
      await cookOn(tester, stop: () => find.text('Läuft nebenbei').evaluate().isNotEmpty);
      expect(find.text('Läuft nebenbei'), findsOneWidget);
    });

    testWidgets('Rückgängig nach dem Weglassen lässt den Timer wieder klingeln', (tester) async {
      await cooking(tester);
      await show(tester, run(), find.text('Fertig'));
      await cookOn(tester, stop: () => bells.timers.isNotEmpty);
      final before = {...bells.timers};
      await tester.pump(const Duration(seconds: 11));
      // die Sperre nach „Fertig“ zählt echte Zeit
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1100)));
      await tap(tester, find.text('Aufhören'));
      await tap(tester, find.text('Ein Gericht weglassen'));
      await tap(tester, find.widgetWithText(OutlinedButton, 'Linsensuppe'));
      await until(tester, find.textContaining('Linsensuppe ist weggelassen.'));
      expect(bells.timers, isEmpty);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, find.text('Läuft nebenbei'));
      expect(bells.timers, before);
    });

    testWidgets('ohne gestellten Timer sagt die Seite es', (tester) async {
      await cooking(tester);
      bells.broken = true;
      await show(tester, run(), find.text('Fertig'));
      await cookOn(tester, stop: () => find.text('Läuft nebenbei').evaluate().isNotEmpty);
      expect(find.textContaining('Der Timer läuft'), findsNothing);
      expect(find.text('Dieser Timer klingelt nicht. Die Restzeit steht nur hier.'), findsOneWidget);
      // beim nächsten Takt klappt es wieder
      bells.broken = false;
      await tester.pump(const Duration(minutes: 1));
      await settled(tester, db);
      expect(bells.timers, hasLength(1));
      expect(find.textContaining('klingelt nicht'), findsNothing);
    });

    testWidgets('Rezept ohne Schritte: Aufhören geht trotzdem', (tester) async {
      final row = await cooking(tester);
      await ask(tester, () => strip('Chili'));
      await show(tester, run(), find.text('Das Rezept hat sich geändert'));
      await tap(tester, find.text('Aufhören'));
      expect(await ask(tester, db.cookRun), isNull);
      expect((await ask(tester, () => db.cookDay(row.id)))!.state, CookState.stopped);
      expect(bells.cleared, greaterThan(0));
    });

    // Chili bis „30 Minuten köcheln“, danach ändert sich das Rezept
    Future<void> simmering(WidgetTester tester, List<String> Function(List<String> steps) edit) async {
      await cooking(tester, names: ['Chili']);
      await show(tester, run(), find.text('Fertig'));
      await cookOn(tester, stop: () => bells.timers.isNotEmpty);
      expect(find.textContaining('30 Minuten köcheln'), findsWidgets);
      await leave(tester);
      await ask(tester, () async {
        final chili = (await db.liveDishes()).firstWhere((dish) => dish.name == 'Chili');
        final steps = edit(chili.steps.split('\n'));
        await db.saveDish(
          DishesCompanion(id: Value(chili.id), steps: Value(steps.join('\n'))),
          '250 g Hackfleisch\n150 g Reis',
        );
      });
    }

    for (final (name, edit) in [
      ('ein erledigter Schritt davor geteilt', (List<String> steps) => ['Alles bereitlegen.', ...steps]),
      ('die offenen Schritte umgestellt', (List<String> steps) => [...steps.take(5), steps[6], steps[5]]),
    ]) {
      testWidgets('Rezept beim Kochen geändert, $name: Timer und Reis bleiben, wo sie waren', (tester) async {
        await simmering(tester, edit);
        final end = bells.timers.values.single;
        await show(tester, run(), find.text('Läuft nebenbei'));
        expect(find.textContaining('30 Minuten köcheln'), findsOneWidget);
        expect(find.textContaining('Chili, noch'), findsOneWidget);
        expect(find.textContaining('Reis, noch'), findsNothing);
        // sonst stünde neben dem Timer der Schritt davor
        expect(find.textContaining('Tomaten aus der Dose'), findsNothing);
        expect(bells.timers.values, [end]);
        await tap(tester, find.text('Alle Schritte'));
        expect(find.textContaining('Reis nach Packung'), findsWidgets);
      });
    }

    testWidgets('ein erledigter oder laufender Schritt fehlt jetzt: neu planen statt falscher Garzeit', (tester) async {
      await simmering(tester, (steps) => steps.sublist(1));
      await show(tester, run(), find.text('Das Rezept hat sich geändert'));
      expect(find.text('Fertig'), findsNothing);
      // die Uhr läuft weiter, bis Mika sich entscheidet
      expect(bells.timers, hasLength(1));
    });

    testWidgets('ein Ablauf von vor dem Update hat keine Schlüssel und läuft weiter', (tester) async {
      await cooking(tester, names: ['Chili']);
      await ask(tester, () async {
        for (var step = 0; step < 4; step++) {
          await db.markCook(CookMark(dish: 0, step: step, at: clock));
        }
        await db.markCook(
          CookMark(dish: 0, step: 4, at: clock),
          wait: CookWait(dish: 0, step: 4, end: clock.add(const Duration(minutes: 30))),
        );
      });
      await show(tester, run(), find.text('Läuft nebenbei'));
      expect(find.textContaining('Chili, noch 30'), findsOneWidget);
      expect(bells.timers.keys, ['0:4']);
    });

    testWidgets('solange „Rückgängig“ noch abgleicht, geht „Fertig“ nicht', (tester) async {
      await cooking(tester);
      await show(tester, run(), find.text('Fertig'));
      await cookOn(tester, steps: 1);
      final held = bells.held = Completer<void>();
      await tester.tap(find.text('Rückgängig'));
      await settled(tester, db);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1100)));
      await tester.tap(find.text('Fertig'));
      await settled(tester, db);
      held.complete();
      await settled(tester, db);
      expect(find.textContaining('Linsensuppe, etwa 12\u00a0Minuten'), findsOneWidget);
    });

    testWidgets('stumm: der Grund steht vor dem Anfangen und im Ablauf, der Knopf führt hin', (tester) async {
      bells.silent = [CookMute.channel, CookMute.volume];
      await ask(tester, () => planned());
      await show(tester, pick(), find.text(muteText(CookMute.volume)));
      expect(find.text('Anfangen'), findsOneWidget);
      await tap(tester, find.text('In Android öffnen').last);
      expect(bells.opened, [CookMute.volume]);
      await takePicture(tester, 'a-stumm');
      await leave(tester);
      await ask(tester, () async => db.startCook((await db.nextCook(day))!, clock));
      await show(tester, run(), find.text(muteText(CookMute.channel)));
      await takePicture(tester, 'c-stumm');
      // die Lautstärke ist wieder da, die Seite merkt es beim nächsten Takt
      bells.silent = const [];
      await tester.pump(const Duration(minutes: 1));
      await settled(tester, db);
      expect(find.text('In Android öffnen'), findsNothing);
    });

    testWidgets('App-Start: verlorene Timer klingeln wieder, übrig gebliebene nicht', (tester) async {
      await ask(tester, () async {
        final row = await planned(names: ['Linsensuppe']);
        await db.startCook(row, clock);
        final wait = CookWait(dish: 0, step: 0, end: clock.add(const Duration(minutes: 20)));
        await db.markCook(CookMark(dish: 0, step: 0, at: clock), wait: wait);
        bells.timers['7:7'] = clock;
        expect(await ringWaits(db, bells, () => clock), isEmpty);
        expect(bells.timers.keys, ['0:0']);
        bells.broken = true;
        expect(await ringWaits(db, bells, () => clock), {'0:0'});
        bells.broken = false;
        await db.endCookRun();
        await ringWaits(db, bells, () => clock);
        expect(bells.timers, isEmpty);
      });
    });

    testWidgets('läuft nichts, bleibt der Bildschirm nicht an', (tester) async {
      await show(tester, run(), find.text('Hier läuft gerade nichts.'));
      expect(kept.where((on) => on == true), isEmpty);
    });

    testWidgets('dunkel und 200 %', (tester) async {
      await cooking(tester);
      await show(tester, run(), find.text('Fertig'), scale: 2, look: Brightness.dark, size: const Size(360, 1800));
      await cookOn(tester, stop: () => bells.timers.isNotEmpty);
      expect(tester.takeException(), isNull);
      await takePicture(tester, 'c-dunkel-200');
    });
  });

  group('Karte', () {
    final live = ValueNotifier(null);
    Widget card() => Scaffold(
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [BatchCard(db: db, live: live, now: () => clock)],
      ),
    );

    testWidgets('ohne Gericht, mit Gericht, geplant, läuft', (tester) async {
      await show(tester, card(), find.text('Vorschläge ansehen'));
      await leave(tester);
      await ask(tester, () => template('Chili'));
      await show(tester, card(), find.text('Gerichte aussuchen'));
      await leave(tester);
      final row = await ask(tester, () => planned(names: ['Linsensuppe'], on: '2027-01-18'));
      await show(tester, card(), find.text('Montag: Linsensuppe, etwa 80\u00a0Minuten.'));
      await leave(tester);
      await ask(tester, () => db.saveCook(row, day: day, days: 4, perDay: 1, picks: picksOf(row)));
      await show(tester, card(), find.text('Anfangen'));
      await leave(tester);
      await ask(tester, () => db.startCook(row, clock));
      await show(tester, card(), find.textContaining('Du kochst gerade. Als Nächstes: Zwiebeln'));
    });

    testWidgets('gekocht: heute aus dem Kühlschrank, Vorabend auftauen, danach die Warnung', (tester) async {
      await ask(tester, () async {
        final row = await planned();
        final parts = await cookParts(db, row, await loadCookTimes());
        final share = shareOf(
          [for (final part in parts) part.pick.copyWith(kinds: part.dish.kinds)],
          days: 4,
          perDay: 1,
        );
        await db.shareCook(row, [
          for (final (i, part) in parts.indexed) (pick: part.pick, freeze: share.splits[i].freeze),
        ]);
      });
      await show(tester, card(), find.text('Heute gibt es Chili. Steht im Kühlschrank, am besten bis morgen.'));
      await leave(tester);
      db.day = '2027-01-18';
      await show(tester, card(), find.text('Heute gibt es Linsensuppe. Steht im Kühlschrank, am besten heute essen.'));
      expect(find.text('Für morgen: Chili heute Abend in den Kühlschrank legen.'), findsOneWidget);
      expect(find.text('Chili ist vom Samstag. Wenn du unsicher bist, lieber weg damit.'), findsOneWidget);
      await takePicture(tester, 'karte-gekocht');
      await tap(tester, find.text('Topf ist leer'));
      await until(tester, find.text('Heute gibt es Linsensuppe. Steht im Kühlschrank, am besten heute essen.'));
      expect(find.textContaining('Chili ist vom Samstag'), findsNothing);
    });

    testWidgets('über die Tagesgrenze: der Timer läuft weiter', (tester) async {
      await ask(tester, () async {
        final row = await planned(names: ['Linsensuppe']);
        await db.startCook(row, clock);
        final wait = CookWait(dish: 0, step: 0, end: clock.add(const Duration(minutes: 20)));
        await db.markCook(CookMark(dish: 0, step: 0, at: clock), wait: wait);
        await bells.start(wait.id, 'Linsensuppe', 20);
      });
      db.day = '2027-01-17';
      await show(tester, card(), find.textContaining('Du kochst gerade.'));
      expect(bells.timers, hasLength(1));
      expect(bells.cleared, 0);
    });

    testWidgets('ein Gericht ohne Schritte nimmt die Karte nicht mit', (tester) async {
      await ask(tester, () async {
        await planned(on: '2027-01-18');
        await strip('Chili');
      });
      await show(tester, card(), find.textContaining('Montag: Linsensuppe'));
      await leave(tester);
      await ask(tester, () async => db.startCook((await db.nextCook(day))!, clock));
      await show(tester, card(), find.textContaining('Das Rezept hat sich geändert'));
    });

    testWidgets('Ablauf vom Vortag fragt nach, der Topf zählt für den Kochtag', (tester) async {
      await cooking(tester, names: ['Chili']);
      db.day = '2027-01-17';
      await show(tester, card(), find.text('Ist das Essen vom Samstag fertig geworden?'));
      await tap(tester, find.text('Abfüllen'));
      await tap(tester, find.text('So ist es verteilt'));
      expect(bells.cleared, greaterThan(0));
      expect((await ask(tester, () => db.potsBetween(day, day))).single.name, 'Chili');
    });
  });
}
