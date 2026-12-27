import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/money.dart';
import 'package:schritt/features/money/amounts.dart';
import 'package:schritt/features/money/deadline.dart';
import 'package:schritt/features/money/money.dart';
import 'package:schritt/src/rust/api/money.dart';
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  final now = DateTime(2026, 12, 22, 10);

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(moneyOn: Value(true)));
  });
  tearDown(() => db.close());

  Future<String> item(
    String title,
    int cents,
    String anchor, {
    MoneyFlow flow = MoneyFlow.cost,
    String? termEnd,
    int? notice = 1,
    int? renew = 12,
    String? end,
    String? keep,
  }) => db.saveMoneyItem(
    MoneyItemsCompanion(
      title: Value(title),
      flow: Value(flow),
      cents: Value(cents),
      anchorDay: Value(anchor),
      endDay: Value(end),
      termEnd: Value(termEnd),
      noticeCount: Value(termEnd == null ? null : notice),
      noticeUnit: Value(termEnd == null || notice == null ? null : NoticeUnit.months),
      renewMonths: Value(termEnd == null ? null : renew),
      keepUntil: Value(keep),
    ),
  );

  Future<void> december() async {
    await item('Handy', 1499, '2026-11-23');
    await item('Strom', 7800, '2026-11-28');
    await item('Miete', 52000, '2026-12-01');
    await item('Gehalt', 150000, '2026-10-31', flow: MoneyFlow.income);
    await db.addBalance(DateTime(2026, 12, 20, 12), 64000);
    await db.addExpense(DateTime(2026, 12, 21, 18), 2340, what: 'Einkauf');
    await db.addExpense(DateTime(2026, 12, 19, 12), 1200);
  }

  group('Beträge', () {
    test('Komma, Punkt und Tausenderpunkt', () {
      const cents = {
        '14': 1400,
        '14,9': 1490,
        '14,99': 1499,
        '14.99': 1499,
        '14.9': 1490,
        '0,05': 5,
        '0': 0,
        '007': 700,
        '1.500': 150000,
        '1.500,00': 150000,
        '1.234.567,89': 123456789,
        '1500,5': 150050,
        ' 14,99 € ': 1499,
        '14,99\u00a0€': 1499,
      };
      for (final MapEntry(key: typed, value: right) in cents.entries) {
        expect(parseCents(typed), right, reason: typed);
      }
    });

    test('nicht eindeutig heißt nachfragen, nicht raten', () {
      for (final typed in [
        '', ' ', ',', '14,', ',99', '14,999', '1,500', '1,500.00', '0.500', '15.00.0', '1.50,00', //
        '1500.000', '14,9,9', 'zehn', '-', '99999999',
      ]) {
        expect(parseCents(typed, minus: true), isNull, reason: typed);
      }
    });

    test('Minus nur beim Kontostand', () {
      expect(parseCents('-12,30', minus: true), -1230);
      expect(parseCents('−12,30', minus: true), -1230);
      expect(parseCents('-12,30'), isNull);
    });

    test('was im Feld steht, liest das Feld auch wieder', () {
      for (final cents in [0, 1, 99, 100, 1499, 150000, 123456789, -5, -1230, -150000]) {
        expect(parseCents(amountOf(cents), minus: true), cents, reason: '$cents');
      }
    });

    test('deutsches Format mit geschütztem Leerzeichen', () {
      expect(euros(1499), '14,99\u00a0€');
      expect(euros(150000), '1.500,00\u00a0€');
      expect(euros(-5), '−0,05\u00a0€');
      expect(spokenEuros(7800), '78 Euro');
      expect(spokenEuros(1499), '14 Euro 99');
      expect(spokenEuros(-1230), 'minus 12 Euro 30');
    });

    test('Satz oben, auch bei eins, null und unter null', () {
      String text(int whole) => leftText('2026-12-30', whole, '2026-12-22');
      expect(text(523), 'Bis 30.\u00a0Dezember bleiben ungefähr 523\u00a0€.');
      expect(text(1), 'Bis 30.\u00a0Dezember bleibt ungefähr 1\u00a0€.');
      expect(text(0), 'Bis 30.\u00a0Dezember bleiben ungefähr 0\u00a0€.');
      expect(text(-1), 'Bis 30.\u00a0Dezember fehlt ungefähr 1\u00a0€.');
      expect(text(-1500), 'Bis 30.\u00a0Dezember fehlen ungefähr 1.500\u00a0€.');
    });

    test('das Jahr steht nur da, wo es fehlen würde', () {
      expect(nearDay('2027-01-31', '2026-12-22'), '31.\u00a0Januar');
      expect(nearDay('2027-12-22', '2026-12-22'), '22.\u00a0Dezember 2027');
      expect(nearDay('2028-01-31', '2026-12-22'), '31.\u00a0Januar 2028');
      expect(nearDay('2026-12-20', '2026-12-22'), '20.\u00a0Dezember');
      expect(nearDay('2026-12-20', '2027-01-02'), '20.\u00a0Dezember 2026');
      expect(nearDay('2029-02-28', '2028-02-29'), '28.\u00a0Februar');
    });
  });

  group('Übrig', () {
    test('Beispiel', () async {
      await december();
      final page = await db.moneyPage(now);
      expect((page.outlook!.to, page.outlook!.euros), ('2026-12-30', 523));
      expect([for (final due in page.outlook!.coming) due.day], ['2026-12-23', '2026-12-28']);
      expect([for (final e in page.spent) e.what], ['Einkauf']);
    });

    test('neues Geld am letzten Tag zählt erst ab dem neuen Monat', () async {
      await december();
      final page = await db.moneyPage(DateTime(2026, 12, 31, 9));
      expect(page.outlook!.to, '2027-01-30');
      // 523,61 + 1500 − 520 − 14,99 − 78
      expect(page.outlook!.euros, 1410);
    });

    test('31 Tage alt geht noch, 32 nicht', () async {
      await december();
      expect((await db.moneyPage(DateTime(2027, 1, 20, 9))).outlook!.euros, isNotNull);
      expect((await db.moneyPage(DateTime(2027, 1, 21, 9))).outlook!.euros, isNull);
    });

    test('nachts um eins gilt schon der neue Kalendertag', () async {
      await december();
      expect((await db.moneyPage(DateTime(2026, 12, 31, 1))).day, '2026-12-31');
      final id = await db.addExpense(DateTime(2027, 1, 1, 1), 500);
      final late = (await db.expensesFrom('2027-01-01')).single;
      expect((late.id, late.day), (id, '2027-01-01'));
    });

    test('noch nicht abgebucht zählt weiter, schon da nicht noch einmal', () async {
      final power = await item('Strom', 7800, '2026-11-20');
      final pay = await item('Gehalt', 150000, '2026-10-31', flow: MoneyFlow.income);
      await db.addBalance(
        DateTime(2026, 12, 20, 12),
        64000,
        open: [MoneyDue(item: power, day: '2026-12-20')],
      );
      expect((await db.moneyPage(now)).outlook!.euros, 562);
      await db.addBalance(
        DateTime(2026, 12, 30, 12),
        214000,
        early: [MoneyDue(item: pay, day: '2026-12-31')],
      );
      final page = await db.moneyPage(DateTime(2026, 12, 30, 13));
      // Geld ist da, also gilt schon der nächste Monat
      expect((page.outlook!.to, page.outlook!.euros), ('2027-01-30', 2062));
    });

    test('Vorgemerktes zu Ausgaben kommt schon richtig an', () async {
      await db.addExpense(DateTime(2026, 12, 19), 1000);
      final open = (await db.expensesFrom('')).single.id;
      await db.addBalance(DateTime(2026, 12, 20, 12), 10000);
      final stand = (await db.lastBalance())!;
      final fed = standOf(stand.copyWith(openDues: '[{"spend":"$open"},{"spend":"x","done":true}]'));
      expect(fed.openSpends, [open]);
      expect(fed.doneSpends, ['x']);
      expect(fed.open, isEmpty);
    });

    test('Gelöschtes zählt nicht, Zurückgeholtes wieder', () async {
      await december();
      final [spend] = (await db.moneyPage(now)).spent;
      await db.deleteExpense(spend.id);
      expect((await db.moneyPage(now)).outlook!.euros, 547);
      await db.deleteExpense(spend.id, deleted: false);
      expect((await db.moneyPage(now)).outlook!.euros, 523);
      final power = (await db.liveMoneyItems()).firstWhere((m) => m.title == 'Strom');
      await db.deleteMoneyItem(power.id);
      expect((await db.moneyPage(now)).outlook!.euros, 601);
      await db.deleteBalance((await db.lastBalance())!.id);
      expect((await db.moneyPage(now)).outlook!.euros, isNull);
    });

    // Stand 100, der Posten 20, heute ist der 22.12.
    for (final (name, flow, standDay, known, next, left, coming) in [
      ('offen, eine Woche später', MoneyFlow.cost, 22, 'offen', '2026-12-28', 80, ['2026-12-28']),
      ('offen, der nächste Termin rückt', MoneyFlow.cost, 22, 'offen', '2027-01-15', 80, ['2026-12-20']),
      ('offen, der nächste Termin bleibt', MoneyFlow.cost, 22, 'offen', '2027-01-20', 80, ['2026-12-20']),
      ('offen, nicht klar, was gemeint ist', MoneyFlow.cost, 22, 'offen', '2027-01-04', 80, ['2026-12-20']),
      ('seit dem Stand abgebucht', MoneyFlow.cost, 18, '', '2027-01-15', 80, ['2026-12-20']),
      ('seit dem Stand fällig und verschoben', MoneyFlow.cost, 18, '', '2026-12-28', 80, ['2026-12-28']),
      ('Geld offen, eine Woche später', MoneyFlow.income, 22, 'offen', '2026-12-28', 120, ['2026-12-28']),
      ('Geld offen, der nächste Termin rückt', MoneyFlow.income, 22, 'offen', '2027-01-15', 120, ['2026-12-20']),
      ('Geld offen, nicht klar, was gemeint ist', MoneyFlow.income, 22, 'offen', '2027-01-04', 100, <String>[]),
      ('Geld schon da, Tag verschoben', MoneyFlow.income, 18, 'da', '2026-12-29', 100, <String>[]),
      ('Geld schon da, der nächste Termin rückt', MoneyFlow.income, 18, 'da', '2027-01-15', 100, <String>[]),
    ]) {
      test('Posten verschoben: $name', () async {
        final id = await item('Posten', 2000, '2026-11-20', flow: flow);
        final due = [MoneyDue(item: id, day: '2026-12-20')];
        await db.addBalance(
          DateTime(2026, 12, standDay, 9),
          10000,
          open: known == 'offen' ? due : const [],
          early: known == 'da' ? due : const [],
        );
        final was = (await db.lastBalance())!;
        final undo = await db.putMoneyItem(
          MoneyItemsCompanion(id: Value(id), flow: Value(flow), anchorDay: Value(next)),
          before: await db.moneyItem(id),
          stand: was,
          moved: (today: '2026-12-22', next: next),
        );
        final outlook = (await db.moneyPage(now)).outlook!;
        expect((outlook.to, outlook.euros), ('2026-12-30', left));
        expect([for (final due in outlook.coming) due.day], coming);
        await undo();
        final back = (await db.lastBalance())!;
        expect((back.openDues, back.earlyDues), (was.openDues, was.earlyDues));
        expect((await db.moneyItem(id)).anchorDay, '2026-11-20');
      });
    }

    test('verschoben: andere Posten und Vorgemerktes zu Ausgaben bleiben im Stand', () async {
      final power = await item('Strom', 2000, '2026-11-20');
      final phone = await item('Handy', 1000, '2026-11-20');
      await db.addBalance(DateTime(2026, 12, 22, 9), 10000);
      final both = '[{"spend":"x"},{"item":"$power","day":"2026-12-20"},{"item":"$phone","day":"2026-12-20"}]';
      await db.update(db.balances).write(BalancesCompanion(openDues: Value(both)));
      await db.putMoneyItem(
        MoneyItemsCompanion(id: Value(power), flow: const Value(MoneyFlow.cost), anchorDay: const Value('2026-12-28')),
        before: await db.moneyItem(power),
        stand: await db.lastBalance(),
        moved: (today: '2026-12-22', next: '2026-12-28'),
      );
      expect((await db.lastBalance())!.openDues, '[{"spend":"x"},{"item":"$phone","day":"2026-12-20"}]');
    });

    test('kaputter Anker: keine Zahl, aber alle Listen', () async {
      await december();
      await db.customStatement("UPDATE money_items SET anchor_day = 'bald' WHERE title = 'Strom'");
      final page = await db.moneyPage(now);
      expect(page.outlook, isNull);
      expect(page.items, hasLength(4));
      expect(page.spent, hasLength(2));
    });
  });

  group('Frist', () {
    Future<Deadline?> next([DateTime? at]) => db.nextDeadline(at ?? now);

    test('die früheste zuerst, ohne Frist oder ausgeschaltet keine', () async {
      await item('Versicherung', 900, '2026-12-01', termEnd: '2027-01-31', notice: null, renew: null);
      expect(await next(), isNull);
      await item('Zeitung', 900, '2026-12-01', termEnd: '2027-02-15');
      await item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-01-31');
      expect((await next())!.item.title, 'Fitnessstudio');
      expect(daysLeft((await next())!, now), 9);
      await db.savePrefs(const SettingsCompanion(moneyOn: Value(false)));
      expect(await next(), isNull);
    });

    test('beide Sätze', () async {
      final id = await item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-01-31');
      expect(
        deadlineText((await next())!, now),
        'Fitnessstudio: Kündigen geht bis 31.\u00a0Dezember, sonst läuft es bis 31.\u00a0Januar 2028 weiter.',
      );
      await db.saveMoneyItem(MoneyItemsCompanion(id: Value(id), renewMonths: const Value(0)));
      expect(
        deadlineText((await next())!, now),
        'Fitnessstudio: Zum 31.\u00a0Januar kündbar, wenn die Kündigung bis 31.\u00a0Dezember da ist. '
        'Danach geht es jeden Monat.',
      );
    });

    test('„Nein danke“ hält bis zur nächsten Frist', () async {
      final id = await item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-01-31');
      final undo = await db.keepContract(id, '2026-12-31');
      expect(await next(), isNull);
      expect((await next(DateTime(2027, 12, 10)))!.cancel.by, '2027-12-31');
      await undo();
      expect((await next())!.cancel.by, '2026-12-31');
    });

    test('Aufgabe mit Schritten, umbenannt bleibt die Zeile weg, Rückgängig nimmt beides', () async {
      await item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-01-31');
      final undo = await db.planCancel((await next())!.item, '2026-12-31');
      final task = (await db.liveTasks()).single;
      expect(
        (task.title, task.area, task.repeatKind, task.reminderLevel, task.startDay),
        ('Fitnessstudio kündigen', Area.sonstiges, RepeatKind.once, Reminder.gentle, await db.today()),
      );
      expect([for (final s in await db.steps(taskId: task.id)) s.title], cancelSteps);
      await db.saveTask(TasksCompanion(id: Value(task.id), title: const Value('Brief')), const []);
      expect(await next(), isNull);
      await undo();
      expect(await db.liveTasks(), isEmpty);
      expect((await next())!.item.title, 'Fitnessstudio');
    });

    test('scheitert die Aufgabe, bleibt auch der Merker aus', () async {
      await item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-01-31');
      await db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON tasks BEGIN SELECT RAISE(ABORT, 'voll'); END");
      await expectLater(db.planCancel((await next())!.item, '2026-12-31'), throwsA(anything));
      expect(await next(), isNotNull);
    });

    test('Rückgängig zur Aufgabe geht ganz oder gar nicht', () async {
      await item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-01-31');
      final undo = await db.planCancel((await next())!.item, '2026-12-31');
      await db.customStatement(
        "CREATE TRIGGER voll BEFORE UPDATE ON money_items BEGIN SELECT RAISE(ABORT, 'voll'); END",
      );
      await expectLater(undo(), throwsA(anything));
      expect(await db.liveTasks(), hasLength(1));
      expect(await next(), isNull);
      await db.customStatement('DROP TRIGGER voll');
      await undo();
      expect(await db.liveTasks(), isEmpty);
      expect(await next(), isNotNull);
    });

    test('gekündigt: keine Frist mehr und ab dem Ende nichts mehr abgebucht', () async {
      await item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-01-31');
      final undo = await db.endMoneyItem((await next())!.item, '2027-01-31');
      expect(await next(), isNull);
      final [ended] = await db.liveMoneyItems();
      expect(moneyNext(item: factOf(ended), from: '2027-01-02'), isNull);
      await undo();
      expect(await next(), isNotNull);
    });

    test('Kachel: ohne Betrag und ohne Namen', () async {
      Future<(String, bool)> tile() async {
        final (:text, :due) = await moneyStatus(db, now: now);
        return (text, due);
      }

      expect(await tile(), ('Noch kein Stand', false));
      await db.addBalance(DateTime(2026, 12, 20, 12), 64000);
      expect(await tile(), ('Stand vom 20.\u00a0Dezember', false));
      await item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-01-31');
      expect(await tile(), ('Frist bis 31.\u00a0Dezember', true));
      await db.savePrefs(const SettingsCompanion(moneyOn: Value(false)));
      expect(await tile(), ('Aus', false));
    });
  });

  group('Benachrichtigung', () {
    Future<List<DateTime>> times(DateTime at, {Map<String, DateTime?> silent = const {}}) async =>
        deadlineTimes(items: await db.liveMoneyItems(), prefs: await db.prefs(), silent: silent, now: at);

    Future<void> quiet(int from, int to) =>
        db.savePrefs(SettingsCompanion(quietFromMin: Value(from), quietToMin: Value(to)));

    final first = DateTime(2026, 12, 17, 12), second = DateTime(2026, 12, 28, 12);
    final early = DateTime(2026, 12, 10, 9);

    setUp(() => quiet(22 * 60, 8 * 60));

    test('14 und 3 Tage vorher um zwölf, Vergangenes nicht', () async {
      await item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-01-31');
      expect(await times(early), [first, second]);
      expect(await times(first), [second]);
      expect(await times(now), [second]);
    });

    test('zwei Verträge am selben Tag ergeben eine', () async {
      await item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-01-31');
      await item('Zeitung', 990, '2026-12-01', termEnd: '2027-01-31', renew: 0);
      expect(await times(early), [first, second]);
    });

    test('beantwortet, gekündigt, ohne Frist oder ausgeschaltet: keine', () async {
      final id = await item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-01-31');
      await item('Zeitung', 990, '2026-12-01', termEnd: '2027-01-31', end: '2027-01-31');
      await item('Versicherung', 990, '2026-12-01', termEnd: '2027-01-31', renew: null);
      for (final off in const [
        SettingsCompanion(moneyOn: Value(false)),
        SettingsCompanion(remindersOn: Value(false)),
      ]) {
        await db.savePrefs(off);
        expect(await times(early), isEmpty);
        await db.savePrefs(const SettingsCompanion(moneyOn: Value(true), remindersOn: Value(true)));
      }
      final undo = await db.keepContract(id, '2026-12-31');
      expect(await times(early), isEmpty);
      await undo();
      expect(await times(early), [first, second]);
    });

    test('Ruhezeit über Mittag schiebt auf ihr Ende', () async {
      await item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-01-31');
      await quiet(11 * 60, 14 * 60);
      expect(await times(early), [DateTime(2026, 12, 17, 14), DateTime(2026, 12, 28, 14)]);
      await quiet(11 * 60, 7 * 60);
      expect(await times(early), [DateTime(2026, 12, 18, 7), DateTime(2026, 12, 29, 7)]);
    });

    test('stumme Tage: die erste rückt, die zweite kommt trotzdem', () async {
      await item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-01-31');
      expect(await times(early, silent: {'2026-12-17': null, '2026-12-28': null}), [
        DateTime(2026, 12, 18, 12),
        second,
      ]);
    });

    test('erst nach zwölf „Heute geht nichts“: die erste kommt nicht noch einmal', () async {
      await item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-01-31');
      final tapped = DateTime(2026, 12, 17, 15);
      expect(await times(tapped, silent: {'2026-12-17': tapped}), [second]);
      final before = DateTime(2026, 12, 17, 9);
      expect(await times(before, silent: {'2026-12-17': before}), [DateTime(2026, 12, 18, 12), second]);
    });

    test('am nächsten Morgen zählt der stille Tag davor noch mit', () async {
      await item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-01-31');
      expect(await times(DateTime(2026, 12, 18, 8), silent: {'2026-12-17': DateTime(2026, 12, 17, 9)}), [
        DateTime(2026, 12, 18, 12),
        second,
      ]);
    });

    test('ein Vertrag mit kaputtem Tag hält die anderen nicht auf', () async {
      final id = await item('Zeitung', 990, '2026-12-01', termEnd: '2027-01-31');
      await item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-01-31');
      await db.customStatement("UPDATE money_items SET term_end = '2027-02-31' WHERE id = '$id'");
      expect(await times(early), [first, second]);
    });

    test('über die Sommerzeit bleibt es zwölf', () async {
      await item('Fitnessstudio', 2990, '2026-12-01', termEnd: '2027-05-01');
      final [a, b] = await times(DateTime(2027, 3, 14, 9));
      expect((a, b), (DateTime(2027, 3, 18, 12), DateTime(2027, 3, 29, 12)));
      expect((a.timeZoneOffset.inHours, b.timeZoneOffset.inHours), (1, 2));
    }, skip: DateTime(2027).timeZoneOffset == DateTime(2027, 7).timeZoneOffset);

    test('der Text nennt weder Namen noch Betrag', () {
      expect(deadlineNotice.title, 'Eine Frist rückt näher.');
      expect(deadlineNotice.body, 'Schau in Kriegich nach.');
    });
  });
}
