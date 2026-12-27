import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/wishes.dart';

import 'fakes.dart';

void main() {
  late AppDb db;
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
  setUp(() async => db = await bareDb());
  tearDown(() => db.close());

  Future<void> tick() => Future<void>.delayed(const Duration(milliseconds: 2));
  Future<List<String>> titles() async => [for (final row in await db.wishRows()) row.title];

  test('derselbe Titel steht nur einmal da, Rückgängig nimmt nur das eigene Merken zurück', () async {
    await db.keepWish('Hafen');
    await tick();
    await db.keepWish('Deichwacht', tmdbId: 42, kind: 'tv', year: 2020, seasons: [1, 2]);
    await tick();
    final undo = await db.keepWish('hafen');
    expect(await titles(), ['hafen', 'Deichwacht']);
    await undo();
    expect(await titles(), ['Hafen', 'Deichwacht']);

    final again = await db.keepWish('Hafen', tmdbId: 603, kind: 'movie');
    expect(await titles(), hasLength(3));
    await again();
    expect(await titles(), hasLength(2));
    final series = (await db.wishRows()).last;
    expect((series.year, series.tmdbId, series.kind), (2020, 42, 'tv'));
    expect(series.picked, [1, 2]);
    expect((await db.wishRows()).first.picked, isNull);
  });

  test('Film und Serie mit derselben Nummer sind zweierlei', () async {
    await db.keepWish('Film', tmdbId: 1, kind: 'movie');
    await db.keepWish('Serie', tmdbId: 1, kind: 'tv');
    expect(await titles(), hasLength(2));
  });

  test('abgeschickt: aus dem gemerkten Titel wird der Wunsch', () async {
    await db.keepWish('leuchturm');
    await db.keepWish('Der leise Leuchtturm', tmdbId: 7, kind: 'movie');
    final note = (await db.wishRows()).firstWhere((w) => w.tmdbId == null);
    await db.wishSent('Der leise Leuchtturm', year: 2019, tmdbId: 7, kind: 'movie', noteId: note.id);
    final only = (await db.wishRows()).single;
    expect((only.title, only.year, only.tmdbId, only.sentAt != null), ('Der leise Leuchtturm', 2019, 7, true));
    // die nächste Staffel derselben Serie ist keine zweite Zeile
    await db.wishSent('Der leise Leuchtturm', year: 2019, tmdbId: 7, kind: 'movie');
    expect(await titles(), hasLength(1));
  });

  test('andere Staffeln bleiben gemerkt', () async {
    Future<List<(List<int>?, bool)>> series() async => [
      for (final row in await db.wishRows()) (row.picked, row.sentAt != null),
    ];
    await db.keepWish('Deichwacht', tmdbId: 42, kind: 'tv', seasons: [3]);
    await db.wishSent('Deichwacht', tmdbId: 42, kind: 'tv', seasons: [1]);
    expect('${await series()}', '[([1], true), ([3], false)]');

    final undo = await db.keepWish('Deichwacht', tmdbId: 42, kind: 'tv', seasons: [2]);
    expect('${await series()}', '[([2, 3], false), ([1], true)]');
    await undo();
    expect('${await series()}', '[([3], false), ([1], true)]');

    await db.wishSent('Deichwacht', tmdbId: 42, kind: 'tv', seasons: [2, 3]);
    expect('${await series()}', '[([2, 3], true), ([1], true)]');
    await db.dropSentWish(42, 'tv', seasons: [2, 3]);
    expect('${await series()}', '[([1], true)]');
  });

  test('Rückgängig stellt auch leere Felder wieder her', () async {
    await db.keepWish('Hafen', tmdbId: 603, kind: 'movie');
    final before = (await db.wishRows()).single;
    final undo = await db.keepWish('Hafen', year: 2019, tmdbId: 603, kind: 'movie');
    await undo();
    final after = (await db.wishRows()).single;
    expect((after.id, after.year), (before.id, null));
  });

  test('aus dem gemerkten Titel wird der gemerkte Treffer, Rückgängig macht beide wieder', () async {
    await db.keepWish('Hafen', tmdbId: 603, kind: 'movie');
    await db.keepWish('hafn');
    final note = (await db.wishRows()).firstWhere((w) => w.tmdbId == null);
    final undo = await db.keepWish('Hafen', year: 2019, tmdbId: 603, kind: 'movie', noteId: note.id);
    expect(await titles(), ['Hafen']);
    await undo();
    final both = await db.wishRows();
    expect({for (final row in both) (row.title, row.year, row.tmdbId)}, {('Hafen', null, 603), ('hafn', null, null)});
  });

  test('löschen und zurückholen; zurückgenommen gilt nur Abgeschicktes', () async {
    await db.keepWish('Hafen', tmdbId: 603, kind: 'movie');
    final undo = await db.dropWish((await db.wishRows()).single.id);
    expect(await titles(), isEmpty);
    await undo();
    await db.dropSentWish(603, 'movie');
    expect(await titles(), ['Hafen']);
    await db.wishSent('Hafen', tmdbId: 603, kind: 'movie');
    await db.dropSentWish(603, 'tv');
    expect(await titles(), ['Hafen']);
    await db.dropSentWish(603, 'movie');
    expect(await titles(), isEmpty);
  });
}
