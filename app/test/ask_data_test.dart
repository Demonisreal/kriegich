import 'dart:io';

import 'package:drift/drift.dart' show DriftSqlType, Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/ask.dart';
import 'package:schritt/data/ask_texts.dart';
import 'package:schritt/data/cabinet.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/money.dart';
import 'package:schritt/features/ask/ask_answer.dart';
import 'package:schritt/features/ask/ask_examples.dart';
import 'package:schritt/features/ask/ask_labels.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/api/ask.dart';
import 'package:schritt/src/rust/api/plants.dart' show PlantAct;
import 'package:schritt/src/rust/api/tasks.dart' show RepeatKind;
import 'package:schritt/src/rust/api/therapy.dart' show ApptKind;
import 'package:schritt/src/rust/api/wardrobe.dart' show ClothPart;
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';
import 'new_areas.dart';

bool _skipped(String column) => askSkips.values
    .expand((list) => list.split(' '))
    .any((mark) => mark.startsWith('*') ? column.endsWith(mark.substring(1)) : column == mark);

final measuring = Platform.environment['MESSEN'] != null;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late String day;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(
      externalLibrary: ExternalLibrary.open('../target/${measuring ? 'release' : 'debug'}/libapp_bridge.so'),
    );
  });
  setUp(() async {
    db = await bareDb();
    await db.savePrefs(
      const SettingsCompanion(
        askOn: Value(true),
        foodOn: Value(true),
        moneyOn: Value(true),
        stashOn: Value(true),
        plantsOn: Value(true),
        apptsOn: Value(true),
        healthOn: Value(true),
        journeyOn: Value(true),
        sleepOn: Value(true),
      ),
    );
    day = await db.today();
  });
  tearDown(() => db.close());

  Future<void> meal(String name, int ago) => db
      .into(db.meals)
      .insert(MealsCompanion.insert(id: newId(), day: daysBefore(day, ago), name: name, updatedAt: DateTime.now()));

  Future<Task> task(String title, {bool homework = false}) async {
    final id = newId();
    await db
        .into(db.tasks)
        .insert(
          TasksCompanion.insert(
            id: id,
            title: title,
            repeatKind: RepeatKind.once,
            startDay: day,
            homework: Value(homework),
            updatedAt: DateTime.now(),
          ),
        );
    return db.task(id);
  }

  Future<AskReply> read(String question) => db.readQuestion(question, DateTime.now());

  Future<AskAnswer> answer(String question) async {
    final reply = await read(question);
    expect(reply.read, AskRead.sure, reason: question);
    return (await Answerer.of(db, DateTime.now())).answer(reply.asks.single);
  }

  test('jede Textspalte steht in askTexts oder mit Grund in askSkips', () {
    final texts = {for (final s in askTexts) '${s.table}.${s.column.replaceAll('"', '')}'};
    final columns = {
      for (final t in db.allTables)
        for (final c in t.$columns)
          if (c.type == DriftSqlType.string) '${t.actualTableName}.${c.name}',
    };
    expect(columns.where((c) => !texts.contains(c) && !_skipped(c)), isEmpty);
    expect(texts.where(_skipped), isEmpty);
    expect(texts.difference(columns), isEmpty);
    final named = askSkips.values.expand((list) => list.split(' ')).where((mark) => !mark.startsWith('*'));
    expect(named.toSet().difference(columns), isEmpty);
  });

  test('jede Quelle lässt sich abfragen, auch die neuen Tabellen', () async {
    await task('Fenster putzen');
    await db.customStatement('PRAGMA foreign_keys = OFF');
    await fill20(db);
    await db.savePrefs(const SettingsCompanion(savingsOn: Value(true), carOn: Value(true)));
    final found = await db.askSearch(['Fahrrad']);
    expect(found.single.source.page, AskPage.savings);
    expect((await db.askSearch(['Kombi'], delicate: true)).map((f) => f.source.page), contains(AskPage.car));
    await db.savePrefs(const SettingsCompanion(savingsOn: Value(false)));
    expect(await db.askSearch(['Fahrrad']), isEmpty);
  });

  test('heikle Zeilen verdrängen keine anderen, wie viele es auch sind', () async {
    for (var i = 0; i < 24; i++) {
      await task('Schlüssel für Dr. Beispiel $i');
    }
    await db
        .into(db.tasks)
        .insert(
          TasksCompanion.insert(
            id: newId(),
            title: 'Schlüssel nachmachen',
            repeatKind: RepeatKind.once,
            startDay: daysBefore(day, 90),
            updatedAt: DateTime.now(),
          ),
        );
    expect((await db.askSearch(['Schlüssel'])).map((f) => f.text), ['Schlüssel nachmachen']);
    expect(await db.askSearch(['Schlüssel'], delicate: true), hasLength(5));
  });

  test('eigene Mittel stehen ohne „Dort auch suchen“ nirgends', () async {
    await db.setMedsOn(true, day);
    await db.savePrefs(const SettingsCompanion(tripsOn: Value(true)));
    for (final (name, until) in [
      ('Candesartan Beispiel 8 mg', null),
      ('Schlummerin', daysBefore(day, 3)),
      ('Ibu 400', null),
    ]) {
      await db
          .into(db.meds)
          .insert(
            MedsCompanion.insert(
              id: newId(),
              name: name,
              perIntake: 1,
              startDay: daysBefore(day, 90),
              deletedDay: Value(until),
              updatedAt: DateTime.now(),
            ),
          );
    }
    final hidden = ['Candesartan nehmen', 'Schlummerinpackung holen', 'ibu einpacken', 'Atacand abholen'];
    final open = ['Ibumusik hören', 'Fenster putzen'];
    final monday = daysBefore(day, DateTime.parse(day).weekday - 1);
    for (final title in [...hidden, ...open]) {
      await db.complete((await task(title)).id, daysBefore(monday, 3), 'Europe/Berlin');
      await db.addExpense(DateTime.now(), 500, what: title);
    }
    await db.saveAppointment(
      title: hidden.first,
      at: DateTime.now().add(const Duration(days: 2)),
      kind: ApptKind.other,
    );
    final drugs = RegExp('candesartan|schlummerin|ibu |atacand', caseSensitive: false);

    final done = await answer('Was habe ich letzte Woche geschafft?');
    expect({for (final l in done.lines) l.title}, {...open});
    expect((await askExamples(db, DateTime.now(), await db.askNames())).join('|'), isNot(contains(drugs)));
    expect((await answer('Wann ist mein nächster Termin?')).small, 'Ein Termin');
    for (final word in ['Candesartan', 'Schlummerin', 'Ibu', 'Atacand', 'nehmen', 'holen']) {
      expect((await db.askSearch([word])).where((f) => drugs.hasMatch(f.text)), isEmpty, reason: word);
    }
    expect(await db.askSearch(['Candesartan'], delicate: true), isNotEmpty);
    expect((await db.askSearch(['Ibumusik'])), hasLength(2));
  });

  group('ein Mittel nur aus der Hausapotheke', () {
    setUp(() async {
      await db.setMedsOn(true, day);
      await db.savePrefs(const SettingsCompanion(cabinetOn: Value(true)));
      final id = await db.saveMed(
        MedsCompanion(name: const Value('Schlummerin'), perIntake: const Value(1), startDay: Value(daysBefore(day, 9))),
        const [0],
      );
      await db
          .into(db.medCounts)
          .insert(
            MedCountsCompanion.insert(
              id: newId(),
              medId: id,
              amount: 20,
              countedAt: DateTime.now(),
              updatedAt: DateTime.now(),
            ),
          );
      await db.saveCabinet((
        kind: CabinetKind.remedy,
        name: 'Quastelin',
        place: CabinetPlace.bath,
        placeName: '',
        expires: '2036-11',
      ));
    });

    for (final (question, big) in [
      ('Wie viele Quastelin habe ich noch?', 'Das steht nur in deiner Hausapotheke.'),
      ('Habe ich heute Quastelin genommen?', 'Das steht nur in deiner Hausapotheke.'),
      // führt zu „zuletzt eingetragen“
      ('Soll ich Quastelin nehmen?', noAdvice),
    ]) {
      test(question, () async {
        final reply = await read(question);
        final a = await (await Answerer.of(db, DateTime.now())).answer(reply.asks.single);
        expect(a.big, big);
        expect(
          [for (final l in a.lines) (l.title, l.meta)],
          [('Quastelin', 'Hausapotheke · Bis Ende November 2036, Bad')],
        );
        expect(
          [a.big, a.small, ...a.notes, for (final l in a.lines) l.title].join(' '),
          isNot(contains('Schlummerin')),
        );
      });
    }

    test('„Wann zuletzt genommen?“ nennt kein anderes Mittel', () async {
      final reply = await read('Wann habe ich zuletzt Quastelin genommen?');
      expect(reply.read, AskRead.search);
      expect(reply.asks, isEmpty);
      expect(await db.askSearch(reply.words), isEmpty);
      final deep = await db.askSearch(reply.words, delicate: true);
      expect({for (final f in deep) f.text}, {'Quastelin'});
    });

    test('die Suche nennt es erst nach „Dort auch suchen“, ausgeschaltet nie', () async {
      expect(await db.askSearch(['Quastelin']), isEmpty);
      expect((await db.askSearch(['Quastelin'], delicate: true)).single.source.page, AskPage.cabinet);
      await db.savePrefs(const SettingsCompanion(cabinetOn: Value(false)));
      expect(await db.askSearch(['Quastelin'], delicate: true), isEmpty);
      expect({for (final n in await db.askNames()) n.text}, isNot(contains('Quastelin')));
    });
  });

  test('Verband und feste Wörter rufen bei Alltagsfragen keine Hilfe, ein Mittel daneben schon', () async {
    await db.savePrefs(const SettingsCompanion(cabinetOn: Value(true)));
    Future<void> put(CabinetKind kind, String name) =>
        db.saveCabinet((kind: kind, name: name, place: null, placeName: '', expires: null));
    await put(CabinetKind.supply, 'Einmalhandschuhe');
    await put(CabinetKind.supply, 'Sicherheitsnadeln');
    await put(CabinetKind.supply, 'Pflaster wasserfest');
    await put(CabinetKind.remedy, 'Quastelin');
    for (final question in [
      'Warum ist auf einmal so viel Geld weg?',
      'Habe ich diesen Monat einmal zu viel ausgegeben?',
      'Ist sicher noch genug Wein da?',
      'Reichen 5 Pflaster?',
    ]) {
      expect((await read(question)).read, isNot(AskRead.help), reason: question);
    }
    expect((await read('Ich habe zu viel Quastelin')).read, AskRead.help);
    // auch als Verband eingetragen bleibt ein eigenes Medikament eins
    await put(CabinetKind.supply, 'Schlummerin');
    expect((await read('Ich habe zu viel Schlummerin')).read, isNot(AskRead.help));
    await db.saveMed(
      MedsCompanion(name: const Value('Schlummerin'), perIntake: const Value(1), startDay: Value(day)),
      const [0],
    );
    expect((await read('Ich habe zu viel Schlummerin')).read, AskRead.help);
  });

  test('Kurzformen und andere Schreibweisen bleiben verborgen, Alltagswörter aus Mittelnamen nicht', () async {
    const own = ['B12 Spritze', 'Müdol', 'Kleine weiße Tablette zum Schlafen', 'Schlummerin gegen trübe Gedanken'];
    for (final name in own) {
      await db
          .into(db.meds)
          .insert(
            MedsCompanion.insert(id: newId(), name: name, perIntake: 1, startDay: day, updatedAt: DateTime.now()),
          );
    }
    const hidden = [
      'Ibu holen',
      'Benuron holen',
      'ben u ron holen',
      'Ferrosanol holen',
      'Ferro-Sanol holen',
      'B12 holen',
      'B 12 holen',
      'Muedol holen',
      'Mu\u0308dol holen',
      'Schlummerin holen',
      'LThyroxin holen',
      'Vitamin D holen',
    ];
    const harmless = [
      'Schlafen gehen und Holz holen',
      'Weiße Wäsche holen',
      'Kleine Runde, Brot holen',
      'Trübe Gedanken wegholen',
      'Vitamindrink holen',
      'Ibumusik holen',
      'Benno holen',
    ];
    for (final title in [...hidden, ...harmless]) {
      await db.complete((await task(title)).id, day, 'Europe/Berlin');
    }
    final done = await answer('Was habe ich heute geschafft?');
    expect({for (final l in done.lines) l.title}, {...harmless});
    for (final word in ['holen', 'Ibu', 'Benuron', 'Ferrosanol', 'B12', 'Muedol']) {
      expect((await db.askSearch([word])).map((f) => f.text).where(hidden.contains), isEmpty, reason: word);
    }
  });

  test('Ausgaben: was nach Gesundheit klingt, steht gesammelt da, die Summe stimmt', () async {
    final now = DateTime.now();
    for (final (what, cents) in [('Psychotherapie', 9000), ('Kino', 1200), ('Apotheke', 850), ('Vitamin D3', 400)]) {
      await db.addExpense(now, cents, what: what);
    }
    final all = await answer('Was habe ich diesen Monat ausgegeben?');
    expect(all.big, 'Etwa 115\u00a0€.');
    expect(all.small, contains('4\u00a0Ausgaben'));
    expect([for (final l in all.lines) l.title], [startsWith('Ausgabe, '), 'Weitere Ausgaben']);
    expect([for (final l in all.lines) l.meta], ['Kino, 12,00\u00a0€', '102,50\u00a0€']);
    expect([all.small, ...all.notes].join().toLowerCase(), isNot(contains('gesundheit')));
  });

  test('nachts vor vier heißt der Kalendertag bei Geld, wie er heißt', () async {
    (db as DatedDb).day = '2026-12-31';
    final night = DateTime(2027, 1, 1, 2);
    await db.addExpense(DateTime(2026, 12, 31, 12), 1100, what: 'Kino');
    await db.addExpense(DateTime(2027, 1, 1, 1), 700, what: 'Taxi');
    Future<AskAnswer> at(String question) async =>
        (await Answerer.of(db, night)).answer((await db.readQuestion(question, night)).asks.single);
    final before = await at('Was habe ich gestern ausgegeben?');
    expect((before.big, before.small), ('Etwa 11\u00a0€.', 'Gestern, 1\u00a0Ausgabe'));
    final now = await at('Was habe ich heute ausgegeben?');
    expect((now.big, now.small), ('Etwa 7\u00a0€.', 'Heute, 1\u00a0Ausgabe'));
    final food = await at('Was habe ich gestern für Essen ausgegeben?');
    expect(food.big, nothingFound);
  });

  test('„Wegfahren“ aus: auch die Suche zeigt keine Reise', () async {
    await db
        .into(db.journeys)
        .insert(
          JourneysCompanion.insert(
            id: newId(),
            place: const Value('Hannover'),
            startDay: daysBefore(day, 48),
            endDay: daysBefore(day, 45),
            updatedAt: DateTime.now(),
          ),
        );
    await db.savePrefs(const SettingsCompanion(tripsOn: Value(true)));
    expect(await db.askSearch(['Hannover']), hasLength(1));
    await db.savePrefs(const SettingsCompanion(journeyOn: Value(false)));
    expect(await db.askSearch(['Hannover']), isEmpty);
  });

  test('ein Beispiel, das Rust nicht sicher liest, kommt nicht vor', () async {
    for (final title in ['Am Montag Tonne raus', 'Fenster putzen']) {
      await db.complete((await task(title)).id, day, 'Europe/Berlin');
    }
    final shown = await askExamples(db, DateTime.now(), await db.askNames());
    expect(shown, ['Wann habe ich zuletzt Fenster putzen gemacht?']);
  });

  test('die selbst eingetippte Farbe wird gefunden', () async {
    await db.savePrefs(const SettingsCompanion(wardrobeOn: Value(true)));
    await db
        .into(db.clothes)
        .insert(
          ClothesCompanion.insert(
            id: newId(),
            name: 'Pullover',
            part: ClothPart.values.first,
            color: const Value('petrolblau'),
            addedDay: day,
            updatedAt: DateTime.now(),
          ),
        );
    expect((await db.askSearch(['petrolblau'])).single.source.column, 'color');
  });

  test('zuletzt gegessen mit Tippfehler, Tagen und Fundstellen', () async {
    await meal('Lasagne', 17);
    await meal('Lasagne', 60);
    await meal('Reis', 2);
    final a = await answer('Wann hatte ich zuletzt Lasange?');
    expect(a.big, 'Am ${weekdayText(daysBefore(day, 17), day)}.');
    expect(a.small, 'Lasagne, vor 17\u00a0Tagen');
    expect(a.lines, hasLength(2));
  });

  test('geschafft: Heikles fehlt und das steht immer dabei', () async {
    final monday = daysBefore(day, DateTime.parse(day).weekday - 1);
    final last = daysBefore(monday, 3);
    for (final t in [
      await task('Fenster putzen'),
      await task('Zahnarzt anrufen'),
      await task('Gedanken aufschreiben', homework: true),
    ]) {
      await db.complete(t.id, last, 'Europe/Berlin');
    }
    final a = await answer('Was habe ich letzte Woche geschafft?');
    expect(a.big, 'Eine Sache geschafft.');
    expect(a.lines.single.title, 'Fenster putzen');
    expect(a.notes, ['Gesundheit und Therapie sind nicht dabei.']);
    await db.customStatement('DELETE FROM completions');
    final none = await answer('Was habe ich letzte Woche geschafft?');
    expect((none.big, none.notes), (nothingFound, a.notes));
  });

  test('Ausgaben: Summe wie unter „Geld“, Beginn mitten im Zeitraum steht dabei', () async {
    final now = DateTime.now();
    await db.addExpense(now, 850, what: 'Bäcker');
    await db.addExpense(now, 1200, what: 'Kino');
    final all = await answer('Was habe ich diesen Monat ausgegeben?');
    expect(all.big, 'Etwa 21\u00a0€.');
    expect((await db.spentFrom('')).fold(0, (sum, s) => sum + s.cents), 2050);
    expect(all.small, contains('2\u00a0Ausgaben'));
    final food = await answer('Was habe ich diesen Monat für Essen ausgegeben?');
    expect(food.big, 'Etwa 9\u00a0€.');
    expect(food.lines.single.meta, startsWith('Bäcker'));
  });

  test('nächster Termin: ein heikler verrät nur Tag und Uhrzeit', () async {
    final at = DateTime.now().add(const Duration(days: 3));
    await db.saveAppointment(title: 'Gespräch Nord', at: at, kind: ApptKind.therapy);
    final a = await answer('Wann ist mein nächster Termin?');
    expect(a.small, 'Ein Termin');
    expect([a.big, ...a.notes, for (final l in a.lines) '${l.title} ${l.meta}'].join(), isNot(contains('Nord')));
    await db.saveAppointment(title: 'Reifen', at: DateTime.now().add(const Duration(days: 1)), kind: ApptKind.other);
    expect((await answer('nächster Termin')).small, 'Reifen');
  });

  test('Friseur: der Termin sagt nicht, dass jemand da war', () async {
    final past = DateTime.now().subtract(const Duration(days: 40));
    await db.saveAppointment(title: 'Friseur', at: past, kind: ApptKind.other);
    expect((await answer('Wann war ich zuletzt beim Friseur?')).big, startsWith('Dein Termin „Friseur“ war am'));
    await db.savePrefs(SettingsCompanion(barberDay: Value(daysBefore(day, 9)), bathOn: const Value(true)));
    final a = await answer('Wann war ich zuletzt beim Friseur?');
    expect((a.big, a.small), ('Am ${weekdayText(daysBefore(day, 9), day)}.', 'Friseur'));
    expect(a.lines, hasLength(2));
  });

  test('„Friseur anrufen“ ist kein Besuch', () async {
    final visit = DateTime.now().subtract(const Duration(days: 40));
    await db.saveAppointment(title: 'Friseur', at: visit, kind: ApptKind.other);
    for (final title in [
      'Friseur anrufen',
      'Termin beim Friseur machen',
      'Friseurtermin absagen',
      'Friseur anschreiben',
      'Friseurtermin eintragen',
      'Neuen Friseur suchen',
      'Friseurtermin bestätigen',
    ]) {
      await db.complete((await task(title)).id, daysBefore(day, 3), 'Europe/Berlin');
    }
    final a = await answer('Wann war ich zuletzt beim Friseur?');
    expect(a.big, startsWith('Dein Termin „Friseur“ war am'));
    expect(a.lines, hasLength(1));
    await db.complete((await task('Haare schneiden lassen')).id, daysBefore(day, 2), 'Europe/Berlin');
    final cut = await answer('Wann war ich zuletzt beim Friseur?');
    expect((cut.small, cut.lines.length), ('„Haare schneiden lassen“ abgehakt', 2));
    await db.complete((await task('Friseurbesuch')).id, daysBefore(day, 1), 'Europe/Berlin');
    expect((await answer('Wann war ich zuletzt beim Friseur?')).lines, hasLength(3));
  });

  test('Tabletten: nichts als „nicht genommen“, ohne Zählung steht das da', () async {
    await db.setMedsOn(true, day);
    final id = newId();
    await db
        .into(db.meds)
        .insert(
          MedsCompanion.insert(
            id: id,
            name: 'Beispielmittel',
            perIntake: 1,
            startDay: daysBefore(day, 5),
            updatedAt: DateTime.now(),
          ),
        );
    await db
        .into(db.medSlots)
        .insert(
          MedSlotsCompanion.insert(
            id: newId(),
            medId: id,
            fromDay: daysBefore(day, 5),
            slots: '[480]',
            updatedAt: DateTime.now(),
          ),
        );
    expect((await answer('Habe ich gestern meine Tabletten genommen?')).big, '08:00 ist noch nicht eingetragen.');
    expect((await answer('Wie viele Tabletten habe ich noch?')).big, contains('noch nicht gezählt'));
    final names = await db.askNames();
    expect(names.where((n) => n.topic == AskTopic.meds).single.ids, [id]);
  });

  test('gegossen, verreist, Vorrat und Einkaufsliste', () async {
    final plant = newId();
    await db
        .into(db.plants)
        .insert(PlantsCompanion.insert(id: plant, name: 'Monstera', addedDay: day, updatedAt: DateTime.now()));
    await db
        .into(db.plantLog)
        .insert(
          PlantLogCompanion.insert(
            id: newId(),
            plantId: plant,
            day: daysBefore(day, 4),
            what: PlantAct.watered,
            at: DateTime.now(),
            updatedAt: DateTime.now(),
          ),
        );
    expect((await answer('Wann habe ich die Monstera gegossen?')).small, 'Monstera');
    for (final (start, end) in [(48, 45), (-20, -23)]) {
      await db
          .into(db.journeys)
          .insert(
            JourneysCompanion.insert(
              id: newId(),
              place: const Value('Hannover'),
              startDay: daysBefore(day, start),
              endDay: daysBefore(day, end),
              updatedAt: DateTime.now(),
            ),
          );
    }
    final away = await answer('Wann war ich zuletzt in Hannover?');
    expect(away.big, '${capital(daysText(daysBefore(day, 48), daysBefore(day, 45), day))}.');
    expect(away.notes.single, startsWith('Das nächste Mal ist am '));
    expect((await answer('Was ist noch im Vorrat?')).big, 'Im Vorrat steht gerade nichts.');
    expect((await answer('Was steht auf der Einkaufsliste?')).big, 'Auf der Einkaufsliste steht nichts.');
  });

  test('jeder Bereich findet seinen Ort, ausgeschaltete stehen nicht in der Liste', () async {
    final all = await answer('Wo finde ich meine Impfungen?');
    expect((all.big, all.button), ('Das findest du unter „Gesundheitsakte“.', AskTopic.shots));
    await db.savePrefs(const SettingsCompanion(moneyOn: Value(false)));
    final off = await read('Was habe ich diesen Monat ausgegeben?');
    expect((off.read, offText(off.topic!)), (AskRead.off, 'Geld ist gerade aus.'));
    for (final t in AskTopic.values) {
      expect(offText(t), endsWith('gerade aus.'));
    }
  });

  test('Beispiele werden sicher verstanden und nennen nichts Heikles', () async {
    await meal('Lasagne', 1);
    await meal('Reis', 2);
    await db.addExpense(DateTime.now(), 850, what: 'Bäcker');
    for (final title in ['Zahnarzt anrufen', 'Fenster putzen']) {
      await db.complete((await task(title)).id, day, 'Europe/Berlin');
    }
    final shown = await askExamples(db, DateTime.now(), await db.askNames());
    expect(shown.first, 'Wann gab es zuletzt Lasagne?');
    expect(shown.join(), isNot(contains('Zahnarzt')));
    for (final q in shown) {
      expect((await read(q)).read, AskRead.sure, reason: q);
    }
  });

  test('Zeiträume heißen, wie man sie sagt', () {
    String said(String from, String to, String today) => spanText(AskSpan(from: from, to: to), today);
    expect(said('2026-11-01', '2026-11-30', '2026-12-25'), 'im November');
    expect(said('2026-12-01', '2026-12-25', '2026-12-25'), 'im Dezember');
    expect(said('2025-12-01', '2025-12-31', '2026-01-01'), 'im Dezember 2025');
    expect(said('2024-02-01', '2024-02-29', '2026-01-01'), 'im Februar 2024');
    expect(said('2026-12-14', '2026-12-20', '2026-12-25'), 'vom 14. bis 20.\u00a0Dezember');
    expect(said('2026-11-28', '2026-12-04', '2026-12-25'), 'vom 28.\u00a0November bis 4.\u00a0Dezember');
    expect(said('2026-12-24', '2026-12-24', '2026-12-25'), 'gestern');
    expect(said('2026-01-01', '2026-12-25', '2026-12-25'), 'im Jahr 2026');
  });

  // cargo build --release -p app_bridge, dann MESSEN=1 flutter test test/ask_data_test.dart --name 50.000
  test('Suche über 50.000 Zeilen', () async {
    await db.transaction(() async {
      final once = DateTime.now().toUtc().toIso8601String();
      await db.customStatement(
        'WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 25000) '
        "INSERT INTO expenses (id, at, cents, day, what, updated_at) SELECT 'n' || i, '$once', 100, "
        "date('2021-01-01', '+' || (i / 14) || ' days'), 'Kurze Notiz Nummer ' || i || ' über den Tag, alles soweit gut', '$once' FROM n",
      );
      await db.customStatement(
        'WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 25000) '
        "INSERT INTO meals (id, day, name, updated_at) SELECT 'm' || i, date('2021-01-01', '+' || (i / 14) || ' days'), "
        "'Nudeln mit Soße ' || (i % 400), '$once' FROM n",
      );
    });
    for (final word in ['Lasagne', 'Notiz', 'Öl', 'Öl']) {
      await db.askSearch([word]);
      final watch = Stopwatch()..start();
      final found = await db.askSearch([word]);
      if (word == 'Öl') await task('Öl für Dr. Beispiel');
      stdout.writeln('$word: ${found.length} Treffer in ${watch.elapsedMilliseconds} ms');
    }
    final watch = Stopwatch()..start();
    await read('Wann hatte ich zuletzt Lasagne?');
    stdout.writeln('Frage lesen: ${watch.elapsedMilliseconds} ms');
    watch.reset();
    final shown = await askExamples(db, DateTime.now(), await db.askNames());
    stdout.writeln('${shown.length} Beispiele: ${watch.elapsedMilliseconds} ms');
  }, skip: !measuring);
}
