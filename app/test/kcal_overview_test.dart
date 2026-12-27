import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/account/server_scope.dart';
import 'package:schritt/features/account/server_screen.dart';
import 'package:schritt/features/shell/section_bar.dart';
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/api.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fake_link.dart';
import 'fakes.dart';
import 'keystore.dart';
import 'pictures.dart';

const careful = 'Wenn dir Zahlen beim Essen nicht guttun, lass das aus. Alles andere geht auch so.';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late String day;
  // null: ohne SCHRITT_SERVER gebaut
  Account? account;
  late int asked;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    account = null;
    asked = 0;
    db = await bareDb();
    await db.savePrefs(
      const SettingsCompanion(
        foodOn: Value(true),
        kcalOn: Value(true),
        onboarded: Value(true),
        notifyAsked: Value(true),
      ),
    );
    day = await db.today();
    await db.setGoal(1, day);
  });
  tearDown(() => db.close());

  Future<String> eat(String name, {int ago = 0, int? min, int? max, double? protein, double? fat}) => db.saveMeal(
    MealsCompanion(
      day: Value(daysBefore(day, ago)),
      name: Value(name),
      kcalMin: Value(min),
      kcalMax: Value(max),
      proteinMin: Value(protein),
      fatMin: Value(fat),
    ),
  );

  Keystore withServer({required bool signedIn}) {
    final store = Keystore()..plugIn();
    addTearDown(store.unplug);
    if (signedIn) store.entries.addAll({'sync_refresh': 'r0', 'sync_email': 'test@example.org'});
    account = Account(
      ApiClient(
        Uri.parse('https://sicherung.example/'),
        client: () => MockClient((_) async {
          asked++;
          return http.Response('{"error":"session_revoked"}', 401);
        }),
      ),
      pauses: const [],
    );
    return store;
  }

  Future<void> off() => db.savePrefs(const SettingsCompanion(kcalOn: Value(false)));

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  Future<void> until(WidgetTester tester, bool Function() there) async {
    for (var i = 0; i < 60 && !there(); i++) {
      await settle(tester);
    }
    expect(there(), isTrue);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 420));
    await tester.tap(f);
    await settle(tester);
  }

  Future<T> read<T>(WidgetTester tester, Future<T> Function() from) async => (await tester.runAsync(from)) as T;

  Future<void> full(WidgetTester tester, String table, {String on = 'UPDATE'}) => tester.runAsync(
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );

  Future<void> space(WidgetTester tester) => tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));

  void view(WidgetTester tester, {double height = 2500, double scale = 1}) {
    tester.view
      ..physicalSize = Size(360, height)
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
  }

  Future<void> openFood(
    WidgetTester tester, {
    double scale = 1,
    double height = 2500,
    Brightness look = Brightness.light,
  }) async {
    view(tester, scale: scale, height: height);
    final notifier = FakeNotifier();
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildTheme(look),
        builder: (_, page) {
          final framed = RepaintBoundary(key: pictureFrame, child: page);
          return switch (account) {
            null => framed,
            final account => ServerScope(link: linkFor(db, account), unlocker: FakeUnlocker(), child: framed),
          };
        },
        home: Shell(
          db: db,
          notifier: notifier,
          calendars: FakeCalendars(),
          unlocker: FakeUnlocker(),
          openFood: FakeOpenFood(),
          scanner: FakeScanners().call,
          account: account,
          replanner: Replanner(
            db,
            notifier,
            FakeCalendars(),
            waker: FakeWaker(),
            vision: FakeVision(),
            dir: Directory.systemTemp,
          ),
          now: () => berlin(day, 12),
          boegen: () async => const [],
        ),
      ),
    );
    await until(tester, () => seen(find.byType(SectionBar)));
    await settle(tester);
    await tester.tap(find.descendant(of: find.byType(SectionBar), matching: find.text('Essen')));
    await until(tester, () => seen(find.widgetWithText(FilledButton, 'Eintragen')));
    await settle(tester);
  }

  String plain(Widget w) => (w is RichText ? w.text.toPlainText() : '').replaceAll('\u00a0', ' ');

  Finder saying(String text) => find.byWidgetPredicate((w) => plain(w).contains(text), description: text);

  Finder said(String text) => find.byWidgetPredicate((w) => plain(w) == text, description: text);

  final offer = find.byKey(const ValueKey('kalorien-aus'));
  final card = find.byKey(const ValueKey('kalorien-heute'));
  final chart = find.byKey(const ValueKey('kalorien-diagramm'));

  Finder within(Finder f, String text) => find.descendant(of: f, matching: said(text));

  Future<void> openPage(
    WidgetTester tester, {
    double scale = 1,
    double height = 2500,
    Brightness look = Brightness.light,
  }) async {
    await openFood(tester, scale: scale, height: height, look: look);
    await tap(tester, find.widgetWithText(TextButton, 'Übersicht'));
    await until(tester, () => seen(find.widgetWithText(ChoiceChip, '7 Tage')));
  }

  String spoken(WidgetTester tester) => tester.getSemantics(chart).label.replaceAll('\u00a0', ' ');

  group('Essen, Kalorien aus', () {
    testWidgets('ein Tipp schaltet ein, Ziel und Bedarf stehen gleich da, Rückgängig schaltet aus', (tester) async {
      await tester.runAsync(() async {
        await off();
        await eat('Döner', min: 600);
      });
      await openFood(tester);
      expect(within(offer, 'Kalorien'), findsOneWidget);
      expect(saying('kcal'), findsNothing);
      expect(card, findsNothing);

      await tap(tester, find.text('Einschalten'));
      await until(tester, () => seen(card));
      expect((await read(tester, db.prefs)).kcalOn, isTrue);
      expect(offer, findsNothing);
      expect(within(card, 'Eingetragen: etwa 600 kcal'), findsOneWidget);
      expect(within(card, '$careful Ein Ziel ist freiwillig.'), findsOneWidget);
      expect(within(card, 'Ziel wählen'), findsOneWidget);
      expect(within(card, 'Bedarf schätzen'), findsOneWidget);

      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(offer));
      expect((await read(tester, db.prefs)).kcalOn, isFalse);
      expect(card, findsNothing);
    });

    testWidgets('„Ziel wählen“ führt zu den Einstellungen, mit Ziel sind die Knöpfe weg', (tester) async {
      await tester.runAsync(off);
      await openFood(tester);
      await tap(tester, find.text('Einschalten'));
      await until(tester, () => seen(card));
      await tap(tester, find.text('Ziel wählen'));
      await until(tester, () => seen(find.text('Zeigen, wenn ich über dem Ziel bin')));
      await tester.runAsync(() => db.setKcalGoal(2200));
      await settle(tester);
      await tester.tap(find.byType(BackButton).last);
      await until(tester, () => seen(within(card, 'Noch nichts eingetragen · Ziel 2.200')));
      expect(find.text('Ziel wählen'), findsNothing);
      expect(saying(careful), findsNothing);
    });

    for (final goal in [null, 2200]) {
      testWidgets('Abnehmen steht immer in der Karte, ${goal == null ? 'ohne' : 'mit'} Ziel', (tester) async {
        await tester.runAsync(() async {
          await db.weigh(day, 80000);
          await db.setKcalGoal(goal);
        });
        for (final scale in [1.0, 2.0]) {
          await openFood(tester, scale: scale);
          await until(tester, () => seen(card));
          await tap(tester, find.widgetWithText(TextButton, 'Abnehmen, halten, zunehmen'));
          await until(tester, () => seen(find.text('Was möchtest du?')));
          await tap(tester, find.text('Abnehmen'));
          expect(find.text('Dafür fehlt noch: Größe, Geburtsjahr, Formel, Bewegung.'), findsOneWidget);
          await tester.pumpWidget(const SizedBox());
          await settle(tester);
        }
      });
    }

    testWidgets('„Bedarf schätzen“ fragt ohne Gewicht zuerst danach', (tester) async {
      await tester.runAsync(off);
      await openFood(tester);
      await tap(tester, find.text('Einschalten'));
      await until(tester, () => seen(card));
      await tap(tester, find.text('Bedarf schätzen'));
      expect(find.text('In Kilogramm'), findsWidgets);
    });

    testWidgets('ausgeblendet bleibt sie weg, Rückgängig holt sie wieder', (tester) async {
      await tester.runAsync(off);
      await openFood(tester);
      await tap(tester, find.text('Ausblenden'));
      await until(tester, () => !seen(offer));
      expect(saying('„Einstellungen“'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(offer));
      await tap(tester, find.text('Ausblenden'));
      await until(tester, () => !seen(offer));
      await openFood(tester);
      expect(offer, findsNothing);
      expect((await read(tester, db.prefs)).kcalOn, isFalse);
    });

    testWidgets('scheitert das Speichern, bleibt die Karte und es steht da', (tester) async {
      await tester.runAsync(off);
      await openFood(tester);
      await full(tester, 'settings');
      await tap(tester, find.text('Einschalten'));
      expect(find.text(notSaved), findsOneWidget);
      expect(seen(offer), isTrue);
      await space(tester);
      await full(tester, 'hints_dismissed', on: 'INSERT');
      await tap(tester, find.text('Ausblenden'));
      expect(find.text(notSaved), findsOneWidget);
      expect(seen(offer), isTrue);
    });

    testWidgets('nach „Heute geht nichts“ steht weder die eine noch die andere Karte da', (tester) async {
      await tester.runAsync(() async {
        await off();
        await eat('Döner', min: 600);
        await tokenActions(db, day).quietToday();
      });
      await openFood(tester);
      expect(offer, findsNothing);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(kcalOn: Value(true))));
      await settle(tester);
      expect(card, findsNothing);
    });
  });

  group('Karte „Kalorien heute“', () {
    testWidgets('steht auch leer da, ohne 0 und ohne die Knöpfe vom Einschalten', (tester) async {
      await openFood(tester);
      expect(within(card, 'Kalorien heute'), findsOneWidget);
      expect(within(card, 'Noch nichts eingetragen'), findsOneWidget);
      expect(within(card, 'Übersicht'), findsOneWidget);
      expect(find.text('Ziel wählen'), findsNothing);
      expect(saying(careful), findsNothing);
      await tester.runAsync(() => db.setKcalGoal(2200));
      await until(tester, () => seen(within(card, 'Noch nichts eingetragen · Ziel 2.200')));
      await tester.runAsync(() => eat('Döner', min: 2520));
      await until(tester, () => seen(within(card, 'Eingetragen: etwa 2.520 kcal, 320 über dem Ziel · Ziel 2.200')));
    });

    testWidgets('darunter Eiweiß, Fett und Kohlenhydrate, für TalkBack ein Satz', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() => eat('Döner', min: 700));
      await openFood(tester);
      expect(within(card, 'Eiweiß, Fett und Kohlenhydrate sind noch unbekannt.'), findsOneWidget);
      await tester.runAsync(() => eat('Quark', min: 150, protein: 24, fat: 0));
      await until(tester, () => seen(within(card, 'mindestens 24 g')));
      expect(within(card, 'unbekannt'), findsNWidgets(2));
      expect(
        find.bySemanticsLabel(RegExp('^Eiweiß mindestens 24.g. Fett unbekannt. Kohlenhydrate unbekannt.\$')),
        findsOneWidget,
      );
      semantics.dispose();
    });

    testWidgets('nach der Tagesgrenze ist sie leer, die Übersicht hat den neuen Tag', (tester) async {
      final zone = noonZone();
      await tester.runAsync(() async {
        await db.savePrefs(SettingsCompanion(timeZone: Value(zone), dayStartMin: const Value(15 * 60)));
        day = await db.today();
        await eat('Döner', min: 500);
      });
      await openFood(tester);
      expect(within(card, 'Eingetragen: etwa 500 kcal'), findsOneWidget);
      await tap(tester, find.widgetWithText(TextButton, 'Übersicht'));
      await until(tester, () => seen(find.byKey(PageStorageKey(day))));
      final row = find.byKey(PageStorageKey(day));
      expect(within(row, 'Heute'), findsOneWidget);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(dayStartMin: Value(0))));
      await until(tester, () => seen(within(row, 'Gestern')));
      await tester.tap(find.byType(BackButton).last);
      await until(tester, () => seen(within(card, 'Noch nichts eingetragen')));
    });
  });

  group('Seite „Kalorien“', () {
    testWidgets('leer: kein Diagramm, keine 0, drei Wege zu Werten, kein Foto', (tester) async {
      await openPage(tester);
      expect(find.text('In dieser Zeit ist nichts eingetragen.'), findsOneWidget);
      expect(chart, findsNothing);
      expect(saying('0 kcal'), findsNothing);
      expect(saying('Schnitt'), findsNothing);
      expect(saying('Foto'), findsNothing);
      for (final (way, there) in [
        ('Gericht anlegen', find.text('Zutaten')),
        ('Packung scannen', find.text('Nummer eintippen')),
        ('Zahl eintragen', find.text('Kalorien der ganzen Mahlzeit')),
      ]) {
        await tap(tester, find.widgetWithText(OutlinedButton, way));
        await until(tester, () => seen(there));
        way == 'Zahl eintragen'
            ? await tester.tapAt(const Offset(180, 10))
            : await tester.tap(find.byType(BackButton).last);
        await settle(tester);
      }
    });

    double topOf(WidgetTester tester, String way) => tester.getTopLeft(find.widgetWithText(OutlinedButton, way)).dy;

    testWidgets('angemeldet kommt zuerst das Foto, ein Tipp öffnet „Eintragen“ mit „Foto“', (tester) async {
      withServer(signedIn: true);
      await openPage(tester);
      expect(topOf(tester, 'Foto vom Essen'), lessThan(topOf(tester, 'Gericht anlegen')));
      expect(saying('anmelden'), findsNothing);
      expect(asked, 0);
      await tap(tester, find.widgetWithText(OutlinedButton, 'Foto vom Essen'));
      await until(tester, () => seen(find.widgetWithText(OutlinedButton, 'Foto')));
      expect(find.widgetWithText(OutlinedButton, 'Aus der Galerie'), findsOneWidget);
    });

    testWidgets('nicht angemeldet führt es zur Seite „Server“, danach stimmt der Satz', (tester) async {
      final store = withServer(signedIn: false);
      await openPage(tester);
      expect(topOf(tester, 'Foto vom Essen'), lessThan(topOf(tester, 'Gericht anlegen')));
      expect(said('Dafür musst du dich an deinem Server anmelden.'), findsOneWidget);
      await tap(tester, find.widgetWithText(OutlinedButton, 'Foto vom Essen'));
      await until(tester, () => seen(find.byType(ServerScreen)));
      expect(find.textContaining('„Bereiche“'), findsNothing);
      store.entries.addAll({'sync_refresh': 'r0', 'sync_email': 'test@example.org'});
      await tester.tap(find.byType(BackButton).last);
      await until(tester, () => seen(said('Beim Eintragen ganz oben, mit „Foto“ oder „Aus der Galerie“.')));
      expect(saying('anmelden'), findsNothing);
    });

    testWidgets('7 und 30 Tage, der Schnitt nur aus ganz bekannten Tagen vor heute', (tester) async {
      await tester.runAsync(() async {
        await eat('Frühstück', min: 300);
        await eat('Nudeln', ago: 1, min: 2000);
        await eat('Reis', ago: 2, min: 460);
        await eat('Döner', ago: 2);
        await eat('Suppe', ago: 4, min: 1800);
        await eat('Pizza', ago: 6, min: 1900);
        await eat('Buffet', ago: 7, min: 3100);
        await eat('Eintopf', ago: 29, min: 1500);
        await eat('Vorher', ago: 30, min: 9000);
      });
      final semantics = tester.ensureSemantics();
      await openPage(tester);
      expect(said('Im Schnitt etwa 1.900 kcal am Tag'), findsOneWidget);
      expect(said('Aus 3 Tagen, an denen alles bekannt ist. Heute zählt noch nicht mit.'), findsOneWidget);
      expect(find.text('Heute'), findsOneWidget);
      expect(find.text('Gestern'), findsOneWidget);
      expect(find.text(dateLabel(daysBefore(day, 6))), findsOneWidget);
      expect(find.text(dateLabel(daysBefore(day, 7))), findsNothing);
      expect(find.text(dateLabel(daysBefore(day, 5))), findsNothing, reason: 'ohne Eintrag keine Zeile');
      expect(said('mindestens 460 kcal'), findsOneWidget);
      expect(said('Es fehlt: Döner'), findsOneWidget);
      expect(find.text('Nur der Umriss: Da fehlt noch etwas.'), findsOneWidget);
      expect(
        spoken(tester),
        'Diagramm der letzten 7 Tage. Mit Werten: 5 Tage, von etwa 300 bis 2.000 kcal. '
        'An 1 Tag fehlt noch etwas. Darunter stehen die Tage einzeln.',
      );

      await tap(tester, find.widgetWithText(ChoiceChip, '30 Tage'));
      expect(said('Im Schnitt etwa 2.060 kcal am Tag'), findsOneWidget);
      expect(find.text(dateLabel(daysBefore(day, 29))), findsOneWidget);
      expect(find.text(dateLabel(daysBefore(day, 30))), findsNothing);
      expect(spoken(tester), startsWith('Diagramm der letzten 30 Tage. Mit Werten: 7 Tage, von etwa 300 bis 3.100'));
      expect(find.text('So kommen Werte dazu'), findsNothing);
      semantics.dispose();
    });

    testWidgets('Gramm im Schnitt, je Wert aus seinen ganz bekannten Tagen', (tester) async {
      final grams = find.byKey(const ValueKey('gramm-im-schnitt'));
      await tester.runAsync(() async {
        await eat('Nudeln', ago: 1, min: 2000, protein: 60, fat: 50);
        await eat('Quark', min: 300, protein: 500);
      });
      await openPage(tester);
      expect(within(grams, 'Für einen Schnitt müssen zwei Tage vor heute ganz bekannt sein.'), findsOneWidget);
      await tester.runAsync(() => eat('Suppe', ago: 3, min: 1800, protein: 80));
      await until(tester, () => seen(within(grams, 'etwa 70 g')));
      expect(within(grams, 'unbekannt'), findsNWidgets(2));
      expect(said('Eiweiß etwa 60 g · Fett etwa 50 g · Kohlenhydrate unbekannt'), findsOneWidget);
    });

    testWidgets('Ziellinie, über dem Ziel kein Rot, kein Wort dazu', (tester) async {
      await tester.runAsync(() async {
        await db.setKcalGoal(2200);
        await eat('Buffet', min: 3100);
        await eat('Buffet', ago: 1, min: 2900);
      });
      final semantics = tester.ensureSemantics();
      await openPage(tester);
      expect(said('Ziel 2.200 kcal'), findsOneWidget);
      expect(spoken(tester), contains('Das Ziel liegt bei 2.200 kcal.'));
      final page = find.ancestor(of: chart, matching: find.byType(Scaffold)).first;
      for (final word in ['über dem Ziel', 'mehr als', 'weniger', 'gut', 'Woche', 'Serie']) {
        expect(
          find.descendant(of: page, matching: saying(word)),
          findsNothing,
          reason: word,
        );
      }
      for (final t in tester.widgetList<RichText>(find.descendant(of: page, matching: find.byType(RichText)))) {
        t.text.visitChildren((span) {
          expect(span.style?.color, isNot(Palette.light.over));
          return true;
        });
      }
      semantics.dispose();
    });

    testWidgets('eine Spanne steht als eine Zahl da, in der Zeile und im Schnitt', (tester) async {
      await tester.runAsync(() async {
        await eat('Salat', ago: 1, min: 1200, max: 1500);
        await eat('Curry', ago: 2, min: 2000);
      });
      await openPage(tester);
      expect(said('etwa 1.430 kcal'), findsOneWidget);
      expect(said('Im Schnitt etwa 1.720 kcal am Tag'), findsOneWidget);
      expect(said('Aus 2 Tagen, an denen alles bekannt ist.'), findsOneWidget);
      expect(saying(' bis '), findsNothing);
    });

    testWidgets('gar nichts bekannt: keine 0 und kein Diagramm, der Tag steht trotzdem da', (tester) async {
      await tester.runAsync(() => eat('Döner', ago: 1));
      await openPage(tester);
      expect(find.text('Die Kalorien aus dieser Zeit sind noch unbekannt.'), findsOneWidget);
      expect(chart, findsNothing);
      expect(said('Kalorien unbekannt'), findsOneWidget);
      expect(saying('0 kcal'), findsNothing);
      expect(find.text('So kommen Werte dazu'), findsOneWidget);
    });

    testWidgets('nur Wasser: bekannt sind 0 kcal, kein „unbekannt“ und kein leeres Diagramm', (tester) async {
      await tester.runAsync(() => eat('Wasser', ago: 1, min: 0));
      await openPage(tester);
      expect(saying('unbekannt'), findsNothing);
      expect(chart, findsNothing);
      expect(said('etwa 0 kcal'), findsOneWidget);
      await tester.runAsync(() => eat('Döner', ago: 2));
      await until(tester, () => seen(said('Kalorien unbekannt')));
      expect(find.text('Die Kalorien aus dieser Zeit sind noch unbekannt.'), findsNothing);
    });

    testWidgets('Tag antippen zeigt die Mahlzeiten, ändern und Rückgängig rechnen neu', (tester) async {
      await tester.runAsync(() async {
        await eat('Müsli', ago: 1, min: 400);
        await eat('Döner', ago: 1);
      });
      await openPage(tester);
      expect(find.text('Müsli'), findsNothing);
      await tap(tester, find.text('Gestern'));
      expect(find.text('Müsli'), findsOneWidget);
      expect(said('etwa 400 kcal'), findsOneWidget);
      await tap(tester, find.text('Döner'));
      await until(tester, () => seen(find.text('Mahlzeit ändern')));
      await tap(tester, find.text('Löschen'));
      await until(tester, () => !seen(find.text('Döner')));
      expect(said('mindestens 400 kcal'), findsNothing);
      expect(find.text('Müsli'), findsOneWidget, reason: 'der Tag bleibt aufgeklappt');
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text('Döner')));
      expect(said('mindestens 400 kcal'), findsOneWidget);
    });

    testWidgets('der Weg zu den Einstellungen; ausgeschaltet steht hier keine Zahl mehr', (tester) async {
      await tester.runAsync(() => eat('Curry', ago: 1, min: 2000));
      await openPage(tester);
      await tap(tester, find.text('Einstellungen'));
      await until(tester, () => seen(find.text('Zeigen, wenn ich über dem Ziel bin')));
      await tap(tester, find.widgetWithText(SwitchListTile, 'Kalorien'));
      await tester.tap(find.byType(BackButton).last);
      await until(tester, () => seen(saying('Kalorien sind ausgeschaltet')));
      expect(saying('kcal'), findsNothing);
    });

    testWidgets('bei 200 % auf 360 dp steht der Titel ganz da', (tester) async {
      await tester.runAsync(() => eat('Curry', ago: 1, min: 2000));
      await openPage(tester, scale: 2);
      final title = tester.renderObject<RenderParagraph>(
        find.descendant(of: find.byType(AppBar), matching: find.text('Kalorien')).last,
      );
      expect(title.getMaxIntrinsicWidth(double.infinity), lessThanOrEqualTo(title.size.width));
    });

    testWidgets('scheitert ein späteres Laden, steht es über dem alten Stand', (tester) async {
      await tester.runAsync(() => eat('Curry', ago: 1, min: 2000));
      await openPage(tester);
      expect(find.text('Noch mal versuchen'), findsNothing);
      await tester.runAsync(() => db.customStatement('ALTER TABLE pots RENAME TO weg'));
      await tester.runAsync(() => eat('Müsli', ago: 2, min: 400));
      await until(tester, () => seen(find.text('Noch mal versuchen')));
      expect(find.text('Gestern'), findsOneWidget);
      await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO pots'));
      await tap(tester, find.text('Noch mal versuchen'));
      await until(tester, () => !seen(find.text('Noch mal versuchen')));
      expect(said('etwa 400 kcal'), findsOneWidget);
    });

    testWidgets('Laden scheitert: ein Satz und noch mal versuchen', (tester) async {
      await tester.runAsync(() => eat('Curry', ago: 1, min: 2000));
      await openFood(tester);
      await tester.runAsync(() => db.customStatement('ALTER TABLE pots RENAME TO weg'));
      await tap(tester, find.widgetWithText(TextButton, 'Übersicht'));
      await until(tester, () => seen(find.text('Noch mal versuchen')));
      await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO pots'));
      await tap(tester, find.text('Noch mal versuchen'));
      await until(tester, () => seen(find.text('Gestern')));
    });
  });

  for (final (kind, look, scale) in [
    ('hell', Brightness.light, 1.0),
    ('dunkel', Brightness.dark, 1.0),
    ('200', Brightness.light, 2.0),
    ('200_dunkel', Brightness.dark, 2.0),
  ]) {
    testWidgets('Bilder, Tippflächen und Kontrast bei 360 dp, $kind', (tester) async {
      final semantics = tester.ensureSemantics();
      final tall = scale == 1 ? 2400.0 : 5200.0;
      Future<void> shot(String name) async {
        ScaffoldMessenger.of(tester.element(find.byType(Scaffold).last)).clearSnackBars();
        tester.view.physicalSize = const Size(360, 780);
        await settle(tester);
        await takePicture(tester, 'uebersicht_${name}_$kind');
        tester.view.physicalSize = Size(360, tall);
        await settle(tester);
        // halb unter den Kopf gescrollte Knöpfe gälten sonst als zu klein
        for (final list in tester.stateList<ScrollableState>(find.byType(Scrollable))) {
          expect(list.position.maxScrollExtent, 0, reason: name);
        }
        expect(tester.takeException(), isNull, reason: name);
        await takePicture(tester, 'uebersicht_${name}_lang_$kind');
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline), reason: name);
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline), reason: name);
        await expectLater(tester, meetsGuideline(textContrastGuideline), reason: name);
      }

      await tester.runAsync(off);
      await openFood(tester, scale: scale, look: look, height: tall);
      await shot('aus');
      await tap(tester, find.text('Einschalten'));
      await until(tester, () => seen(card));
      await shot('eben_an');
      await tap(tester, find.widgetWithText(TextButton, 'Übersicht'));
      await until(tester, () => seen(find.text('So kommen Werte dazu')));
      await shot('leer');
      for (final signedIn in [false, true]) {
        withServer(signedIn: signedIn);
        await openPage(tester, scale: scale, look: look, height: tall);
        await shot(signedIn ? 'foto' : 'foto_anmelden');
      }
      await tester.runAsync(() async {
        await db.setKcalGoal(2200);
        await eat('Müsli', min: 420, protein: 14, fat: 9);
        await eat('Linsensuppe', min: 610);
        await eat('Nudeln mit Tomatensoße', ago: 1, min: 1950, protein: 62, fat: 48);
        await eat('Salat', ago: 2, min: 1300, max: 1750);
        await eat('Reis', ago: 3, min: 900);
        await eat('Döner', ago: 3);
        await eat('Auflauf', ago: 5, min: 2480, protein: 95, fat: 110);
        await eat('Brot', ago: 6, min: 2050);
        for (var ago = 8; ago < 30; ago += ago % 5 == 0 ? 3 : 1) {
          await eat('Eintopf', ago: ago, min: 1500 + ago * 370 % 900);
        }
      });
      await until(tester, () => seen(chart));
      await shot('sieben');
      await tap(tester, find.text('Gestern'));
      await tap(tester, find.widgetWithText(ChoiceChip, '30 Tage'));
      await shot('dreissig');
      await tester.tap(find.byType(BackButton).last);
      await settle(tester);
      await shot('an');
      semantics.dispose();
    });
  }
}
