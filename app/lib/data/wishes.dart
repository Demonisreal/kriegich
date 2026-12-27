import 'dart:convert';

import 'package:drift/drift.dart';

import 'db.dart';
import 'money.dart' show Undo;

extension WishData on AppDb {
  // gemerkte und abgeschickte, die neuesten zuerst
  Future<List<WishRow>> wishRows() =>
      (select(wishes)
            ..where((w) => w.deletedAt.isNull())
            ..orderBy([(w) => OrderingTerm.desc(w.updatedAt), (w) => OrderingTerm.desc(w.rowId)]))
          .get();

  // ohne tmdbId ist es nur ein getippter Titel; noteId ist die Notiz, die dieser Titel ersetzt
  Future<Undo> keepWish(String title, {int? year, int? tmdbId, String? kind, List<int>? seasons, String? noteId}) =>
      transaction(() async {
        final before = [
          for (final w in await wishRows())
            if (w.sentAt == null &&
                (w.id == noteId ||
                    (tmdbId == null
                        ? w.tmdbId == null && w.title.toLowerCase() == title.toLowerCase()
                        : w.tmdbId == tmdbId && w.kind == kind)))
              w,
        ];
        final numbers = {for (final w in before) ...?w.picked, ...?seasons}.toList()..sort();
        final id = before.firstOrNull?.id ?? newId();
        await _setGone([for (final w in before.skip(1)) w.id], true);
        await into(wishes).insertOnConflictUpdate(
          WishesCompanion.insert(
            id: id,
            title: title,
            year: Value(year),
            tmdbId: Value(tmdbId),
            kind: Value(kind),
            seasons: Value(numbers.isEmpty ? null : jsonEncode(numbers)),
            updatedAt: DateTime.now(),
          ),
        );
        if (before.isEmpty) return () => _setGone([id], true);
        // toCompanion(false), sonst ließe drift leere Felder weg und die neuen blieben stehen
        return () => batch(
          (b) => b.insertAllOnConflictUpdate(wishes, [
            for (final w in before) w.copyWith(updatedAt: DateTime.now()).toCompanion(false),
          ]),
        );
      });

  // noteId ist der gemerkte Titel, aus dem der Wunsch wurde; andere Staffeln behalten ihre Zeile
  Future<void> wishSent(
    String title, {
    int? year,
    required int tmdbId,
    required String kind,
    List<int> seasons = const [],
    String? noteId,
  }) => transaction(() async {
    final same = [
      for (final w in await wishRows())
        if (w.id == noteId || w.within(tmdbId, kind, seasons)) w,
    ];
    final now = DateTime.now();
    await _setGone([for (final w in same.skip(1)) w.id], true);
    await into(wishes).insertOnConflictUpdate(
      WishesCompanion.insert(
        id: same.firstOrNull?.id ?? newId(),
        title: title,
        year: Value(year),
        tmdbId: Value(tmdbId),
        kind: Value(kind),
        seasons: Value(seasons.isEmpty ? null : jsonEncode(seasons)),
        sentAt: Value(now),
        updatedAt: now,
      ),
    );
  });

  Future<Undo> dropWish(String id) async {
    await _setGone([id], true);
    return () => _setGone([id], false);
  }

  // in Seerr zurückgenommen
  Future<void> dropSentWish(int tmdbId, String kind, {List<int> seasons = const []}) async => _setGone([
    for (final w in await wishRows())
      if (w.sentAt != null && w.within(tmdbId, kind, seasons)) w.id,
  ], true);

  Future<void> _setGone(List<String> ids, bool gone) {
    final now = DateTime.now();
    return (update(
      wishes,
    )..where((w) => w.id.isIn(ids))).write(WishesCompanion(deletedAt: Value(gone ? now : null), updatedAt: Value(now)));
  }
}

extension WishSeasons on WishRow {
  // null heißt: noch nicht ausgesucht
  List<int>? get picked => switch (seasons) {
    final json? => [for (final number in jsonDecode(json) as List) number as int],
    null => null,
  };

  bool within(int tmdbId, String kind, List<int> numbers) =>
      this.tmdbId == tmdbId && this.kind == kind && (picked ?? const []).every(numbers.contains);
}
