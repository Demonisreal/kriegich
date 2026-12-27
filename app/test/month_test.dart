import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/evening.dart';
import 'package:schritt/data/learn.dart';
import 'package:schritt/data/ideas.dart';
import 'package:schritt/data/money.dart';
import 'package:schritt/data/month.dart';
import 'package:schritt/data/walks.dart';
import 'package:schritt/features/learn/packs.dart';
import 'package:schritt/features/month/month_row.dart';
import 'package:schritt/features/month/month_screen.dart';
import 'package:schritt/src/rust/api/booklet.dart';
import 'package:schritt/src/rust/api/ideas.dart' show IdeaKind;
import 'package:schritt/src/rust/api/money.dart' show MoneyFlow;
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/api/walks.dart' show NewWalk;
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

void main() {
  late DatedDb db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(monthOn: Value(true)));
  });
  tearDown(() => db.close());

  Future<String> done(String title, String on, {Area area = Area.haushalt, bool homework = false}) async {
    final id = await db.saveTask(
      TasksCompanion(
        title: Value(title),
        area: Value(area),
        homework: Value(homework),
        repeatKind: const Value(RepeatKind.daily),
        startDay: const Value('2026-01-01'),
      ),
      const [],
    );
    await db.complete(id, on, 'Europe/Berlin');
    return id;
  }

  Future<void> pot(String name, String on) => db
      .into(db.pots)
      .insert(
        PotsCompanion.insert(id: newId(), day: on, name: name, servings: 2, parts: '[]', updatedAt: DateTime.now()),
      );

  Future<Map<BookPart, List<String>>> book(String month) async => {
    for (final page in (await db.monthBook(month)).pages) page.part_: [for (final e in page.entries) e.title],
  };

  test('eigene und bekannte Mittel kommen nicht ins Heft, auch nicht über Gerichte und Ideen', () async {
    await db
        .into(db.meds)
        .insert(
          MedsCompanion.insert(
            id: newId(),
            name: 'Schlummerin 20 mg',
            perIntake: 1,
            startDay: '2026-01-01',
            deletedDay: const Value('2026-02-01'),
            updatedAt: DateTime.now(),
          ),
        );
    for (final title in [
      'Ramipril nehmen',
      'Schlummerin abholen',
      'Ibu kaufen',
      'Zahnarzt anrufen',
      'Fenster putzen',
    ]) {
      await done(title, '2026-11-10');
    }
    await pot('Schlummerin-Tee', '2026-11-11');
    await pot('Linsensuppe', '2026-11-11');
    final shown = await book('2026-11-01');
    expect(shown[BookPart.done], ['Fenster putzen']);
    expect(shown[BookPart.cooked], ['Linsensuppe']);
  });

  test('Grenzen des Monats', () {
    expect((monthOf('2026-12-22'), monthBefore('2027-01-05')), ('2026-12-01', '2026-12-01'));
    expect(
      [
        for (final m in ['2027-02-01', '2028-02-01', '2026-12-01']) lastDayOf(m),
      ],
      ['2027-02-28', '2028-02-29', '2026-12-31'],
    );
  });

  test('Gekochtes, Geschafftes, Gelerntes und Fotos aus dem Monat', () async {
    await pot('Linsensuppe', '2026-11-03');
    await pot('linsensuppe ', '2026-11-20');
    await pot('Eintopf', '2026-12-01');
    await done('Wäsche', '2026-11-30');
    await db.startTopic(learnPacks.first);
    await db.customStatement("UPDATE morsels SET read_day = '2026-11-12' WHERE id IN ('weltraum-01', 'weltraum-02')");
    await db.customStatement("UPDATE morsels SET flagged = 1 WHERE id = 'weltraum-02'");
    await db.addMonthPhoto('2026-11-08', 'photos/month/a.jpg');
    expect(await book('2026-11-01'), {
      BookPart.photos: [''],
      BookPart.cooked: ['Linsensuppe'],
      BookPart.done: ['Wäsche'],
      BookPart.learned: ['Sonnenlicht ist acht Minuten alt'],
    });
  });

  test('Körper, Kontakt und Hausaufgaben kommen nie hinein, Gelöschtes mit Haken schon', () async {
    await done('Arzttermin machen', '2026-11-03', area: Area.kontakt);
    await done('Fragen für Dr. Berg aufschreiben', '2026-11-03', area: Area.kontakt);
    await done('Duschen', '2026-11-03', area: Area.koerper);
    await done('Gedanken sammeln', '2026-11-03', area: Area.sonstiges, homework: true);
    final shelf = await done('Regal aufbauen', '2026-11-04', area: Area.sonstiges);
    await db.deleteTask(shelf);
    expect(await book('2026-11-01'), {
      BookPart.done: ['Regal aufbauen'],
    });
  });

  test('Aufgaben aus anderen Bereichen, die nie hineingehören, fehlen überall', () async {
    final cancel = await done('Haftpflicht kündigen', '2026-11-03', area: Area.sonstiges);
    // derselbe Titel von Hand angelegt ist nur eine Aufgabe
    expect(await db.earlierMonths('2026-12-02'), ['2026-11-01']);
    Future<Set<String>> kept(AppDb db) async => {cancel};
    privateTasks.add(kept);
    addTearDown(() => privateTasks.remove(kept));
    expect(await book('2026-11-01'), isEmpty);
    expect(await db.earlierMonths('2026-12-02'), isEmpty);
    expect(await db.monthReady('2026-12-02'), isNull);
    await done('Haftpflicht kündigen', '2026-11-04', area: Area.sonstiges);
    expect(await book('2026-11-01'), {
      BookPart.done: ['Haftpflicht kündigen'],
    });
  });

  test('eine Kündigung aus „Geld“ steht nie im Heft, auch umbenannt, zurückgenommen oder ohne den Vertrag', () async {
    final id = await db.saveMoneyItem(
      const MoneyItemsCompanion(
        title: Value('Fitnessstudio'),
        flow: Value(MoneyFlow.cost),
        cents: Value(2990),
        anchorDay: Value('2026-10-01'),
        termEnd: Value('2027-01-31'),
      ),
    );
    final before = await db.moneyItem(id);
    Future<void> cancel(String by, String on) async {
      final old = {for (final t in await db.allTasks()) t.id};
      await db.planCancel(before, by);
      final task = (await db.liveTasks()).firstWhere((t) => !old.contains(t.id));
      await db.saveTask(TasksCompanion(id: Value(task.id), title: const Value('Brief wegen Fitness')), const []);
      await db.complete(task.id, on, 'Europe/Berlin');
    }

    // jedes Jahr kommt eine dazu
    await cancel('2026-12-31', '2026-11-05');
    await cancel('2027-12-31', '2026-11-06');
    expect(await db.cancelTasks(), hasLength(2));
    expect((await db.monthBook('2026-11-01')).pages, isEmpty);
    await db.restoreMoneyItem(before);
    expect((await db.monthBook('2026-11-01')).pages, isEmpty);
    await db.deleteMoneyItem(id);
    expect((await db.monthBook('2026-11-01')).pages, isEmpty);
    expect(await db.earlierMonths('2026-12-02'), isEmpty);
    expect(await db.monthReady('2026-12-02'), isNull);
  });

  test('Unternommenes kommt aus den Ideen, „eher nicht“ und Zurückgenommenes fehlen', () async {
    Future<void> went(String title, String on, {int? liked, bool undone = false}) async {
      final idea = await db.saveIdea(IdeasCompanion(title: Value(title), kind: Value(IdeaKind.values.first)));
      final log = newId();
      await db
          .into(db.ideaLog)
          .insert(IdeaLogCompanion.insert(id: log, ideaId: idea, day: on, updatedAt: DateTime.now()));
      if (liked != null) await db.rateIdea(log, liked);
      if (undone) await db.undoIdea(log);
      if (title == 'Bootsfahrt') await db.deleteIdeas([idea]);
    }

    await went('Museum', '2026-11-05');
    await went('Bootsfahrt', '2026-11-06', liked: 3);
    await went('Minigolf', '2026-11-07', liked: 2);
    await went('Trödelmarkt', '2026-11-08', liked: 1);
    await went('Picknick', '2026-11-09', undone: true);
    await went('Kino', '2026-12-01');
    expect(await book('2026-11-01'), {
      BookPart.out: ['Museum', 'Bootsfahrt', 'Minigolf'],
    });
  });

  test('Gesehenes mit Titel, eine Serie einmal und ohne Folge', () async {
    await db.addWatched('2026-11-02', itemId: 'e3', title: 'Folge 3', series: 'Leuchtturm Nord');
    await db.addWatched('2026-11-09', itemId: 'hafen', title: 'Der stille Hafen');
    await db.addWatched('2026-11-10', itemId: 'e4', title: 'Folge 4', series: 'Leuchtturm Nord');
    await db.addWatched('2026-11-11', itemId: 'gipfel', title: 'Zwei am Gipfel');
    await db.dropWatched((await db.runningOn('2026-11-11'))!.id);
    await db.addWatched('2026-12-01', itemId: 'nebel', title: 'Nebel über der Marsch');
    expect(await book('2026-11-01'), {
      BookPart.watched: ['Leuchtturm Nord', 'Der stille Hafen'],
    });
  });

  group('Draußen', () {
    const line = '[[[10.0,20.0],[10.001,20.0]]]';

    Future<void> walk(String id, String at) =>
        db.addWalk(id, NewWalk(startedMs: DateTime.parse(at).millisecondsSinceEpoch, line: line));

    Future<List<String>> outside(String month) async => [
      for (final page in (await db.monthBook(month)).pages)
        if (page.part_ == BookPart.outside) ...[for (final e in page.entries) e.id],
    ];

    setUp(() => db.savePrefs(const SettingsCompanion(timeZone: Value('Europe/Berlin'), dayStartMin: Value(240))));

    test('Wege aus dem Monat ohne Titel, um den Monatswechsel zählt der App-Tag', () async {
      await walk('okt', '2026-11-01T02:59:00Z');
      await walk('erster', '2026-11-01T03:00:00Z');
      // 03:59 in Berlin
      await walk('letzter', '2026-12-01T02:59:00Z');
      await walk('dez', '2026-12-01T03:00:00Z');
      expect(await outside('2026-10-01'), ['okt']);
      expect(await outside('2026-11-01'), ['erster', 'letzter']);
      expect(await outside('2026-12-01'), ['dez']);
      expect(await book('2026-11-01'), {
        BookPart.outside: ['', ''],
      });
      expect(await db.earlierMonths('2026-12-02'), ['2026-11-01', '2026-10-01']);
      expect(await db.monthReady('2026-12-02'), '2026-11-01');
    });

    test('ohne Wege und nach dem Löschen fehlt der Teil', () async {
      expect(await outside('2026-11-01'), isEmpty);
      await walk('a', '2026-11-05T14:00:00Z');
      await db.deleteWalk('a');
      expect(await outside('2026-11-01'), isEmpty);
      expect(await db.monthReady('2026-12-02'), isNull);
    });

    test('ist „Deine Wege“ aus, bleiben gemerkte Wege im Heft', () async {
      await walk('a', '2026-11-05T14:00:00Z');
      await db.savePrefs(const SettingsCompanion(mapOn: Value(false)));
      expect(await outside('2026-11-01'), ['a']);
    });

    test('„Weglassen“ schreibt je Weg einen Schlüssel, ein Rückgängig holt alle zurück', () async {
      await walk('a', '2026-11-05T14:00:00Z');
      await walk('b', '2026-11-09T14:00:00Z');
      final undo = await db.skipEachInMonth('2026-11-01', ['outside:a', 'outside:b']);
      expect(await db.monthSkipsOf('2026-11-01'), unorderedEquals(['outside:a', 'outside:b']));
      expect(await outside('2026-11-01'), isEmpty);
      await undo();
      expect(await outside('2026-11-01'), ['a', 'b']);
    });

    test('Linien fürs Heft: was davor war und was gezeigt wird', () async {
      await walk('vorher', '2026-10-05T14:00:00Z');
      await walk('weggelassen', '2026-11-04T14:00:00Z');
      await walk('gezeigt', '2026-11-05T14:00:00Z');
      await walk('danach', '2026-12-05T14:00:00Z');
      final lines = await db.monthLines('2026-11-01', {'gezeigt'});
      expect((lines.before.length, lines.shown.length), (1, 1));
    });
  });

  test('Medikamente, Arzt und Therapie kommen in keinem Bereich hinein', () async {
    const never = [
      'Rezept abholen',
      'Neues Rezept',
      'Folgerezept Hausarzt',
      'Apotheke',
      'Tabletten kaufen',
      'Schmerztabletten besorgen',
      'Keine Tabletten mehr, nachbestellen',
      'Medikamente sortieren',
      'Praxis zurückrufen',
      'Zahnarzt',
      'Zahnarztrechnung bezahlen',
      'Ärztin anrufen',
      'Therapie',
      'Zur Psychotherapie fahren',
      'Psychiaterin anrufen',
      'Überweisung holen',
      'Krankmeldung abgeben',
      'Krankenkasse anrufen',
      'Grippeimpfung',
      'Klinik anrufen',
    ];
    for (final (i, title) in never.indexed) {
      await done(title, '2026-11-${'${i + 1}'.padLeft(2, '0')}', area: Area.values[i % 2 == 0 ? 0 : 4]);
    }
    expect(await book('2026-11-01'), isEmpty);
    expect(await db.earlierMonths('2026-12-02'), isEmpty);
    expect(await db.monthReady('2026-12-02'), isNull);
    const fine = [
      'Zähne putzen',
      'Schwarztee kaufen',
      'Therme besuchen',
      'Schimpfwörter sammeln',
      'Rezeption fragen',
      'Spülmaschinentabletten kaufen',
    ];
    for (final (i, title) in fine.indexed) {
      await done(title, '2026-11-0${i + 1}', area: Area.sonstiges);
    }
    expect(await book('2026-11-01'), {BookPart.done: fine});
  });

  test('„Weglassen“ gilt auch für dieselbe Aufgabe, neu angelegt', () async {
    final shelf = await done('Regal streichen', '2026-10-05', area: Area.sonstiges);
    await done('Regal streichen ', '2026-09-05', area: Area.sonstiges);
    await done('regal streichen ', '2026-11-05', area: Area.sonstiges);
    await done('Regal aufbauen', '2026-11-06', area: Area.sonstiges);
    final undo = await db.skipInMonth('2026-10-01', 'done:$shelf');
    expect(await book('2026-10-01'), isEmpty);
    expect(await book('2026-11-01'), {
      BookPart.done: ['Regal aufbauen'],
    });
    // ältere Hefte bleiben, wie sie waren
    expect(await book('2026-09-01'), isNotEmpty);
    await undo();
    expect(await book('2026-11-01'), {
      BookPart.done: ['regal streichen ', 'Regal aufbauen'],
    });
  });

  test('„Weglassen“ gilt für die Aufgabe, auch in späteren Heften, Rückgängig holt sie zurück', () async {
    final shelf = await done('Regal streichen', '2026-10-05', area: Area.sonstiges);
    for (final on in ['2026-11-04', '2026-11-18', '2026-12-09']) {
      await db.complete(shelf, on, 'Europe/Berlin');
    }
    await pot('Linsensuppe', '2026-11-03');
    final entry = (await db.monthBook('2026-11-01')).pages.last.entries.single;
    expect(entry.id, shelf);
    final undo = await db.skipInMonth('2026-11-01', 'done:${entry.id}');
    expect((await book('2026-11-01')).keys, [BookPart.cooked]);
    expect(await book('2026-12-01'), isEmpty);
    // ältere Hefte bleiben, wie sie waren
    expect(await book('2026-10-01'), isNotEmpty);
    await undo();
    expect(await book('2026-12-01'), isNotEmpty);
    // Gekochtes bleibt Sache des einen Hefts
    await pot('Linsensuppe', '2026-12-03');
    final soup = (await db.monthBook('2026-11-01')).pages.first.entries.single.id;
    await db.skipInMonth('2026-11-01', 'cooked:$soup');
    expect((await book('2026-12-01')).keys, contains(BookPart.cooked));
  });

  test('Weglassen und Rückgängig', () async {
    await pot('Linsensuppe', '2026-11-03');
    final id = (await db.monthBook('2026-11-01')).pages.single.entries.single.id;
    final undo = await db.skipInMonth('2026-11-01', 'cooked:$id');
    expect(await book('2026-11-01'), isEmpty);
    await undo();
    expect(await book('2026-11-01'), isNotEmpty);
  });

  test('frühere Hefte: neueste zuerst, leere fehlen, der laufende Monat auch', () async {
    await pot('Linsensuppe', '2026-09-03');
    await pot('Eintopf', '2026-11-03');
    await pot('Auflauf', '2026-12-03');
    await done('Duschen', '2026-10-03', area: Area.koerper);
    expect(await db.earlierMonths('2026-12-22'), ['2026-11-01', '2026-09-01']);
    final id = (await db.monthBook('2026-09-01')).pages.single.entries.single.id;
    await db.skipInMonth('2026-09-01', 'cooked:$id');
    expect(await db.earlierMonths('2026-12-22'), ['2026-11-01']);
  });

  group('Zeile auf „Heute“', () {
    Future<String?> row(String day, {bool quiet = false, Set<String> dismissed = const {}}) =>
        monthRowFor(db, day, quiet: quiet, dismissed: dismissed);

    test('nur vom 1. bis 7. und nur mit Inhalt', () async {
      expect(await row('2026-12-01'), isNull);
      await pot('Linsensuppe', '2026-11-03');
      expect(
        [
          for (final d in ['2026-11-30', '2026-12-01', '2026-12-07', '2026-12-08']) await row(d),
        ],
        [null, '2026-11-01', '2026-11-01', null],
      );
    });

    test('nicht an ruhigen Tagen, nicht nach „Nein danke“, nicht nach „Ansehen“, nicht ausgeschaltet', () async {
      await pot('Linsensuppe', '2026-11-03');
      expect(await row('2026-12-02', quiet: true), isNull);
      expect(await row('2026-12-02', dismissed: {monthRowKey}), isNull);
      await db.savePrefs(const SettingsCompanion(monthOn: Value(false)));
      expect(await row('2026-12-02'), isNull);
      await db.savePrefs(const SettingsCompanion(monthOn: Value(true)));
      await db.monthSeen('2026-11-01');
      await db.monthSeen('2026-11-01');
      expect(await db.monthSkipsOf('2026-11-01'), [seenMonth]);
      expect(await row('2026-12-02'), isNull);
      expect(await book('2026-11-01'), isNotEmpty);
    });
  });

  test('Stand der Kachel', () async {
    expect((await monthStatus(db, '2026-12-02')).text, 'Wird gerade gefüllt');
    await pot('Linsensuppe', '2026-11-03');
    expect((await monthStatus(db, '2026-12-02')).text, 'November liegt bereit');
    expect((await monthStatus(db, '2026-12-22')).text, 'Wird gerade gefüllt');
    await db.savePrefs(const SettingsCompanion(monthOn: Value(false)));
    expect(await monthStatus(db, '2026-12-02'), (text: 'Aus', due: false));
  });
}
