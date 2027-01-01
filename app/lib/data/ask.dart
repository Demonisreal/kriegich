import 'package:drift/drift.dart';

import '../features/meds/med_list.dart';
import '../src/rust/api/ask.dart';
import '../src/rust/api/therapy.dart' show ApptKind;
import 'ask_texts.dart';
import 'cabinet.dart';
import 'db.dart';
import 'gifts.dart';
import 'health.dart';
import 'ideas.dart';
import 'journeys.dart';
import 'learn.dart';
import 'medical_words.dart';
import 'money.dart';
import 'plants.dart';
import 'shops.dart';
import 'trips.dart';
import 'wardrobe.dart';

typedef AskFound = ({AskText source, String text, int start, int end, String? day, String? open});

// vor der id einer Packung, damit sie nie als Medikament durchgeht
const cabinetId = 'schrank:';

// care.rs liest beides: Verband und Geräte sind dort nie Tabletten
String shelfId(CabinetRow c) => '$cabinetId${c.kind == CabinetKind.supply ? 'verband:' : ''}${c.id}';

bool delicateTask(Task t, MedicalCheck touchy) => t.homework || touchy(t.title);

bool delicateAppt(Appointment a, MedicalCheck touchy) => a.kind != ApptKind.other || touchy(a.title);

// ein Name je Bereich, gleich geschriebene legen ihre IDs zusammen
class _Names {
  final _own = <(AskTopic, String), ({String text, Set<String> ids, bool delicate})>{};

  void add(AskTopic topic, String text, {String? id, bool delicate = false}) {
    final name = text.trim();
    if (name.isEmpty) return;
    final own = _own.putIfAbsent((topic, name.toLowerCase()), () => (text: name, ids: {}, delicate: delicate));
    if (id != null) own.ids.add(id);
  }

  List<AskName> get all => [
    for (final MapEntry(key: (topic, _), value: own) in _own.entries)
      AskName(text: own.text, topic: topic, ids: [...own.ids], delicate: own.delicate),
  ];
}

extension AskRows on AppDb {
  Future<List<AskTopic>> askTopics() async {
    final p = await prefs();
    final meds = await medsOn(await today());
    return [
      for (final t in AskTopic.values)
        if (topicOn(t, p, meds: meds)) t,
    ];
  }

  // auch aus ausgeschalteten Bereichen: Rust soll „ist gerade aus“ sagen und eigene Mittel als Tabletten erkennen
  Future<List<AskName>> askNames() async {
    final known = await loadKnownMeds();
    return transaction(() async {
      final names = _Names();
      final own = await select(meds).get();
      final touchy = medicalCheck(known, await ownMedNames());
      for (final t in await liveTasks()) {
        names.add(AskTopic.tasks, t.title, id: t.id, delicate: delicateTask(t, touchy));
      }
      for (final r in await liveRooms()) {
        names.add(AskTopic.rooms, r.name, id: r.id);
      }
      for (final d in await (select(dishes)..where((d) => d.deletedAt.isNull())).get()) {
        names.add(AskTopic.meals, d.name, id: d.id);
      }
      for (final name in await _distinct(meals.name, meals)) {
        names.add(AskTopic.meals, name);
      }
      for (final g in await liveGroceries()) {
        names.add(AskTopic.purchases, g.name, id: g.id);
      }
      for (final s in await liveShops()) {
        names.add(AskTopic.shops, s.name, id: s.id);
      }
      for (final m in await liveMoneyItems()) {
        names.add(AskTopic.money, m.title, id: m.id);
      }
      for (final m in own) {
        names.add(AskTopic.meds, m.name, id: m.id);
        final name = m.name.toLowerCase();
        for (final k in known) {
          final also = [k.name, ...k.brands];
          if (!also.any((n) => name.contains(n.toLowerCase()))) continue;
          for (final n in also) {
            names.add(AskTopic.meds, n, id: m.id);
          }
        }
      }
      if ((await prefs()).cabinetOn) {
        for (final c in await liveCabinet()) {
          names.add(AskTopic.meds, c.name, id: shelfId(c));
        }
      }
      for (final c in await liveCheckups()) {
        names.add(AskTopic.checkups, c.title, id: c.id);
      }
      for (final s in await liveShots()) {
        names.add(AskTopic.shots, s.name, id: s.id);
      }
      for (final name in await _distinct(labValues.name, labValues, all: true)) {
        names.add(AskTopic.labs, name);
      }
      for (final c in await liveClothes()) {
        names.add(AskTopic.wardrobe, c.name, id: c.id);
      }
      for (final p in await livePlants()) {
        names.add(AskTopic.plants, p.name, id: p.id);
        names.add(AskTopic.plants, p.species ?? '', id: p.id);
      }
      for (final g in await liveGiftPeople()) {
        names.add(AskTopic.gifts, g.name, id: g.id);
      }
      for (final j in await liveJourneys()) {
        names.add(AskTopic.journeys, j.place, id: j.id, delicate: touchy(j.place));
      }
      for (final w in await liveWays()) {
        names.add(AskTopic.journeys, w.name, id: w.id, delicate: touchy(w.name));
      }
      for (final t in await (select(trips)..where((t) => t.deletedAt.isNull() & t.appointmentId.isNull())).get()) {
        names.add(AskTopic.journeys, t.title, id: t.id, delicate: touchy(t.title));
      }
      for (final name in [...await _distinct(watched.title, watched), ...await _distinct(watched.series, watched)]) {
        names.add(AskTopic.watched, name);
      }
      for (final i in await liveIdeas()) {
        names.add(AskTopic.ideas, i.title, id: i.id);
      }
      for (final t in await liveTopics()) {
        names.add(AskTopic.learn, t.name, id: t.id);
      }
      return names.all;
    });
  }

  Future<List<String>> _distinct(GeneratedColumn<String> name, TableInfo<Table, dynamic> table, {bool all = false}) =>
      customSelect(
        'SELECT DISTINCT ${name.name} AS n FROM ${table.actualTableName} '
        'WHERE ${name.name} IS NOT NULL${all ? '' : ' AND deleted_at IS NULL'}',
        readsFrom: {table},
      ).map((row) => row.read<String>('n')).get();

  // ohne delicate bleibt alles draußen, was zu Gesundheit und Therapie gehört, auch einzelne Aufgaben und Termine
  Future<List<AskFound>> askSearch(List<String> words, {bool delicate = false}) async {
    final patterns = {for (final w in words) ...askPatterns(word: w)}.toList();
    if (patterns.isEmpty) return const [];
    final topics = {...await askTopics()};
    final p = await prefs();
    final shown = [
      for (final s in askTexts)
        if ((s.on?.call(p) ?? topics.contains(s.topic)) && (delicate || !askDelicate(topic: s.topic))) s,
    ];
    String like(String column) => [for (final i in patterns.indexed) '$column LIKE ?${i.$1 + 1}'].join(' OR ');
    final rows = await customSelect(
      [
        for (final (i, s) in shown.indexed)
          'SELECT $i AS src, t.${s.column} AS body, ${s.day} AS day, ${s.about} AS about, ${s.open} AS opens '
              'FROM ${s.table} t ${s.join} WHERE ${s.alive} AND (${like('t.${s.column}')})'
              '${delicate ? '' : ' AND NOT (${s.marked})'}',
      ].join(' UNION ALL '),
      variables: [for (final p in patterns) Variable.withString(p)],
    ).get();
    final touchy = await medicalWords();
    bool hot(QueryRow r) => [r.read<String>('body'), ?r.readNullable<String>('about')].any(touchy);
    final days = <String?, String?>{};
    String? dayOf(QueryRow r) {
      final day = r.readNullable<String>('day');
      return days.putIfAbsent(day, () => realDay(day));
    }

    Future<List<AskHit>> hits(List<QueryRow> rows) => askHits(
      rows: [
        for (final r in rows)
          AskRow(topic: shown[r.read<int>('src')].topic, day: dayOf(r), text: r.read<String>('body')),
      ],
      words: words,
    );
    var open = rows;
    var found = await hits(open);
    // alle Zeilen zu prüfen dauert bei „Öl“ eine Sekunde, darum zweimal nur die Treffer
    for (var round = 1; !delicate && found.any((h) => hot(open[h.row])); round++) {
      final hit = {for (final h in found) h.row};
      open = [
        for (final (i, r) in open.indexed)
          if (!((round > 2 || hit.contains(i)) && hot(r))) r,
      ];
      found = await hits(open);
    }
    return [
      for (final h in found)
        if (open[h.row] case final r)
          (
            source: shown[r.read<int>('src')],
            text: r.read<String>('body'),
            start: h.start,
            end: h.end,
            day: dayOf(r),
            open: r.readNullable<String>('opens'),
          ),
    ];
  }

  Future<AskReply> readQuestion(String question, DateTime now, {List<AskName>? names}) async {
    final p = await prefs();
    return askRead(
      text: question,
      nowMs: now.millisecondsSinceEpoch,
      timeZone: p.timeZone,
      dayStartMin: p.dayStartMin,
      names: names ?? await askNames(),
      on_: await askTopics(),
    );
  }
}
