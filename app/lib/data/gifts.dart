import 'package:drift/drift.dart';

import '../src/rust/api/gifts.dart';
import 'db.dart';

extension GiftData on AppDb {
  Stream<void> get giftChanges => tableUpdates(TableUpdateQuery.onAllTables([giftPeople, gifts, settings]));

  Future<List<GiftPerson>> liveGiftPeople() =>
      (select(giftPeople)
            ..where((p) => p.deletedAt.isNull())
            ..orderBy([(p) => OrderingTerm.asc(p.id)]))
          .get();

  Future<List<Gift>> liveGifts() =>
      (select(gifts)
            ..where((g) => g.deletedAt.isNull())
            ..orderBy([(g) => OrderingTerm.asc(g.id)]))
          .get();

  Future<String> saveGiftPerson(GiftPeopleCompanion person) async {
    final row = person.copyWith(id: person.id.present ? person.id : Value(newId()), updatedAt: Value(DateTime.now()));
    await into(giftPeople).insertOnConflictUpdate(row);
    return row.id.value;
  }

  // gibt die mitgelöschten Geschenke zurück, nur die holt restoreGiftPerson wieder
  Future<List<String>> deleteGiftPerson(String id) => transaction(() async {
    final now = DateTime.now();
    final own = [
      for (final g in await (select(gifts)..where((g) => g.personId.equals(id) & g.deletedAt.isNull())).get()) g.id,
    ];
    await (update(
      gifts,
    )..where((g) => g.id.isIn(own))).write(GiftsCompanion(deletedAt: Value(now), updatedAt: Value(now)));
    await (update(
      giftPeople,
    )..where((p) => p.id.equals(id))).write(GiftPeopleCompanion(deletedAt: Value(now), updatedAt: Value(now)));
    return own;
  });

  Future<void> restoreGiftPerson(String id, List<String> own) => transaction(() async {
    final now = Value(DateTime.now());
    await (update(
      giftPeople,
    )..where((p) => p.id.equals(id))).write(GiftPeopleCompanion(deletedAt: const Value(null), updatedAt: now));
    await (update(
      gifts,
    )..where((g) => g.id.isIn(own))).write(GiftsCompanion(deletedAt: const Value(null), updatedAt: now));
  });

  Future<String> saveGift(GiftsCompanion gift) async {
    final row = gift.copyWith(id: gift.id.present ? gift.id : Value(newId()), updatedAt: Value(DateTime.now()));
    await into(gifts).insertOnConflictUpdate(row);
    return row.id.value;
  }

  Future<void> deleteGift(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(gifts)..where((g) => g.id.equals(id))).write(
      GiftsCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  Future<void> _putFeast(String id, GiftDay? occasion, String? feastDay, {GiftState? state}) =>
      (update(gifts)..where((g) => g.id.equals(id))).write(
        GiftsCompanion(
          state: Value.absentIfNull(state),
          occasion: Value(occasion),
          feastDay: Value(feastDay),
          updatedAt: Value(DateTime.now()),
        ),
      );

  Future<Future<void> Function()> markGift(String id, GiftState state) => transaction(() async {
    final gift = await (select(gifts)..where((g) => g.id.equals(id))).getSingle();
    final person = await (select(giftPeople)..where((p) => p.id.equals(gift.personId!))).getSingle();
    final feast = bookGift(gift: giftFact(gift), person: personFact(person), to: state, today: await today());
    await _putFeast(id, feast?.occasion, feast?.day, state: state);
    return () => _putFeast(id, gift.occasion, gift.feastDay, state: gift.state);
  });

  // ein neues Datum gilt auch für das, was schon besorgt ist
  Future<Future<void> Function()> changeGiftPerson(GiftPerson before, GiftPeopleCompanion person) =>
      transaction(() async {
        await saveGiftPerson(person);
        final now = await (select(giftPeople)..where((p) => p.id.equals(before.id))).getSingle();
        final day = await today();
        final moved = <Gift>[];
        for (final g in await (select(gifts)..where((g) => g.personId.equals(before.id))).get()) {
          final feast = rebookGift(gift: giftFact(g), person: personFact(now), today: day);
          if (feast?.occasion == g.occasion && feast?.day == g.feastDay) continue;
          await _putFeast(g.id, feast?.occasion, feast?.day);
          moved.add(g);
        }
        return () => transaction(() async {
          await saveGiftPerson(before.toCompanion(false));
          for (final g in moved) {
            await _putFeast(g.id, g.occasion, g.feastDay);
          }
        });
      });

  // gilt bis nach dem Anlass; null, wenn es für alle schon so ist
  Future<Future<void> Function()?> quietGifts(List<String> people, String until) => transaction(() async {
    final before = [
      for (final p in await (select(giftPeople)..where((p) => p.id.isIn(people))).get())
        if (p.quietUntil != until) p,
    ];
    if (before.isEmpty) return null;
    Future<void> put(String id, String? until) => (update(giftPeople)..where((p) => p.id.equals(id))).write(
      GiftPeopleCompanion(quietUntil: Value(until), updatedAt: Value(DateTime.now())),
    );
    for (final p in before) {
      await put(p.id, until);
    }
    return () => transaction(() async {
      for (final p in before) {
        await put(p.id, p.quietUntil);
      }
    });
  });
}

PersonFact personFact(GiftPerson p) => PersonFact(
  id: p.id,
  birthMonth: p.birthMonth,
  birthDay: p.birthDay,
  christmas: p.christmas,
  quietUntil: p.quietUntil,
);

GiftFact giftFact(Gift g) =>
    GiftFact(personId: g.personId, state: g.state, occasion: g.occasion, feastDay: g.feastDay, cents: g.cents);
