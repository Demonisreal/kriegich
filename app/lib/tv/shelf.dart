import 'dart:async' show Completer;

import '../data/cause.dart';
import 'jellyfin.dart';
import 'tv_net.dart' show must;
import 'tv_title.dart';

// was zuletzt aus Jellyfin kam
class TvShelf {
  const TvShelf({
    required this.base,
    required this.userId,
    required this.whole,
    required this.asked,
    required this.titles,
  });

  factory TvShelf.fromJson(Map<String, Object?> json) => TvShelf(
    base: must(json['base']),
    userId: must(json['user']),
    whole: DateTime.fromMillisecondsSinceEpoch(must(json['whole'])),
    asked: DateTime.fromMillisecondsSinceEpoch(must(json['asked'])),
    titles: [for (final title in must<List<Object?>>(json['titles'])) TvTitle.fromJson(must(title))],
  );

  final String base;
  final String userId;
  // zuletzt jede Seite geholt
  final DateTime whole;
  // zuletzt überhaupt gefragt
  final DateTime asked;
  final List<TvTitle> titles;

  bool belongsTo(TvAccess access) => base == '${access.base}' && userId == access.userId;

  TvShelf without(String id) => TvShelf(
    base: base,
    userId: userId,
    whole: whole,
    asked: asked,
    titles: [
      for (final title in titles)
        if (title.id != id) title,
    ],
  );

  Map<String, Object?> toJson() => {
    'base': base,
    'user': userId,
    'whole': whole.millisecondsSinceEpoch,
    'asked': asked.millisecondsSinceEpoch,
    'titles': titles,
  };
}

// jede Seite; null heißt zwischen zwei Seiten abgebrochen, first bekommt die erste Seite schon vorher
Future<TvShelf?> loadShelf(
  JellyfinClient jellyfin,
  TvAccess access, {
  required DateTime now,
  required Completer<void> stop,
  void Function(List<TvTitle> titles)? first,
}) async {
  final resume = await jellyfin.resume(access, stop: stop.future);
  if (stop.isCompleted) return null;
  // kommt unterwegs etwas dazu, rutscht ein Titel auf die nächste Seite und käme doppelt
  final byId = <String, TvTitle>{};
  for (int? from = 0; from != null;) {
    final page = await jellyfin.shelf(access, from: from, stop: stop.future);
    if (stop.isCompleted) return null;
    for (final title in page.titles) {
      byId[title.id] = title;
    }
    if (from == 0 && page.next != null) first?.call(_begun(page.titles, resume));
    from = page.next;
  }
  await _addLengths(jellyfin, access, byId, stop: stop);
  if (stop.isCompleted) return null;
  return TvShelf(
    base: '${access.base}',
    userId: access.userId,
    whole: now,
    asked: now,
    titles: _begun(byId.values, resume),
  );
}

// nur Neues, Angefangenes und zuletzt Gesehenes; Gelöschtes bleibt bis zum nächsten loadShelf stehen
Future<TvShelf?> freshenShelf(
  JellyfinClient jellyfin,
  TvAccess access,
  TvShelf old, {
  required DateTime now,
  required Completer<void> stop,
}) async {
  final resume = await jellyfin.resume(access, stop: stop.future);
  if (stop.isCompleted) return null;
  final newest = await jellyfin.newest(access, stop: stop.future);
  if (stop.isCompleted) return null;
  final seen = await jellyfin.lastSeen(access, stop: stop.future);
  if (stop.isCompleted) return null;
  final touched = await jellyfin.titles(access, {
    for (final item in [...resume, ...seen]) item.seriesId ?? item.id,
  }, stop: stop.future);
  if (stop.isCompleted) return null;
  final byId = {for (final title in old.titles) title.id: title};
  final known = {...byId.keys};
  for (final title in [...newest, ...touched]) {
    final minutes = byId[title.id]?.facts.minutes;
    // die Länge aus einer Folge kennt Jellyfin auch beim zweiten Mal nicht
    byId[title.id] = title.facts.minutes == null && minutes != null ? title.lasting(minutes) : title;
  }
  await _addLengths(jellyfin, access, byId, known: known, stop: stop);
  if (stop.isCompleted) return null;
  return TvShelf(base: old.base, userId: old.userId, whole: old.whole, asked: now, titles: _begun(byId.values, resume));
}

// Jellyfin nennt bei vielen Serien keine Länge; die erste Folge ist oft überlang, darum zuerst die zweite
Future<void> _addLengths(
  JellyfinClient jellyfin,
  TvAccess access,
  Map<String, TvTitle> byId, {
  Set<String> known = const {},
  required Completer<void> stop,
}) async {
  final series = [...byId.values.where((title) => title.facts.series)];
  final open = {
    for (final title in series)
      if (title.facts.minutes == null && !known.contains(title.id)) title.id,
  };
  // mehr wären es nur bei einem Server, der alle Folgen schickt
  final most = (series.length / tvPage).ceil();
  try {
    for (final number in [2, 1]) {
      int? from = 0;
      for (var read = 0; read < most && from != null && open.isNotEmpty; read++) {
        final page = await jellyfin.episodes(access, number, from: from, stop: stop.future);
        if (stop.isCompleted) return;
        for (final TvItem(:seriesId, :season, :episode, :runtimeTicks) in page.episodes) {
          if (season != 1 || episode != number || (runtimeTicks ?? 0) <= 0 || !open.remove(seriesId)) continue;
          byId[seriesId!] = byId[seriesId]!.lasting(minutesOf(runtimeTicks!));
        }
        from = page.next;
      }
    }
  } on TvError catch (e) {
    // das Regal ist auch ohne diese Längen ganz
    if (!stop.isCompleted) logCause('Länge der Serien nicht geladen', e);
  }
}

List<TvTitle> _begun(Iterable<TvTitle> titles, List<TvItem> resume) {
  final series = {for (final item in resume) ?item.seriesId};
  return [
    for (final title in titles)
      title.facts.series && title.facts.resumed != series.contains(title.id)
          ? title.begun(!title.facts.resumed)
          : title,
  ];
}
