import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/src/rust/api/evening.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/tv/jellyfin.dart';
import 'package:schritt/tv/offers.dart';

const minute = 600000000;

TvItem folge(String id, String series, {int? minutes = 42, int seen = 0, List<String> genres = const []}) => TvItem(
  id: id,
  title: 'Folge $id',
  seriesId: series,
  runtimeTicks: minutes == null ? null : minutes * minute,
  positionTicks: seen * minute,
  genres: genres,
);

TvItem film(String id, {int? minutes = 90, int seen = 0, bool played = false, List<String> genres = const []}) =>
    TvItem(
      id: id,
      title: 'Film $id',
      runtimeTicks: minutes == null ? null : minutes * minute,
      positionTicks: seen * minute,
      played: played,
      genres: genres,
    );

void main() {
  setUpAll(() => RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so')));

  List<(String, TvSource, int)> told(List<TvOffer> offers) => [for (final o in offers) (o.id, o.source, o.left)];

  test('eine Serie mit angefangener Folge steht nicht noch einmal als nächste Folge da', () {
    final offers = tvOffers(
      resume: [folge('e3', 'deichwacht', seen: 11)],
      nextUp: [folge('e4', 'deichwacht'), folge('u1', 'kater-uwe', minutes: 24)],
      movies: [],
    );
    expect(told(offers), [('e3', TvSource.resume, 31), ('u1', TvSource.nextUp, 24)]);
  });

  test('zwei angefangene Folgen einer Serie: nur die zuletzt gesehene', () {
    final offers = tvOffers(
      resume: [
        folge('e5', 'deichwacht', seen: 11),
        folge('e3', 'deichwacht', seen: 20),
        folge('u2', 'kater-uwe', seen: 2),
        film('f1', seen: 30),
        film('f2', seen: 30),
      ],
      nextUp: [],
      movies: [],
    );
    expect([for (final o in offers) o.id], ['e5', 'u2', 'f1', 'f2']);
  });

  test('ein angefangener Film verdrängt weder Folgen noch steht er doppelt da', () {
    final offers = tvOffers(
      resume: [film('f1', seen: 30)],
      nextUp: [folge('e4', 'deichwacht')],
      movies: [film('f1', seen: 30), film('f2'), film('f3', played: true)],
    );
    expect(told(offers), [
      ('f1', TvSource.resume, 60),
      ('e4', TvSource.nextUp, 42),
      ('f2', TvSource.unseen, 90),
      ('f3', TvSource.seen, 90),
    ]);
  });

  test('Folgen bekommen die Genres ihrer Serie, Filme behalten ihre', () {
    final offers = tvOffers(
      resume: [folge('e3', 'deichwacht')],
      nextUp: [
        folge('u1', 'kater-uwe', genres: ['Animation']),
      ],
      movies: [
        film('f2', genres: ['Drama']),
      ],
      genres: {
        'deichwacht': ['Krimi'],
      },
    );
    expect(
      [for (final o in offers) o.genres],
      [
        ['Krimi'],
        ['Animation'],
        ['Drama'],
      ],
    );
  });

  test('ohne Laufzeit oder ohne Rest kein Angebot', () {
    final offers = tvOffers(
      resume: [film('f1', seen: 90)],
      nextUp: [folge('e4', 'deichwacht', minutes: null)],
      movies: [film('f2', minutes: null), film('f3', minutes: 1)],
    );
    expect(told(offers), [('f3', TvSource.unseen, 1)]);
  });

  test('bis zum Vorschlag für den Abend', () {
    final offers = tvOffers(
      resume: [folge('e3', 'deichwacht', seen: 2)],
      nextUp: [folge('u1', 'kater-uwe')],
      movies: [
        film('f2'),
        film('f3', minutes: 45, genres: ['Komödie']),
      ],
      genres: {
        'deichwacht': ['Krimi'],
      },
    );
    List<String> tonight(TvMood mood) => tvTonight(
      offers: offers,
      wish: TvWish(minutes: 45, mood: mood),
      turn: 0,
    );
    expect(tonight(TvMood.any), ['e3', 'u1', 'f3']);
    expect(tonight(TvMood.tense), ['e3']);
    expect(tonight(TvMood.funny), ['f3']);
  });
}
