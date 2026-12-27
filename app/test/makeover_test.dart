import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/makeover.dart';
import 'package:schritt/features/makeover/makeover.dart';
import 'package:schritt/src/rust/api/makeover.dart';
import 'package:schritt/src/rust/api/tasks.dart' show RepeatKind;
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

const blocked = [
  'unordentlich', 'chaos', 'aufräum', 'ausmist', 'müll', 'schmutz', 'kahl', 'hässlich', 'altmodisch', //
  'person', 'gesicht', 'bewohner', 'medikament', 'tablette', 'anklemm', 'verkabel', 'sicherungskasten', 'http', 'www.',
];
final wholeWord = RegExp(r'(?<![a-zäöüß])(mann|frau)(?![a-zäöüß])');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;
  late List<SketchRoom> rooms;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    rooms = await loadRooms();
  });
  setUp(() async {
    db = await dbOn('2026-12-25');
    await db.savePrefs(const SettingsCompanion(makeoverOn: Value(true)));
  });
  tearDown(() => db.close());

  RoomSketch named(String title) => rooms.expand((r) => r.ideas).firstWhere((i) => i.title == title);
  Future<void> mood(String on, int drive) => db
      .into(db.moods)
      .insert(MoodsCompanion.insert(id: 'm$on', day: on, drive: Value(drive), updatedAt: DateTime.now()));
  const tight = RoomLimits(cents: 0, noDrill: true, noPaint: true);

  test('jede Idee hält sich an Längen, Preise und die Sperrliste', () {
    for (final idea in rooms.expand((r) => r.ideas)) {
      final why = idea.title;
      expect(idea.title.length, lessThanOrEqualTo(60), reason: why);
      expect(idea.effect.length, lessThanOrEqualTo(160), reason: why);
      // Streichen braucht mehr und längere Schritte, sonst wäre die Dauer gelogen
      expect(idea.steps.length, inInclusiveRange(1, idea.paint ? 8 : 6), reason: why);
      expect(idea.buys.length, lessThanOrEqualTo(4), reason: why);
      for (final s in idea.steps) {
        expect(s.text.length, lessThanOrEqualTo(100), reason: why);
        expect(s.minutes, inInclusiveRange(1, idea.paint ? 30 : 15), reason: why);
      }
      for (final b in idea.buys) {
        expect(b.euros, inInclusiveRange(1, 1000), reason: why);
      }
      final said = [
        idea.title,
        idea.effect,
        for (final s in idea.steps) s.text,
        for (final b in idea.buys) b.name,
      ].join(' ').toLowerCase();
      expect(
        [
          for (final word in blocked)
            if (said.contains(word)) word,
        ],
        isEmpty,
        reason: why,
      );
      expect(wholeWord.hasMatch(said), isFalse, reason: why);
      expect(said, isNot(matches(r'\d')), reason: why);
    }
  });

  test('je Raum mindestens sechs Ideen, vier davon ohne Kauf, Bohren und Streichen', () {
    expect({for (final r in rooms) r.kind}, hasLength(8));
    for (final r in rooms) {
      expect(r.ideas.length, greaterThanOrEqualTo(6), reason: r.name);
      expect(
        r.ideas.where((i) => i.buys.isEmpty && !i.drill && !i.paint).length,
        greaterThanOrEqualTo(4),
        reason: r.name,
      );
    }
    final titles = [
      for (final r in rooms)
        for (final i in r.ideas) i.title,
    ];
    expect(titles.toSet(), hasLength(titles.length));
  });

  test('jeder Kauf hat seine Stelle, gemessen und ausgesucht wird davor', () async {
    final json = jsonDecode(await rootBundle.loadString('assets/makeover/de.json')) as Map<String, dynamic>;
    for (final raw in (json['rooms'] as List).expand((r) => r['ideas'] as List)) {
      final why = raw['title'] as String;
      expect(raw.containsKey('buyAfter'), raw.containsKey('buys'), reason: why);
      if (!raw.containsKey('buys')) continue;
      // nach dem Einkauf kommt immer noch etwas
      expect(raw['buyAfter'], inInclusiveRange(0, (raw['steps'] as List).length - 1), reason: why);
      final plan = named(why).plan;
      final after = plan.skip(plan.indexWhere((s) => s.euros != null)).where((s) => s.euros == null);
      for (final s in after) {
        expect(
          s.text.toLowerCase(),
          isNot(matches(RegExp(r'(?<![a-zäöüß])(messen|nachsehen|aussuchen|suchen|fragen|ausleihen)(?![a-zäöüß])'))),
          reason: why,
        );
      }
    }
  });

  test('Bohren, Streichen und Balkon nennen, worauf es ankommt', () {
    String said(RoomSketch i) => [i.effect, for (final s in i.plan) s.text].join(' ');
    final all = rooms.expand((r) => r.ideas);
    for (final i in all.where((i) => i.drill)) {
      for (final word in ['Vermietung fragen', 'nie über, unter oder neben Steckdose', 'Leitungssucher', 'Dübel']) {
        expect(said(i), contains(word), reason: i.title);
      }
      final order = [for (final s in i.plan) s.text];
      expect(
        order.indexWhere((s) => s.contains('mit dem Leitungssucher')),
        lessThan(order.indexWhere((s) => s.startsWith('Bohren'))),
        reason: i.title,
      );
    }
    expect(all.where((i) => i.drill), hasLength(3));
    for (final i in all.where((i) => i.paint)) {
      expect(said(i), allOf(contains('beim Auszug'), contains('trocknen')), reason: i.title);
    }
    for (final title in ['Ein Stuhl für draußen', 'Sitzplatz in die Sonne', 'Eine Kiste als Tisch']) {
      expect(said(named(title)), contains('mit Abstand zum Geländer'), reason: title);
    }
    expect(said(named('Ein Topf, der jetzt blüht')), contains('auf den Boden'));
  });

  test('alles passt unter 50 €, sonst käme eine Idee nie dran', () {
    for (final r in rooms) {
      for (final i in r.ideas) {
        expect(i.buys.fold(0, (sum, b) => sum + b.euros), lessThanOrEqualTo(50), reason: i.title);
      }
    }
  });

  test('Aufgabe mit Dauer und Schritten, gekauft wird nach dem Platzmachen', () async {
    final lamp = named('Stehlampe neben das Sofa');
    await db.startSketch(lamp, day: '2026-12-26', minutes: sketchMinutes(lamp));
    final task = (await db.liveTasks()).single;
    expect(
      (task.title, task.area, task.repeatKind, task.startDay, task.minutes, task.reminderLevel, task.roomId),
      (lamp.title, Area.haushalt, RepeatKind.once, '2026-12-26', 15, Reminder.off, null),
    );
    expect(
      [for (final s in await db.steps(taskId: task.id)) s.title],
      [
        lamp.steps.first.text,
        'Stehlampe besorgen',
        'Warmweiße LED-Birne besorgen',
        for (final s in lamp.steps.skip(1)) s.text,
      ],
    );
    final row = await db.select(db.makeoverIdeas).getSingle();
    expect(
      (row.taskId, row.makeoverId, row.buys),
      (task.id, null, '[{"name":"Stehlampe","euros":25},{"name":"Warmweiße LED-Birne","euros":5}]'),
    );
  });

  test('„Rückgängig“ hinterlässt weder Aufgabe noch Eintrag', () async {
    final undo = await db.startSketch(named('Sessel ans Fenster'), day: '2026-12-25', minutes: 15);
    expect(await makeoverStatus(db), 'Eine Idee läuft');
    await undo();
    expect(await db.liveTasks(), isEmpty);
    expect((await db.select(db.makeoverIdeas).getSingle()).deletedAt, isNotNull);
    expect(await makeoverStatus(db), 'Kleine Ideen für jeden Raum');
  });

  test('was angelegt ist, kommt nicht noch mal, bis die Aufgabe gelöscht ist', () async {
    final living = rooms.first;
    Future<String?> next() async =>
        sketchFor(living, await loadMakeover(db), limits: tight, quiet: false, further: 0)?.id;
    final first = (await next())!;
    await db.startSketch(named(first), day: '2026-12-25', minutes: 5);
    expect(await next(), isNot(first));
    final task = (await db.liveTasks()).single;
    await db.complete(task.id, '2026-12-25', 'Europe/Berlin');
    expect((await loadMakeover(db)).started, [(title: first, running: false)]);
    expect(await makeoverStatus(db), 'Kleine Ideen für jeden Raum');
    expect(await next(), isNot(first));
    await db.deleteTask(task.id);
    expect(await next(), first);
  });

  test('weggelegt läuft nicht mehr, kommt aber auch nicht neu; verschoben läuft weiter', () async {
    await db.startSketch(named('Decke übers Sofa'), day: '2026-12-25', minutes: 5);
    final task = (await db.liveTasks()).single;
    await db.shiftTask(task.id, '2026-12-28');
    expect(await makeoverStatus(db), 'Eine Idee läuft');
    final undo = await db.shiftTask(task.id, null);
    expect((await loadMakeover(db)).started, [(title: 'Decke übers Sofa', running: false)]);
    expect(await makeoverStatus(db), 'Kleine Ideen für jeden Raum');
    await undo();
    expect(await makeoverStatus(db), 'Eine Idee läuft');
  });

  test('am schweren Tag zuerst die kürzeste ohne Kauf', () async {
    String? first(MakeoverStand stand, {bool quiet = false}) => sketchFor(
      rooms.first,
      stand,
      limits: const RoomLimits(cents: 5000, noDrill: true, noPaint: false),
      quiet: quiet,
      further: 0,
    )?.id;
    final plain = await loadMakeover(db);
    expect(first(plain), isNot('Decke übers Sofa'));
    expect(first(plain, quiet: true), 'Decke übers Sofa');
    await mood('2026-12-24', 1);
    expect((await loadMakeover(db)).drive, 1);
    expect(first(await loadMakeover(db)), 'Decke übers Sofa');
    // der von heute zählt vor dem von gestern
    await mood('2026-12-25', 4);
    expect((await loadMakeover(db)).drive, 4);
  });

  test('Dauer und Preis in Worten', () {
    expect(
      [
        for (final m in [1, 15, 60, 90, 120]) minutesText(m).replaceAll('\u00a0', ' '),
      ],
      [
        'etwa 1 Minute', 'etwa 15 Minuten', 'etwa 1 Stunde', 'etwa 1,5 Stunden', 'etwa 2 Stunden', //
      ],
    );
    List<String> meta(String title) => [for (final m in sketchMeta(named(title))) m.replaceAll('\u00a0', ' ')];
    expect(meta('Sessel ans Fenster'), ['0 €', 'etwa 15 Minuten', '3 Schritte']);
    expect(meta('Eine Wand in deiner Farbe'), ['etwa 50 €', 'etwa 2 Stunden ohne Einkauf', '11 Schritte']);
    expect(meta('Neue Geschirrtücher'), ['etwa 10 €', 'etwa 2 Minuten ohne Einkauf', '2 Schritte']);
  });

  test('viele laufende Ideen füllen nicht die Seite', () {
    expect(runningText(['A', 'B', 'C']), 'Steht bei deinen Aufgaben: A, B, C');
    expect(runningText(['A', 'B', 'C', 'D', 'E']), 'Steht bei deinen Aufgaben: A, B, C und 2\u00a0mehr');
  });

  test('ausgeschaltet steht auf der Kachel „Aus“', () async {
    await db.savePrefs(const SettingsCompanion(makeoverOn: Value(false)));
    expect(await makeoverStatus(db), 'Aus');
  });
}
