import 'dart:convert';

import 'package:drift/drift.dart';

import '../features/learn/packs.dart';
import '../src/rust/api/learn.dart';
import 'db.dart';

typedef Learning = ({
  Topic? topic,
  MorselRow? morsel,
  // nur die Kurzfassung, weil heute wenig Antrieb da ist
  bool short,
  bool read,
  // noch etwas Ungelesenes im aktiven Thema
  bool more,
});

List<PackSource> sourcesOf(MorselRow m) => [
  for (final {'title': String title, 'url': String url} in jsonDecode(m.sources) as List) (title: title, url: url),
];

extension LearnData on AppDb {
  Future<List<Topic>> liveTopics() => (select(topics)..where((t) => t.deletedAt.isNull())).get();

  // angefangene Themen, in denen nichts Ungelesenes mehr liegt
  Future<Set<String>> spentTopics() async {
    final open =
        await (selectOnly(morsels, distinct: true)
              ..addColumns([morsels.topicId])
              ..where(morsels.deletedAt.isNull() & morsels.readDay.isNull() & morsels.flagged.equals(false)))
            .map((row) => row.read(morsels.topicId)!)
            .get();
    return {
      for (final t in await liveTopics())
        if (!open.contains(t.id)) t.id,
    };
  }

  Future<Future<void> Function()> startTopic(LearnPack pack) => transaction(() async {
    final before = (await liveTopics()).where((t) => t.active).firstOrNull;
    final now = DateTime.now();
    await batch((b) {
      b.insert(
        topics,
        TopicsCompanion.insert(id: pack.id, name: pack.name, active: false, starter: Value(pack.id), updatedAt: now),
        mode: InsertMode.insertOrIgnore,
      );
    });
    await freshenPacks([pack]);
    await _activate(pack.id);
    return () => _activate(before?.id);
  });

  // bringt neue und berichtigte Stücke aus der App zu den angefangenen Themen
  Future<void> freshenPacks([List<LearnPack> packs = learnPacks]) => transaction(() async {
    final begun = {for (final t in await liveTopics()) t.starter};
    for (final pack in packs) {
      if (!begun.contains(pack.id)) continue;
      final known = {for (final m in await (select(morsels)..where((m) => m.topicId.equals(pack.id))).get()) m.id: m};
      for (final (i, m) in pack.morsels.indexed) {
        final id = '${pack.id}-${'${i + 1}'.padLeft(2, '0')}';
        final sources = jsonEncode([
          for (final s in m.sources) {'title': s.title, 'url': s.url},
        ]);
        final old = known[id];
        if (old == null) {
          await into(morsels).insert(
            MorselsCompanion.insert(
              id: id,
              topicId: pack.id,
              position: i + 1,
              title: m.title,
              body: m.body,
              short: m.short,
              sources: sources,
              // nicht die Uhrzeit, sonst gälte ein Stück ab Werk beim Einspielen als neuester Eintrag
              updatedAt: DateTime.utc(2026),
            ),
          );
        } else if ((old.title, old.body, old.short, old.sources) != (m.title, m.body, m.short, sources)) {
          // auch hier bleibt updatedAt, wie es war
          await (update(morsels)..where((row) => row.id.equals(id))).write(
            MorselsCompanion(
              title: Value(m.title),
              body: Value(m.body),
              short: Value(m.short),
              sources: Value(sources),
            ),
          );
        }
      }
    }
  });

  Future<void> _activate(String? id) => transaction(() async {
    final now = DateTime.now();
    await (update(
      topics,
    )..where((t) => t.active.equals(true))).write(TopicsCompanion(active: const Value(false), updatedAt: Value(now)));
    if (id == null) return;
    await (update(
      topics,
    )..where((t) => t.id.equals(id))).write(TopicsCompanion(active: const Value(true), updatedAt: Value(now)));
  });

  Future<Learning> learning(String today, {int? drive, required bool quiet}) => transaction(() async {
    final topic = (await liveTopics()).where((t) => t.active).firstOrNull;
    // ein Wechsel des Themas bringt kein zweites Stück am selben Tag
    final rows = await (select(
      morsels,
    )..where((m) => m.deletedAt.isNull() & (m.topicId.equals(topic?.id ?? '') | m.readDay.equals(today)))).get();
    final next = todaysMorsel(
      morsels: [for (final m in rows) Morsel(id: m.id, position: m.position, read: m.readDay, flagged: m.flagged)],
      drive: drive,
      quiet: quiet,
      today: today,
    );
    final morsel = rows.where((m) => m.id == next?.id).firstOrNull;
    return (
      topic: topic,
      morsel: morsel,
      short: next?.short ?? false,
      read: morsel?.readDay == today,
      more: rows.any((m) => m.topicId == topic?.id && m.readDay == null && !m.flagged),
    );
  });

  Future<Future<void> Function()> readMorsel(String id) async {
    await _morsel(id, MorselsCompanion(readDay: Value(await today())));
    return () => _morsel(id, const MorselsCompanion(readDay: Value(null)));
  }

  Future<Future<void> Function()> flagMorsel(String id) async {
    await _morsel(id, const MorselsCompanion(flagged: Value(true)));
    return () => _morsel(id, const MorselsCompanion(flagged: Value(false)));
  }

  Future<void> _morsel(String id, MorselsCompanion change) =>
      (update(morsels)..where((m) => m.id.equals(id))).write(change.copyWith(updatedAt: Value(DateTime.now())));

  Future<List<MorselRow>> readMorsels() =>
      (select(morsels)
            ..where((m) => m.deletedAt.isNull() & m.readDay.isNotNull() & m.flagged.equals(false))
            ..orderBy([(m) => OrderingTerm.desc(m.readDay), (m) => OrderingTerm.desc(m.updatedAt)]))
          .get();
}
