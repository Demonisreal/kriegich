import 'dart:io';

import 'package:drift/drift.dart';

import '../features/today/today.dart' show daysBefore;
import '../src/rust/api/booklet.dart';
import 'cause.dart';
import 'db.dart';
import 'energy.dart';
import 'medical_words.dart';
import 'money.dart';
import 'photo_files.dart' show savingPhotos;
import 'walks.dart';

const seenMonth = 'seen';
const monthFolder = 'photos/month';

// Medikamente, Stimmung, Geld, Körper und Kontakt gehören nie ins Heft
const _shown = [Area.haushalt, Area.essen, Area.sonstiges];

// Bereiche melden hier die Aufgaben, die nie ins Heft gehören, etwa Kündigungen aus Geld
final privateTasks = <Future<Set<String>> Function(AppDb db)>[(db) => db.cancelTasks(), (db) => db.energyTasks()];

// `taken` ist der Tag der Aufnahme, null heißt unbekannt
typedef PickedPhoto = ({String path, String? taken});

typedef MonthBook = ({
  // erster Tag des Monats
  String month,
  List<BookPage> pages,
  Map<String, MonthPhoto> photos,
});

// Wege als Text aus `Walks.line`
typedef MonthLines = ({List<String> before, List<String> shown});

String monthOf(String day) => '${day.substring(0, 7)}-01';

String monthBefore(String day) => monthOf(daysBefore(monthOf(day), 1));

String lastDayOf(String month) {
  final first = DateTime.parse('${monthOf(month)}T00:00:00Z');
  return DateTime.utc(first.year, first.month + 1, 0).toIso8601String().substring(0, 10);
}

// so lange kann eine frühere Auswahl noch schreiben
const stillWriting = Duration(minutes: 5);

// was liegen bleibt, wenn die App mitten im Schreiben endet: <id>.jpg.<Zahl>
Future<void> clearHalfPhotos(Directory base, {Duration age = Duration.zero}) async {
  final before = DateTime.now().subtract(age);
  for (final name in [monthFolder, savingPhotos]) {
    final folder = Directory('${base.path}/$name');
    if (!await folder.exists()) continue;
    await for (final file in folder.list()) {
      if (file is! File || !RegExp(r'\.jpg\.\d+$').hasMatch(file.path)) continue;
      try {
        if (age > Duration.zero && (await file.lastModified()).isAfter(before)) continue;
        await file.delete();
      } catch (e) {
        logCause('Rest eines Fotos nicht gelöscht', e);
      }
    }
  }
}

// wie title_key in booklet.rs
String _titleKey(String title) => title.trim().toLowerCase();

extension MonthData on AppDb {
  Future<List<BookFind>> monthFinds(String from, String to) async {
    final ticks =
        await (select(completions).join([innerJoin(tasks, tasks.id.equalsExp(completions.taskId))])..where(
              completions.deletedAt.isNull() &
                  completions.localDay.isBetweenValues(from, to) &
                  tasks.area.isInValues(_shown) &
                  tasks.homework.equals(false) &
                  tasks.id.isNotIn({for (final ids in privateTasks) ...await ids(this)}),
            ))
            .get();
    final learned = await (select(
      morsels,
    )..where((m) => m.deletedAt.isNull() & m.flagged.equals(false) & m.readDay.isBetweenValues(from, to))).get();
    final went =
        await (select(ideaLog).join([innerJoin(ideas, ideas.id.equalsExp(ideaLog.ideaId))])..where(
              ideaLog.deletedAt.isNull() &
                  ideaLog.day.isBetweenValues(from, to) &
                  // 1 heißt „eher nicht“
                  (ideaLog.liked.isNull() | ideaLog.liked.isBiggerThanValue(1)),
            ))
            .get();
    final seen = await (select(watched)..where((w) => w.deletedAt.isNull() & w.day.isBetweenValues(from, to))).get();
    // ohne die Linien, für „Heute“ und die Kachel reicht, dass es welche gibt
    final walked = selectOnly(walks)
      ..addColumns([walks.id, walks.day])
      ..where(walks.deletedAt.isNull() & walks.day.isBetweenValues(from, to));
    final medical = await medicalWords();
    return [
      for (final f in await monthPhotosBetween(from, to))
        BookFind(part_: BookPart.photos, day: f.day, id: f.id, title: f.caption),
      for (final p in await potsBetween(from, to))
        if (!medical(p.name)) BookFind(part_: BookPart.cooked, day: p.day, id: p.id, title: p.name),
      for (final row in went)
        if (!medical(row.readTable(ideas).title))
          BookFind(
            part_: BookPart.out,
            day: row.readTable(ideaLog).day,
            id: row.readTable(ideas).id,
            title: row.readTable(ideas).title,
          ),
      for (final row in ticks)
        if (!medical(row.readTable(tasks).title))
          BookFind(
            part_: BookPart.done,
            day: row.readTable(completions).localDay,
            // die Aufgabe, nicht der Haken, damit „Weglassen“ auch für spätere Hefte gilt
            id: row.readTable(tasks).id,
            title: row.readTable(tasks).title,
          ),
      for (final row in await walked.get())
        BookFind(part_: BookPart.outside, day: row.read(walks.day)!, id: row.read(walks.id)!, title: ''),
      for (final w in seen) BookFind(part_: BookPart.watched, day: w.day, id: w.id, title: w.series ?? w.title),
      for (final m in learned) BookFind(part_: BookPart.learned, day: m.readDay!, id: m.id, title: m.title),
    ];
  }

  Future<List<MonthPhoto>> monthPhotosBetween(String from, String to) =>
      (select(monthPhotos)..where((f) => f.deletedAt.isNull() & f.day.isBetweenValues(from, to))).get();

  // weggelassene Aufgaben bleiben es in allen späteren Heften
  Future<List<String>> monthSkipsOf(String month) async {
    final own = month.substring(0, 7);
    final rows = select(monthSkips)
      ..where(
        (s) =>
            s.deletedAt.isNull() &
            (s.month.equals(own) | s.month.isSmallerThanValue(own) & s.key.like('${BookPart.done.name}:%')),
      );
    final keys = [for (final s in await rows.get()) s.key];
    return [...keys, ...await _sameTasks(keys)];
  }

  // neu angelegt ist es für Mika dieselbe Aufgabe
  Future<List<String>> _sameTasks(List<String> skipped) async {
    final prefix = '${BookPart.done.name}:';
    final ids = {
      for (final key in skipped)
        if (key.startsWith(prefix)) key.substring(prefix.length),
    };
    if (ids.isEmpty) return const [];
    final all = await select(tasks).get();
    final titles = {
      for (final t in all)
        if (ids.contains(t.id)) _titleKey(t.title),
    };
    return [
      for (final t in all)
        if (!ids.contains(t.id) && titles.contains(_titleKey(t.title))) '$prefix${t.id}',
    ];
  }

  Future<MonthBook> monthBook(String day) => transaction(() async {
    final month = monthOf(day);
    final last = lastDayOf(month);
    final finds = await monthFinds(month, last);
    return (
      month: month,
      pages: booklet(finds: finds, skipped: await monthSkipsOf(month), month: month),
      photos: {for (final f in await monthPhotosBetween(month, last)) f.id: f},
    );
  });

  Future<MonthLines> monthLines(String month, Set<String> shown) async {
    final all = await liveWalks();
    return (
      before: [
        for (final w in all)
          if (w.day.compareTo(monthOf(month)) < 0) w.line,
      ],
      shown: [
        for (final w in all)
          if (shown.contains(w.id)) w.line,
      ],
    );
  }

  // neueste zuerst, nur Monate mit Inhalt
  Future<List<String>> earlierMonths(String today) => transaction(() async {
    final finds = await monthFinds('', daysBefore(monthOf(today), 1));
    final byMonth = <String, List<BookFind>>{};
    for (final f in finds) {
      byMonth.putIfAbsent(monthOf(f.day), () => []).add(f);
    }
    return [
      for (final month in byMonth.keys.toList()..sort((a, b) => b.compareTo(a)))
        if (booklet(finds: byMonth[month]!, skipped: await monthSkipsOf(month), month: month).isNotEmpty) month,
    ];
  });

  // der Vormonat, vom 1. bis 7. und nur mit Inhalt
  Future<String?> monthReady(String today) => transaction(() async {
    final previous = monthBefore(today);
    return bookletDue(
      today: today,
      finds: await monthFinds(previous, lastDayOf(previous)),
      skipped: await monthSkipsOf(previous),
      previous: previous,
    );
  });

  Future<Future<void> Function()> skipInMonth(String month, String key) => skipEachInMonth(month, [key]);

  Future<Future<void> Function()> skipEachInMonth(String month, List<String> keys) async {
    final ids = {for (final key in keys) newId(): key};
    final now = DateTime.now();
    await batch(
      (b) => b.insertAll(monthSkips, [
        for (final MapEntry(key: id, value: key) in ids.entries)
          MonthSkipsCompanion.insert(id: id, month: month.substring(0, 7), key: key, updatedAt: now),
      ]),
    );
    return () async {
      final gone = DateTime.now();
      await (update(
        monthSkips,
      )..where((s) => s.id.isIn(ids.keys))).write(MonthSkipsCompanion(deletedAt: Value(gone), updatedAt: Value(gone)));
    };
  }

  Future<void> monthSeen(String month) => transaction(() async {
    if ((await monthSkipsOf(month)).contains(seenMonth)) return;
    await skipInMonth(month, seenMonth);
  });

  Future<Future<void> Function()> addMonthPhoto(String day, String path) async {
    final id = newId();
    await into(monthPhotos)
        .insert(MonthPhotosCompanion.insert(id: id, day: day, path: path, updatedAt: DateTime.now()));
    return () => _photo(id, MonthPhotosCompanion(deletedAt: Value(DateTime.now())));
  }

  Future<Future<void> Function()> dropMonthPhoto(String id) async {
    await _photo(id, MonthPhotosCompanion(deletedAt: Value(DateTime.now())));
    return () => _photo(id, const MonthPhotosCompanion(deletedAt: Value(null)));
  }

  Future<void> captionMonthPhoto(String id, String caption) =>
      _photo(id, MonthPhotosCompanion(caption: Value(caption)));

  // so lange wie die Bilddatei; ohne updatedAt, Aufräumen ist kein Eintrag
  Future<void> clearOldCaptions(DateTime now) =>
      (update(monthPhotos)..where(
            (f) => f.deletedAt.isSmallerThanValue(now.subtract(const Duration(days: 30))) & f.caption.equals('').not(),
          ))
          .write(const MonthPhotosCompanion(caption: Value('')));

  Future<void> _photo(String id, MonthPhotosCompanion change) =>
      (update(monthPhotos)..where((f) => f.id.equals(id))).write(change.copyWith(updatedAt: Value(DateTime.now())));
}
