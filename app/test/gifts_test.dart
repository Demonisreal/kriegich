import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/gifts.dart';
import 'package:schritt/features/gifts/gifts.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/api/gifts.dart';
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

void main() {
  late AppDb db;
  late String day;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(giftsOn: Value(true)));
    day = await db.today();
  });
  tearDown(() => db.close());

  // Geburtstag in so vielen Tagen, auch rückwärts
  Future<String> person(String name, {int? away, bool christmas = false, int? budget}) {
    final date = away == null ? null : DateTime.parse(daysBefore(day, -away));
    return db.saveGiftPerson(
      GiftPeopleCompanion(
        name: Value(name),
        birthMonth: Value(date?.month),
        birthDay: Value(date?.day),
        christmas: Value(christmas),
        budgetCents: Value(budget),
      ),
    );
  }

  Future<String> gift(String what, String? personId, {int? cents}) =>
      db.saveGift(GiftsCompanion(what: Value(what), personId: Value(personId), cents: Value(cents)));

  Future<Gift> read(String id) => (db.select(db.gifts)..where((g) => g.id.equals(id))).getSingle();

  GiftStand on(String today, List<GiftPerson> people, [List<Gift> gifts = const []]) {
    final persons = [for (final p in people) personFact(p)];
    final facts = [for (final g in gifts) giftFact(g)];
    return (
      day: today,
      on: true,
      people: people,
      gifts: gifts,
      cards: giftCards(people: persons, gifts: facts, today: today),
      hint: giftHint(people: persons, gifts: facts, today: today),
    );
  }

  GiftPerson born(String name, int? month, int? date, {int? year, bool christmas = false}) => GiftPerson(
    id: name,
    name: name,
    birthMonth: month,
    birthDay: date,
    birthYear: year,
    christmas: christmas,
    updatedAt: DateTime(2026),
  );

  Gift idea(String personId, {GiftState state = GiftState.idea, int? cents, String what = 'Buch', String note = ''}) =>
      Gift(
        id: '$personId $what',
        personId: personId.isEmpty ? null : personId,
        what: what,
        note: note,
        cents: cents,
        state: state,
        updatedAt: DateTime(2026),
      );

  group('Zeile für „Heute“', () {
    String? text(String today, List<GiftPerson> people, [List<Gift> gifts = const []]) =>
        askOf(on(today, people, gifts))?.text.replaceAll('\u00a0', ' ');

    test('Geburtstag ab 21 Tagen vorher, mit und ohne Ideen', () {
      final mama = [born('Mama', 1, 14)];
      expect(text('2026-12-23', mama), isNull);
      expect(text('2026-12-24', mama), 'Mama hat am 14. Januar Geburtstag. Magst du etwas überlegen?');
      expect(text('2026-12-24', mama, [idea('Mama')]), 'Mama hat am 14. Januar Geburtstag. Du hast eine Idee.');
      expect(
        text('2026-12-24', mama, [idea('Mama'), idea('Mama', what: 'Tasse')]),
        'Mama hat am 14. Januar Geburtstag. Du hast 2 Ideen.',
      );
      expect(text('2027-01-13', mama), startsWith('Mama hat morgen Geburtstag.'));
      expect(text('2027-01-14', mama), isNull);
      final got = idea('Mama', state: GiftState.got).copyWith(occasion: const Value(GiftDay.birthday));
      expect(text('2026-12-24', mama, [got.copyWith(feastDay: const Value('2027-01-14'))]), isNull);
      expect(text('2026-12-24', mama, [got.copyWith(feastDay: const Value('2026-01-14'))]), isNotNull);
    });

    test('zwei und drei am selben Tag', () {
      final two = [born('Mama', 1, 14), born('Oma', 1, 14)];
      expect(text('2027-01-10', two), 'Mama und Oma haben am 14. Januar Geburtstag. Magst du etwas überlegen?');
      expect(text('2027-01-10', [...two, born('Opa', 1, 14)]), startsWith('3 Leute haben am 14. Januar Geburtstag.'));
    });

    test('Weihnachten', () {
      final people = [born('Mama', null, null, christmas: true), born('Oma', null, null, christmas: true)];
      expect(text('2026-12-03', people), 'Weihnachten ist in 21 Tagen. Für Mama und Oma fehlt noch etwas.');
      expect(
        text('2026-12-23', [...people, born('Opa', null, null, christmas: true)]),
        'Weihnachten ist morgen. Für 3 Leute fehlt noch etwas.',
      );
    });

    test('keine Beträge, ausgeschaltet nichts', () async {
      final id = await person('Mama', away: 5, budget: 5000);
      await gift('Buch', id, cents: 1499);
      final ask = (await giftAsk(db))!;
      expect(ask.text, isNot(contains('€')));
      expect((await giftsStatus(db)).due, isTrue);
      await db.savePrefs(const SettingsCompanion(giftsOn: Value(false)));
      expect(await giftAsk(db), isNull);
      expect(await giftsStatus(db), (text: 'Aus', due: false));
    });

    test('„Nein danke“ gilt für alle Genannten bis nach dem Anlass und lässt sich zurücknehmen', () async {
      final ids = [await person('Mama', away: 5), await person('Oma', away: 5)];
      await person('Opa', away: 9);
      final ask = (await giftAsk(db))!;
      expect(ask.people.toSet(), ids.toSet());
      final undo = await db.quietGifts(ask.people, ask.until);
      expect((await giftAsk(db))!.text, startsWith('Opa'));
      expect(
        {for (final p in await db.liveGiftPeople()) p.name: p.quietUntil},
        {'Mama': daysBefore(day, -5), 'Oma': daysBefore(day, -5), 'Opa': null},
      );
      expect(await db.quietGifts(ask.people, ask.until), isNull);
      await undo!();
      expect((await giftAsk(db))!.text, startsWith('Mama und Oma'));
    });
  });

  test('Stand der Kachel', () async {
    expect(await giftsStatus(db), (text: 'Noch niemand eingetragen', due: false));
    await person('Oma');
    expect((await giftsStatus(db)).text, '1 Person');
    await person('Mama', away: 40);
    final date = dayAndMonth(daysBefore(day, -40));
    expect(await giftsStatus(db), (text: 'Mama hat am $date Geburtstag', due: false));
  });

  test('Datumszeile', () {
    String line(GiftPerson p, String today) =>
        dateLine(p, on(today, [p]).cards.single.next, today).replaceAll('\u00a0', ' ');
    expect(line(born('Mama', 1, 14), '2026-12-22'), '14. Januar, in 23 Tagen');
    expect(line(born('Mama', 1, 14, year: 1967), '2026-12-22'), '14. Januar, in 23 Tagen, wird 60');
    expect(line(born('Mama', 1, 14, year: 2027), '2027-01-14'), '14. Januar, heute');
    expect(
      line(born('Mama', 1, 14, christmas: true), '2026-12-22'),
      'Weihnachten, in 2 Tagen · Geburtstag am 14. Januar',
    );
    expect(line(born('Mama', null, null), '2026-12-22'), 'Geburtstag noch nicht eingetragen');
  });

  test('Geburtstag lesen', () {
    Birthday? read(String typed) => birthdayOf(typed, '2026-12-22');
    for (final typed in ['14.1.', '14.1', ' 14. 1. ', '14/1', '14-01', '14. Januar', '14 jan', '14.Jan.']) {
      expect(read(typed), (month: 1, day: 14, year: null), reason: typed);
    }
    expect(read('14.1.1965'), (month: 1, day: 14, year: 1965));
    expect(read('14. März 65'), (month: 3, day: 14, year: 1965));
    expect(read('1.2.20'), (month: 2, day: 1, year: 2020));
    expect(read('29.2.'), (month: 2, day: 29, year: null));
    for (final typed in ['', '14', '31.4.', '30.2.', '0.1.', '1.13.', '14.1.2030', '14.1.1850', 'bald', '14. Foo']) {
      expect(read(typed), isNull, reason: typed);
    }
  });

  test('Beträge und Wunschliste', () {
    expect(
      [
        for (final c in [3500, 1499, 1405, 0]) euros(c),
      ],
      ['35\u00a0€', '14,99\u00a0€', '14,05\u00a0€', '0\u00a0€'],
    );
    expect(
      wishText([
        idea('', what: 'Kopfhörer', note: 'schwarz', cents: 5000),
        idea('Mama', what: 'Geheimes'),
        idea('', what: 'Buch'),
      ]),
      'Meine Wünsche:\nKopfhörer, schwarz\nBuch',
    );
  });

  group('Abhaken', () {
    test('besorgt, verschenkt, zurück', () async {
      final id = await gift('Buch', await person('Mama', away: 5));
      final undoGot = await db.markGift(id, GiftState.got);
      expect((await read(id)).state, GiftState.got);
      final undoGiven = await db.markGift(id, GiftState.given);
      final given = await read(id);
      expect((given.state, given.occasion, given.feastDay), (GiftState.given, GiftDay.birthday, daysBefore(day, -5)));
      await undoGiven();
      await undoGot();
      final back = await read(id);
      expect((back.state, back.occasion, back.feastDay), (GiftState.idea, null, null));
    });

    test('drei Tage nach dem Geburtstag gehört es noch zu diesem, weit davon weg zu keinem', () async {
      final late = await gift('Buch', await person('Mama', away: -3));
      await db.markGift(late, GiftState.given);
      expect((await read(late)).feastDay, daysBefore(day, 3));
      final free = await gift('Tasse', await person('Oma', away: 100));
      await db.markGift(free, GiftState.given);
      final given = await read(free);
      expect((given.occasion, given.feastDay), (GiftDay.other, day));
    });
  });

  test('„Besorgt“ hält den nächsten Anlass fest, früh Verschenktes bleibt dabei', () async {
    final id = await gift('Buch', await person('Mama', away: 60));
    await db.markGift(id, GiftState.got);
    final feast = (GiftDay.birthday, daysBefore(day, -60));
    var g = await read(id);
    expect((g.occasion, g.feastDay), feast);
    await db.markGift(id, GiftState.given);
    g = await read(id);
    expect((g.state, g.occasion, g.feastDay), (GiftState.given, feast.$1, feast.$2));
    final free = await gift('Tasse', await person('Oma'));
    await db.markGift(free, GiftState.got);
    g = await read(free);
    expect((g.occasion, g.feastDay), (null, null));
  });

  test('Person löschen nimmt ihre Geschenke mit, Rückgängig holt nur diese zurück', () async {
    final mama = await person('Mama');
    final oma = await person('Oma');
    final gone = await gift('Altes', mama);
    await db.deleteGift(gone);
    final book = await gift('Buch', mama);
    final cup = await gift('Tasse', oma);
    final wish = await gift('Kopfhörer', null);
    Future<Set<String>> live() async => {for (final g in await db.liveGifts()) g.id};

    final own = await db.deleteGiftPerson(mama);
    expect(own, [book]);
    expect(await live(), {cup, wish});
    expect([for (final p in await db.liveGiftPeople()) p.name], ['Oma']);
    await db.restoreGiftPerson(mama, own);
    expect(await live(), {book, cup, wish});
    expect(await db.liveGiftPeople(), hasLength(2));
  });

  test('zählen als Eintrag, aber nicht als Spur eines Tages', () async {
    final heard = expectLater(db.entries, emits(anything));
    await person('Mama');
    await heard;
    expect(traced.keys, isNot(contains('gifts')));
  });
}
