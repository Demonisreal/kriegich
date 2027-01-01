import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show TextInputAction, rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/energy.dart';
import 'package:schritt/data/money.dart';
import 'package:schritt/features/energy/energy_screen.dart';
import 'package:schritt/features/energy/stands_screen.dart';
import 'package:schritt/features/money/item_editor.dart';
import 'package:schritt/features/money/sheets.dart';
import 'package:schritt/features/shell/section_card.dart';
import 'package:schritt/features/shell/suggestions.dart';
import 'package:schritt/src/rust/api/energy.dart';
import 'package:schritt/src/rust/api/money.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

String _plain(String text) => text.replaceAll('\u00a0', ' ');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;
  final now = DateTime(2026, 9, 20, 10);

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    db = await dbOn('2026-09-20');
    await db.savePrefs(const SettingsCompanion(moneyOn: Value(true), energyOn: Value(true)));
  });
  tearDown(() => db.close());

  Future<EnergyPage> page() => db.energyPage(now);
  Future<MeterView> named(String title) async => (await page()).meters.firstWhere((v) => v.meter.title == title);

  Future<void> meter(
    String title, {
    MeterKind kind = MeterKind.power,
    MeterPurpose purpose = MeterPurpose.daily,
    MeterUnit unit = MeterUnit.kwh,
    List<(String, num)> stands = const [],
    int? price,
    int base = 12000,
    int? heat,
    String from = '2025-03-01',
  }) async {
    await db.addMeter(
      MetersCompanion(title: Value(title), kind: Value(kind), purpose: Value(purpose), unit: Value(unit)),
    );
    final row = (await named(title)).meter;
    for (final (day, high) in stands) {
      await db.putReading(row, day: day, high: (high * 1000).round(), now: now);
    }
    if (price == null) return;
    await db.putRate(
      row,
      MeterRatesCompanion(
        fromDay: Value(from),
        high: Value(price),
        low: const Value(null),
        base: Value(base),
        heatValue: Value(heat),
      ),
    );
  }

  const year = [('2025-03-01', 41900), ('2026-03-01', 43900), ('2026-06-02', 44150), ('2026-09-14', 44620)];

  Future<void> power({List<(String, num)> stands = year, int? price = 34500}) =>
      meter('Strom', stands: stands, price: price);

  Future<void> started(String title, [String day = '2026-03-01', String? end]) async {
    final deal = (await page()).deals.firstWhere((d) => d.meters.any((v) => v.meter.title == title)).deal;
    await db.changeDeal(deal, EnergyDealsCompanion(startDay: Value(day), endDay: Value(end)));
  }

  Future<String> cost(String title, int cents, {String? termEnd}) => db.saveMoneyItem(
    MoneyItemsCompanion(
      title: Value(title),
      flow: const Value(MoneyFlow.cost),
      cents: Value(cents),
      everyMonths: const Value(1),
      anchorDay: const Value('2026-10-01'),
      termEnd: Value(termEnd),
      noticeCount: Value(termEnd == null ? null : 1),
      noticeUnit: Value(termEnd == null ? null : NoticeUnit.months),
      renewMonths: Value(termEnd == null ? null : 1),
    ),
  );

  Future<void> link(String title, int cents, {String? termEnd}) async {
    final id = await cost('$title Abschlag', cents, termEnd: termEnd);
    final item = (await db.liveMoneyItems()).firstWhere((m) => m.id == id);
    final deal = (await page()).deals.firstWhere((d) => d.meters.any((v) => v.meter.title == title)).deal;
    await db.linkDeal(deal, item);
  }

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Finder said(String text) =>
      find.byWidgetPredicate((w) => w is Text && w.data != null && _plain(w.data!) == text, description: '„$text“');
  Finder part(String text) =>
      find.byWidgetPredicate((w) => w is Text && _plain(w.data ?? '').contains(text), description: '„…$text…“');

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settle(tester);
  }

  Future<T> ask<T>(WidgetTester tester, Future<T> Function() query) async => (await tester.runAsync(query)) as T;

  Future<void> show(
    WidgetTester tester, {
    Widget? home,
    double scale = 1,
    double height = 7200,
    Brightness look = Brightness.light,
  }) async {
    tester.view.physicalSize = Size(1080, height);
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        debugShowCheckedModeBanner: false,
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: home ?? EnergyScreen(db: db, now: () => now),
      ),
    );
    for (var i = 0; i < 60 && said('Einen Moment.').evaluate().isNotEmpty; i++) {
      await settle(tester);
    }
    await settle(tester);
    expect(said('Einen Moment.'), findsNothing);
  }

  // die Zahl steht in Feldern ohne eigenen Namen, darum über das Blatt gezählt
  Finder nth(int i) => find.byType(TextField).at(i);

  void noBadWords(WidgetTester tester) {
    for (final w in tester.widgetList<Text>(find.byType(Text, skipOffstage: false))) {
      final text = (w.data ?? '').toLowerCase();
      for (final bad in ['zu viel', 'sparen', 'leider', '!', 'verschwend', 'achtung']) {
        expect(text, isNot(contains(bad)), reason: w.data);
      }
    }
  }

  group('Karte je Zähler', () {
    testWidgets('kein Zähler: ein Satz und der schwarze Knopf', (tester) async {
      await show(tester);
      expect(said('Trag einen Zähler ein. Danach reicht ab und zu ein Stand.'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Zähler anlegen'), findsOneWidget);
      expect(said('Ablesen'), findsNothing);
      await takePicture(tester, 'leer-hell');
    });

    testWidgets('ausgeschaltet steht nur der Schalter da', (tester) async {
      await tester.runAsync(() async {
        await power();
        await db.savePrefs(const SettingsCompanion(energyOn: Value(false)));
      });
      await show(tester);
      expect(part('Deine Zähler und Stände bleiben gespeichert.'), findsOneWidget);
      expect(said('Stand eintragen'), findsNothing);
      await tap(tester, find.byType(Switch));
      expect(said('Stand eintragen'), findsOneWidget);
    });

    testWidgets('alles da: Monat, letzter Stand, für TalkBack ausgeschrieben', (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(power);
      await show(tester);
      expect(part('im Monat, übers Jahr gerechnet.'), findsOneWidget);
      expect(said('Letzter Stand 44.620 kWh am 14. September.'), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp(r'im Monat, übers Jahr gerechnet\.\nLetzter Stand 44\.620 Kilowattstunden')),
        findsOneWidget,
      );
      noBadWords(tester);
      semantics.dispose();
    });

    for (final (name, lay, text) in <(String, Future<void> Function(), String)>[
      ('ohne Stand', () => power(stands: []), 'Trag den ersten Stand ein.'),
      (
        'widersprüchlich',
        () => power(stands: [('2026-03-01', 43900), ('2026-06-02', 43000), ('2026-09-14', 44620)]),
        'passt nicht zu den anderen. Schau kurz drauf.',
      ),
      ('zu früh', () => power(stands: [('2026-09-14', 44620)]), 'Noch zu früh für eine Zahl. Mit'),
      (
        'Heizung zu früh',
        () => meter(
          'Gas',
          kind: MeterKind.gas,
          purpose: MeterPurpose.both,
          unit: MeterUnit.m3,
          stands: [('2026-09-14', 8100)],
        ),
        'Heizen schwankt stark übers Jahr. Mit',
      ),
      (
        'zu alt',
        () => power(stands: [('2026-01-01', 43900), ('2026-04-20', 44500)]),
        'Der letzte Stand ist vom 20. April. Mit einem neuen kann ich wieder rechnen.',
      ),
      ('ohne Preis', () => power(price: null), 'Für Euro fehlt mir der Preis.'),
      (
        'ohne Brennwert',
        () => meter(
          'Gas',
          kind: MeterKind.gas,
          purpose: MeterPurpose.both,
          unit: MeterUnit.m3,
          stands: [('2025-09-01', 7000), ('2026-09-14', 8240)],
          price: 9800,
        ),
        'Für Euro fehlt mir der Brennwert von der Rechnung.',
      ),
    ]) {
      testWidgets(name, (tester) async {
        await tester.runAsync(lay);
        await show(tester);
        expect(part(text), findsOneWidget);
        expect(part('übers Jahr gerechnet'), findsNothing);
        noBadWords(tester);
      });
    }

    testWidgets('mehr als sonst: Satz mit Zahl, „Ist gut so“ nimmt ihn weg und Rückgängig holt ihn', (tester) async {
      await tester.runAsync(
        () => power(
          stands: [
            ('2025-03-01', 41900),
            ('2026-03-01', 43700),
            ('2026-06-02', 44150),
            ('2026-08-01', 44640),
            ('2026-09-14', 45000),
          ],
        ),
      );
      await show(tester);
      expect(part('Seit dem Stand vom 2. Juni läuft mehr durch als sonst: etwa'), findsOneWidget);
      noBadWords(tester);
      await tap(tester, said('Ist gut so'));
      expect(part('läuft mehr durch'), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      expect(part('läuft mehr durch'), findsOneWidget);
    });

    testWidgets('scheitert das Laden, steht das da und geht noch einmal', (tester) async {
      await tester.runAsync(() => db.customStatement('ALTER TABLE meters RENAME TO weg'));
      await show(tester);
      expect(find.byType(LoadFailed), findsOneWidget);
      await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO meters'));
      await tap(
        tester,
        find.descendant(of: find.byType(LoadFailed), matching: find.byWidgetPredicate((w) => w is ButtonStyleButton)),
      );
      expect(find.widgetWithText(FilledButton, 'Zähler anlegen'), findsOneWidget);
    });
  });

  group('Abschlag', () {
    testWidgets('fragt erst nach dem Beginn, dann nach dem Posten', (tester) async {
      await tester.runAsync(() async {
        await power();
        await cost('Miete', 60000);
        await cost('Stadtwerke', 7500);
      });
      await show(tester);
      expect(said('Seit wann läuft die Abrechnung? Das steht auf der letzten Rechnung.'), findsOneWidget);
      expect(said('Welcher Abschlag gehört dazu?'), findsNothing);
      await tester.runAsync(() => started('Strom'));
      await settle(tester);
      expect(said('Welcher Abschlag gehört dazu?'), findsOneWidget);
      await tap(tester, said('Abschlag wählen'));
      final (fits, other) = (
        find.widgetWithText(MarkedChip, 'Stadtwerke, 75\u00a0€'),
        find.widgetWithText(MarkedChip, 'Miete, 600\u00a0€'),
      );
      expect((fits.evaluate().length, other.evaluate().length), (1, 1));
      expect(tester.getTopLeft(fits).dy, lessThan(tester.getTopLeft(other).dy));
      await tap(tester, fits);
      expect(part('Gerechnet mit 12 Abschlägen zu 75 €.'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect(said('Welcher Abschlag gehört dazu?'), findsOneWidget);
    });

    testWidgets('neu in Geld: monatlich, ohne Auto, danach verknüpft', (tester) async {
      await tester.runAsync(() async {
        await power();
        await started('Strom');
      });
      await show(tester);
      await tap(tester, said('Abschlag wählen'));
      await tap(tester, said('Neu in „Geld“ eintragen'));
      expect(find.byType(MoneyEditor), findsOneWidget);
      expect(find.text('Gehört zum Auto'), findsNothing);
      expect(tester.widget<TextField>(find.byType(TextField).first).controller!.text, 'Strom');
      await tester.enterText(find.byType(TextField).last, '75');
      await tap(tester, find.text('Am 1.'));
      await tap(tester, find.text('Speichern'));
      expect(find.byType(MoneyEditor), findsNothing);
      expect(part('Gerechnet mit 12 Abschlägen zu 75 €.'), findsOneWidget);
      expect((await ask(tester, db.liveMoneyItems)).single.everyMonths, 1);
      await tap(tester, find.text('Rückgängig'));
      expect(said('Welcher Abschlag gehört dazu?'), findsOneWidget);
      expect(await ask(tester, db.liveMoneyItems), isEmpty);
    });

    testWidgets('mit Vertrag: Urteil, Zeitraum, Abschläge, ein Tipp öffnet den Posten', (tester) async {
      await tester.runAsync(() async {
        await power();
        await started('Strom');
        await link('Strom', 7500, termEnd: '2027-02-28');
      });
      await show(tester);
      expect(said('läuft bis 28. Februar'), findsOneWidget);
      expect(said('Am Ende bleiben etwa 210 € übrig.'), findsOneWidget);
      noBadWords(tester);
      await tap(tester, said('Vertrag'));
      expect(find.byType(MoneyEditor), findsOneWidget);
    });

    testWidgets('der freie Monat zählt einen Abschlag weniger', (tester) async {
      await tester.runAsync(() async {
        await power();
        await started('Strom');
        await link('Strom', 7500);
      });
      await show(tester);
      await tap(tester, said('Abschläge'));
      await tap(tester, find.widgetWithText(PickChip, 'Februar'));
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect(part('Gerechnet mit 11 Abschlägen zu 75 €.'), findsOneWidget);
    });

    testWidgets('geänderter Betrag: „Ab wann?“ mit Tagen', (tester) async {
      await tester.runAsync(() async {
        await power();
        await started('Strom');
        await link('Strom', 7500);
        final item = (await db.liveMoneyItems()).single;
        await db.saveMoneyItem(MoneyItemsCompanion(id: Value(item.id), cents: const Value(9500)));
      });
      await show(tester);
      expect(said('Der Abschlag steht jetzt auf 95 €. Ab wann?'), findsOneWidget);
      expect(find.byType(MarkedChip), findsNWidgets(5));
      await takePicture(tester, 'abschlag-ab-wann');
      await tap(tester, said('Ab 1. September'));
      expect(part('Abschlägen, zusammen'), findsOneWidget);
    });

    testWidgets('Posten gelöscht, Zeitraum um, „Geld“ aus', (tester) async {
      await tester.runAsync(() async {
        await power();
        await started('Strom');
        await link('Strom', 7500);
        await db.deleteMoneyItem((await db.liveMoneyItems()).single.id);
      });
      await show(tester);
      expect(said('Den Abschlag gibt es in „Geld“ nicht mehr.'), findsOneWidget);
      expect(said('Anderen wählen'), findsOneWidget);
      await tester.runAsync(() async {
        await db.deleteMoneyItem((await db.select(db.moneyItems).get()).single.id, deleted: false);
        await started('Strom', '2025-03-01', '2026-02-28');
      });
      await settle(tester);
      expect(said('Die Abrechnung bis 28. Februar ist um. Ist die Rechnung da?'), findsOneWidget);
      expect(find.text('Von der Rechnung abtippen'), findsOneWidget);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(moneyOn: Value(false))));
      await settle(tester);
      expect(part('Ist die Rechnung da?'), findsNothing);
      expect(part('im Monat, übers Jahr gerechnet.'), findsOneWidget);
    });

    testWidgets('Ende vor dem Beginn: kein Urteil, und das Blatt speichert es nicht', (tester) async {
      await tester.runAsync(() async {
        await power();
        await started('Strom', '2026-10-10', '2026-10-05');
        await link('Strom', 7500);
      });
      await show(tester);
      expect(part('liegt der letzte Tag nicht nach dem ersten'), findsOneWidget);
      expect(said('Der Abschlag passt ungefähr.'), findsNothing);
      expect(said('Abschläge'), findsNothing);
      noBadWords(tester);
      await takePicture(tester, 'ende-vor-beginn-hell');
      await tap(tester, said('Tage ändern'));
      Future<void> last(String day) async {
        await tap(tester, find.byType(PickChip).last);
        await tap(tester, find.text(day));
        await tap(tester, find.text('OK'));
        await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      }

      for (final day in ['7', '10']) {
        await last(day);
        expect(said('Der letzte Tag muss nach dem ersten liegen.'), findsOneWidget);
        expect((await ask(tester, page)).deals.single.deal.endDay, '2026-10-05');
      }
      await last('31');
      expect((await ask(tester, page)).deals.single.deal.endDay, '2026-10-31');
      expect(part('nicht nach dem ersten'), findsNothing);
    });

    testWidgets('schweigt ein Zähler, wird er genannt', (tester) async {
      await tester.runAsync(() async {
        await power();
        await meter('Wasser', kind: MeterKind.water, unit: MeterUnit.m3, stands: [('2026-09-14', 120)]);
        final water = (await named('Wasser')).meter;
        final deal = (await page()).deals.firstWhere((d) => d.meters.first.meter.title == 'Strom').deal;
        await db.joinDeal(water, deal);
        await started('Strom');
        await link('Strom', 7500);
      });
      await show(tester);
      expect(part('Bei „Wasser“ fehlt noch etwas.'), findsOneWidget);
      expect(part('Abschlag Strom, Wasser'), findsOneWidget);
    });
  });

  group('gekündigter Abschlag', () {
    for (final (name, cancelled, own, texts) in <(String, String, String?, List<String>)>[
      (
        'im laufenden Jahr',
        '2026-11-30',
        null,
        [
          'Der Abschlag passt ungefähr.',
          'läuft bis 30. November · Abschlag gekündigt',
          'Gerechnet mit 9 Abschlägen zu 55 €.',
        ],
      ),
      (
        'eigener letzter Tag danach',
        '2026-11-30',
        '2027-01-31',
        ['Der Abschlag passt ungefähr.', 'läuft bis 30. November · Abschlag gekündigt'],
      ),
      (
        'eigener letzter Tag davor',
        '2026-11-30',
        '2026-10-31',
        ['läuft bis 31. Oktober', 'Gerechnet mit 8 Abschlägen zu 55 €.'],
      ),
      (
        'schon vorbei',
        '2026-08-31',
        null,
        [
          'Die Abrechnung bis 31. August ist um. Ist die Rechnung da?',
          'läuft bis 31. August · Abschlag gekündigt',
          'Von der Rechnung abtippen',
        ],
      ),
      (
        'vor dem Beginn',
        '2026-02-28',
        null,
        ['Der Abschlag ist zum 28. Februar 2026 gekündigt. Welcher gehört jetzt dazu?', 'läuft bis 28. Februar 2027'],
      ),
    ]) {
      testWidgets(name, (tester) async {
        await tester.runAsync(() async {
          await power();
          await started('Strom', '2026-03-01', own);
          await link('Strom', 5500);
          await db.endMoneyItem((await db.liveMoneyItems()).single, cancelled);
        });
        await show(tester);
        for (final text in texts) {
          expect(said(text), findsOneWidget);
        }
        expect(part('Am Ende fehlen'), findsNothing);
        noBadWords(tester);
      });
    }

    testWidgets('vor dem Beginn führt zum neuen Abschlag', (tester) async {
      await tester.runAsync(() async {
        await power();
        await started('Strom');
        await link('Strom', 7500);
        await db.endMoneyItem((await db.liveMoneyItems()).single, '2026-02-28');
        await cost('Strom Kassel', 8000);
      });
      await show(tester);
      await tap(tester, said('Anderen wählen'));
      expect(part('Strom Abschlag'), findsNothing);
      await tap(tester, said('Strom Kassel, 80 €'));
      expect(said('Gerechnet mit 12 Abschlägen zu 80 €.'), findsOneWidget);
    });
  });

  group('vergessener Zählerwechsel', () {
    const forgotten = [('2025-03-01', 41900), ('2026-03-01', 43900), ('2026-06-02', 44150), ('2026-09-14', 480)];

    Future<List<(String, int, ReadingMark)>> stands(WidgetTester tester) async => [
      for (final s in (await ask(tester, () => named('Strom'))).stands) (s.day, s.high ~/ 1000, s.mark),
    ];

    Future<void> clean(WidgetTester tester) async {
      final v = await ask(tester, () => named('Strom'));
      expect(v.odd, isEmpty);
      expect(v.month?.cents, isNotNull);
    }

    testWidgets('über „Ansehen“, ohne den Tag zu wissen', (tester) async {
      await tester.runAsync(() => power(stands: forgotten));
      await show(tester);
      expect(said('Der Stand vom 14. September passt nicht zu den anderen. Schau kurz drauf.'), findsOneWidget);
      await tap(tester, said('Ansehen'));
      await tap(tester, said('480 kWh'));
      expect(said('Am 2. Juni stand er auf 44.150. Zähler laufen nicht rückwärts.'), findsOneWidget);
      await takePicture(tester, 'wechsel-nachtragen-hell');
      await tap(tester, said('Neuer Zähler'));
      await tap(tester, find.widgetWithText(PickChip, 'Weiß ich nicht'));
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect((await stands(tester)).take(2), [
        ('2026-09-14', 480, ReadingMark.fresh),
        ('2026-06-02', 44150, ReadingMark.read),
      ]);
      await clean(tester);
      await tap(tester, find.text('Rückgängig'));
      expect((await stands(tester)).first, ('2026-09-14', 480, ReadingMark.read));
    });

    testWidgets('mit Tag und Endstand', (tester) async {
      await tester.runAsync(() => power(stands: forgotten));
      await show(tester);
      await tap(tester, said('Ansehen'));
      await tap(tester, said('480 kWh'));
      await tap(tester, said('Neuer Zähler'));
      await tap(tester, find.widgetWithText(PickChip, 'Tag auswählen'));
      await tap(tester, find.text('7'));
      await tap(tester, find.text('OK'));
      await tester.enterText(nth(1), '44100');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect(said('Der alte stand am 2. Juni schon auf 44.150 kWh.'), findsOneWidget);
      await tester.enterText(nth(1), '44550');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect((await stands(tester)).take(4), [
        ('2026-09-14', 480, ReadingMark.read),
        ('2026-09-07', 0, ReadingMark.fresh),
        ('2026-09-07', 44550, ReadingMark.read),
        ('2026-06-02', 44150, ReadingMark.read),
      ]);
      await clean(tester);
    });

    testWidgets('über „Zähler wurde getauscht“ mit dem Stand von heute', (tester) async {
      await tester.runAsync(() => power(stands: forgotten));
      await show(tester);
      await tap(tester, said('Ansehen'));
      await tap(tester, said('Zähler wurde getauscht'));
      await tester.enterText(nth(0), '510');
      await tester.pump();
      await tap(tester, find.widgetWithText(PickChip, 'Weiß ich nicht'));
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect((await stands(tester)).take(3), [
        ('2026-09-20', 510, ReadingMark.read),
        ('2026-09-14', 480, ReadingMark.fresh),
        ('2026-06-02', 44150, ReadingMark.read),
      ]);
      await clean(tester);
    });

    testWidgets('der Anfang darf nicht über dem ersten Stand des neuen liegen', (tester) async {
      await tester.runAsync(() => power(stands: [...forgotten.take(3), ('2026-09-14', 80)]));
      await show(tester);
      await tap(tester, said('Ansehen'));
      await tap(tester, said('Zähler wurde getauscht'));
      await tester.enterText(nth(0), '200');
      await tester.pump();
      await tap(tester, find.widgetWithText(PickChip, 'Tag auswählen'));
      await tap(tester, find.text('7'));
      await tap(tester, find.text('OK'));
      await tester.enterText(nth(2), '100');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect(said('Der Anfang ist höher als der Stand vom 14. September.'), findsOneWidget);
      await tester.enterText(nth(2), '60');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect((await stands(tester)).take(3), [
        ('2026-09-20', 200, ReadingMark.read),
        ('2026-09-14', 80, ReadingMark.read),
        ('2026-09-07', 60, ReadingMark.fresh),
      ]);
      await clean(tester);
    });

    testWidgets('am selben Tag noch einmal abgelesen', (tester) async {
      await tester.runAsync(() => power(stands: [...forgotten.take(3), ('2026-09-20', 480)]));
      await show(tester);
      await tap(tester, said('Ansehen'));
      await tap(tester, said('Zähler wurde getauscht'));
      await tester.enterText(nth(0), '481');
      await tester.pump();
      await tap(tester, find.widgetWithText(PickChip, 'Weiß ich nicht'));
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect((await stands(tester)).take(2), [
        ('2026-09-20', 481, ReadingMark.fresh),
        ('2026-06-02', 44150, ReadingMark.read),
      ]);
      await clean(tester);
    });

    testWidgets('hat der neue schon mehr Stände, führt der alte zum ersten neuen', (tester) async {
      await tester.runAsync(
        () => power(
          stands: [
            ('2026-03-01', 43900),
            ('2026-06-02', 44150),
            ('2026-07-01', 200),
            ('2026-08-01', 340),
            ('2026-09-14', 480),
          ],
        ),
      );
      await show(tester);
      await tap(tester, said('Ansehen'));
      await tap(tester, said('44.150 kWh'));
      await tap(tester, said('Danach kam ein neuer'));
      await tap(tester, find.widgetWithText(PickChip, 'Weiß ich nicht').last);
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern').last);
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect((await stands(tester))[2], ('2026-07-01', 200, ReadingMark.fresh));
      await clean(tester);
    });
  });

  group('ein und zwei Zählwerke', () {
    testWidgets('der alte hatte eins, der neue hat zwei', (tester) async {
      await tester.runAsync(power);
      await show(tester);
      await tap(tester, said('Stände und Preise'));
      await tap(tester, said('Zähler wurde getauscht'));
      await tap(tester, said('Der Zähler zeigt zwei Stände'));
      await tester.enterText(nth(0), '7');
      await tester.enterText(nth(1), '3');
      await tester.pump();
      await tap(tester, find.widgetWithText(PickChip, 'Tag auswählen'));
      await tap(tester, find.text('18'));
      await tap(tester, find.text('OK'));
      expect(find.byType(TextField), findsNWidgets(5));
      await tester.enterText(nth(2), '44640');
      await takePicture(tester, 'wechsel-ein-zwei-hell');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      var v = await ask(tester, () => named('Strom'));
      expect(
        [for (final s in v.stands.take(3)) (s.day, s.high ~/ 1000, s.low, s.mark)],
        [
          ('2026-09-20', 7, 3000, ReadingMark.read),
          ('2026-09-18', 0, 0, ReadingMark.fresh),
          ('2026-09-18', 44640, null, ReadingMark.read),
        ],
      );
      expect((v.meter.two, v.odd.isEmpty, v.month?.cents != null), (true, true, true));
      await tap(tester, said('Stand eintragen'));
      expect(find.byType(TextField), findsNWidgets(2));
      await tester.tapAt(const Offset(180, 20));
      await settle(tester);
      await tester.runAsync(() => db.putReading(v.meter, day: '2026-09-20', high: 8000, low: 4000, now: now));
      v = await ask(tester, () => named('Strom'));
      expect(v.odd, isEmpty);
    });

    testWidgets('der alte hatte zwei, der neue hat eins', (tester) async {
      await tester.runAsync(() async {
        await power(stands: const []);
        final row = (await named('Strom')).meter;
        for (final (day, high, low) in [('2026-03-01', 30000, 14000), ('2026-09-14', 30900, 14400)]) {
          await db.putReading((await named('Strom')).meter, day: day, high: high * 1000, low: low * 1000, now: now);
        }
        expect(row.two, isFalse);
      });
      await show(tester);
      await tap(tester, said('Stände und Preise'));
      await tap(tester, said('Zähler wurde getauscht'));
      await tap(tester, said('Der Zähler zeigt nur einen Stand'));
      await tester.enterText(nth(0), '5');
      await tester.pump();
      await tap(tester, find.widgetWithText(PickChip, 'Tag auswählen'));
      await tap(tester, find.text('18'));
      await tap(tester, find.text('OK'));
      await tester.enterText(nth(1), '30920');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect(find.widgetWithText(FilledButton, 'Speichern'), findsOneWidget);
      await tester.enterText(nth(2), '14410');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      final v = await ask(tester, () => named('Strom'));
      expect(
        [for (final s in v.stands.take(3)) (s.day, s.high ~/ 1000, s.low, s.mark)],
        [
          ('2026-09-20', 5, null, ReadingMark.read),
          ('2026-09-18', 0, null, ReadingMark.fresh),
          ('2026-09-18', 30920, 14410000, ReadingMark.read),
        ],
      );
      expect((v.meter.two, v.odd.isEmpty, v.month?.cents != null), (false, true, true));
    });
  });

  group('Rückfrage zu Zahlen', () {
    Future<void> heat() => meter(
      'Fernwärme',
      kind: MeterKind.heat,
      purpose: MeterPurpose.heating,
      unit: MeterUnit.mwh,
      stands: const [('2025-03-01', 4.1), ('2026-03-01', 11.2)],
    );

    for (final (word, thousandths) in [('12,345 MWh', 12345), ('12345 MWh', 12345000)]) {
      testWidgets('12.345 beim Wärmezähler, gemeint sind $word', (tester) async {
        await tester.runAsync(heat);
        await show(tester);
        await tap(tester, said('Stand eintragen'));
        await tester.enterText(nth(0), '12.345');
        await tester.pump();
        expect(part('Das lese ich als'), findsNothing);
        await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
        expect(said('Das lese ich als 12345 MWh. Oder meinst du 12,345 MWh?'), findsOneWidget);
        expect(said('Tipp noch an, welche Zahl du meinst.'), findsOneWidget);
        await takePicture(tester, 'mwh-rueckfrage-hell');
        await tap(tester, said(word));
        expect(part('Das lese ich als'), findsNothing);
        await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
        if (find.text('Stimmt so').evaluate().isNotEmpty) await tap(tester, said('Stimmt so'));
        expect((await ask(tester, () => named('Fernwärme'))).stands.first.high, thousandths);
      });
    }

    for (final (word, thousandths) in [('34,5 ct', 34500), ('0,345 ct', 345)]) {
      testWidgets('0,345 beim Arbeitspreis, gemeint sind $word', (tester) async {
        await tester.runAsync(() => power(price: null));
        await show(tester);
        await tap(tester, said('Stände und Preise'));
        await tap(tester, said('Neuer Preis'));
        for (final typed in ['0,3', '0,34', '0,345']) {
          await tester.enterText(nth(0), typed);
          await tester.pump();
          expect(part('Das lese ich als'), findsNothing);
        }
        await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
        expect(said('Das lese ich als 0,345 ct je kWh. Oder meinst du 34,5 ct?'), findsOneWidget);
        expect(said('Tipp noch an, welche Zahl du meinst.'), findsOneWidget);
        await takePicture(tester, 'preis-rueckfrage-hell');
        await tap(tester, said(word));
        await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
        expect((await ask(tester, () => named('Strom'))).rates.single.high, thousandths);
      });
    }
  });

  testWidgets('wer das Preisfeld verlässt, wird auch ohne „Speichern“ gefragt', (tester) async {
    await tester.runAsync(() => power(price: null));
    await show(tester);
    await tap(tester, said('Stände und Preise'));
    await tap(tester, said('Neuer Preis'));
    await tester.enterText(nth(0), '0,345');
    await tester.pump();
    expect(part('Das lese ich als'), findsNothing);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
    expect(part('Das lese ich als'), findsOneWidget);
    expect(said('Tipp noch an, welche Zahl du meinst.'), findsNothing);
  });

  group('Stadtwerke', () {
    Future<void> both() async {
      await power();
      await meter('Wasser', kind: MeterKind.water, unit: MeterUnit.m3, stands: const [('2025-09-01', 100)]);
      final water = (await named('Wasser')).meter;
      await db.joinDeal(water, (await page()).deals.firstWhere((d) => d.meters.first.meter.title == 'Strom').deal);
    }

    testWidgets('nach der ersten Rechnung bleibt die zweite erreichbar', (tester) async {
      await tester.runAsync(() async {
        await both();
        await started('Strom', '2025-09-01');
        await link('Strom', 7500);
      });
      await show(tester);
      expect(said('Rechnung für Wasser'), findsOneWidget);
      await tester.runAsync(
        () async => db.putBill((await named('Strom')).meter, (
          day: '2026-09-01',
          high: 44500000,
          low: null,
          guessed: false,
          from: null,
          start: null,
          rate: null,
        )),
      );
      await settle(tester);
      expect(said('Rechnung für Strom'), findsNothing);
      await tap(tester, said('Rechnung für Wasser'));
      expect(said('Von der Rechnung'), findsOneWidget);
      await tester.tapAt(const Offset(180, 20));
      await settle(tester);
      await tester.runAsync(
        () async => db.putReading((await named('Wasser')).meter, day: '2026-09-01', high: 140000, now: now),
      );
      await settle(tester);
      expect(said('Rechnung für Wasser'), findsNothing);
    });

    testWidgets('ein Zähler geht wieder auf einen eigenen Abschlag, mit Rückgängig', (tester) async {
      await tester.runAsync(both);
      await show(tester);
      await tap(tester, said('Stände und Preise').last);
      await tap(tester, said('Name und Art ändern'));
      expect(tester.widget<PickChip>(find.widgetWithText(PickChip, 'Zusammen mit Strom')).selected, isTrue);
      await tap(tester, find.widgetWithText(PickChip, 'Ein eigener'));
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect((await ask(tester, page)).deals, hasLength(2));
      await tap(tester, find.text('Rückgängig'));
      expect((await ask(tester, page)).deals.single.meters, hasLength(2));
    });
  });

  group('Stand eintragen', () {
    testWidgets('ohne Zahl steht am Knopf, was fehlt', (tester) async {
      await tester.runAsync(power);
      await show(tester);
      await tap(tester, said('Stand eintragen'));
      expect(said('Letzter Stand: 44.620 kWh am 14. September'), findsOneWidget);
      expect(said('Die roten Stellen kannst du weglassen.'), findsOneWidget);
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect(said('Tipp noch den Stand ein.'), findsOneWidget);
      await tester.enterText(nth(0), '44.660,5');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect(said('Letzter Stand 44.660,5 kWh am 20. September.'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect(said('Letzter Stand 44.620 kWh am 14. September.'), findsOneWidget);
    });

    testWidgets('zu klein: Rückfrage, alter Stand im Blatt darüber, danach geht es weiter', (tester) async {
      await tester.runAsync(power);
      await show(tester);
      await tap(tester, said('Stand eintragen'));
      await tester.enterText(nth(0), '44600');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect(said('Am 14. September stand er auf 44.620. Zähler laufen nicht rückwärts.'), findsOneWidget);
      for (final word in ['Ändern', 'Alten Stand ändern', 'Neuer Zähler']) {
        expect(said(word), findsOneWidget);
      }
      await takePicture(tester, 'stand-rueckfrage-hell');
      await tap(tester, said('Alten Stand ändern'));
      await tester.enterText(find.byType(TextField).last, '44500');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern').last);
      expect(part('Zähler laufen nicht rückwärts'), findsNothing);
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      final stands = (await ask(tester, () => named('Strom'))).stands;
      expect([for (final s in stands.take(2)) s.high], [44600000, 44500000]);
      await tap(tester, find.text('Rückgängig'));
      expect((await ask(tester, () => named('Strom'))).stands.first.high, 44620000);
    });

    testWidgets('alter Stand geändert, das Blatt darunter verworfen: „Rückgängig“ steht trotzdem da', (tester) async {
      await tester.runAsync(power);
      await show(tester);
      await tap(tester, said('Stand eintragen'));
      await tester.enterText(nth(0), '44600');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      await tap(tester, said('Alten Stand ändern'));
      await tester.enterText(find.byType(TextField).last, '44500');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern').last);
      await tester.tapAt(const Offset(180, 20));
      await settle(tester);
      await tap(tester, said('Verwerfen'));
      expect(find.byType(TextField), findsNothing);
      expect((await ask(tester, () => named('Strom'))).stands.first.high, 44500000);
      await tap(tester, find.text('Rückgängig'));
      expect((await ask(tester, () => named('Strom'))).stands.first.high, 44620000);
    });

    testWidgets('nach „Alten Stand ändern“ holt „Stand löschen“ beide zurück', (tester) async {
      await tester.runAsync(() => power(stands: [...year.take(3), ('2026-09-14', 480)]));
      await show(tester);
      await tap(tester, said('Ansehen'));
      await tap(tester, said('480 kWh'));
      await tap(tester, said('Alten Stand ändern'));
      await tester.enterText(find.byType(TextField).last, '44151');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern').last);
      await tap(tester, said('Stand löschen'));
      expect((await ask(tester, () => named('Strom'))).stands.first.high, 44151000);
      await tap(tester, find.text('Rückgängig'));
      expect([for (final s in (await ask(tester, () => named('Strom'))).stands.take(2)) s.high], [480000, 44150000]);
    });

    testWidgets('viel mehr als sonst: „Stimmt so“ speichert', (tester) async {
      await tester.runAsync(power);
      await show(tester);
      await tap(tester, said('Stand eintragen'));
      await tester.enterText(nth(0), '45600');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect(part('am Tag, sonst sind es etwa'), findsOneWidget);
      await tap(tester, said('Stimmt so'));
      expect((await ask(tester, () => named('Strom'))).stands.first.high, 45600000);
    });

    testWidgets('ein zweites Speichern geht auch ohne „Stimmt so“', (tester) async {
      await tester.runAsync(power);
      await show(tester);
      await tap(tester, said('Stand eintragen'));
      await tester.enterText(nth(0), '44600');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect((await ask(tester, () => named('Strom'))).stands.first.high, 44600000);
    });

    testWidgets('neuer Zähler ohne Tag', (tester) async {
      await tester.runAsync(power);
      await show(tester);
      await tap(tester, said('Stand eintragen'));
      await tester.enterText(nth(0), '40');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      await tap(tester, said('Neuer Zähler'));
      expect(said('Wo stand der alte am Schluss?'), findsOneWidget);
      expect(said('Womit fing der neue an?'), findsOneWidget);
      await takePicture(tester, 'neuer-zaehler-hell');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect(said('Such noch aus, wann er getauscht wurde.'), findsOneWidget);
      await tap(tester, find.widgetWithText(PickChip, 'Weiß ich nicht'));
      expect(said('Womit fing der neue an?'), findsNothing);
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      final first = (await ask(tester, () => named('Strom'))).stands.first;
      expect((first.day, first.high, first.mark), ('2026-09-20', 40000, ReadingMark.fresh));
    });

    testWidgets('zwei Stände: fehlt NT, steht das am Knopf', (tester) async {
      await tester.runAsync(power);
      await show(tester);
      await tap(tester, said('Stand eintragen'));
      await tap(tester, said('Der Zähler zeigt zwei Stände'));
      await tester.enterText(nth(0), '44660');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect(said('NT fehlt noch.'), findsOneWidget);
      expect(said('HT (1.8.1)'), findsOneWidget);
    });

    testWidgets('scheitert das Speichern, bleibt das Blatt mit der Eingabe', (tester) async {
      await tester.runAsync(() async {
        await power();
        await db.customStatement(
          "CREATE TRIGGER voll BEFORE INSERT ON meter_readings BEGIN SELECT RAISE(ABORT, 'voll'); END",
        );
      });
      await show(tester);
      await tap(tester, said('Stand eintragen'));
      await tester.enterText(nth(0), '44660');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect(find.widgetWithText(FilledButton, 'Speichern'), findsOneWidget);
      expect(tester.widget<TextField>(nth(0)).controller!.text, '44660');
      await tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect((await ask(tester, () => named('Strom'))).stands.first.high, 44660000);
    });
  });

  group('Neuer Zähler', () {
    testWidgets('Gas fragt nach dem Zweck, der Name füllt sich', (tester) async {
      await show(tester);
      await tap(tester, said('Zähler anlegen'));
      await tap(tester, find.widgetWithText(FilledButton, 'Anlegen'));
      expect(said('Tipp noch an, was er misst.'), findsOneWidget);
      await tap(tester, find.widgetWithText(PickChip, 'Gas').first);
      await tap(tester, find.widgetWithText(FilledButton, 'Anlegen'));
      expect(said('Tipp noch an, wofür er ist.'), findsOneWidget);
      expect(find.widgetWithText(PickChip, 'Nur Kochen'), findsOneWidget);
      await tap(tester, find.widgetWithText(PickChip, 'Heizen'));
      await takePicture(tester, 'zaehler-anlegen-hell');
      await tap(tester, find.widgetWithText(FilledButton, 'Anlegen'));
      final v = await ask(tester, () => named('Gas'));
      expect((v.meter.kind, v.meter.purpose, v.meter.unit), (MeterKind.gas, MeterPurpose.heating, MeterUnit.m3));
      expect(said('Trag den ersten Stand ein.'), findsOneWidget);
    });

    testWidgets('Wärme fragt nach der Einheit', (tester) async {
      await show(tester);
      await tap(tester, said('Zähler anlegen'));
      await tap(tester, find.widgetWithText(PickChip, 'Wärme'));
      await tap(tester, find.widgetWithText(PickChip, 'Heizen und Warmwasser'));
      await tap(tester, find.widgetWithText(FilledButton, 'Anlegen'));
      expect(said('Tipp noch an, was hinter der Zahl steht.'), findsOneWidget);
      await tap(tester, find.widgetWithText(PickChip, 'MWh'));
      await tap(tester, find.widgetWithText(FilledButton, 'Anlegen'));
      expect((await ask(tester, () => named('Wärme'))).meter.unit, MeterUnit.mwh);
    });
  });

  group('Von der Rechnung', () {
    testWidgets('sagt, was fehlt, trägt alles ein und fragt nach der Nachzahlung', (tester) async {
      await tester.runAsync(() => power(price: null));
      await show(tester);
      await tap(tester, said('Von der Rechnung abtippen'));
      expect(said('Nimm die Preise mit Steuer, also brutto.'), findsOneWidget);
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect(said('Such noch aus, bis wann abgerechnet wurde.'), findsOneWidget);
      await tap(tester, find.byType(DayButton));
      await tap(tester, find.text('10'));
      await tap(tester, find.text('OK'));
      await tester.enterText(nth(0), '44.600');
      await tester.enterText(nth(3), '120');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      expect(said('Der Arbeitspreis fehlt noch.'), findsOneWidget);
      await tap(tester, find.widgetWithText(PickChip, 'Genau ein Jahr'));
      await tester.enterText(nth(1), '42.900');
      await tester.enterText(nth(2), '34,50');
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      final page = await ask(tester, () => db.energyPage(now));
      final v = page.meters.single;
      expect([for (final s in v.stands.take(2)) (s.day, s.high)], [('2026-09-14', 44620000), ('2026-09-11', 44600000)]);
      expect(v.stands.any((s) => s.day == '2025-09-11' && s.high == 42900000), isTrue);
      expect((v.rates.single.fromDay, v.rates.single.high, v.rates.single.base), ('2025-09-11', 34500, 12000));
      expect(page.deals.single.deal.startDay, '2026-09-11');
      expect(said('Kam eine Nachzahlung? Die gehört in „Geld“.'), findsOneWidget);
      await tap(tester, said('Nein'));
      expect(part('Nachzahlung'), findsNothing);
    });
  });

  group('Stände und Preise', () {
    Future<void> stands(
      WidgetTester tester, {
      double scale = 1,
      double height = 7200,
      Brightness look = Brightness.light,
    }) async {
      final id = (await ask(tester, () => named('Strom'))).meter.id;
      await show(
        tester,
        home: StandsScreen(db: db, meterId: id, now: () => now),
        scale: scale,
        height: height,
        look: look,
      );
    }

    testWidgets('geschätzt, neu und unpassend stehen dabei', (tester) async {
      await tester.runAsync(() async {
        await power(stands: [('2026-03-01', 43900), ('2026-06-02', 43000), ('2026-07-01', 44400)]);
        final row = (await named('Strom')).meter;
        await db.putBill(row, (
          day: '2026-04-01',
          high: 44000000,
          low: null,
          guessed: true,
          from: null,
          start: null,
          rate: null,
        ));
        await db.swapMeter(
          row,
          swapped: null,
          end: null,
          start: (high: 0, low: null),
          stand: (day: '2026-09-14', high: 30000, low: null),
          now: now,
        );
      });
      await stands(tester);
      expect(said('14. September · neuer Zähler'), findsOneWidget);
      expect(said('1. April · geschätzt'), findsOneWidget);
      expect(part('passt nicht dazu'), findsWidgets);
      expect(said('34,50 ct je kWh'), findsOneWidget);
      await takePicture(tester, 'staende-hell');
    });

    testWidgets('ein Stand geht weg und kommt zurück', (tester) async {
      await tester.runAsync(power);
      await stands(tester);
      await tap(tester, said('44.150 kWh'));
      await tap(tester, said('Stand löschen'));
      expect(said('44.150 kWh'), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      expect(said('44.150 kWh'), findsOneWidget);
    });

    testWidgets('neuer Preis: der Hinweis auf die Kündigung nur bei höher und später', (tester) async {
      await tester.runAsync(power);
      await stands(tester);
      await tap(tester, said('Neuer Preis'));
      await tester.enterText(nth(0), '39,90');
      await tester.pump();
      expect(part('ob du deswegen kündigen kannst'), findsNothing);
      await tap(tester, find.byType(DayButton));
      await tap(tester, find.text('30'));
      await tap(tester, find.text('OK'));
      expect(said('Schau ins Schreiben, ob du deswegen kündigen kannst.'), findsOneWidget);
      await tester.enterText(nth(0), '29,90');
      await tester.pump();
      expect(part('ob du deswegen kündigen kannst'), findsNothing);
      await tester.enterText(nth(1), '10');
      await tap(tester, find.widgetWithText(PickChip, 'Im Monat'));
      await tap(tester, find.widgetWithText(FilledButton, 'Speichern'));
      final rate = (await ask(tester, () => named('Strom'))).rates.first;
      expect((rate.fromDay, rate.high, rate.base), ('2026-09-30', 29900, 12000));
    });

    testWidgets('den Zähler gibt es nicht mehr: unter „Frühere Zähler“, mit Rückgängig', (tester) async {
      await tester.runAsync(power);
      await show(tester);
      await tap(tester, said('Stände und Preise'));
      await tap(tester, said('Zähler gibt es nicht mehr'));
      expect(find.byType(StandsScreen), findsNothing);
      expect(said('Frühere Zähler'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Zähler anlegen'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect(said('Stand eintragen'), findsOneWidget);
    });

    for (final (name, look, scale) in [('dunkel', Brightness.dark, 1.0), ('gross', Brightness.light, 2.0)]) {
      testWidgets('nichts läuft über, $name', (tester) async {
        await tester.runAsync(power);
        await stands(tester, look: look, scale: scale, height: scale == 1 ? 3600 : 6600);
        await takePicture(tester, 'staende-$name');
        await tap(tester, said('Von der Rechnung abtippen'));
        await takePicture(tester, 'rechnung-$name');
      });
    }
  });

  testWidgets('„Als Aufgabe anlegen“ steht danach als Satz da', (tester) async {
    await tester.runAsync(power);
    await show(tester);
    await tap(tester, said('Als Aufgabe anlegen'));
    expect(said('Steht bei deinen Aufgaben.'), findsOneWidget);
    expect((await ask(tester, db.liveTasks)).single.title, readingTask);
  });

  group('Bilder', () {
    for (final (name, look, scale) in [
      ('hell', Brightness.light, 1.0),
      ('dunkel', Brightness.dark, 1.0),
      ('gross', Brightness.light, 2.0),
    ]) {
      testWidgets('nichts läuft über, $name', (tester) async {
        await tester.runAsync(() async {
          await power();
          await started('Strom');
          await link('Strom', 7500, termEnd: '2027-02-28');
        });
        await show(tester, look: look, scale: scale, height: scale == 1 ? 3300 : 6000);
        await takePicture(tester, 'einer-$name');
        await tester.runAsync(
          () => meter(
            'Gasheizung mit Warmwasser im Keller',
            kind: MeterKind.gas,
            purpose: MeterPurpose.both,
            unit: MeterUnit.m3,
            stands: [('2025-09-01', 7000), ('2026-09-14', 8240)],
            price: 9800,
            heat: 11200,
          ),
        );
        await settle(tester);
        await tap(tester, said('Stand eintragen').first);
        await takePicture(tester, 'stand-$name');
      });

      testWidgets('zwei Zähler, $name', (tester) async {
        await tester.runAsync(() async {
          await power(
            stands: [
              ('2025-03-01', 41900),
              ('2026-03-01', 43700),
              ('2026-06-02', 44150),
              ('2026-08-01', 44640),
              ('2026-09-14', 45000),
            ],
          );
          await meter(
            'Gasheizung mit Warmwasser im Keller',
            kind: MeterKind.gas,
            purpose: MeterPurpose.both,
            unit: MeterUnit.m3,
            stands: [('2025-09-01', 7000), ('2026-09-14', 8240)],
            price: 9800,
          );
          await started('Strom');
        });
        await show(tester, look: look, scale: scale, height: scale == 1 ? 4500 : 8700);
        await takePicture(tester, 'zwei-$name');
      });
    }
  });
}
