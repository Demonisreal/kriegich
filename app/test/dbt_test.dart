import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/rendering.dart' show CustomSemanticsAction, RenderParagraph, SemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/help/help_screen.dart';
import 'package:schritt/features/help/hotlines.dart';
import 'package:schritt/features/history/evening_check.dart';
import 'package:schritt/features/history/labels.dart';
import 'package:schritt/features/history/pdf_export.dart';
import 'package:schritt/features/history/pdf_parts.dart';
import 'package:schritt/features/settings/areas_screen.dart';
import 'package:schritt/features/therapy/dbt_screen.dart';
import 'package:schritt/features/therapy/diary_card.dart';
import 'package:schritt/features/shell/suggestions.dart';
import 'package:schritt/features/therapy/skills_screen.dart';
import 'package:schritt/features/therapy/tension_sheet.dart';
import 'package:schritt/features/therapy/therapy_screen.dart';
import 'package:schritt/features/therapy/therapy_settings.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart' show bareDb, berlin, settled;

const urges = ['Selbstverletzung', 'Suizidgedanken', 'Substanzen'];

void main() {
  late AppDb db;
  late String today;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    final figtree = FontLoader('Figtree');
    for (final cut in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
      figtree.addFont(rootBundle.load('assets/fonts/Figtree-$cut.ttf'));
    }
    await figtree.load();
  });

  setUp(() async {
    db = await bareDb();
    today = await db.today();
    await db.setGoal(1, daysBefore(today, 60));
    await db.savePrefs(const SettingsCompanion(onboarded: Value(true)));
    rootBundle.clear();
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<void> until(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 50 && finder.evaluate().isEmpty; i++) {
      await settle(tester);
    }
    expect(finder, findsWidgets);
  }

  // übliche Handybreite, hoch genug für alles
  Future<void> show(WidgetTester tester, Widget home, Finder ready, {double scale = 1}) async {
    tester.view.physicalSize = const Size(1080, 15000);
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildTheme(Brightness.light),
        supportedLocales: const [Locale('de')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: home,
      ),
    );
    await until(tester, ready);
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await settle(tester);
  }

  Future<void> openSheet(
    WidgetTester tester,
    Future<void> Function(BuildContext) open,
    Finder ready, {
    double scale = 1,
  }) async {
    final button = Scaffold(
      body: Builder(
        builder: (context) => TextButton(onPressed: () => open(context), child: const Text('auf')),
      ),
    );
    await show(tester, button, find.text('auf'), scale: scale);
    await tester.tap(find.text('auf'));
    await until(tester, ready);
  }

  Future<void> check(WidgetTester tester, {double scale = 1}) =>
      openSheet(tester, (context) => showEveningCheck(context, db, today), find.text('Fertig'), scale: scale);

  // Pille mit dem, was TalkBack liest
  Finder spoken(String label) => find.ancestor(
    of: find.byWidgetPredicate((w) => w is Text && w.semanticsLabel == label),
    matching: find.byType(ChoiceChip),
  );
  bool picked(WidgetTester tester, String label) => tester.widget<ChoiceChip>(spoken(label)).selected;

  Future<Map<String, String>> ids() async => {for (final f in await db.liveDiaryFields()) f.label: f.id};

  Future<List<String>> labels(DiaryKind kind) async => [
    for (final f in await db.liveDiaryFields())
      if (f.kind == kind) f.label,
  ];

  Future<void> card(
    int back,
    Map<String, int> strengths, {
    List<String> acted = const [],
    Set<String> skills = const {},
  }) async {
    final of = await ids();
    final day = daysBefore(today, back);
    final had = (await db.dayLogBefore(day)).draft;
    await db.saveDayLog(
      day,
      DayLogDraft(
        mood: had.mood,
        diary: (
          values: strengths.map((label, n) => MapEntry(of[label]!, n)),
          acted: {for (final label in acted) of[label]!},
          skills: skills,
        ),
      ),
    );
  }

  List<String> dialled() {
    final numbers = <String>[];
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      ..setMockMethodCallHandler(channel, (call) async {
        numbers.add((call.arguments as Map)['url'] as String);
        return true;
      });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    return numbers;
  }

  group('Datenbank', () {
    test('Standardfelder nur beim ersten Einschalten, keine Skills', () async {
      expect((await db.prefs()).dbtOn, isFalse);
      expect(await db.liveDiaryFields(), isEmpty);
      await db.setDbtOn(true);
      expect(await labels(DiaryKind.feeling), ['Traurigkeit', 'Angst', 'Wut', 'Scham', 'Freude']);
      expect(await labels(DiaryKind.urge), urges);
      expect(await db.liveSkills(), isEmpty);

      await db.deleteDiaryField((await ids())['Scham']!);
      await db.setDbtOn(false);
      await db.setDbtOn(true);
      expect(await db.liveDiaryFields(), hasLength(7));
      for (final id in (await ids()).values) {
        await db.deleteDiaryField(id);
      }
      await db.setDbtOn(false);
      await db.setDbtOn(true);
      expect(await db.liveDiaryFields(), isEmpty);
    });

    test('Karte: Rückgängig stellt sie her, eine leere Karte wird gelöscht, je Tag bleibt eine Zeile', () async {
      await db.setDbtOn(true);
      final wut = (await ids())['Wut']!;
      Diary of(int n) => (values: {wut: n}, acted: const {}, skills: const {});
      await db.saveDayLog(today, DayLogDraft(mood: 3, diary: of(2)));
      final before = await db.saveDayLog(today, DayLogDraft(mood: 4, diary: of(5)));
      expect(diaryOf((await db.diaryCardsBetween(today, today)).single).values, {wut: 5});
      await db.restoreDayLog(today, before);
      expect(diaryOf((await db.diaryCardsBetween(today, today)).single).values, {wut: 2});
      expect((await db.dayLog(today)).$1!.mood, 3);

      await db.saveDayLog(today, const DayLogDraft(mood: 3));
      expect(await db.diaryCardsBetween(today, today), isEmpty);
      await db.saveDayLog(today, DayLogDraft(mood: 3, diary: of(1)));
      expect(await db.select(db.diaryCards).get(), hasLength(1));
    });

    test('Abend-Check gilt mit einer Karte allein als eingetragen, aber nur mit dem Bereich', () async {
      await db.savePrefs(const SettingsCompanion(moodOn: Value(false), sleepOn: Value(false)));
      await db.setDbtOn(true);
      expect(await db.dayEntered(today), isFalse);
      await card(0, {'Freude': 0});
      expect(await db.dayEntered(today), isTrue);
      await db.setDbtOn(false);
      expect(await db.dayEntered(today), isFalse);
    });
  });

  group('Spannung', () {
    Future<void> help(WidgetTester tester) async {
      final t = (await tester.runAsync(() => loadToday(db, today)))!;
      await show(tester, HelpScreen(db: db, today: ValueNotifier<Today?>(t)), find.byType(Hotlines));
    }

    Future<void> skills() async {
      await db.setDbtOn(true);
      await db.addSkill('Eis', high: true);
      await db.addSkill('Igelball', high: true);
      await db.addSkill('Spaziergang', high: false);
    }

    testWidgets('Bereich aus: auf der Hilfe-Seite steht nichts davon', (tester) async {
      await help(tester);
      expect(find.text(addTensionText), findsNothing);
      expect(find.text(skillsHeading), findsNothing);
    });

    testWidgets('ab der Schwelle die einen Skills mit „Hilfe“, darunter die anderen ohne', (tester) async {
      await tester.runAsync(skills);
      await help(tester);
      await tap(tester, find.text(addTensionText));
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Speichern')).onPressed, isNull);
      await tap(tester, find.text('80'));
      await tap(tester, find.text('Speichern'));
      await until(tester, find.text('Eingetragen.'));
      final sheet = find.byType(TensionSheet);
      Finder link(String text) => find.descendant(of: sheet, matching: find.text(text));
      expect(link('Eis'), findsOneWidget);
      expect(link('Igelball'), findsOneWidget);
      expect(link('Spaziergang'), findsNothing);
      expect(find.byType(HotlinesPage), findsNothing);
      expect((await tester.runAsync(() => db.tensionBetween(today, today)))!.single.value, 80);
      await tap(tester, link('Hilfe'));
      expect(find.byType(HotlinesPage), findsOneWidget);
      await tester.binding.handlePopRoute();
      await settle(tester);
      await tap(tester, find.text('Fertig'));

      await tap(tester, find.text(addTensionText));
      await tap(tester, find.text('60'));
      await tap(tester, find.text('Speichern'));
      await until(tester, find.text('Eingetragen.'));
      expect(link('Spaziergang'), findsOneWidget);
      expect(link('Eis'), findsNothing);
      expect(link('Hilfe'), findsNothing);
    });

    testWidgets('eine andere Schwelle wirkt, „Rückgängig“ führt zurück zur Auswahl', (tester) async {
      await tester.runAsync(skills);
      await show(tester, DbtScreen(db: db), find.text('70'));
      for (final _ in [1, 2, 3]) {
        await tap(tester, find.byTooltip('Zehn weniger'));
      }
      expect((await tester.runAsync(db.prefs))!.tensionAt, 40);

      await openSheet(tester, (context) => showTensionSheet(context, db), find.text('Speichern'));
      await tap(tester, find.text('40'));
      await tap(tester, find.text('Speichern'));
      await until(tester, find.text('Eis'));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, find.text('Speichern'));
      expect(picked(tester, 'Spannung 40'), isTrue);
      expect(await tester.runAsync(() => db.tensionBetween(daysBefore(today, 1), today)), isEmpty);
    });

    testWidgets('ohne Skills führt der Knopf hin, danach stehen sie im Sheet', (tester) async {
      await tester.runAsync(() => db.setDbtOn(true));
      await openSheet(tester, (context) => showTensionSheet(context, db), find.text('Speichern'));
      await tap(tester, find.text('100'));
      await tap(tester, find.text('Speichern'));
      await until(tester, find.text('Skills eintragen'));
      await tap(tester, find.text('Skills eintragen'));
      await until(tester, find.text(highSkills));
      await tap(tester, find.widgetWithText(ActionChip, 'Skill').first);
      await tester.enterText(find.byType(TextField), 'Eis');
      await tester.pump();
      await tap(tester, find.text('Anlegen'));
      await until(tester, find.byTooltip('Eis löschen'));
      await tester.binding.handlePopRoute();
      await until(tester, find.descendant(of: find.byType(TensionSheet), matching: find.text('Eis')));
    });

    for (final scale in [1.0, 2.0]) {
      testWidgets('elf Werte, mindestens 56 hoch, „100“ ungebrochen bei ${(scale * 100).round()} %', (tester) async {
        await openSheet(tester, (context) => showTensionSheet(context, db), find.text('100'), scale: scale);
        for (var n = 0; n <= 100; n += 10) {
          final pill = spoken('Spannung $n');
          final area = tester.getSize(find.descendant(of: pill, matching: find.byType(Material)).first);
          expect(area.width, greaterThan(70), reason: '$n');
          expect(area.height, greaterThanOrEqualTo(56), reason: '$n');
          final text = tester.renderObject<RenderParagraph>(find.descendant(of: pill, matching: find.byType(RichText)));
          expect(area.width - text.getMinIntrinsicWidth(double.infinity), greaterThanOrEqualTo(10), reason: '$n');
        }
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('Tagebuchkarte', () {
    testWidgets('Bereich aus: der Abend-Check zeigt nichts davon', (tester) async {
      await check(tester);
      expect(find.byType(DiaryFold), findsNothing);
      expect(find.text('Weiteres'), findsNothing);
    });

    testWidgets('steht eingeklappt als letzte Zeile unter „Weiteres“, „Hilfe“ immer oben darin', (tester) async {
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(bodyOn: Value(true), symptomsOn: Value(true)));
        await db.setDbtOn(true);
      });
      await check(tester);
      final top = tester.getTopLeft(find.text(diaryHeading)).dy;
      expect(top, greaterThan(tester.getTopLeft(find.text('Weiteres')).dy));
      expect(top, greaterThan(tester.getTopLeft(find.text(symptomsHeading)).dy));
      expect(find.text('Traurigkeit'), findsNothing);
      await tap(tester, find.text(diaryHeading));
      expect(tester.getBottomLeft(find.text('Hilfe')).dy, lessThan(tester.getTopLeft(find.text('Traurigkeit')).dy));
      expect(find.text(offerText), findsNothing);
      expect(find.textContaining('estern'), findsNothing);
      await tap(tester, find.text('Hilfe'));
      expect(find.byType(HotlinesPage), findsOneWidget);
    });

    testWidgets('Drang 4 bietet an, nichts öffnet sich, „Fertig“ speichert, „Rückgängig“ holt zurück', (tester) async {
      final numbers = dialled();
      await tester.runAsync(() => db.setDbtOn(true));
      await check(tester);
      await tap(tester, find.text(diaryHeading));
      await tap(tester, spoken('Selbstverletzung 2'));
      await tap(tester, spoken('Suizidgedanken 3'));
      expect(find.text(offerText), findsNothing);
      await tap(tester, spoken('Suizidgedanken 4'));
      expect(find.byType(HotlinesPage), findsNothing);
      final offer = tester.getTopLeft(find.text(offerText)).dy;
      expect(offer, greaterThan(tester.getBottomLeft(spoken('Suizidgedanken 4')).dy));
      expect(offer, lessThan(tester.getTopLeft(find.text('Substanzen')).dy));

      await tap(tester, find.text('Telefonseelsorge'));
      expect(numbers, ['tel:08001110111']);
      await tap(tester, find.text('Fertig'));
      await until(tester, find.text('Rückgängig'));
      final of = (await tester.runAsync(ids))!;
      final saved = (await tester.runAsync(() => db.diaryCardsBetween(today, today)))!.single;
      expect(jsonDecode(saved.values), {of['Selbstverletzung']: 2, of['Suizidgedanken']: 4});
      expect(find.byType(HotlinesPage), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      expect(await tester.runAsync(() => db.diaryCardsBetween(today, today)), isEmpty);
    });

    testWidgets('„gehandelt“ bietet auch ohne Wert an und lässt sich zurücknehmen', (tester) async {
      await tester.runAsync(() => db.setDbtOn(true));
      await check(tester);
      await tap(tester, find.text(diaryHeading));
      expect(find.text(actedWord), findsNWidgets(3));
      await tap(tester, spoken('Substanzen, gehandelt'));
      expect(find.text(offerText), findsOneWidget);
      await tap(tester, spoken('Substanzen, gehandelt'));
      expect(find.text(offerText), findsNothing);
      // ein hohes Gefühl ist kein Drang
      await tap(tester, spoken('Traurigkeit 5'));
      expect(find.text(offerText), findsNothing);
    });

    testWidgets('der erste Vorschlag lässt beide Gruppen offen und den angefangenen Text stehen', (tester) async {
      await show(tester, SkillsScreen(db: db), find.text(highSkills));
      await tap(tester, find.widgetWithText(ActionChip, 'Skill').last);
      await tester.enterText(find.byType(TextField), 'Halb getippt');
      await tap(tester, find.widgetWithText(ActionChip, 'Skill'));
      await tap(tester, find.text(skillsHigh.first));
      await until(tester, find.byTooltip('${skillsHigh.first} löschen'));
      expect(find.byType(AddChips), findsNWidgets(2));
      expect(find.text('Halb getippt'), findsOneWidget);
    });

    testWidgets('Skills aus dem Angebot angelegt lassen sich gleich als genutzt wählen', (tester) async {
      await tester.runAsync(() async {
        await db.setDbtOn(true);
        await db.addSkill('Eis', high: true);
      });
      await check(tester);
      await tap(tester, find.text(diaryHeading));
      await tap(tester, spoken('Substanzen 5'));
      await tap(tester, find.widgetWithText(TextButton, skillsHeading));
      await until(tester, find.byType(SkillsScreen));
      await tester.runAsync(() => db.addSkill('Igelball', high: true));
      await tester.binding.handlePopRoute();
      await until(tester, spoken('Igelball, genutzt'));
      expect(picked(tester, 'Substanzen 5'), isTrue);
      await tap(tester, spoken('Igelball, genutzt'));
      await tap(tester, spoken('Eis, genutzt'));
      await tap(tester, find.text('Fertig'));
      await until(tester, find.text('Rückgängig'));
      final (cards, skills) = (await tester.runAsync(
        () async => (await db.diaryCardsBetween(today, today), await db.liveSkills()),
      ))!;
      expect(diaryOf(cards.single).skills, {for (final s in skills) s.id});
    });

    testWidgets('entfernte Felder bleiben beim Speichern auf der Karte', (tester) async {
      final wut = (await tester.runAsync(() async {
        await db.setDbtOn(true);
        await card(0, {'Wut': 3});
        final id = (await ids())['Wut']!;
        await db.deleteDiaryField(id);
        return id;
      }))!;
      await check(tester);
      await tap(tester, find.text(diaryHeading));
      expect(find.text('Wut'), findsNothing);
      await tap(tester, spoken('Freude 2'));
      await tap(tester, find.text('Fertig'));
      await until(tester, find.text('Rückgängig'));
      final kept = (await tester.runAsync(() => db.diaryCardsBetween(today, today)))!.single;
      expect(diaryOf(kept).values, containsPair(wut, 3));
    });
  });

  group('Einstellen', () {
    testWidgets('der Schalter unter „Bereiche“ legt die Felder an', (tester) async {
      await show(tester, AreasScreen(db: db, boegen: () async => const []), find.text(dbtName));
      final row = find.widgetWithText(SwitchListTile, dbtName);
      expect(tester.widget<SwitchListTile>(row).value, isFalse);
      expect(find.text(dbtOff), findsOneWidget);
      await tap(tester, row);
      expect((await tester.runAsync(db.prefs))!.dbtOn, isTrue);
      expect(await tester.runAsync(db.liveDiaryFields), hasLength(8));
    });

    testWidgets('unter Borderline steht der Vorschlag mit Schalter, unter Depression nicht', (tester) async {
      final page = TherapySettingsScreen(db: db, boegen: () async => const []);
      Future<void> ill(String key, String label) =>
          db.saveDiagnose(DiagnosesCompanion(key: Value(key), label: Value(label), suspected: const Value(false)));
      await tester.runAsync(() => ill('depression', 'Depression'));
      await show(tester, page, find.text('Depression'));
      expect(find.text(dbtName), findsNothing);
      await tester.runAsync(() => ill('bpd', 'Borderline'));
      await show(tester, page, find.text('Borderline'));
      expect(find.text('Vorgeschlagen: DBT-Werkzeuge'), findsOneWidget);
      await tap(tester, find.widgetWithText(SwitchListTile, dbtName));
      expect((await tester.runAsync(db.prefs))!.dbtOn, isTrue);
      expect(await tester.runAsync(db.liveDiaryFields), hasLength(8));
    });

    testWidgets('Skills: TalkBack verschiebt ohne Ziehen, Löschen mit „Rückgängig“', (tester) async {
      final semantics = tester.ensureSemantics();
      Future<List<String>> names() async => [for (final s in await db.liveSkills()) s.name];
      await tester.runAsync(() async {
        await db.addSkill('Eis', high: true);
        await db.addSkill('Igelball', high: true);
        await db.addSkill('Spaziergang', high: false);
      });
      await show(tester, SkillsScreen(db: db), find.text('Igelball'));
      final row = find.semantics.byPredicate((node) => node.label == 'Igelball').evaluate().single;
      final up = row.getSemanticsData().customSemanticsActionIds!.firstWhere(
        (id) => CustomSemanticsAction.getAction(id)!.label == 'Nach oben verschieben',
      );
      row.owner!.performAction(row.id, SemanticsAction.customAction, up);
      await settle(tester);
      expect(await tester.runAsync(names), containsAllInOrder(['Igelball', 'Eis']));
      expect(tester.getTopLeft(find.text('Igelball')).dy, lessThan(tester.getTopLeft(find.text('Eis')).dy));

      await tap(tester, find.byTooltip('Eis löschen'));
      expect(await tester.runAsync(names), isNot(contains('Eis')));
      await tap(tester, find.text('Rückgängig'));
      expect(await tester.runAsync(names), containsAllInOrder(['Igelball', 'Eis']));
      semantics.dispose();
    });

    testWidgets('Skills lassen sich am Griff ziehen', (tester) async {
      await tester.runAsync(() async {
        await db.addSkill('Eis', high: true);
        await db.addSkill('Igelball', high: true);
      });
      await show(tester, SkillsScreen(db: db), find.text('Igelball'));
      final from = tester.getCenter(find.byIcon(Icons.drag_handle_rounded).first);
      final drag = await tester.startGesture(from);
      await tester.pump(const Duration(milliseconds: 100));
      for (var i = 0; i < 8; i++) {
        await drag.moveBy(const Offset(0, 10));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await drag.up();
      await settle(tester);
      expect([for (final s in (await tester.runAsync(db.liveSkills))!) s.name], ['Igelball', 'Eis']);
    });

    testWidgets('Felder anlegen, umbenennen, entfernen und zurückholen', (tester) async {
      await tester.runAsync(() => db.setDbtOn(true));
      await show(tester, DbtScreen(db: db), find.text('Scham'));
      await tap(tester, find.widgetWithText(ActionChip, 'Drang'));
      await tester.enterText(find.byType(TextField), ' Rückzug ');
      await tester.pump();
      await tap(tester, find.text('Anlegen'));
      await until(tester, find.byTooltip('Rückzug ändern'));
      expect(await tester.runAsync(() => labels(DiaryKind.urge)), [...urges, 'Rückzug']);

      await tap(tester, find.byTooltip('Scham ändern'));
      await tester.enterText(find.byType(TextField), 'Schuld');
      await tester.pump();
      await tap(tester, find.text('Speichern'));
      await until(tester, find.text('Schuld'));
      expect(find.text('Scham'), findsNothing);

      await tap(tester, find.byTooltip('Schuld ändern'));
      await tap(tester, find.text('Feld entfernen'));
      await until(tester, find.text('Entfernt: Schuld'));
      expect(await tester.runAsync(() => labels(DiaryKind.feeling)), ['Traurigkeit', 'Angst', 'Wut', 'Freude']);
      await tap(tester, find.text('Rückgängig'));
      expect(await tester.runAsync(() => labels(DiaryKind.feeling)), [
        'Traurigkeit',
        'Angst',
        'Wut',
        'Schuld',
        'Freude',
      ]);
    });

    testWidgets('Zurück mit getipptem Skill oder Feld fragt nach', (tester) async {
      for (final (open, ready, chip) in [
        (openSkills, highSkills, 'Skill'),
        (
          (BuildContext context, AppDb db) =>
              Navigator.push(context, MaterialPageRoute<void>(builder: (_) => DbtScreen(db: db))),
          'Schwelle',
          'Gefühl',
        ),
      ]) {
        await openSheet(tester, (context) => open(context, db), find.text(ready));
        await tap(tester, find.widgetWithText(ActionChip, chip).first);
        await tester.enterText(find.byType(TextField), 'Decke');
        await tester.pump();
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        await tap(tester, find.text('Weiter bearbeiten'));
        expect(find.text('Decke'), findsOneWidget, reason: chip);
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        await tap(tester, find.text('Verwerfen'));
        expect(find.text('Decke'), findsNothing, reason: chip);
        expect(find.text('auf'), findsOneWidget, reason: chip);
      }
    });

    testWidgets('bei 200 % bricht kein Feldname im Wort', (tester) async {
      await tester.runAsync(() => db.setDbtOn(true));
      void unbroken(Finder of) {
        for (final text in tester.renderObjectList<RenderParagraph>(
          find.descendant(of: of, matching: find.byType(RichText)),
        )) {
          final word = text.text.toPlainText();
          // Symbole sind auch Schrift
          if (!word.contains(RegExp('[A-Za-z0-9]'))) continue;
          expect(text.getMinIntrinsicWidth(double.infinity), lessThanOrEqualTo(text.size.width + .01), reason: word);
        }
        expect(tester.takeException(), isNull);
      }

      await show(tester, DbtScreen(db: db), find.text('Scham'), scale: 2);
      unbroken(find.byType(ListView).first);
      await check(tester, scale: 2);
      await tap(tester, find.text(diaryHeading));
      await tap(tester, spoken('Selbstverletzung 5'));
      unbroken(find.byType(DiaryFold));
    });
  });

  group('Therapie', () {
    testWidgets('Tageswerte, Einträge von heute, Wochen der Karte und die Wege zum Einstellen', (tester) async {
      final now = DateTime.now();
      await tester.runAsync(() async {
        await db.setDbtOn(true);
        await db.addTension(berlin(daysBefore(today, 3), 10), 40);
        await db.addTension(berlin(daysBefore(today, 3), 12), 90);
        await db.addTension(now, 60);
        // drei Tage zurück können in zwei Wochen liegen, einer nicht
        await card(0, {'Traurigkeit': 3, 'Substanzen': 1}, acted: ['Substanzen']);
      });
      await show(tester, TherapyScreen(db: db), find.text(tensionHeading));
      expect(find.text('Aus den letzten 30 Tagen.'), findsOneWidget);
      await tap(tester, find.text('Tage mit Eintrag'));
      expect(find.text('${dayAndMonth(daysBefore(today, 3))}: höchster Wert 90, 2 Einträge'), findsOneWidget);
      expect(find.text('${dayAndMonth(today)}: 60'), findsOneWidget);
      expect(find.text('Traurigkeit\u00a03'), findsOneWidget);
      expect(find.text('Substanzen\u00a01, gehandelt an 1\u00a0Tag'), findsOneWidget);
      expect(find.text('Noch keine eingetragen'), findsOneWidget);

      final entry = find.byWidgetPredicate(
        (w) => w is IconButton && (w.tooltip ?? '').endsWith('Spannung\u00a060 löschen'),
      );
      await tap(tester, entry);
      expect(await tester.runAsync(() => db.tensionBetween(today, today)), isEmpty);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, entry);

      await tap(tester, find.text(dbtScreenName));
      expect(find.byType(DbtScreen), findsOneWidget);
    });

    testWidgets('PDF: Karte je Woche und Feld, der Hinweis nennt sie nur, wenn sie mitkommt', (tester) async {
      Future<PdfData> load() => loadPdfData(
        db,
        PdfTemplate.therapy,
        daysBefore(today, 14),
        daysBefore(today, 1),
        today: today,
        diagnoses: false,
      );
      Future<void> sheet() => openSheet(
        tester,
        (context) => showPdfSheet(context, db, template: PdfTemplate.therapy),
        find.textContaining(pdfTherapyHint),
      );
      await tester.runAsync(() => db.setDbtOn(true));
      await sheet();
      expect(find.text(pdfTherapyHint), findsOneWidget);
      await tester.runAsync(() => card(40, {'Wut': 5}));
      await sheet();
      expect(find.text(pdfTherapyHint), findsOneWidget);

      await tester.runAsync(() => card(1, {}, skills: {'eis'}));
      await sheet();
      expect(find.text(pdfTherapyHint), findsOneWidget);

      await tester.runAsync(() => card(1, {'Wut': 2, 'Suizidgedanken': 1}, acted: ['Suizidgedanken']));
      await sheet();
      expect(find.text('$pdfTherapyHint $pdfDiaryHint'), findsOneWidget);
      final rows = therapyDiaryRows((await tester.runAsync(load))!);
      expect(
        [for (final r in rows) r.skip(1)],
        [
          ['Wut', '2,0', ''],
          ['Suizidgedanken', '1,0', '1'],
        ],
      );
      expect([rows.first.first.isEmpty, rows.last.first.isEmpty], [false, true]);

      await tester.runAsync(() => db.setDbtOn(false));
      expect(therapyDiaryRows((await tester.runAsync(load))!), isEmpty);
      await sheet();
      expect(find.text(pdfTherapyHint), findsOneWidget);
    });

    testWidgets('Bereich aus: auf der Seite steht nichts davon', (tester) async {
      await tester.runAsync(() async {
        await db.setDbtOn(true);
        await db.addTension(DateTime.now(), 60);
        await db.setDbtOn(false);
        await db.savePrefs(const SettingsCompanion(situationsOn: Value(true)));
      });
      await show(tester, TherapyScreen(db: db), find.text('Situation'));
      for (final gone in [tensionHeading, diaryHeading, skillsHeading, dbtScreenName]) {
        expect(find.text(gone), findsNothing, reason: gone);
      }
    });
  });
}
