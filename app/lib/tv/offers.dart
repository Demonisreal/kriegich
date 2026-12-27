import '../src/rust/api/evening.dart';
import 'jellyfin.dart';

// genres je Serie aus seriesGenres
List<TvOffer> tvOffers({
  required List<TvItem> resume,
  required List<TvItem> nextUp,
  required List<TvItem> movies,
  Map<String, List<String>> genres = const {},
}) {
  // je Serie nur eine Folge; ein angefangener Film steht auch unter den Filmen
  final taken = <String>{};
  return [
    for (final (item, source) in [
      for (final item in resume) (item, TvSource.resume),
      for (final item in nextUp) (item, TvSource.nextUp),
      for (final item in movies) (item, item.played ? TvSource.seen : TvSource.unseen),
    ])
      if (tvMinutesLeft(runtimeTicks: item.runtimeTicks, positionTicks: item.positionTicks) case final left?
          when taken.add(item.seriesId ?? item.id))
        TvOffer(id: item.id, source: source, left: left, genres: genres[item.seriesId] ?? item.genres),
  ];
}
