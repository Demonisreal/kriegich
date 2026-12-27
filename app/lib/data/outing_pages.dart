import 'package:drift/drift.dart';

import '../features/today/today.dart' show daysBefore;
import '../src/rust/api/ideas.dart' show IdeaKind;
import 'db.dart';
import 'ideas.dart';
import 'money.dart';
import 'outing_tables.dart';
import 'same_payment.dart';
import 'savings.dart' show SavingsDb, StandAnswer;

const outingPhotosMost = 12;

// cents fehlt nur, wenn ein Eintrag ohne seinen Betrag vom Server kam; there: die Zahlung steht noch in „Geld“
typedef OutingCost = ({int? cents, bool there});

// stand und stands nur bei eingeschaltetem „Geld“
typedef OutingPage = ({
  OutingRow outing,
  List<MonthPhoto> photos,
  int? liked,
  OutingCost? cost,
  bool moneyOn,
  Balance? stand,
  List<Balance> stands,
});

const _openedToday = 'outing-photos';

OutingsCompanion _paidOf(OutingRow o) => OutingsCompanion(spendId: Value(o.spendId), paidCents: Value(o.paidCents));

String _closed(String id) => 'outing-page-$id';

// so lange fragt die Seite höchstens nach, danach räumt dismissHint die Zeile weg
String _until(OutingRow o) => daysBefore(o.day, -15);

// wann in „Geld“ bezahlt ist; an einem früheren Tag weiß niemand die Uhrzeit
DateTime outingPaidAt(String day, DateTime now) => day == calendarDay(now) ? now : DateTime.parse('$day 12:00');

String _plain(String title) => title.trim().toLowerCase();

extension OutingPageRows on AppDb {
  Stream<void> get outingPageChanges => tableUpdates(
    TableUpdateQuery.onAllTables([
      outings, monthPhotos, ideaLog, settings, expenses, receipts, moneyItems, balances, //
    ]),
  );

  Future<OutingPage?> outingPage(String id) => transaction(() async {
    final row = await _past(id);
    if (row == null) return null;
    final log = row.ideaLogId == null ? null : await _logEntry(row.ideaLogId!);
    final moneyOn = (await prefs()).moneyOn;
    return (
      outing: row,
      photos: await outingPhotos(id),
      liked: log?.deletedAt == null ? log?.liked : null,
      cost: await _costOf(row),
      moneyOn: moneyOn,
      stand: moneyOn ? await lastBalance() : null,
      stands: moneyOn ? await (select(balances)..where((b) => b.deletedAt.isNull())).get() : const <Balance>[],
    );
  });

  Future<OutingRow?> _past(String id) =>
      (select(outings)..where((o) => o.id.equals(id) & o.deletedAt.isNull() & o.canceledAt.isNull())).getSingleOrNull();

  Future<IdeaDone?> _logEntry(String id) => (select(ideaLog)..where((d) => d.id.equals(id))).getSingleOrNull();

  // die selbst angelegte Ausgabe trägt die ID ihres Ausflugs; same: dieselbe Zahlung steht schon in „Geld“
  Future<Undo> payOuting(String id, int cents, {required DateTime now, SameSpend? same, StandAnswer? answer}) =>
      transaction(() async {
        final o = (await _past(id))!;
        if (o.spendId case final paid? when same == null) return _changeCost(o, paid, cents);
        final back = [await writeOutingPage(id)];
        if (same == null) {
          await dropAnswers(id);
          await addExpense(outingPaidAt(o.day, now), cents, what: o.title, as: id);
          if (answer != null) await tellStand(answer, id);
          back.add(() => deleteExpense(id));
        }
        final paid = same == null ? id : same.spend ?? same.item;
        await _writeCost(id, OutingsCompanion(spendId: Value(paid), paidCents: Value(cents)));
        back.add(() => _writeCost(id, _paidOf(o)));
        return _backwards(back);
      });

  Future<Undo> _changeCost(OutingRow o, String paid, int cents) async {
    final spend = await _alive(paid);
    Future<void> write(int? cents) => _writeCost(o.id, OutingsCompanion(paidCents: Value(cents)));
    if (o.paidCents != cents) await write(cents);
    return _backwards([
      if (spend != null) await changeExpense(paid, at: DateTime.parse('${spend.day} 12:00'), cents: cents),
      if (o.paidCents != cents) () => write(o.paidCents),
    ]);
  }

  Future<Expense?> _alive(String id) =>
      (select(expenses)..where((e) => e.id.equals(id) & e.deletedAt.isNull())).getSingleOrNull();

  Future<void> _writeCost(String id, OutingsCompanion cost) =>
      (update(outings)..where((o) => o.id.equals(id))).write(cost.copyWith(updatedAt: Value(DateTime.now())));

  // eine Zahlung, die nicht von hier kam, bleibt in „Geld“
  Future<Undo> unpayOuting(String id) => transaction(() async {
    final o = (await _past(id))!;
    final back = [if (o.spendId == id) await dropExpense(id)];
    await _writeCost(id, const OutingsCompanion(spendId: Value(null), paidCents: Value(null)));
    return _backwards([...back, () => _writeCost(id, _paidOf(o))]);
  });

  Undo _backwards(List<Undo> steps) =>
      () => transaction(() async {
        for (final undo in steps.reversed) {
          await undo();
        }
      });

  Future<OutingCost?> _costOf(OutingRow o) async {
    final paid = o.spendId;
    if (paid == null) return null;
    final spend = await _alive(paid);
    final bon = select(receipts)..where((r) => r.id.equals(paid) & r.deletedAt.isNull());
    final item = select(moneyItems)..where((m) => m.id.equals(paid) & m.deletedAt.isNull());
    return (
      // eine Ausgabe gehört ganz zum Ausflug, von einem Bon nur sein Anteil
      cents: spend?.cents ?? o.paidCents,
      there: spend != null || await bon.getSingleOrNull() != null || await item.getSingleOrNull() != null,
    );
  }

  // in der Reihenfolge der Auswahl
  Future<List<MonthPhoto>> outingPhotos(String id) =>
      (select(monthPhotos)
            ..where((f) => f.outingId.equals(id) & f.deletedAt.isNull())
            ..orderBy([(f) => OrderingTerm.asc(f.id)]))
          .get();

  // das erste Mal trägt auch in „Ideen für heute“ ein, am Tag des Ausflugs
  Future<Undo> writeOutingPage(
    String id, {
    Value<int?> liked = const Value.absent(),
    Value<String> words = const Value.absent(),
  }) => transaction(() async {
    final before = (await _past(id))!;
    final (logId, unlog) = await _logged(before, liked);
    final after = before.copyWith(
      wentAt: Value(before.wentAt ?? DateTime.now()),
      ideaLogId: Value(logId),
      words: words.present ? words.value.trim() : before.words,
    );
    if (after != before) await update(outings).replace(after.copyWith(updatedAt: DateTime.now()));
    return () => transaction(() async {
      await (update(outings)..where((o) => o.id.equals(id))).write(
        OutingsCompanion(
          wentAt: Value(before.wentAt),
          ideaLogId: Value(before.ideaLogId),
          words: Value(before.words),
          updatedAt: Value(DateTime.now()),
        ),
      );
      await unlog();
    });
  });

  Future<(String, Undo)> _logged(OutingRow o, Value<int?> liked) async {
    final linked = o.ideaLogId == null ? null : await _logEntry(o.ideaLogId!);
    var there = linked?.deletedAt == null ? linked : null;
    var idea = there?.ideaId;
    Undo? unmake;
    if (there == null) {
      idea = (await liveIdeas()).where((i) => _plain(i.title) == _plain(o.title)).firstOrNull?.id;
      if (idea == null) {
        final made = idea = await saveIdea(
          IdeasCompanion(
            title: Value(o.title),
            kind: const Value(IdeaKind.place),
            energy: Value(o.size == OutingSize.small ? 1 : 2),
            span: Value(o.size == OutingSize.small ? 1 : 2),
            cost: Value((o.entryCents ?? 0) > 0 || o.food == OutingFood.there ? 1 : 0),
            dry: Value(!o.indoors),
          ),
        );
        unmake = () => deleteIdeas([made]);
      }
      there =
          await (select(ideaLog)
                ..where((d) => d.ideaId.equals(idea!) & d.day.equals(o.day) & d.deletedAt.isNull())
                ..limit(1))
              .getSingleOrNull();
    }
    if (there case final had?) {
      // asked: „Ideen für heute“ fragt danach nicht noch mal
      if (!had.asked || liked.present && liked.value != had.liked) {
        await rateIdea(had.id, liked.present ? liked.value : had.liked);
      }
      return (had.id, () => rateIdea(had.id, had.liked, asked: had.asked));
    }
    final id = newId();
    await into(ideaLog).insert(
      IdeaLogCompanion.insert(
        id: id,
        ideaId: idea!,
        day: o.day,
        liked: liked,
        asked: const Value(true),
        updatedAt: DateTime.now(),
      ),
    );
    return (
      id,
      () async {
        await undoIdea(id);
        await unmake?.call();
      },
    );
  }

  // nimmt nur, was noch Platz hat, und sagt, welche; alle zählen zum Tag des Ausflugs, auch im Heft
  Future<({List<String> taken, Undo undo})> addOutingPhotos(String id, List<String> paths) => transaction(() async {
    final day = (await _past(id))!.day;
    final free = outingPhotosMost - (await outingPhotos(id)).length;
    final taken = [...paths.take(free < 0 ? 0 : free)];
    if (taken.isEmpty) return (taken: taken, undo: () async {});
    final unwrite = await writeOutingPage(id);
    final rows = {for (final path in taken) newId(): path};
    final now = DateTime.now();
    await batch(
      (b) => b.insertAll(monthPhotos, [
        for (final MapEntry(key: photo, value: path) in rows.entries)
          MonthPhotosCompanion.insert(id: photo, day: day, path: path, outingId: Value(id), updatedAt: now),
      ]),
    );
    return (
      taken: taken,
      undo: () => transaction(() async {
        final gone = DateTime.now();
        await (update(monthPhotos)..where((f) => f.id.isIn(rows.keys))).write(
          MonthPhotosCompanion(deletedAt: Value(gone), updatedAt: Value(gone)),
        );
        await unwrite();
      }),
    );
  });

  // „Schließen“ auf der Seite und „Nein“ auf „Heute“: danach fragt keine von beiden mehr
  Future<Undo> closeOutingPage(OutingRow o) async {
    final (day, what) = (_until(o), _closed(o.id));
    await into(hintsDismissed).insertOnConflictUpdate(HintsDismissedCompanion.insert(day: day, what: what));
    return () => undoHint(day, what);
  }

  Future<bool> outingPageClosed(OutingRow o) async => (await dismissedHints(_until(o))).contains(_closed(o.id));

  // „Heute“ fragt nur am Tag danach, und nach jeder Antwort nicht noch mal
  Future<OutingRow?> outingToAsk(String today) => transaction(() async {
    if (!(await prefs()).outingsOn || (await dismissedHints(today)).contains(_openedToday)) return null;
    final rows =
        await (select(outings)
              ..where(
                (o) =>
                    o.day.equals(daysBefore(today, 1)) &
                    o.deletedAt.isNull() &
                    o.canceledAt.isNull() &
                    o.wentAt.isNull(),
              )
              ..orderBy([(o) => OrderingTerm.asc(o.id)]))
            .get();
    for (final row in rows) {
      if (!await outingPageClosed(row)) return row;
    }
    return null;
  });

  Future<Undo> outingAnswered(String today) async {
    await dismissHint(today, _openedToday);
    return () => undoHint(today, _openedToday);
  }

  // „Nein“ gilt für den ganzen Tag, auch wenn gestern zwei Ausflüge waren
  Future<Undo> refusePhotos(OutingRow o, String today) => transaction(() async {
    final undos = [await outingAnswered(today), await closeOutingPage(o)];
    return () => transaction(() async {
      for (final undo in undos) {
        await undo();
      }
    });
  });
}
