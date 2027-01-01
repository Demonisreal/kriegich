import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/energy.dart';
import 'package:schritt/data/money.dart';
import 'package:schritt/data/month.dart';
import 'package:schritt/features/energy/energy.dart';
import 'package:schritt/src/rust/api/energy.dart';
import 'package:schritt/src/rust/api/money.dart';
import 'package:schritt/src/rust/api/tasks.dart' show Away, RepeatKind;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;
  final now = DateTime(2026, 12, 22, 10);

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await dbOn('2026-12-22');
    await db.savePrefs(const SettingsCompanion(moneyOn: Value(true), energyOn: Value(true)));
  });
  tearDown(() => db.close());

  Future<EnergyPage> page() => db.energyPage(now);
  Future<MeterView> only() async => (await page()).meters.single;

  Future<Undo> add({String title = 'Strom', ({String day, int high, int? low})? stand, String? deal}) => db.addMeter(
    MetersCompanion(
      title: Value(title),
      kind: const Value(MeterKind.power),
      purpose: const Value(MeterPurpose.daily),
      unit: const Value(MeterUnit.kwh),
      dealId: deal == null ? const Value.absent() : Value(deal),
    ),
    stand: stand,
  );

  Future<Undo> read(String day, int whole, {MeterReading? before}) async =>
      db.putReading((await only()).meter, day: day, high: whole * 1000, before: before, now: now);

  Future<Undo> bill({
    String day = '2026-06-01',
    int end = 43000,
    bool guessed = false,
    String? from = '2025-06-01',
    int? start = 40800,
    bool priced = true,
  }) async => db.putBill((await only()).meter, (
    day: day,
    high: end * 1000,
    low: null,
    guessed: guessed,
    from: from,
    start: start == null ? null : (high: start * 1000, low: null),
    rate: priced ? const MeterRatesCompanion(high: Value(34500), low: Value(null), base: Value(12000)) : null,
  ));

  Future<MoneyItem> advance({int cents = 7500}) async {
    final id = await db.saveMoneyItem(
      MoneyItemsCompanion(
        title: const Value('Strom Abschlag'),
        flow: const Value(MoneyFlow.cost),
        cents: Value(cents),
        everyMonths: const Value(1),
        anchorDay: const Value('2027-01-01'),
      ),
    );
    return (await db.liveMoneyItems()).firstWhere((m) => m.id == id);
  }

  // ein Zähler mit Rechnung, einem späteren Stand und dem Abschlag dazu
  Future<void> whole() async {
    await add();
    await bill();
    await read('2026-12-01', 44100);
    await db.linkDeal((await page()).deals.single.deal, await advance());
  }

  List<(String, int, ReadingMark)> standsOf(MeterView v) => [for (final s in v.stands) (s.day, s.high ~/ 1000, s.mark)];

  test('ein neuer Zähler bekommt eine eigene Abrechnung, Rückgängig nimmt alles weg und holt es wieder', () async {
    final undo = await add(stand: (day: '2026-12-22', high: 44480000, low: null));
    expect(standsOf(await only()), [('2026-12-22', 44480, ReadingMark.read)]);
    expect((await page()).deals.single.meters.single.meter.title, 'Strom');
    await undo();
    expect((await page()).meters, isEmpty);
    for (final rows in [
      await db.select(db.energyDeals).get(),
      await db.select(db.meters).get(),
      await db.select(db.meterReadings).get(),
    ]) {
      expect(rows, hasLength(1));
    }
    expect((await db.select(db.energyDeals).get()).single.deletedAt, isNotNull);
  });

  test('am selben Tag gilt der letzte Stand, Rückgängig holt den alten zurück', () async {
    await add();
    await read('2026-12-01', 44000);
    final undo = await read('2026-12-01', 44100);
    expect(standsOf(await only()), [('2026-12-01', 44100, ReadingMark.read)]);
    await undo();
    expect(standsOf(await only()), [('2026-12-01', 44000, ReadingMark.read)]);
  });

  test('ein Stand, der auf den Tag eines anderen rückt, ersetzt ihn', () async {
    await add();
    await read('2026-11-01', 43900);
    await read('2026-12-01', 44100);
    final late = (await only()).stands.first;
    final undo = await read('2026-11-01', 43950, before: late);
    expect(standsOf(await only()), [('2026-11-01', 43950, ReadingMark.read)]);
    await undo();
    expect(standsOf(await only()), [('2026-12-01', 44100, ReadingMark.read), ('2026-11-01', 43900, ReadingMark.read)]);
  });

  test('zwei Geräte am selben Tag: der zuletzt eingetragene geht zuletzt an die Regeln', () async {
    await add();
    final meter = (await only()).meter.id;
    for (final (id, high, hour) in [('a', 44200000, 12), ('b', 44100000, 9)]) {
      await db
          .into(db.meterReadings)
          .insert(
            MeterReadingsCompanion.insert(
              id: id,
              meterId: meter,
              day: '2026-12-01',
              high: high,
              mark: ReadingMark.read,
              updatedAt: DateTime(2026, 12, 1, hour),
            ),
          );
    }
    final v = await only();
    expect([for (final s in meterFact(v.meter, v.stands, v.rates).stands) s.high], [44100000, 44200000]);
  });

  test('zwei Stände stellen den Zähler auf zwei Zählwerke um', () async {
    await add();
    final undo = await db.putReading((await only()).meter, day: '2026-12-01', high: 1000, low: 2000, now: now);
    expect((await only()).meter.two, isTrue);
    await undo();
    expect((await only()).meter.two, isFalse);
  });

  group('Rechnung', () {
    test('trägt beide Stände, den Preis ab Beginn und den neuen Anfang ein', () async {
      await add();
      final undo = await bill();
      final v = await only();
      expect(standsOf(v), [('2026-06-01', 43000, ReadingMark.read), ('2025-06-01', 40800, ReadingMark.read)]);
      expect(v.rates.single.fromDay, '2025-06-01');
      expect((await page()).deals.single.deal.startDay, '2026-06-01');
      await undo();
      expect((await only()).stands, isEmpty);
      expect((await only()).rates, isEmpty);
      expect((await page()).deals.single.deal.startDay, isNull);
    });

    test('ohne Beginn gilt der Preis ab einem Jahr davor', () async {
      await add();
      await bill(from: null, start: null);
      expect((await only()).rates.single.fromDay, '2025-06-01');
    });

    test('eine alte Rechnung lässt die laufende Abrechnung stehen', () async {
      await add();
      await bill();
      await bill(day: '2025-06-01', end: 40800, from: '2024-06-01', start: 38700);
      expect((await page()).deals.single.deal.startDay, '2026-06-01');
      expect((await only()).stands, hasLength(3));
    });

    test('der echte Endstand löst den geschätzten ab, ein geschätzter lässt den echten stehen', () async {
      await add();
      await bill(guessed: true);
      expect((await only()).stands.first.mark, ReadingMark.guessed);
      await bill();
      expect(standsOf(await only()).first, ('2026-06-01', 43000, ReadingMark.read));
      expect((await only()).stands, hasLength(2));
      await bill(end: 43100, guessed: true);
      expect((await only()).stands.where((s) => s.day == '2026-06-01'), hasLength(2));
    });
  });

  group('neuer Zähler', () {
    Future<void> swap(String? day, {int? end}) async {
      await add();
      await read('2026-10-01', 43900);
      await db.swapMeter(
        (await only()).meter,
        swapped: day,
        end: end == null ? null : (high: end * 1000, low: null),
        start: (high: 0, low: null),
        stand: (day: '2026-12-20', high: 90000, low: null),
        now: now,
      );
    }

    test('mit bekanntem Tag', () async {
      await swap('2026-12-01', end: 44200);
      expect(standsOf(await only()), [
        ('2026-12-20', 90, ReadingMark.read),
        ('2026-12-01', 0, ReadingMark.fresh),
        ('2026-12-01', 44200, ReadingMark.read),
        ('2026-10-01', 43900, ReadingMark.read),
      ]);
      expect((await only()).odd, isEmpty);
    });

    test('ohne Tag beginnt er mit dem Stand von jetzt', () async {
      await swap(null);
      expect(standsOf(await only()), [('2026-12-20', 90, ReadingMark.fresh), ('2026-10-01', 43900, ReadingMark.read)]);
      expect((await only()).odd, isEmpty);
    });

    test('am Tag des Wechsels verbessert ein weiterer Stand den neuen Zähler', () async {
      await swap(null);
      await read('2026-12-20', 95);
      expect(standsOf(await only()).first, ('2026-12-20', 95, ReadingMark.fresh));
      expect((await only()).stands, hasLength(2));
    });
  });

  test('eine alte Rechnung mit HT und NT ändert die Felder des neuen Zählers nicht', () async {
    await add();
    await read('2026-10-01', 500);
    Future<void> paper(String day, int high, int low) async => db.putBill((await only()).meter, (
      day: day,
      high: high * 1000,
      low: low * 1000,
      guessed: false,
      from: null,
      start: null,
      rate: null,
    ));
    await paper('2026-06-01', 30000, 14000);
    expect((await only()).meter.two, isFalse);
    await db.swapMeter(
      (await only()).meter,
      swapped: null,
      start: (high: 0, low: null),
      stand: (day: '2026-12-01', high: 5000, low: null),
      now: now,
    );
    await paper('2026-12-01', 30900, 14400);
    expect((await only()).meter.two, isFalse);
    await paper('2026-12-15', 40, 20);
    expect((await only()).meter.two, isTrue);
  });

  group('Abschlag', () {
    test('rechnet mit dem Betrag aus Geld und lässt „Übrig“ in Ruhe', () async {
      await db.addBalance(DateTime(2026, 12, 20, 9), 100000);
      final before = await db.moneyPage(now);
      await whole();
      final deal = (await page()).deals.single;
      expect(deal.outcome?.settled, isNotNull);
      expect(advancesOf(deal.deal), [(from: '2026-06-01', cents: 7500)]);
      final after = await db.moneyPage(now);
      expect(after.items, hasLength(before.items.length + 1));
      // nur der Posten selbst zählt, die Verknüpfung nicht noch einmal
      final id = deal.deal.itemId!;
      await db.changeDeal(deal.deal, const EnergyDealsCompanion(itemId: Value(null)));
      expect((await db.moneyPage(now)).outlook?.euros, after.outlook!.euros);
      expect((await db.liveMoneyItems()).single.id, id);
    });

    test('ein geänderter Betrag fragt nach dem Tag, danach rechnet er weiter', () async {
      await whole();
      final item = (await db.liveMoneyItems()).single;
      await db.saveMoneyItem(MoneyItemsCompanion(id: Value(item.id), cents: const Value(9500)));
      var deal = (await page()).deals.single;
      expect((deal.outcome!.quiet!.why, deal.outcome!.quiet!.cents), (EnergyWhy.askAdvance, 9500));
      final undo = await db.noteAdvance(deal.deal, 9500, from: '2026-11-01');
      deal = (await page()).deals.single;
      expect(advancesOf(deal.deal), [(from: '2026-06-01', cents: 7500), (from: '2026-11-01', cents: 9500)]);
      expect(deal.outcome?.settled, isNotNull);
      await undo();
      deal = (await page()).deals.single;
      expect(deal.outcome!.quiet!.why, EnergyWhy.askAdvance);
      await db.noteAdvance(deal.deal, 9500);
      expect(advancesOf((await page()).deals.single.deal), [(from: '2026-06-01', cents: 9500)]);
    });

    test('ein gelöschter Posten fehlt, die Zahl vom Zähler bleibt', () async {
      await whole();
      final item = (await db.liveMoneyItems()).single;
      await db.deleteMoneyItem(item.id);
      var deal = (await page()).deals.single;
      expect((deal.item, deal.outcome, deal.deal.itemId), (null, null, item.id));
      expect(deal.meters.single.month?.cents, isNotNull);
      await db.deleteMoneyItem(item.id, deleted: false);
      deal = (await page()).deals.single;
      expect(deal.outcome?.settled, isNotNull);
    });

    test('„Ab wann?“ nennt die letzten drei Buchungstage und den nächsten', () async {
      await whole();
      final deal = (await page()).deals.single;
      expect(bookedDays(deal.item!, deal.deal, '2026-12-22'), ['2026-10-01', '2026-11-01', '2026-12-01', '2027-01-01']);
    });

    test('ein Zähler kommt dazu, die leere Abrechnung geht und kommt zurück', () async {
      await add();
      await add(title: 'Wasser');
      final deals = (await page()).deals;
      final water = (await page()).meters.firstWhere((v) => v.meter.title == 'Wasser');
      final target = deals.firstWhere((d) => d.deal.id != water.meter.dealId);
      final undo = await db.joinDeal(water.meter, target.deal);
      expect((await page()).deals.single.meters, hasLength(2));
      await undo();
      expect((await page()).deals, hasLength(2));
    });
  });

  test('Löschen nimmt Stände, Preise und Abrechnung mit, Rückgängig bringt alles wieder', () async {
    await whole();
    final before = await page();
    final undo = await db.deleteMeter(before.meters.single.meter);
    expect((await page()).meters, isEmpty);
    expect((await db.select(db.meterReadings).get()).every((s) => s.deletedAt != null), isTrue);
    expect((await db.select(db.meterRates).get()).every((r) => r.deletedAt != null), isTrue);
    expect((await db.select(db.energyDeals).get()).every((d) => d.deletedAt != null), isTrue);
    expect(await db.liveMoneyItems(), hasLength(1));
    await undo();
    final after = await page();
    expect(standsOf(after.meters.single), standsOf(before.meters.single));
    expect(after.deals.single.outcome?.settled, isNotNull);
  });

  test('einen früheren Zähler gibt es noch, seine Abrechnung steht nicht mehr da', () async {
    await whole();
    final undo = await db.goneMeter((await only()).meter, now);
    var seen = await page();
    expect((seen.meters.length, seen.deals.length, seen.gone.single.meter.goneDay), (0, 0, '2026-12-22'));
    await undo();
    seen = await page();
    expect((seen.meters.length, seen.deals.length, seen.gone.length), (1, 1, 0));
  });

  group('Zähler ablesen', () {
    test('liegt 90 Tage nach dem letzten Stand und steht nie in „Dein Monat“', () async {
      await add();
      await read('2026-12-01', 44100);
      final undo = await db.planReading();
      final task = (await db.liveTasks()).single;
      expect(
        (task.title, task.repeatKind, task.everyN, task.startDay),
        (readingTask, RepeatKind.everyNDays, 90, '2027-03-01'),
      );
      expect((await page()).planned, isTrue);
      expect({for (final ask in privateTasks) ...await ask(db)}, contains(task.id));
      await undo();
      expect((await page()).planned, isFalse);
      expect(await db.liveTasks(), isEmpty);
    });

    test('ein Stand von heute hakt sie ab, Rückgängig nimmt den Haken weg', () async {
      await add();
      await db.planReading();
      final undo = await read('2026-12-22', 44100);
      expect((await db.liveCompletions()).single.localDay, '2026-12-22');
      await undo();
      expect(await db.liveCompletions(), isEmpty);
    });

    test('ein Haken von Hand bleibt, auch nach Rückgängig', () async {
      await add();
      await db.planReading();
      await db.complete((await db.liveTasks()).single.id, '2026-12-22', (await db.prefs()).timeZone);
      final undo = await read('2026-12-22', 44100);
      await undo();
      expect(await db.liveCompletions(), hasLength(1));
    });

    test('ein alter Stand und ein geänderter haken nichts ab', () async {
      await add();
      await read('2026-12-22', 44100);
      await db.planReading();
      await read('2026-08-01', 43000);
      await read('2026-12-22', 44110, before: (await only()).stands.first);
      expect(await db.liveCompletions(), isEmpty);
    });
  });

  test('die Aufgabe zum Ablesen kommt nach dem Löschen mit ihren Haken zurück', () async {
    await add();
    await db.planReading();
    final first = (await db.prefs()).energyTask!;
    await db.complete(first, '2026-12-20', 'Europe/Berlin');
    await db.deleteTask(first);
    expect((await page()).planned, isFalse);
    final undo = await db.planReading();
    expect((await db.prefs()).energyTask, first);
    expect((await page()).planned, isTrue);
    expect((await db.monthFinds('2026-12-01', '2026-12-31')).where((f) => f.title == readingTask), isEmpty);
    await undo();
    expect((await page()).planned, isFalse);
  });

  test('weggelegt und gelöscht kommt sie nicht weggelegt zurück', () async {
    await add();
    await db.planReading();
    final id = (await db.prefs()).energyTask!;
    await db.shiftTask(id, null);
    await db.deleteTask(id);
    bool aside(Map<String, List<Away>> aways) => (aways[id] ?? const []).any((a) => a.toDay == null);
    expect(aside(await db.aways()), isTrue);
    final undo = await db.planReading();
    expect(aside(await db.aways()), isFalse);
    await undo();
    expect(aside(await db.aways()), isTrue);
  });

  test('die Kachel nennt den letzten abgelesenen Stand, nie einen Betrag', () async {
    Future<String> status() => energyStatus(db, now: now);
    expect(await status(), 'Noch kein Zähler');
    await add();
    expect(await status(), 'Noch kein Stand');
    await bill(guessed: true, from: null, start: null);
    expect(await status(), 'Noch kein Stand');
    await read('2026-09-14', 43900);
    expect(await status(), 'Stand vom 14.\u00a0September');
    await db.savePrefs(const SettingsCompanion(energyOn: Value(false)));
    expect(await status(), 'Aus');
  });

  test('Zahlen lesen und schreiben', () {
    expect(
      [
        for (final typed in ['44620', '44.620', '44.620,5', '8.123', '12,345', '0', '0.055']) parseStand(typed),
      ],
      [44620000, 44620000, 44620500, 8123000, 12345, 0, 55],
    );
    for (final typed in ['', '4.62', '44,6205', 'abc', '1.2.3', '012.345']) {
      expect(parseStand(typed), isNull, reason: typed);
    }
    expect(
      [parsePart('34,50', 3), parsePart('34.5', 3), parsePart('2,17', 5), parsePart('0,9512', 4)],
      [34500, 34500, 217000, 9512],
    );
    expect(parsePart('1.200,5', 3), isNull);
    expect(
      [standText(44620500), standText(90000), partText(34500, 3, least: 2), partText(9512, 4)],
      ['44.620,5', '90', '34,50', '0,9512'],
    );
    expect(
      [aboutText(183400), aboutText(64400), aboutText(9960), aboutText(6780), aboutText(40)],
      ['180', '64', '10', '6,8', '0,04'],
    );
    expect(
      aloud('Etwa 180\u00a0kWh und 4\u00a0m³, 34,50\u00a0ct'),
      'Etwa 180 Kilowattstunden und 4 Kubikmeter, 34,50 Cent',
    );
  });
}
