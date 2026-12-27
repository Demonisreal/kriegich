import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/key.dart';
import 'package:schritt/features/help/help_screen.dart';
import 'package:schritt/features/help/hotlines.dart';
import 'package:schritt/features/help/plan_edit.dart';
import 'package:schritt/features/help/plan_screen.dart';
import 'package:schritt/features/help/poison.dart';
import 'package:schritt/features/household/household_screen.dart';
import 'package:schritt/features/restore/restore_screen.dart';
import 'package:schritt/features/signs/my_plan_screen.dart' show MyPlanScreen;
import 'package:schritt/features/signs/signs.dart' show myPlan;
import 'package:schritt/features/start/locked_out_screen.dart';
import 'package:schritt/features/therapy/skills_screen.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/today/today_screen.dart';
import 'package:schritt/features/today/token_sheet.dart';
import 'package:schritt/lock/lock_screen.dart';
import 'package:schritt/lock/unlocker.dart';
import 'package:schritt/main.dart' as app;
import 'package:schritt/notify/notifier.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

const note =
    'Bei Vergiftung oder zu viel von einem Medikament, auch wenn du noch nichts merkst. '
    'Bei Beschwerden oder wenn niemand abnimmt: 112.';
const therapy = 'Am besten füllst du das mit deiner Therapie aus. Kriegich liest nicht mit und ruft niemanden an.';
const planButton = 'Entsperren und Plan öffnen';
const quiet = 'Hier kannst du aufschreiben, was dir hilft.';

void main() {
  late AppDb db;
  late FakeUnlocker unlocker;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });

  setUp(() async {
    db = await bareDb();
    unlocker = FakeUnlocker(on: true);
    rootBundle.clear();
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  // übliche Handybreite
  Future<void> show(
    WidgetTester tester,
    Widget home, {
    Brightness look = Brightness.light,
    double scale = 1,
    Size size = const Size(360, 3000),
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          key: UniqueKey(),
          debugShowCheckedModeBanner: false,
          theme: buildTheme(look),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: scale == 1 ? null : AndroidScaler(scale)),
            child: child!,
          ),
          home: home,
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await settle(tester);
  }

  List<String> dialled({bool works = true}) {
    final numbers = <String>[];
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      ..setMockMethodCallHandler(channel, (call) async {
        numbers.add((call.arguments as Map)['url'] as String);
        return works;
      });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    return numbers;
  }

  Future<String> add(PlanKind kind, String body, [String? phone]) =>
      db.savePlanItem(stage: PlanStage.crisis, kind: kind, body: body, phone: phone);

  Future<void> fill() async {
    await add(PlanKind.sign, 'Ich schlafe kaum');
    await add(PlanKind.sign, 'Ich sage alles ab, gehe nicht mehr ans Telefon und lasse die Post ungeöffnet liegen');
    await add(PlanKind.help, 'Rausgehen');
    await add(PlanKind.help, 'Musik hören');
    await add(PlanKind.person, 'Ein Freund', '0000 1234');
    await add(PlanKind.person, 'Jemand aus der Familie');
    await add(PlanKind.person, 'Meine Praxis', '+49 (0)1234 99-88');
    await db.setRegion('nw');
  }

  Finder call(String name) => find.bySemanticsLabel(RegExp('^${RegExp.escape(name)} anrufen'));

  void numbersFirst(WidgetTester tester) {
    for (final number in ['0800 111 0 111', '0800 111 0 222', '112']) {
      expect(find.text(number), findsOneWidget, reason: number);
    }
  }

  // die Wahl gilt nur für diese Seite
  Future<void> poisonWithoutDb(WidgetTester tester) async {
    expect(find.textContaining('nach dem Entsperren'), findsNothing);
    expect(find.text(note), findsOneWidget);
    await tap(tester, find.text(chooseRegion));
    await tap(tester, find.text('Bayern'));
    expect(find.text('089 19240'), findsOneWidget);
    expect(find.text(note), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect((await tester.runAsync(db.prefs))!.region, isNull);
  }

  Future<void> blockWrites(WidgetTester tester, String on, String table) => tester.runAsync(
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );
  Future<void> unblock(WidgetTester tester) => tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));

  group('Wählen', () {
    test('Ziffern und ein führendes Plus, „(0)“ nur nach einer Ländervorwahl', () {
      for (final (typed, kept) in [
        ('112', '112'),
        ('0800 111 0 111', '08001110111'),
        ('(030) 123 45', '03012345'),
        ('030/12345', '03012345'),
        ('030 123-45', '03012345'),
        ('030 – 123 45', '03012345'),
        ('+49 (0)30 12345', '+493012345'),
        ('+49 ( 0 ) 30 12345', '+493012345'),
        ('(+49) 30 12345', '+493012345'),
        ('0049 30 12345', '00493012345'),
        ('0049 (0)30 12345', '00493012345'),
        ('+49 0551 19240', '+4955119240'),
        ('+49 (0551) 19240', '+4955119240'),
        ('(+49) 0551 19240', '+4955119240'),
        ('0049 0551 19240', '004955119240'),
        ('0049 (0551) 19240', '004955119240'),
        ('+43 (0)1 23450', '+43123450'),
        ('+39 06 12345', '+390612345'),
        ('0490 12345', '049012345'),
        ('(0)30 12345', '03012345'),
        ('Tel. 030 12345', '03012345'),
        ('030+12345', '03012345'),
        ('+', ''),
        ('weiß ich nicht', ''),
      ]) {
        expect(dialable(typed), kept, reason: typed);
      }
    });

    testWidgets('das Plus kommt beim Telefon an', (tester) async {
      final numbers = dialled();
      await tester.runAsync(() => add(PlanKind.person, 'Meine Praxis', '+49 (0)1234 99-88'));
      await show(tester, PlanScreen(db: db));
      await tap(tester, find.text('Meine Praxis'));
      expect(numbers, ['tel:+4912349988']);
    });

    for (final (why, setUpChannel) in [('Absage', true), ('kein Plugin', false)]) {
      testWidgets('klappt es nicht, steht die Nummer da: $why', (tester) async {
        if (setUpChannel) dialled(works: false);
        await show(tester, const HotlinesPage());
        await tap(tester, find.text('112'));
        expect(find.text('Anrufen klappt gerade nicht.'), findsOneWidget);
        expect(find.text('Die Nummer ist 112.'), findsOneWidget);
        await tap(tester, find.text('Schließen'));
        expect(find.byType(AlertDialog), findsNothing);
      });
    }
  });

  group('Giftnotruf', () {
    test('16 Länder, jede Nummer wortgleich in HERKUNFT.md und unverändert gewählt', () async {
      final centers = await loadPoison();
      final rows = [
        for (final line in File('assets/help/HERKUNFT.md').readAsLinesSync())
          if (line.startsWith('| ')) [for (final cell in line.split('|')) cell.trim()],
      ];
      expect({for (final c in centers) c.key}, hasLength(16));
      expect({for (final c in centers) c.land}, hasLength(16));
      for (final c in centers) {
        final row = rows.singleWhere((r) => r[1] == c.land);
        expect(row[2], c.name, reason: c.land);
        expect(row[3], c.number, reason: c.land);
        expect(row[4], startsWith('https://'), reason: c.land);
        expect(dialable(c.number!), c.number!.replaceAll(' ', ''), reason: c.land);
      }
    });

    testWidgets('ohne Auswahl Satz und 112, danach Nummer, Stelle und Land', (tester) async {
      final numbers = dialled();
      await show(tester, HelpScreen(db: db, today: ValueNotifier<Today?>(null)));
      numbersFirst(tester);
      expect(find.text(note), findsOneWidget);
      expect(find.text('Giftnotruf'), findsOneWidget);

      await tap(tester, find.text(chooseRegion));
      final sheet = find.byType(BottomSheet);
      expect(find.descendant(of: sheet, matching: find.byType(ListTile)), findsNWidgets(16));
      expect(find.descendant(of: sheet, matching: find.byIcon(Icons.check_rounded)), findsNothing);
      await tap(tester, find.text('Sachsen'));

      expect((await tester.runAsync(db.prefs))!.region, 'sn');
      expect(find.text(note), findsOneWidget);
      expect(tester.getTopLeft(find.text(note)).dy, greaterThan(tester.getBottomLeft(find.text('0361 730 730')).dy));
      expect(find.text('Giftnotruf Erfurt (GGIZ)\nSachsen'), findsOneWidget);
      expect(tester.getTopLeft(find.text('Giftnotruf')).dy, greaterThan(tester.getBottomLeft(find.text('112')).dy));
      await tap(tester, find.text('0361 730 730'));
      expect(numbers, ['tel:0361730730']);

      await tap(tester, find.text(chooseRegion));
      final chosen = find.ancestor(of: find.byIcon(Icons.check_rounded), matching: find.byType(ListTile));
      expect(find.descendant(of: chosen, matching: find.text('Sachsen')), findsOneWidget);
    });

    testWidgets('ein Land ohne Nummer zeigt Satz und 112', (tester) async {
      await tester.runAsync(() => db.setRegion('xx'));
      await show(
        tester,
        Scaffold(
          body: PoisonCard(db, load: () async => [(key: 'xx', land: 'Beispielland', name: 'Stelle', number: null)]),
        ),
      );
      expect(find.text(note), findsOneWidget);
      expect(find.byType(CallCard), findsNothing);
    });

    testWidgets('im Plan gewählt, steht es auch auf der Hilfe-Seite darunter', (tester) async {
      await show(tester, HelpScreen(db: db, today: ValueNotifier<Today?>(null)));
      await tap(tester, find.text(planRow));
      await tap(tester, find.text(chooseRegion));
      await tap(tester, find.text('Bayern'));
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(PlanScreen), findsNothing);
      expect(find.text('089 19240'), findsOneWidget);
    });
  });

  group('Datenbank nicht lesbar', () {
    testWidgets('Nummern bleiben, keine Plan-Zeile, das Bundesland geht trotzdem', (tester) async {
      await tester.runAsync(() async {
        await db.customStatement('DROP TABLE plan_items');
        await db.customStatement('DROP TABLE settings');
      });
      await show(tester, HelpScreen(db: db, today: ValueNotifier<Today?>(null)));
      numbersFirst(tester);
      expect(find.text(note), findsOneWidget);
      expect(find.text(planRow), findsNothing);
      await tap(tester, find.text(chooseRegion));
      await tap(tester, find.text('Hessen'));
      expect(find.text('06131 19240'), findsOneWidget);
      expect(find.text(notSaved), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('der Plan zeigt die Nummern und lässt es noch mal versuchen', (tester) async {
      await tester.runAsync(() => db.customStatement('ALTER TABLE plan_items RENAME TO weg'));
      await show(tester, PlanScreen(db: db));
      numbersFirst(tester);
      expect(find.text(quiet), findsNothing);
      await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO plan_items'));
      await tap(tester, find.text('Noch mal versuchen'));
      expect(find.text(quiet), findsOneWidget);
    });

    testWidgets('jede Sackgasse beim Start führt zu den Nummern', (tester) async {
      for (final cause in [const WrongKey(), const KeyMissing(), const KeyUnreadable(), StateError('x')]) {
        await show(tester, stuckOn(cause, onStartOver: () async {}));
        await tap(tester, find.text('Hilfe'));
        numbersFirst(tester);
        expect(find.text(planButton), findsNothing);
        expect(find.text(planRow), findsNothing);
        await poisonWithoutDb(tester);
      }
    });

    testWidgets('auch der Bildschirm nach dem Einspielen', (tester) async {
      await show(tester, RestoreReadyScreen(FakeRestoreHost()));
      await tap(tester, find.text('Hilfe'));
      await poisonWithoutDb(tester);
    });

    testWidgets('scheitert der Kaltstart mit Plan, bleiben die Nummern', (tester) async {
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      final messenger = tester.binding.defaultBinaryMessenger
        ..setMockMethodCallHandler(paths, (_) async => throw PlatformException(code: 'weg'));
      addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
      await tester.runAsync(() => app.start(plan: true));
      await tester.pumpAndSettle();
      expect(find.byType(CantOpenScreen), findsOneWidget);
      await tester.tap(find.text('Hilfe'));
      await tester.pumpAndSettle();
      expect(find.text('0800 111 0 111'), findsOneWidget);
    });
  });

  group('Plan', () {
    testWidgets('leer: nur die Nummern und die ruhige Zeile', (tester) async {
      await show(tester, HelpScreen(db: db, today: ValueNotifier<Today?>(null)));
      expect(tester.getTopLeft(find.text(planRow)).dy, greaterThan(tester.getBottomLeft(find.text(chooseRegion)).dy));
      await tap(tester, find.text(planRow));
      numbersFirst(tester);
      expect(find.text(quiet), findsOneWidget);
      for (final heading in [signHeading, helpHeading, personHeading]) {
        expect(find.text(heading), findsNothing, reason: heading);
      }
    });

    testWidgets('gefüllt: Nummern zuerst, dann die drei Teile in eigener Reihenfolge', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(fill);
      await show(tester, PlanScreen(db: db));
      final order = [
        '0800 111 0 111',
        '0800 111 0 222',
        '112',
        '0228 19240',
        signHeading,
        'Ich schlafe kaum',
        helpHeading,
        'Rausgehen',
        'Musik hören',
        personHeading,
        'Ein Freund',
        'Jemand aus der Familie',
        'Meine Praxis',
      ];
      final tops = [for (final text in order) tester.getTopLeft(find.text(text)).dy];
      expect(tops, [...tops]..sort());
      expect(find.text(therapy), findsNothing);
      expect(call('Ein Freund'), findsOneWidget);
      expect(call('Meine Praxis'), findsOneWidget);
      expect(call('Jemand aus der Familie'), findsNothing);
      expect(call('Telefonseelsorge'), findsNWidgets(2));
      expect(call('Notruf'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets(
      '„Mein Plan“ steht eingeschaltet immer da, ausgeschaltet nur mit Einträgen; seine „Hilfe“ führt hierher zurück',
      (tester) async {
        Future<ValueNotifier<Today?>> today({required bool on}) async => (await tester.runAsync(() async {
          await db.savePrefs(SettingsCompanion(signsOn: Value(on)));
          return ValueNotifier<Today?>(await loadToday(db, await db.today(), boegen: () async => const []));
        }))!;
        await show(tester, HelpScreen(db: db, today: await today(on: false)));
        expect(find.text(myPlan), findsNothing);
        await show(tester, HelpScreen(db: db, today: await today(on: true)));
        expect(find.text(myPlan), findsOneWidget);
        await tester.runAsync(
          () => db.savePlanItem(stage: PlanStage.early, kind: PlanKind.person, body: 'Ein Freund', phone: '0000 1234'),
        );
        await show(tester, HelpScreen(db: db, today: await today(on: false)));
        await tap(tester, find.text(myPlan));
        expect(call('Ein Freund'), findsOneWidget);
        expect(find.byType(MyPlanScreen), findsOneWidget);
        await tap(tester, find.text('Hilfe').last);
        expect(find.byType(MyPlanScreen), findsNothing);
        expect(find.byType(HelpScreen), findsOneWidget);
      },
    );

    testWidgets('andere Stufen stehen nicht da', (tester) async {
      await tester.runAsync(() => db.savePlanItem(stage: PlanStage.early, kind: PlanKind.sign, body: 'Früh'));
      await show(tester, PlanScreen(db: db));
      expect(find.text('Früh'), findsNothing);
      expect(find.text(quiet), findsOneWidget);
    });
  });

  group('Bearbeiten', () {
    Future<List<(PlanKind, String, String?)>> stored(WidgetTester tester) async => [
      for (final e in (await tester.runAsync(() => db.livePlanItems(PlanStage.crisis)))!) (e.kind, e.body, e.phone),
    ];

    testWidgets('Vorschläge und eigenes Feld, der Plan zeigt es danach', (tester) async {
      await show(tester, PlanScreen(db: db));
      await tap(tester, find.text('Bearbeiten'));
      expect(find.text(therapy), findsOneWidget);
      expect(await stored(tester), isEmpty);
      await tap(tester, find.widgetWithText(ActionChip, 'Zeichen'));
      await tap(tester, find.text('Ich schlafe kaum'));
      await tester.enterText(find.byType(TextField), 'Ich esse nichts mehr');
      await tester.pump();
      await tap(tester, find.text('Anlegen'));
      expect(await stored(tester), [
        (PlanKind.sign, 'Ich schlafe kaum', null),
        (PlanKind.sign, 'Ich esse nichts mehr', null),
      ]);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(PlanEditScreen), findsNothing);
      expect(find.text('Ich esse nichts mehr'), findsOneWidget);
    });

    testWidgets('eigene Skills stehen nur mit dem Bereich dabei, doppelte nicht', (tester) async {
      await tester.runAsync(() async {
        await db.setDbtOn(true);
        await db.addSkill('Igelball', high: true);
        await db.addSkill('musik hören', high: false);
      });
      await show(tester, PlanEditScreen(db: db));
      await tap(tester, find.widgetWithText(ActionChip, 'Was hilft'));
      expect(find.text('Igelball'), findsOneWidget);
      expect(find.text('Musik hören'), findsOneWidget);
      expect(find.text('musik hören'), findsNothing);

      await tester.runAsync(() => db.setDbtOn(false));
      await show(tester, PlanEditScreen(db: db));
      await tap(tester, find.widgetWithText(ActionChip, 'Was hilft'));
      expect(find.text('Igelball'), findsNothing);
    });

    testWidgets('Person: nichts vorgewählt, Nummer freiwillig, darunter steht, was gewählt wird', (tester) async {
      await show(tester, PlanEditScreen(db: db));
      await tap(tester, find.text('Person oder Stelle'));
      expect(find.text('Eine Nummer, wenn du magst'), findsOneWidget);
      expect(tester.widgetList<ChoiceChip>(find.byType(ChoiceChip)).any((c) => c.selected), isFalse);
      await tap(tester, find.text('Meine Praxis'));
      await tester.enterText(find.byType(TextField).last, '+49 (0)1234 12-34');
      await tester.pump();
      expect(find.text('Gewählt wird +4912341234.'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, 'weiß ich nicht');
      await tester.pump();
      expect(find.text('Darin steht keine Nummer zum Anrufen.'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, '');
      await tester.pump();
      await tap(tester, find.text('Speichern'));
      expect(await stored(tester), [(PlanKind.person, 'Meine Praxis', null)]);
    });

    testWidgets('Nummer ohne Namen: ein Satz sagt, was fehlt, und geht mit dem Namen weg', (tester) async {
      const missing = 'Schreib noch dazu, wer das ist.';
      await show(tester, PlanEditScreen(db: db));
      await tap(tester, find.text('Person oder Stelle'));
      await tester.enterText(find.byType(TextField).last, '0000 1234');
      await tester.pump();
      expect(find.text(missing), findsNothing);
      await tap(tester, find.text('Speichern'));
      expect(find.text(missing), findsOneWidget);
      expect(await stored(tester), isEmpty);
      await tester.enterText(find.byType(TextField).first, 'Ein Freund');
      await tester.pump();
      expect(find.text(missing), findsNothing);
      await tap(tester, find.text('Speichern'));
      expect(await stored(tester), [(PlanKind.person, 'Ein Freund', '0000 1234')]);
    });

    for (final works in [true, false]) {
      testWidgets('„Rückgängig“ auf der Plan-Seite ${works ? 'holt zurück' : 'sagt, wenn es scheitert'}', (
        tester,
      ) async {
        await tester.runAsync(() => add(PlanKind.help, 'Rausgehen'));
        await show(tester, PlanScreen(db: db));
        await tap(tester, find.text('Bearbeiten'));
        await tap(tester, find.text('Ändern'));
        await tap(tester, find.text('Löschen'));
        await tester.binding.handlePopRoute();
        await settle(tester);
        expect(find.byType(PlanEditScreen), findsNothing);
        expect(find.text('Rausgehen'), findsNothing);
        if (!works) await blockWrites(tester, 'UPDATE', 'plan_items');
        await tap(tester, find.text('Rückgängig'));
        expect(find.text('Rausgehen'), works ? findsOneWidget : findsNothing);
        expect(find.text(notSaved), works ? findsNothing : findsOneWidget);
      });
    }

    testWidgets('eigener Text bleibt bei einem Schreibfehler stehen', (tester) async {
      await show(tester, PlanEditScreen(db: db));
      await blockWrites(tester, 'INSERT', 'plan_items');
      await tap(tester, find.widgetWithText(ActionChip, 'Zeichen'));
      await tester.enterText(find.byType(TextField), 'Ich esse nichts mehr');
      await tester.pump();
      await tap(tester, find.text('Anlegen'));
      expect(find.text(notSaved), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Ich esse nichts mehr'), findsOneWidget);
      await unblock(tester);
      await tap(tester, find.text('Anlegen'));
      expect(find.byType(TextField), findsNothing);
      expect(await stored(tester), [(PlanKind.sign, 'Ich esse nichts mehr', null)]);
    });

    testWidgets('ebenso bei den Skills und im Haushalt', (tester) async {
      await tester.runAsync(() => db.addRoom('Bad'));
      for (final (page, chip, table) in [
        (SkillsScreen(db: db), 'Skill', 'skills'),
        (HouseholdScreen(db: db), 'Sache', 'tasks'),
      ]) {
        await show(tester, page);
        await blockWrites(tester, 'INSERT', table);
        await tap(tester, find.widgetWithText(ActionChip, chip).first);
        await tester.enterText(find.byType(TextField).first, 'Etwas Eigenes');
        await tester.pump();
        await tap(tester, find.text('Anlegen'));
        expect(tester.takeException(), isNull);
        expect(find.text(notSaved), findsOneWidget, reason: chip);
        expect(find.widgetWithText(TextField, 'Etwas Eigenes'), findsOneWidget, reason: chip);
        await unblock(tester);
        await tap(tester, find.text('Anlegen'));
        expect(find.byType(TextField), findsNothing, reason: chip);
        expect(find.text('Etwas Eigenes'), findsOneWidget, reason: chip);
      }
    });

    testWidgets('ändern, löschen und zurückholen', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() => add(PlanKind.person, 'Ein Freund', '0000 1234'));
      await show(tester, PlanEditScreen(db: db));
      expect(find.bySemanticsLabel('Ein Freund, 0000 1234 ändern'), findsOneWidget);
      await tap(tester, find.text('Ändern'));
      await tester.enterText(find.byType(TextField).last, '0000 5678');
      await tester.pump();
      await tap(tester, find.text('Speichern'));
      expect(await stored(tester), [(PlanKind.person, 'Ein Freund', '0000 5678')]);
      await tap(tester, find.text('Ändern'));
      await tap(tester, find.text('Löschen'));
      expect(await stored(tester), isEmpty);
      await tap(tester, find.text('Rückgängig'));
      expect(await stored(tester), [(PlanKind.person, 'Ein Freund', '0000 5678')]);
      expect(find.text('Ein Freund\n0000 5678'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('ziehen ändert die Reihenfolge nur in der eigenen Liste', (tester) async {
      await tester.runAsync(fill);
      await show(tester, PlanEditScreen(db: db));
      final grip = find.byIcon(Icons.drag_handle_rounded);
      final from = tester.getCenter(grip.at(2));
      final hand = await tester.startGesture(from);
      await tester.pump(const Duration(milliseconds: 100));
      for (var i = 0; i < 10; i++) {
        await hand.moveBy(const Offset(0, 9));
        await tester.pump(const Duration(milliseconds: 20));
      }
      await hand.up();
      await settle(tester);
      final bodies = [
        for (final (kind, body, _) in await stored(tester))
          if (kind == PlanKind.help) body,
      ];
      expect(bodies, ['Musik hören', 'Rausgehen']);
      expect(
        [
          for (final (kind, body, _) in await stored(tester))
            if (kind == PlanKind.person) body,
        ],
        ['Ein Freund', 'Jemand aus der Familie', 'Meine Praxis'],
      );
    });

    testWidgets('lässt es sich nicht speichern, bleibt das Getippte im Sheet', (tester) async {
      await show(tester, PlanEditScreen(db: db));
      await tap(tester, find.text('Person oder Stelle'));
      await tester.enterText(find.byType(TextField).first, 'Meine Therapie');
      await tester.pump();
      await tester.runAsync(() => db.customStatement('ALTER TABLE plan_items RENAME TO weg'));
      await tap(tester, find.text('Speichern'));
      expect(find.text(notSaved), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Meine Therapie'), findsOneWidget);
    });
  });

  group('An der Sperre', () {
    Future<List<bool>> lock(WidgetTester tester, Unlock outcome) async {
      final opened = <bool>[];
      unlocker.next = outcome;
      await show(tester, LockScreen(unlocker: unlocker, onUnlocked: ({plan = false}) => opened.add(plan)));
      await tap(tester, find.text('Hilfe'));
      numbersFirst(tester);
      await poisonWithoutDb(tester);
      expect(unlocker.asked, 0);
      await tap(tester, find.text(planButton));
      expect(unlocker.asked, 1);
      return opened;
    }

    for (final outcome in [Unlock.done, Unlock.noLock]) {
      testWidgets('${outcome.name} öffnet mit Plan', (tester) async {
        expect(await lock(tester, outcome), [true]);
      });
    }

    for (final (outcome, why) in [
      (Unlock.cancelled, null),
      (Unlock.wait, 'Zu viele Versuche. Warte kurz, dann geht es wieder.'),
      (Unlock.pin, 'Nimm die PIN deines Handys.'),
      (Unlock.failed, 'Das hat nicht geklappt. Versuch es noch mal.'),
    ]) {
      testWidgets('${outcome.name}: die Nummern bleiben, der Satz steht auf der Seite', (tester) async {
        expect(await lock(tester, outcome), isEmpty);
        numbersFirst(tester);
        for (final text in ['Zu viele', 'Nimm die', 'Das hat nicht']) {
          expect(find.textContaining(text), why != null && why.startsWith(text) ? findsOneWidget : findsNothing);
        }
        unlocker.next = Unlock.done;
        await tap(tester, find.text(planButton));
        expect(unlocker.asked, 2);
      });
    }

    testWidgets('„Entsperren“ allein öffnet ohne Plan', (tester) async {
      final opened = <bool>[];
      await show(tester, LockScreen(unlocker: unlocker, onUnlocked: ({plan = false}) => opened.add(plan)));
      await tap(tester, find.text('Entsperren'));
      expect(opened, [false]);
    });

    // räumt auch nach einem Fehlschlag ab, sonst hinge db.close() im tearDown am offenen Timer
    void rootTest(String name, Future<void> Function(WidgetTester tester) body) => testWidgets(name, (tester) async {
      try {
        await body(tester);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 1));
      }
    });

    var clock = DateTime(2026, 12, 8, 10);
    late FakeNotifier notifier;
    Future<void> root(WidgetTester tester, {bool plan = false, String? launch, FakeShare? shared}) async {
      notifier = FakeNotifier();
      final cal = FakeCalendars();
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(onboarded: Value(true))));
      await tester.pumpWidget(
        app.SchrittApp(
          db: db,
          notifier: notifier,
          calendars: cal,
          replanner: Replanner(db, notifier, cal, vision: FakeVision(), dir: Directory.systemTemp),
          unlocker: unlocker,
          now: () => clock,
          shared: shared,
          recipes: FakeRecipes(),
          launchPayload: launch,
          plan: plan,
        ),
      );
    }

    Future<void> away(WidgetTester tester) async {
      for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      clock = clock.add(const Duration(minutes: 6));
      for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await settle(tester);
    }

    rootTest('Kaltstart mit Plan wartet nicht auf „Heute“', (tester) async {
      final shared = FakeShare()..waiting = 'https://kochen.example/suppe';
      await root(tester, plan: true, shared: shared);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('0800 111 0 111'), findsOneWidget);
      await settle(tester);
      expect(find.byType(PlanScreen), findsOneWidget);
      expect(shared.waiting, isNotNull);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(TodayScreen), findsOneWidget);
    });

    rootTest('nach dem Hintergrund: Plan statt Benachrichtigung, und nie zweimal', (tester) async {
      await root(tester);
      await settle(tester);
      for (var i = 0; i < 2; i++) {
        await away(tester);
        expect(find.byType(LockScreen), findsOneWidget);
        notifier.tapped.add(eveningPayload);
        await settle(tester);
        await tester.tap(find.text('Hilfe'));
        await settle(tester);
        await tester.tap(find.text(planButton));
        await settle(tester);
        expect(find.byType(LockScreen), findsNothing);
        expect(find.byType(PlanScreen, skipOffstage: false), findsOneWidget);
        expect(find.byType(TokenSheet, skipOffstage: false), findsNothing);
      }
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(TodayScreen), findsOneWidget);
    });
  });

  test('der Plan steht in keiner Benachrichtigung, keinem Kalender und keiner PDF', () {
    for (final dir in ['lib/notify', 'lib/calendar', 'lib/watch', 'lib/features/history']) {
      for (final file in Directory(dir).listSync(recursive: true).whereType<File>()) {
        expect(file.readAsStringSync().toLowerCase(), isNot(contains('planitem')), reason: file.path);
      }
    }
    for (final file in ['plan_screen', 'plan_edit', 'poison', 'hotlines']) {
      final code = File('lib/features/help/$file.dart').readAsStringSync();
      for (final log in ['debugPrint', 'print(', 'logCause', ' log(']) {
        expect(code, isNot(contains(log)), reason: '$file: $log');
      }
    }
    expect(jsonDecode(File('assets/help/giftnotruf.json').readAsStringSync()), hasLength(16));
  });

  final states = <String, (Widget Function(), Future<void> Function(WidgetTester)?)>{
    'hilfe_leer': (() => HelpScreen(db: db, today: ValueNotifier<Today?>(null)), null),
    'hilfe_gesperrt': (
      () => HotlinesPage(onPlan: () async => 'Nimm die PIN deines Handys.'),
      (t) async {
        await t.tap(find.text(planButton));
        await settle(t);
      },
    ),
    'plan_leer': (() => PlanScreen(db: db), null),
    'plan': (() => PlanScreen(db: db), (t) => t.runAsync(fill)),
    'bearbeiten': (() => PlanEditScreen(db: db), (t) => t.runAsync(fill)),
    'land': (() => HelpScreen(db: db, today: ValueNotifier<Today?>(null)), null),
    'person': (() => PlanEditScreen(db: db), null),
    'anruf': (() => const HotlinesPage(), null),
  };

  for (final MapEntry(key: name, value: (page, before)) in states.entries) {
    for (final (kind, look, scale) in [
      ('hell', Brightness.light, 1.0),
      ('dunkel', Brightness.dark, 1.0),
      ('200', Brightness.light, 2.0),
    ]) {
      testWidgets('Bild $name, $kind', (tester) async {
        final semantics = tester.ensureSemantics();
        final filled = name == 'plan' || name == 'bearbeiten';
        if (filled) await before!(tester);
        final sheet = ['land', 'person', 'anruf'].contains(name);
        final size = Size(360, sheet || name.startsWith('hilfe_g') ? 780 : (scale == 2 ? 2600 : 1500));
        await show(tester, page(), look: look, scale: scale, size: size);
        if (!filled && before != null) await before(tester);
        if (name == 'land') await tap(tester, find.text(chooseRegion));
        if (name == 'person') {
          await tap(tester, find.text('Person oder Stelle'));
          await tester.enterText(find.byType(TextField).first, 'Meine Praxis');
          await tester.enterText(find.byType(TextField).last, '+49 (0)1234 99-88');
          await settle(tester);
        }
        if (name == 'anruf') await tap(tester, find.text('0800 111 0 111'));
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        // mit echter Schrift misst sie bei 13 dp nur die Kantenglättung
        if (pictures == null && !sheet) await expectLater(tester, meetsGuideline(textContrastGuideline));
        await takePicture(tester, '${name}_$kind');
        semantics.dispose();
      });
    }
  }
}
